package oracle

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strconv"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
)

func TestSimpleQuery(t *testing.T) {
	port, err := strconv.ParseUint(os.Getenv("XPG_TEST_PORT"), 10, 16)
	if err != nil || port == 0 {
		t.Fatal("set XPG_TEST_PORT to the disposable server port")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	conn, err := pgconn.Connect(ctx, fmt.Sprintf("host=127.0.0.1 port=%d user=xpg dbname=postgres sslmode=disable", port))
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := conn.Close(ctx); err != nil {
			t.Error(err)
		}
	}()
	query := func(sql string, count int) []*pgconn.Result {
		t.Helper()
		results, err := conn.Exec(ctx, sql).ReadAll()
		if err != nil || len(results) != count {
			t.Fatalf("%q returned %d results, want %d, error %v", sql, len(results), count, err)
		}
		return results
	}
	expectError := func(sql, code string) {
		t.Helper()
		_, err := conn.Exec(ctx, sql).ReadAll()
		var pgErr *pgconn.PgError
		if !errors.As(err, &pgErr) || pgErr.Code != code {
			t.Fatalf("%q error %v, want SQLSTATE %s", sql, err, code)
		}
	}

	expectError("SELECT FROM WHERE", "42601")
	batch := query("SELECT 1 AS n; SELECT 'café' AS label, NULL, ''", 2)
	for i, name := range []string{"n", "label"} {
		result := batch[i]
		if result.CommandTag.String() != "SELECT 1" || len(result.Rows) != 1 ||
			len(result.FieldDescriptions) != 1+2*i || result.FieldDescriptions[0].Name != name ||
			result.FieldDescriptions[0].DataTypeOID != []uint32{23, 25}[i] {
			t.Fatalf("result %d: %+v", i, result)
		}
	}
	row := batch[1].Rows[0]
	if string(batch[0].Rows[0][0]) != "1" || string(row[0]) != "café" || row[1] != nil || row[2] == nil || len(row[2]) != 0 {
		t.Fatalf("unexpected rows %v, %v", batch[0].Rows, batch[1].Rows)
	}

	query("BEGIN", 1)
	if conn.TxStatus() != 'T' {
		t.Fatal("transaction did not start")
	}
	expectError("SELECT 1; SELECT 1 / 0; SELECT 2", "22012")
	if conn.TxStatus() != 'E' {
		t.Fatal("missing failed transaction state")
	}
	if query("ROLLBACK", 1)[0].CommandTag.String() != "ROLLBACK" || conn.TxStatus() != 'I' {
		t.Fatal("rollback did not restore idle state")
	}
	rows := query("SELECT i FROM generate_series(1, 3) AS i ORDER BY i", 1)[0]
	if rows.CommandTag.String() != "SELECT 3" || len(rows.Rows) != 3 || string(rows.Rows[2][0]) != "3" {
		t.Fatalf("unexpected recovery result %+v", rows)
	}
}

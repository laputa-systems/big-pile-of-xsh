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

func TestExtendedParameterBinding(t *testing.T) {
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
	execParams := func(sql string, params [][]byte) *pgconn.Result {
		t.Helper()
		result := conn.ExecParams(ctx, sql, params, nil, nil, nil).Read()
		if result.Err != nil {
			t.Fatalf("%q returned error %v", sql, result.Err)
		}
		return result
	}

	quote := []byte("O'Brien \"double\" café; DROP TABLE items --")
	quoted := execParams("SELECT $1::text AS value", [][]byte{quote})
	if quoted.CommandTag.String() != "SELECT 1" || len(quoted.Rows) != 1 ||
		len(quoted.FieldDescriptions) != 1 || quoted.FieldDescriptions[0].Name != "value" ||
		quoted.FieldDescriptions[0].DataTypeOID != 25 || string(quoted.Rows[0][0]) != string(quote) {
		t.Fatalf("unexpected bound quote result %+v", quoted)
	}

	nulls := execParams("SELECT $1::text AS value, $2::text AS second", [][]byte{nil, []byte("")})
	if nulls.CommandTag.String() != "SELECT 1" || len(nulls.Rows) != 1 || len(nulls.Rows[0]) != 2 ||
		nulls.Rows[0][0] != nil || nulls.Rows[0][1] == nil || len(nulls.Rows[0][1]) != 0 ||
		nulls.FieldDescriptions[0].Name != "value" || nulls.FieldDescriptions[1].Name != "second" ||
		nulls.FieldDescriptions[0].DataTypeOID != 25 || nulls.FieldDescriptions[1].DataTypeOID != 25 {
		t.Fatalf("unexpected bound NULL/empty result %+v", nulls)
	}

	typedBad := conn.ExecParams(ctx, "SELECT $1::int AS value", [][]byte{[]byte("not-an-int")}, nil, nil, nil).Read()
	var pgErr *pgconn.PgError
	if !errors.As(typedBad.Err, &pgErr) || pgErr.Code != "22P02" {
		t.Fatalf("typed bad parameter error %v, want SQLSTATE 22P02", typedBad.Err)
	}

	typedOK := execParams("SELECT $1::int AS value", [][]byte{[]byte("42")})
	if typedOK.CommandTag.String() != "SELECT 1" || len(typedOK.Rows) != 1 ||
		typedOK.FieldDescriptions[0].Name != "value" || typedOK.FieldDescriptions[0].DataTypeOID != 23 ||
		string(typedOK.Rows[0][0]) != "42" {
		t.Fatalf("unexpected typed result %+v", typedOK)
	}
	typedNull := execParams("SELECT $1::int AS value", [][]byte{nil})
	if len(typedNull.Rows) != 1 || typedNull.Rows[0][0] != nil || typedNull.FieldDescriptions[0].DataTypeOID != 23 {
		t.Fatalf("unexpected typed NULL result %+v", typedNull)
	}

	reused, err := conn.Exec(ctx, "SELECT 3").ReadAll()
	if err != nil || len(reused) != 1 || len(reused[0].Rows) != 1 || string(reused[0].Rows[0][0]) != "3" {
		t.Fatalf("connection reuse after typed error: results %+v, error %v", reused, err)
	}
}

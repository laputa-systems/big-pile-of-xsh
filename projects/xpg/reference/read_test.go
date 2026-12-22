package oracle

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgproto3"
	"github.com/jackc/pgx/v5/pgtype"
)

const manyRows = `SELECT i::int4 AS i, i::int8 * -4294967311 AS l, i::float8 / 7 AS f, (i * 7919 % 100003)::numeric / 100 AS n, 'row ' || i AS t FROM generate_series(1, $1::int4) AS i`

// Read the rows of manyRows through a portal, 1,000 at a time, and return the
// chained digest of their text.
func readMany(s *session, rows int) string {
	s.Helper()
	s.run(step{Name: "many"}, &pgproto3.Parse{Name: "many", Query: manyRows}, &pgproto3.Describe{ObjectType: 'S', Name: "many"})
	if _, err := s.conn.Exec(s.ctx, "BEGIN").ReadAll(); err != nil {
		s.Fatal(err)
	}
	open := &pgproto3.Bind{DestinationPortal: "many", PreparedStatement: "many", Parameters: [][]byte{s.encode(pgtype.Int4OID, new("int4:"+strconv.Itoa(rows)))}, ParameterFormatCodes: []int16{1}, ResultFormatCodes: []int16{1}}
	portal := step{Portal: "many"}
	s.run(portal, open, &pgproto3.Describe{ObjectType: 'P', Name: "many"})
	state, count := "", 0
	for {
		s.lines = nil
		s.run(portal, &pgproto3.Execute{Portal: "many", MaxRows: 1000})
		hash := sha256.New()
		hash.Write([]byte(state))
		more := false
		for _, line := range s.lines {
			if text, ok := strings.CutPrefix(line, "row "); ok {
				count++
				fmt.Fprintln(hash, text)
			}
			more = more || line == "suspended"
		}
		state = hex.EncodeToString(hash.Sum(nil))
		if !more {
			break
		}
	}
	if count != rows {
		s.Fatalf("read %d of %d rows", count, rows)
	}
	if _, err := s.conn.Exec(s.ctx, "COMMIT").ReadAll(); err != nil {
		s.Fatal(err)
	}
	return state
}

// Leave the digests in the table xpg_reads for tests/read_rows.xsh.
func TestManyRows(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	conn, err := pgconn.Connect(ctx, fmt.Sprintf("host=127.0.0.1 port=%s user=xpg dbname=postgres sslmode=disable", os.Getenv("XPG_TEST_PORT")))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close(ctx)
	if _, err := conn.Exec(ctx, "DROP TABLE IF EXISTS xpg_reads; CREATE TABLE xpg_reads (rows int4 PRIMARY KEY, sql text NOT NULL, digest text NOT NULL)").ReadAll(); err != nil {
		t.Fatal(err)
	}
	s := &session{T: t, ctx: ctx, conn: conn, types: pgtype.NewMap(), params: map[string][]uint32{}, columns: map[string][]pgproto3.FieldDescription{}}
	for _, rows := range []int{10_000, 100_000} {
		if _, err := conn.Exec(ctx, "DEALLOCATE ALL").ReadAll(); err != nil {
			t.Fatal(err)
		}
		digest := readMany(s, rows)
		result := conn.ExecParams(ctx, "INSERT INTO xpg_reads VALUES ($1, $2, $3)", [][]byte{[]byte(strconv.Itoa(rows)), []byte(manyRows), []byte(digest)}, nil, nil, nil).Read()
		if result.Err != nil {
			t.Fatal(result.Err)
		}
	}
}

// The report of examples/report.xsh for 5,000 orders, written by the server
// alone. The lines go to the table xpg_report.
const report = `DROP TABLE IF EXISTS xpg_report;
CREATE TEMP TABLE orders AS
SELECT i AS id, (ARRAY['east', 'north', 'south'])[1 + i % 3] AS region, ((i * 7919 % 100003)::numeric / 100)::numeric(10,2) AS amount, date '2026-01-01' + i % 90 AS day,
  CASE WHEN i % 10 = 0 THEN NULL WHEN i % 4 = 0 THEN ARRAY['gift', 'fast'] WHEN i % 5 = 0 THEN ARRAY['fast', NULL] ELSE '{}' END AS tags
FROM generate_series(1, 5000) AS i;
CREATE TABLE xpg_report AS
SELECT row_number() OVER (ORDER BY part, name) AS n, line FROM (
  SELECT 1 AS part, name, format('%s %s orders, %s in total, %s to %s', name, count(id), coalesce(sum(amount), 0), coalesce(min(day)::text, 'none'), coalesce(max(day)::text, 'none')) AS line
  FROM unnest(ARRAY['east', 'north', 'south', 'west']) AS name LEFT JOIN orders ON region = name GROUP BY name
  UNION ALL
  SELECT 2, coalesce(tag, 'unnamed'), format('%s %s', coalesce(tag, 'unnamed'), count(*)) FROM orders, unnest(tags) AS tag GROUP BY tag
) AS lines`

func TestReport(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	conn, err := pgconn.Connect(ctx, fmt.Sprintf("host=127.0.0.1 port=%s user=xpg dbname=postgres sslmode=disable", os.Getenv("XPG_TEST_PORT")))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close(ctx)
	if _, err := conn.Exec(ctx, report).ReadAll(); err != nil {
		t.Fatal(err)
	}
}

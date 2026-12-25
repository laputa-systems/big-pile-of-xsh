package oracle

import (
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
)

//go:embed copy_steps.json
var copyStepsJSON []byte

type copyStep struct {
	Op, SQL, Text string
	Rows          int
}

// brokenReader gives its text and then fails, which makes pgconn send CopyFail.
type brokenReader struct{ text io.Reader }

func (r brokenReader) Read(p []byte) (int, error) {
	n, err := r.text.Read(p)
	if errors.Is(err, io.EOF) {
		err = errors.New("changed my mind")
	}
	return n, err
}

// Runs copy_steps.json with pgconn and leaves what it saw in the table xpg_copies, for
// tests/copy_check.xsh to compare.
func TestCopyTranscript(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	var steps []copyStep
	if err := json.Unmarshal(copyStepsJSON, &steps); err != nil {
		t.Fatal(err)
	}
	config, err := pgconn.ParseConfig(fmt.Sprintf("host=127.0.0.1 port=%s user=xpg dbname=postgres sslmode=disable", os.Getenv("XPG_TEST_PORT")))
	if err != nil {
		t.Fatal(err)
	}
	var lines, told []string
	config.OnNotice = func(_ *pgconn.PgConn, n *pgconn.Notice) {
		told = append(told, fmt.Sprintf("notice %s %s %s|%s|%s", n.Severity, n.Code, n.Message, n.Detail, n.Hint))
	}
	config.OnNotification = func(_ *pgconn.PgConn, n *pgconn.Notification) {
		told = append(told, fmt.Sprintf("notification %s|%s", n.Channel, n.Payload))
	}
	conn, err := pgconn.ConnectConfig(ctx, config)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close(ctx)
	failed := func(err error) bool {
		if err == nil {
			return false
		}
		var server *pgconn.PgError
		if !errors.As(err, &server) {
			t.Fatal(err)
		}
		lines = append(lines, fmt.Sprintf("error %s %s", server.Code, server.Message))
		return true
	}
	for _, step := range steps {
		told = nil
		lines = append(lines, step.Op+" "+step.SQL)
		switch step.Op {
		case "query":
			results, err := conn.Exec(ctx, step.SQL).ReadAll()
			if !failed(err) {
				for _, result := range results {
					for _, row := range result.Rows {
						cells := make([]string, len(row))
						for i, cell := range row {
							cells[i] = string(cell)
							if cell == nil {
								cells[i] = "NULL"
							}
						}
						lines = append(lines, "row "+strings.Join(cells, "|"))
					}
					lines = append(lines, "tag "+result.CommandTag.String())
				}
			}
		case "out":
			hash, size := sha256.New(), new(strings.Builder)
			tag, err := conn.CopyTo(ctx, io.MultiWriter(hash, size), step.SQL)
			if !failed(err) {
				lines = append(lines, fmt.Sprintf("tag %s, %d bytes %s", tag, size.Len(), hex.EncodeToString(hash.Sum(nil))))
			}
		case "in", "abort":
			text := step.Text
			for i := 1; i <= step.Rows; i++ {
				text += fmt.Sprintf("%d\titem é %d\t%d.%02d\n", i, i*7919%100003, i%500, i%100)
			}
			var from io.Reader = strings.NewReader(text)
			if step.Op == "abort" {
				from = brokenReader{from}
			}
			tag, err := conn.CopyFrom(ctx, from, step.SQL)
			if !failed(err) {
				lines = append(lines, "tag "+tag.String())
			}
		}
		lines = append(lines, told...)
		lines = append(lines, "status "+string(conn.TxStatus()))
	}
	if _, err := conn.Exec(ctx, "DROP TABLE IF EXISTS xpg_copies; CREATE TABLE xpg_copies (n int4 PRIMARY KEY, line text NOT NULL)").ReadAll(); err != nil {
		t.Fatal(err)
	}
	for i, line := range lines {
		result := conn.ExecParams(ctx, "INSERT INTO xpg_copies VALUES ($1, $2)", [][]byte{[]byte(fmt.Sprint(i)), []byte(line)}, nil, nil, nil).Read()
		if result.Err != nil {
			t.Fatal(result.Err)
		}
	}
}

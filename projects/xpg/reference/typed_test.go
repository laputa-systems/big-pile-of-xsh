package oracle

import (
	"context"
	_ "embed"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"math/big"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgproto3"
	"github.com/jackc/pgx/v5/pgtype"
)

//go:embed typed_steps.json
var typedSteps []byte

type step struct {
	Op, Name, SQL, Portal string
	Types                 []uint32
	Params                []*string
	Max                   uint32
}

type session struct {
	*testing.T
	ctx   context.Context
	conn  *pgconn.PgConn
	types *pgtype.Map
	lines []string
	// Parameter types by statement and columns by portal.
	params  map[string][]uint32
	columns map[string][]pgproto3.FieldDescription
}

func (s *session) line(format string, args ...any) {
	s.lines = append(s.lines, fmt.Sprintf(format, args...))
}

func (s *session) encode(oid uint32, param *string) []byte {
	s.Helper()
	if param == nil {
		return nil
	}
	kind, text, _ := strings.Cut(*param, ":")
	var value any
	var err error
	switch kind {
	case "bool":
		value = text == "t"
	case "int2", "int4", "int8":
		value, err = strconv.ParseInt(text, 10, 64)
	case "float8":
		var raw []byte
		raw, err = base64.StdEncoding.DecodeString(text)
		value = math.Float64frombits(binary.BigEndian.Uint64(raw))
	case "text":
		value = text
	case "bytea":
		value, err = base64.StdEncoding.DecodeString(text)
	case "numeric":
		var number pgtype.Numeric
		err = number.Scan(text)
		value = number
	default:
		s.Fatalf("unknown parameter kind %q", kind)
	}
	if err != nil {
		s.Fatal(err)
	}
	data, err := s.types.Encode(oid, pgtype.BinaryFormatCode, value, []byte{})
	if err != nil {
		s.Fatalf("encode %s: %v", *param, err)
	}
	return data
}

// The value comes from pgx. Only the display scale is read from the header.
func (s *session) numeric(data []byte) string {
	s.Helper()
	var number pgtype.Numeric
	if err := s.types.Scan(pgtype.NumericOID, pgtype.BinaryFormatCode, data, &number); err != nil {
		s.Fatal(err)
	}
	if number.NaN {
		return "NaN"
	}
	if number.InfinityModifier != pgtype.Finite {
		return map[pgtype.InfinityModifier]string{pgtype.Infinity: "Infinity", pgtype.NegativeInfinity: "-Infinity"}[number.InfinityModifier]
	}
	scale := int(binary.BigEndian.Uint16(data[6:]))
	shift := new(big.Int).Exp(big.NewInt(10), big.NewInt(int64(int(number.Exp)+scale)), nil)
	if int(number.Exp)+scale < 0 {
		s.Fatalf("exponent %d hides digits at scale %d", number.Exp, scale)
	}
	digits := new(big.Int).Mul(number.Int, shift)
	sign := ""
	if digits.Sign() < 0 {
		sign = "-"
	}
	text := digits.Abs(digits).String()
	if scale == 0 {
		return sign + text
	}
	if len(text) <= scale {
		text = strings.Repeat("0", scale+1-len(text)) + text
	}
	return sign + text[:len(text)-scale] + "." + text[len(text)-scale:]
}

func (s *session) cell(oid uint32, data []byte) string {
	s.Helper()
	if data == nil {
		return "null"
	}
	scan := func(target any) {
		s.Helper()
		if err := s.types.Scan(oid, pgtype.BinaryFormatCode, data, target); err != nil {
			s.Fatal(err)
		}
	}
	switch oid {
	case pgtype.BoolOID:
		var value bool
		scan(&value)
		return fmt.Sprintf("bool:%t", value)
	case pgtype.Int2OID, pgtype.Int4OID, pgtype.Int8OID:
		var value int64
		scan(&value)
		return fmt.Sprintf("int%d:%d", len(data), value)
	case pgtype.Float8OID:
		var value float64
		scan(&value)
		return fmt.Sprintf("float8:%016x", math.Float64bits(value))
	case pgtype.TextOID, pgtype.VarcharOID:
		var value string
		scan(&value)
		return "text:" + base64.StdEncoding.EncodeToString([]byte(value))
	case pgtype.ByteaOID:
		var value []byte
		scan(&value)
		return fmt.Sprintf("bytea:%x", value)
	case pgtype.NumericOID:
		return "numeric:" + s.numeric(data)
	}
	s.Fatalf("no codec for type %d", oid)
	return ""
}

func (s *session) describe(columns []pgproto3.FieldDescription) {
	for _, c := range columns {
		s.line("column %s oid=%d size=%d modifier=%d table=%t attribute=%d format=%d", c.Name, c.DataTypeOID, c.DataTypeSize, c.TypeModifier, c.TableOID != 0, c.TableAttributeNumber, c.Format)
	}
}

func (s *session) fail(err *pgconn.PgError) {
	or := func(text string) string {
		if text == "" {
			return "-"
		}
		return text
	}
	s.line("error %s %s %s|%s|%s|%d|%s|%s|%s|%s|%s", err.Severity, err.Code, err.Message, or(err.Detail), or(err.Hint), err.Position,
		or(err.SchemaName), or(err.TableName), or(err.ColumnName), or(err.DataTypeName), or(err.ConstraintName))
}

// Send one group and record every reply through ReadyForQuery.
func (s *session) run(st step, messages ...pgproto3.FrontendMessage) {
	s.Helper()
	for _, message := range append(messages, &pgproto3.Sync{}) {
		s.conn.Frontend().Send(message)
	}
	if err := s.conn.Frontend().Flush(); err != nil {
		s.Fatal(err)
	}
	start := len(s.lines)
	columns := s.columns[st.Portal]
	text := func(row [][]byte) string {
		cells := make([]string, len(row))
		for i, data := range row {
			cells[i] = s.cell(columns[i].DataTypeOID, data)
		}
		return strings.Join(cells, " ")
	}
	for {
		reply, err := s.conn.ReceiveMessage(s.ctx)
		if err != nil {
			s.Fatal(err)
		}
		switch m := reply.(type) {
		case *pgproto3.ParameterDescription:
			s.params[st.Name] = append([]uint32{}, m.ParameterOIDs...)
			s.line("parameters %d", m.ParameterOIDs)
		case *pgproto3.RowDescription:
			columns = nil
			for _, field := range m.Fields {
				field.Name = append([]byte{}, field.Name...)
				columns = append(columns, field)
			}
			s.describe(columns)
			if st.Portal != "" {
				s.columns[st.Portal] = columns
			}
		case *pgproto3.DataRow:
			s.line("row %s", text(m.Values))
		case *pgproto3.CommandComplete:
			s.line("done %s", m.CommandTag)
		case *pgproto3.EmptyQueryResponse:
			s.line("done ")
		case *pgproto3.PortalSuspended:
			s.line("suspended")
		case *pgproto3.ErrorResponse:
			// XSH returns an error alone, without the rows that came before it.
			s.lines = s.lines[:start]
			s.fail(pgconn.ErrorResponseToPgError(m))
		case *pgproto3.ReadyForQuery:
			s.line("status %c", m.TxStatus)
			return
		case *pgproto3.ParseComplete, *pgproto3.BindComplete, *pgproto3.CloseComplete, *pgproto3.NoData, *pgproto3.NoticeResponse, *pgproto3.ParameterStatus:
		default:
			s.Fatalf("unexpected %T", reply)
		}
	}
}

// Run typed_steps.json and leave the transcript in the table xpg_transcript.
// tests/postgres_check.xsh runs the same steps and compares every line.
func TestTypedTranscript(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 60*time.Second)
	defer cancel()
	address := fmt.Sprintf("host=127.0.0.1 port=%s user=xpg dbname=postgres sslmode=disable", os.Getenv("XPG_TEST_PORT"))
	conn, err := pgconn.Connect(ctx, address)
	if err != nil {
		t.Fatal(err)
	}
	var steps []step
	if err := json.Unmarshal(typedSteps, &steps); err != nil {
		t.Fatal(err)
	}
	s := &session{T: t, ctx: ctx, conn: conn, types: pgtype.NewMap(), params: map[string][]uint32{}, columns: map[string][]pgproto3.FieldDescription{}}
	for i, st := range steps {
		if st.Max == 0 {
			st.Max = 1024
		}
		s.line("step %d %s", i, st.Op)
		bind := func() *pgproto3.Bind {
			values := [][]byte{}
			for j, param := range st.Params {
				values = append(values, s.encode(s.params[st.Name][j], param))
			}
			return &pgproto3.Bind{DestinationPortal: st.Portal, PreparedStatement: st.Name, Parameters: values, ParameterFormatCodes: []int16{1}, ResultFormatCodes: []int16{1}}
		}
		switch st.Op {
		case "simple":
			result, err := conn.Exec(ctx, st.SQL).ReadAll()
			var failure *pgconn.PgError
			if errors.As(err, &failure) {
				s.fail(failure)
			} else if err != nil {
				t.Fatal(err)
			} else {
				s.line("done %s", result[0].CommandTag)
			}
			s.line("status %c", conn.TxStatus())
		case "prepare":
			s.run(st, &pgproto3.Parse{Name: st.Name, Query: st.SQL, ParameterOIDs: st.Types}, &pgproto3.Describe{ObjectType: 'S', Name: st.Name})
		case "execute":
			s.run(st, bind(), &pgproto3.Describe{ObjectType: 'P'}, &pgproto3.Execute{MaxRows: st.Max})
		case "open":
			s.run(st, bind(), &pgproto3.Describe{ObjectType: 'P', Name: st.Portal})
		case "fetch":
			s.run(st, &pgproto3.Execute{Portal: st.Portal, MaxRows: st.Max})
		case "close_portal":
			s.run(st, &pgproto3.Close{ObjectType: 'P', Name: st.Portal})
		case "close_statement":
			s.run(st, &pgproto3.Close{ObjectType: 'S', Name: st.Name})
		default:
			t.Fatalf("unknown step %q", st.Op)
		}
	}

	store, err := pgconn.Connect(ctx, address)
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close(ctx)
	if _, err := store.Exec(ctx, "DROP TABLE IF EXISTS xpg_transcript; CREATE TABLE xpg_transcript (n int4 PRIMARY KEY, line text NOT NULL)").ReadAll(); err != nil {
		t.Fatal(err)
	}
	for i, line := range s.lines {
		result := store.ExecParams(ctx, "INSERT INTO xpg_transcript VALUES ($1, $2)", [][]byte{[]byte(strconv.Itoa(i)), []byte(line)}, nil, nil, nil).Read()
		if result.Err != nil {
			t.Fatal(result.Err)
		}
	}
	t.Logf("%d steps, %d transcript lines", len(steps), len(s.lines))
}

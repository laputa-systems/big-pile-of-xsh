package oracle

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"maps"
	"math"
	"math/big"
	"math/rand"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/dynamicpb"
)

// tame gives the well-known types below m contents that mostly have a JSON
// form. One in eight has none.
func (s some) tame(t *testing.T, r *reference, m protoreflect.Message, depth int) {
	fields := m.Descriptor().Fields()
	field := func(name string) protoreflect.FieldDescriptor { return fields.ByName(protoreflect.Name(name)) }
	odd := s.Intn(8) == 0
	switch strings.TrimPrefix(string(m.Descriptor().FullName()), "google.protobuf.") {
	case "Timestamp":
		seconds := s.Int63n(62135596800+253402300800) - 62135596800
		s.setTime(m, []int64{seconds, -62135596800, 253402300799, -1, 951782400}[s.Intn(5)], s.nanos(), odd)
		return
	case "Duration":
		seconds, nanos := s.Int63n(315576000001), s.nanos()
		if s.Intn(3) == 0 {
			seconds = 0
		}
		if s.Intn(2) == 0 {
			seconds, nanos = -seconds, -nanos
		}
		s.setTime(m, seconds, nanos, odd)
		return
	case "FieldMask":
		paths := m.Mutable(field("paths")).List()
		paths.Truncate(0)
		good, bad := []string{"foo", "bar_baz", "a.b_c", "_x", "a1"}, []string{"fooBar", "a__b", "x_1", "", "a,b", "a-b", "_"}
		for range s.Intn(3) {
			paths.Append(protoreflect.ValueOfString(good[s.Intn(len(good))]))
		}
		if odd {
			paths.Append(protoreflect.ValueOfString(bad[s.Intn(len(bad))]))
		}
		return
	case "Any":
		kinds := []string{allTypes3, "google.protobuf.Timestamp", "google.protobuf.UInt64Value", "google.protobuf.Any", "google.protobuf.Struct", "google.protobuf.Value"}
		kind := kinds[s.Intn(len(kinds))]
		inner := r.message(t, kind)
		if depth < 3 {
			s.fill(inner, 2)
		}
		s.tame(t, r, inner, depth+1)
		body, err := proto.Marshal(inner)
		if err != nil {
			t.Fatal(err)
		}
		if odd {
			kind = "google.protobuf.Missing"
		}
		m.Set(field("type_url"), protoreflect.ValueOfString("type.googleapis.com/"+kind))
		m.Set(field("value"), protoreflect.ValueOfBytes(body))
		return
	case "Value":
		if !odd && (m.WhichOneof(m.Descriptor().Oneofs().Get(0)) == nil || m.Has(field("number_value"))) {
			m.Set(field("number_value"), protoreflect.ValueOfFloat64(s.NormFloat64()))
		}
	}
	each := func(fd protoreflect.FieldDescriptor, v protoreflect.Value) protoreflect.Value {
		switch {
		case fd.Message() != nil:
			s.tame(t, r, v.Message(), depth+1)
		case fd.Kind() == protoreflect.FloatKind && s.Intn(2) == 0:
			return protoreflect.ValueOfFloat32(math.Float32frombits(s.Uint32()))
		case fd.Kind() == protoreflect.DoubleKind && s.Intn(2) == 0 && fd.FullName() != "google.protobuf.Value.number_value":
			return protoreflect.ValueOfFloat64(math.Float64frombits(s.Uint64()))
		}
		return v
	}
	for i := range fields.Len() {
		fd := fields.Get(i)
		if !m.Has(fd) {
			continue
		}
		switch {
		case fd.IsMap():
			items := m.Mutable(fd).Map()
			var keys []protoreflect.MapKey
			items.Range(func(key protoreflect.MapKey, _ protoreflect.Value) bool { keys = append(keys, key); return true })
			slices.SortFunc(keys, func(a, b protoreflect.MapKey) int { return strings.Compare(a.String(), b.String()) })
			for _, key := range keys {
				items.Set(key, each(fd.MapValue(), items.Get(key)))
			}
		case fd.IsList():
			items := m.Mutable(fd).List()
			for i := range items.Len() {
				items.Set(i, each(fd, items.Get(i)))
			}
		case fd.Message() != nil:
			each(fd, m.Mutable(fd))
		default:
			m.Set(fd, each(fd, m.Get(fd)))
		}
	}
}

func (s some) nanos() int64 {
	return s.Int63n(1000) * []int64{0, 1, 1000, 1000000}[s.Intn(4)]
}

func (s some) setTime(m protoreflect.Message, seconds, nanos int64, odd bool) {
	if odd {
		seconds, nanos = []int64{-62135596801, 253402300800, 315576000001, math.MinInt64, 5}[s.Intn(5)], []int64{0, -1, 1000000000}[s.Intn(3)]
	}
	m.Set(m.Descriptor().Fields().ByName("seconds"), protoreflect.ValueOfInt64(seconds))
	m.Set(m.Descriptor().Fields().ByName("nanos"), protoreflect.ValueOfInt32(int32(nanos)))
}

var jsonKinds = []string{allTypes3, allTypes2, allTypes3, shape, allTypes3, presence}

func (r *reference) sampleMessages(t *testing.T, s some, count int) (out []row) {
	for i := range count {
		kind := jsonKinds[i%len(jsonKinds)]
		m := r.message(t, kind)
		s.fill(m, 0)
		if kind == allTypes3 {
			// optional_bool_wrapper to repeated_list_value are well-known types.
			for range 4 {
				fd := m.Descriptor().Fields().ByNumber(protoreflect.FieldNumber(201 + s.Intn(124)))
				if fd == nil || fd.Message() == nil {
					continue
				}
				if fd.IsList() {
					s.fill(m.Mutable(fd).List().AppendMutable().Message(), 1)
				} else {
					s.fill(m.Mutable(fd).Message(), 1)
				}
			}
		}
		s.tame(t, r, m, 0)
		data, err := proto.MarshalOptions{Deterministic: true}.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, row{kind, data})
	}
	return out
}

// plain is a JSON document with its numbers as exact fractions and the names of
// each object in order, so two texts of one document are equal.
func plain(t *testing.T, text []byte) string {
	decoder := json.NewDecoder(strings.NewReader(string(text)))
	decoder.UseNumber()
	var value any
	if err := decoder.Decode(&value); err != nil {
		t.Fatalf("%v: %s", err, text)
	}
	var show func(any) string
	show = func(value any) string {
		switch v := value.(type) {
		case json.Number:
			exact, ok := new(big.Rat).SetString(string(v))
			if !ok {
				t.Fatalf("number %s", v)
			}
			return exact.RatString()
		case []any:
			var items []string
			for _, item := range v {
				items = append(items, show(item))
			}
			return "[" + strings.Join(items, ",") + "]"
		case map[string]any:
			var items []string
			for _, name := range slices.Sorted(maps.Keys(v)) {
				items = append(items, fmt.Sprintf("%q:%s", name, show(v[name])))
			}
			return "{" + strings.Join(items, ",") + "}"
		}
		return fmt.Sprintf("%T %q", value, fmt.Sprint(value))
	}
	return show(value)
}

func (r *reference) resolver() *dynamicpb.Types { return dynamicpb.NewTypes(r.files) }

// TestJSONWrittenLikeGo writes seeded messages as JSON. XSH must refuse those
// that Go refuses. For the others both must write the same document, with the
// same digits in each number, and Go must read the same message from both.
func TestJSONWrittenLikeGo(t *testing.T) {
	r := open(t)
	rows := r.sampleMessages(t, some{rand.New(rand.NewSource(seed + 4))}, 1500)
	lines := strings.Split(strings.TrimSuffix(string(r.driver(t, "json", rows)), "\n"), "\n")
	if len(lines) != len(rows) {
		t.Fatalf("%d lines for %d rows", len(lines), len(rows))
	}
	written := 0
	for i, item := range rows {
		m := r.message(t, item.kind)
		if err := proto.Unmarshal(item.data, m); err != nil {
			t.Fatal(err)
		}
		want, err := protojson.MarshalOptions{Resolver: r.resolver()}.Marshal(m)
		verdict, text, _ := strings.Cut(lines[i], " ")
		if (err == nil) != (verdict == "ok") {
			t.Errorf("%s %x: %s, Go says %v", item.kind, item.data, lines[i], err)
			continue
		}
		if err != nil {
			continue
		}
		written++
		if got, want := plain(t, []byte(text)), plain(t, want); got != want {
			t.Errorf("%s: %.300s\nGo: %.300s", item.kind, got, want)
		}
		// The sign of a zero is lost in plain.
		back, own := r.message(t, item.kind), r.message(t, item.kind)
		reader := protojson.UnmarshalOptions{Resolver: r.resolver()}
		if err := reader.Unmarshal(want, own); err != nil {
			t.Fatal(err)
		}
		if err := reader.Unmarshal([]byte(text), back); err != nil || dump(back, nanPlain) != dump(own, nanPlain) {
			t.Errorf("%.300s reads back as another message: %v", text, err)
		}
	}
	t.Logf("%d messages: %d written alike, %d refused by both", len(rows), written, len(rows)-written)
	if written < 1000 || len(rows)-written < 100 {
		t.Error("the messages do not cover both verdicts")
	}
}

const known = "xgrpc.lanejson.Known"

// Messages in text format whose JSON tests/protojson.xsh compares with Go's.
var jsonGoldens = []string{
	``,
	`small_number: -5 large_number: 18446744073709551615 signed_number: -9223372036854775808`,
	`large_number: 9223372036854775808 half: 0.1 full: 0.1 raw_data: "\xfb\xff" color: COLOR_CRIMSON`,
	`half: 16777216 full: -0.0 colors: [COLOR_NONE, 7, COLOR_RED] flag: false`,
	`half: 3.4028235e38 full: 1e-07 text: "a\"\\\n\001/\177é😀"`,
	`half: nan full: -inf`,
	`half: 0.333333343 full: 0.3333333333333333`,
	`names: {key: 0 value: ""} names: {key: 18446744073709551615 value: "x"}`,
	`children: {key: false value: {}} children: {key: true value: {small_number: 1}}`,
	`at: {seconds: -62135596800} span: {seconds: 315576000000 nanos: 999999999}`,
	`at: {seconds: 253402300799 nanos: 999999999} span: {seconds: -315576000000 nanos: -1}`,
	`at: {seconds: 951868799 nanos: 10000000} span: {nanos: -500000000}`,
	`at: {seconds: 951868800 nanos: 10000} span: {}`,
	`at: {seconds: -1 nanos: 1}`,
	`at: {seconds: 4107542400}`,
	`at: {seconds: -62135596801}`,
	`at: {seconds: 253402300800}`,
	`at: {nanos: -1}`,
	`at: {nanos: 1000000000}`,
	`span: {seconds: 315576000001}`,
	`span: {seconds: 1 nanos: -1}`,
	`span: {nanos: 1000000000}`,
	`mask: {}`,
	`mask: {paths: "foo_bar.baz_q" paths: "a"}`,
	`mask: {paths: "fooBar"}`,
	`mask: {paths: "foo_3"}`,
	`mask: {paths: "a,b"}`,
	`record: {}`,
	`record: {fields: {key: "" value: {null_value: NULL_VALUE}} fields: {key: "b" value: {list_value: {values: {bool_value: true}}}}}`,
	`value: {null_value: NULL_VALUE}`,
	`value: {number_value: 1.5}`,
	`value: {number_value: nan}`,
	`value: {}`,
	`list: {}`,
	`list: {values: {struct_value: {}} values: {string_value: "s"}}`,
	`any: {}`,
	`any: {[type.googleapis.com/xgrpc.lanejson.Known] {small_number: 1 nothing: NULL_VALUE}}`,
	`any: {[example.com/x/google.protobuf.Any] {[example.com/google.protobuf.Duration] {seconds: 1}}}`,
	`any: {type_url: "example.com/google.protobuf.Timestamp" value: "\x08\x01"}`,
	`any: {type_url: "example.com/google.protobuf.Timestamp" value: "\x08"}`,
	`any: {type_url: "example.com/missing.Type"}`,
	`any: {value: "a"}`,
	`count: {} ratio: {value: 0.1} blob: {value: "a"}`,
	`nothing: NULL_VALUE`,
	`something: 0`,
	`values: {null_value: NULL_VALUE} values: {string_value: ""}`,
}

// TestJSONGoldens keeps the files that tests/protojson.xsh reads equal to what
// the pinned protoc and Go produce. XGRPC_UPDATE=1 rewrites them.
func TestJSONGoldens(t *testing.T) {
	r := open(t)
	dir := filepath.Join(project(t), "fixtures", "json")
	r.set = filepath.Join(t.TempDir(), "lanejson.binpb")
	run(t, filepath.Join(r.work, "source"), filepath.Join(r.work, "bin", "protoc"), "-Isrc", "-I"+dir, "--include_imports",
		"--descriptor_set_out="+r.set, filepath.Join(dir, "lanejson.proto"))
	r.files, r.sets = load(t, r.set)
	descriptors, err := os.ReadFile(r.set)
	if err != nil {
		t.Fatal(err)
	}
	var written strings.Builder
	for _, source := range jsonGoldens {
		m := r.message(t, known)
		if err := (prototext.UnmarshalOptions{Resolver: r.resolver()}).Unmarshal([]byte(source), m); err != nil {
			t.Fatalf("%s: %v", source, err)
		}
		data, err := proto.MarshalOptions{Deterministic: true}.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		// Go adds spaces at random.
		var text bytes.Buffer
		if out, err := (protojson.MarshalOptions{Resolver: r.resolver()}).Marshal(m); err != nil {
			text.WriteString("error")
		} else if err := json.Compact(&text, out); err != nil {
			t.Fatal(err)
		}
		fmt.Fprintf(&written, "%s %s\n", base64.StdEncoding.EncodeToString(data), text.String())
	}
	goldenFiles(t, dir, map[string][]byte{"lanejson.binpb": descriptors, "written.txt": []byte(written.String())})
	t.Logf("lanejson.binpb and %d rows are current", len(jsonGoldens))
}

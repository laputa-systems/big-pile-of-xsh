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
	"regexp"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"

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
	lines := strings.Split(strings.TrimSuffix(string(r.driver(t, "write", rows)), "\n"), "\n")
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

// JSON of xgrpc.lanejson.Known that tests/protojson.xsh reads like Go.
var jsonReads = []string{
	`{}`,
	` { "small_number" : "1e2" , "largeNumber" : 18446744073709551615 } `,
	`{"smallNumber": 2147483648}`,
	`{"smallNumber": 0.5}`,
	`{"largeNumber": "-1"}`,
	`{"largeNumber": 1.8446744073709551615E+19, "signedNumber": "-9223372036854775808"}`,
	`{"half": "NaN", "full": "-Infinity"}`,
	`{"half": 1e39}`,
	`{"half": 0.1, "full": -0}`,
	`{"rawData": "-_8"}`,
	`{"rawData": "+/8="}`,
	`{"rawData": "+/8"}`,
	`{"rawData": "A"}`,
	`{"color": "COLOR_CRIMSON", "colors": [0, "COLOR_RED", 9]}`,
	`{"color": "COLOR_BLUE"}`,
	`{"colors": [null]}`,
	`{"colors": null, "the text": "\u00e9\n", "flag": false}`,
	`{"the text": "\ud800"}`,
	`{"text": "by its name", "flag": null}`,
	`{"the text": "a", "text": "b"}`,
	`{"names": {"0": "a", "18446744073709551615": "b"}, "children": {"true": {}, "false": {"smallNumber": 1}}}`,
	`{"names": {"1.0": "a"}}`,
	`{"children": {"true": null}}`,
	`{"at": "2024-02-29T01:00:00.5+01:30", "span": "-1.000000001s"}`,
	`{"at": "2023-02-29T00:00:00Z"}`,
	`{"at": "0001-01-01T00:00:00+00:01"}`,
	`{"span": "315576000001s"}`,
	`{"span": "0.1234567890s"}`,
	`{"mask": "fooBar.bazQ,a"}`,
	`{"mask": "foo_bar"}`,
	`{"mask": ""}`,
	`{"record": {"a": null, "b": [1, "x", {}]}, "value": null, "list": [], "values": [null, true]}`,
	`{"value": 1e999}`,
	`{"any": {}}`,
	`{"any": {"value": "1s", "@type": "a.b/google.protobuf.Duration"}}`,
	`{"any": {"smallNumber": 1, "@type": "a.b/xgrpc.lanejson.Known"}}`,
	`{"any": {"@type": "a.b/missing.Type"}}`,
	`{"any": {"smallNumber": 1}}`,
	`{"count": "0", "ratio": 1, "blob": null}`,
	`{"nothing": null}`,
	`{"nothing": "NULL_VALUE"}`,
	`{"something": 0, "nothing": null}`,
	`{"smallNumber": 1,}`,
	`{"smallNumber": 01}`,
	`{"smallNumber": 1} {}`,
	`{"missing": 1}`,
	`null`,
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
	var read strings.Builder
	for _, source := range jsonReads {
		m := r.message(t, known)
		data := "error"
		if err := (protojson.UnmarshalOptions{Resolver: r.resolver()}).Unmarshal([]byte(source), m); err == nil {
			raw, err := proto.MarshalOptions{Deterministic: true}.Marshal(m)
			if err != nil {
				t.Fatal(err)
			}
			data = base64.StdEncoding.EncodeToString(raw)
		}
		fmt.Fprintf(&read, "%s\t%s\n", source, data)
	}
	goldenFiles(t, dir, map[string][]byte{"lanejson.binpb": descriptors, "written.txt": []byte(written.String()), "read.txt": []byte(read.String())})
	t.Logf("lanejson.binpb, %d written and %d read rows are current", len(jsonGoldens), len(jsonReads))
}

// XSH refuses some texts that Go reads. Each rule matches such a text.
var stricter = []struct {
	reason string
	text   *regexp.Regexp
}{
	{"number that ends in e", regexp.MustCompile(`[0-9][eE][,}\]\s]`)},
	{"map key with a plus or leading zeros", regexp.MustCompile(`"map(Int|Uint)\w+": ?\{"(\+|-?0[0-9])`)},
	{"line break in base64", regexp.MustCompile(`Bytes": "[^"]*\\n`)},
	{"duration with a plus or without digits around the point", regexp.MustCompile(`Duration": "(\+|-?\.|[0-9]+\.s)`)},
	{"timestamp with a comma or one digit for the hour", regexp.MustCompile(`Timestamp": "[0-9-]+T([0-9]:|[0-9:]+,)`)},
	{"timestamp in year 0 whose offset leads to year 1", regexp.MustCompile(`"0000-12-31T`)},
	{"type URL without a slash", regexp.MustCompile(`"@type": "[^/"]+"`)},
	{"number that a closed enum lacks", regexp.MustCompile(`estedEnum": .*77`)},
	{"group by the name of its type", regexp.MustCompile(`"Data"`)},
	{"float that is rounded twice", regexp.MustCompile(`3\.4028235677973366e38`)},
}

// compareRead reads JSON rows with XSH and with Go.
func (r *reference) compareRead(t *testing.T, rows []row) (accepted int) {
	t.Helper()
	got := parseResults(t, r.driver(t, "read", rows), len(rows))
	differ, reasons := 0, map[string]int{}
	for i, item := range rows {
		want := r.message(t, item.kind)
		err := (protojson.UnmarshalOptions{Resolver: r.resolver()}).Unmarshal(item.data, want)
		if err == nil && !got[i].ok {
			reason := ""
			for _, rule := range stricter {
				if rule.text.Match(item.data) {
					reason = rule.reason
				}
			}
			if reason != "" {
				reasons[reason]++
				continue
			}
		}
		if (err == nil) != got[i].ok {
			t.Errorf("%s %.400q: XSH %v %s, Go %v", item.kind, item.data, got[i].ok, got[i].text, err)
			differ++
			continue
		}
		if err != nil {
			continue
		}
		accepted++
		back := r.message(t, item.kind)
		if err := proto.Unmarshal(got[i].data, back); err != nil {
			t.Fatal(err)
		}
		// The bytes inside an Any may have another order.
		if left, right := dump(back, nanPlain), dump(want, nanPlain); left != right && r.shown(t, back) != r.shown(t, want) {
			t.Errorf("%s %.400q:\nXSH %.400s\nGo  %.400s", item.kind, item.data, left, right)
			differ++
		}
	}
	t.Logf("%d texts, %d accepted, %d differ", len(rows), accepted, differ)
	for _, reason := range sorted(reasons) {
		t.Logf("%d read by Go only: %s", reasons[reason], reason)
	}
	return accepted
}

func (r *reference) shown(t *testing.T, m proto.Message) string {
	text, err := protojson.MarshalOptions{Resolver: r.resolver()}.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return plain(t, text)
}

// TestJSONReadLikeGo reads what Go writes, with and without its options. Go
// gives a group the name of its type as the proto name, and XSH the name of the
// field, so Shape is written with JSON names only.
func TestJSONReadLikeGo(t *testing.T) {
	r := open(t)
	var rows []row
	for i, item := range r.sampleMessages(t, some{rand.New(rand.NewSource(seed + 5))}, 1200) {
		m := r.message(t, item.kind)
		if err := proto.Unmarshal(item.data, m); err != nil {
			t.Fatal(err)
		}
		options := protojson.MarshalOptions{Resolver: r.resolver(), Multiline: i%2 == 0, UseProtoNames: i%3 == 0 && item.kind != shape, UseEnumNumbers: i%5 == 0, EmitUnpopulated: i%50 == 0}
		if text, err := options.Marshal(m); err == nil {
			rows = append(rows, row{item.kind, text})
		}
	}
	if r.compareRead(t, rows) != len(rows) {
		t.Error("a text of Go is refused")
	}
}

// Values for a field of each kind, also as strings.
var jsonScalars = strings.Fields(`0 -0 1 -1 1.0 1.5 0.1e1 1e2 1E+2 1e-1 100e-2 10.0e-1 -1.0 0.0 0e5 0e-5 0e99999999999999999999
	1e99999999999999999999 1e-99999999999999999999 1.000000000000000000000000 1e18 1e19 1e20 0.00001e5
	127 2147483647 2147483648 -2147483648 -2147483649 4294967295 4294967296 9223372036854775807 9223372036854775808
	-9223372036854775808 -9223372036854775809 18446744073709551615 18446744073709551616 99999999999999999999 100000000000000000000
	18446744073709551615.0 1844674407370955161.5e1 922337203685477580.7e1 01 -01 +1 1. .1 1e 1e+ - -- 0x1 1_0 1,0 --1
	3.4028234e38 3.4028235e38 3.4028235677973366e38 3.4028236e38 1e39 1e-46 1e308 1.8e308 1e309 1e-400 0.1 0.30000001192092896
	true false null True nan NaN Infinity -Infinity +Infinity inf`)

func TestJSONScalarsLikeGo(t *testing.T) {
	r := open(t)
	var rows []row
	add := func(name, value string) {
		rows = append(rows, row{allTypes3, []byte(`{"` + name + `": ` + value + `}`)})
	}
	for _, name := range strings.Fields(`optionalInt32 optionalInt64 optionalUint32 optionalUint64 optionalSint64 optionalFixed32 optionalFixed64
		optionalFloat optionalDouble optionalBool optionalString optionalNestedEnum optionalValue optionalNullValue oneofNullValue optionalInt64Wrapper
		optionalUint32Wrapper optionalFloatWrapper optionalBoolWrapper repeatedInt32`) {
		for _, value := range jsonScalars {
			add(name, value)
			add(name, `"`+value+`"`)
		}
		for _, value := range []string{`""`, `" 1"`, `"1 "`, `[]`, `{}`, `[1]`, `[null]`, `{"value": 1}`, `"\u0031"`, `"FOO"`, `"NULL_VALUE"`} {
			add(name, value)
		}
	}
	for _, name := range strings.Fields("mapInt32Int32 mapUint64Uint64 mapInt64Int64 mapBoolBool mapStringString") {
		for _, key := range jsonScalars {
			for _, value := range []string{"1", "true", `"x"`} {
				add(name, fmt.Sprintf(`{"%s": %s}`, key, value))
			}
		}
	}
	for _, value := range []string{"", "=", "A", "AA", "AAA", "AAAA", "AA==", "AA=", "AAA=", "AAA==", "AAAA=", "AAAA==", "AAAA====", "AAAAA", "-_", "+/", "-/",
		"_w==", "/x==", "A A=", "AA\\n==", "AAAA\\n", "AA==AA==", "é", "AB", "A=AA"} {
		add("optionalBytes", `"`+value+`"`)
	}
	for _, value := range []string{"0s", "-0s", "1s", "+1s", "1.s", ".5s", "0.5s", "-0.5s", "-.5s", "01s", "00s", "1.1234567891s", "1.123456789s", "1", "s", "", "-s", "1S", " 1s",
		"1s ", "1e1s", "315576000000s", "315576000000.999999999s", "315576000001s", "-315576000001s", "99999999999999999999s", "0000000000000001s", "1,5s"} {
		add("optionalDuration", `"`+value+`"`)
	}
	for _, value := range []string{"2000-02-29T00:00:00Z", "1900-02-29T00:00:00Z", "2100-02-29T00:00:00Z", "2024-02-29T23:59:59.5Z", "2023-02-29T00:00:00Z", "2023-04-31T00:00:00Z",
		"2023-06-30T12:00:00.123456789Z", "2023-06-30T12:00:00.Z", "2023-06-30T12:00:00,5Z", "2023-06-30T12:00Z", "2023-6-30T12:00:00Z", "2023-06-30T1:00:00Z", "2023-06-30T12:00:00+0:00",
		"2023-06-30T12:00:00+23:59", "2023-06-30T12:00:00-00:00", "2023-06-30T12:00:00.1+01:30", "0001-01-01T00:00:00+00:00", "0000-12-31T23:59:59-23:59", "10000-01-01T00:00:00Z",
		"9999-12-31T23:59:59.999999999Z", "2023-06-30T12:00:00z", "2023-06-30 12:00:00Z", "2023-06-30T12:00:00", "", "2023-06-30T12:00:61Z", "2023-12-31T23:59:60Z", "2023-06-30T12:00:00ZZ"} {
		add("optionalTimestamp", `"`+value+`"`)
	}
	for _, value := range []string{"", ",", "a,", ",a", "a,b", "aB", "AB", "a.bC", "a..b", ".a", "a.", "a_b", "a-b", "a b", "1a", "a1", "é"} {
		add("optionalFieldMask", `"`+value+`"`)
	}
	for _, value := range []string{`"\ud83d\ude00"`, `"\ud83d"`, `"\ude00"`, `"\ud83dx"`, `"\u00"`, `"\x41"`, `"\u0000"`, "\"\t\"", "\"\x7f\"", `"\/"`, `"a`, `"\"`, `"\\"`, `"\\\""`, `"\u00E9"`} {
		add("optionalString", value)
		add("optionalStruct", `{`+value+`: 1}`)
	}
	any := func(body string) {
		add("optionalAny", strings.ReplaceAll(body, "$", "type.googleapis.com/google.protobuf."))
	}
	for _, body := range []string{`{}`, `null`, `[]`, `{"@type": 1}`, `{"value": 1}`, `{"@type": "$Int32Value"}`, `{"@type": "$Int32Value", "value": null}`, `{"@type": "$Int32Value", "value": 1, "x": 2}`,
		`{"@type": "$Value", "value": null}`, `{"@type": "$Value"}`, `{"@type": "$Any", "value": {}}`, `{"@type": "$Any", "value": null}`, `{"@type": "$Duration", "value": "1"}`,
		`{"@type": "x/google.protobuf.Struct", "value": {"a": [null]}}`, `{"@type": "/google.protobuf.Struct", "value": {}}`, `{"@type": "google.protobuf.Struct", "value": {}}`,
		`{"@type": "$Missing", "value": {}}`, `{"@type": "x/protobuf_test_messages.proto2.TestAllTypesProto2.OneStringProto2"}`, `{"@type": "$BoolValue", "value": false}`,
		`{"@type": "x/protobuf_test_messages.proto3.ForeignMessage", "c": 1, "d": 2}`, `{"\u0040type": "x/protobuf_test_messages.proto3.ForeignMessage", "c": 1}`,
		`{"@type": "x/protobuf_test_messages.proto3.ForeignMessage", "c": 1, "c": 1}`, `{"@type": "", "value": ""}`} {
		any(body)
	}
	for _, text := range []string{``, ` `, `{}`, ` {} `, `{} {}`, `{},`, `[]`, `"a"`, `1`, `{"optionalInt32": 1}x`, "\ufeff{}", "{}\u00a0", `{"optionalInt32" 1}`, `{optionalInt32: 1}`, `{"": 1}`,
		`{"optionalNestedMessage": []}`, `{"optionalNestedMessage": "a"}`, `{"repeatedNestedMessage": [{}, {}]}`, `{"repeatedInt32": [[1]]}`, `{"mapStringNestedMessage": {"a": null}}`,
		`{"mapInt32Int32": {"1": 1, "1.0": 2}}`, `{"mapInt32Int32": {"1": 1, "01": 2}}`, `{"mapStringString": {"a": "1", "\u0061": "2"}}`, `{"optionalStruct": {"a": 1, "a": 2}}`,
		`{"optionalInt32": 1, "optional_int32": null}`, `{"optionalInt32": null, "optionalInt32": null}`, `{"oneofUint32": 1, "oneofNullValue": null}`, `{"oneofUint32": null, "oneofBool": true}`,
		`{"repeatedValue": [null, 1]}`, `{"repeatedListValue": [null]}`, `{"repeatedStruct": [null]}`, `{"optionalListValue": null}`, `{"mapStringString": {null: "a"}}`} {
		rows = append(rows, row{allTypes3, []byte(text)})
	}
	for _, text := range []string{`{"optionalNestedEnum": 77}`, `{"repeatedNestedEnum": [77, 0]}`, `{"mapStringNestedEnum": {"a": 77}}`, `{"data": {"groupInt32": 1}}`, `{"Data": {"group_int32": 1}}`} {
		rows = append(rows, row{allTypes2, []byte(text)})
	}
	for _, text := range []string{`{}`, `{"name": "a"}`, `{"name": null}`} {
		rows = append(rows, row{shape, []byte(text)})
	}
	r.compareRead(t, rows)
}

// TestJSONDamagedLikeGo changes one or two characters of texts that Go wrote.
func TestJSONDamagedLikeGo(t *testing.T) {
	r := open(t)
	s := some{rand.New(rand.NewSource(seed + 6))}
	pieces := strings.Split(`{ } [ ] , : " \ / 0 1 9 - + . e E n t f null true "" "a" a _ Z s @ = é \u0041 \n`, " ")
	pieces = append(pieces, " ", "\n", "\t", "\x01")
	var rows []row
	for _, item := range r.sampleMessages(t, s, 3000) {
		m := r.message(t, item.kind)
		if err := proto.Unmarshal(item.data, m); err != nil {
			t.Fatal(err)
		}
		text, err := protojson.MarshalOptions{Resolver: r.resolver()}.Marshal(m)
		if err != nil || len(text) > 1500 {
			continue
		}
		for range 1 + s.Intn(2) {
			at, size := s.Intn(len(text)), s.Intn(3)
			text = cat(text[:at], []byte(pieces[s.Intn(len(pieces))]), text[min(at+size, len(text)):])
		}
		if utf8.Valid(text) {
			rows = append(rows, row{item.kind, text})
		}
	}
	if accepted := r.compareRead(t, rows); accepted < 150 || len(rows)-accepted < 1500 {
		t.Error("the texts do not cover both verdicts")
	}
}

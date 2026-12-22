package oracle

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"io"
	"math"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protodesc"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/reflect/protoregistry"
	"google.golang.org/protobuf/types/descriptorpb"
	"google.golang.org/protobuf/types/dynamicpb"
)

// These tests compare xgrpc.typed with Go's dynamicpb and with the Python
// runtime at the pinned protobuf commit. dev/oracle unpacks protoc and the
// protobuf source below TMPDIR. Python runs upstream's own conformance
// testee, which only knows the two official TestAllTypes messages used here.

const (
	allTypes2 = "protobuf_test_messages.proto2.TestAllTypesProto2"
	allTypes3 = "protobuf_test_messages.proto3.TestAllTypesProto3"
	seed      = 20261222
)

type reference struct {
	set   string // descriptor set path
	files *protoregistry.Files
	sets  map[string]bool // MessageSet types
	work  string
}

func run(t *testing.T, dir, name string, args ...string) []byte {
	t.Helper()
	cmd := exec.Command(name, args...)
	cmd.Dir = dir
	cmd.Stderr = os.Stderr
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("%s %v: %v", name, args, err)
	}
	return out
}

func project(t *testing.T) string {
	path, err := filepath.Abs("../..")
	if err != nil {
		t.Fatal(err)
	}
	return path
}

func open(t *testing.T) *reference {
	t.Helper()
	work := os.Getenv("TMPDIR")
	protoc := filepath.Join(work, "bin", "protoc")
	if _, err := os.Stat(protoc); err != nil {
		t.Fatalf("no pinned protoc below TMPDIR, run dev/oracle xgrpc: %v", err)
	}
	typed := filepath.Join(project(t), "fixtures", "typed")
	set := filepath.Join(t.TempDir(), "set.binpb")
	run(t, filepath.Join(work, "source"), protoc, "-Isrc", "-I"+typed, "--include_imports", "--descriptor_set_out="+set,
		"src/google/protobuf/test_messages_proto2.proto", "src/google/protobuf/test_messages_proto3.proto",
		filepath.Join(typed, "lane2.proto"), filepath.Join(typed, "lane3.proto"))
	files, sets := load(t, set)
	return &reference{set: set, files: files, sets: sets, work: work}
}

func load(t *testing.T, path string) (*protoregistry.Files, map[string]bool) {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var set descriptorpb.FileDescriptorSet
	if err := proto.Unmarshal(raw, &set); err != nil {
		t.Fatal(err)
	}
	sets := withoutMessageSets(&set)
	files, err := protodesc.NewFiles(&set)
	if err != nil {
		t.Fatal(err)
	}
	return files, sets
}

// withoutMessageSets makes the MessageSet types of the official proto2
// schema plain empty messages in Go's copy, because Go rejects them. It
// returns their names. No generated message uses them.
func withoutMessageSets(set *descriptorpb.FileDescriptorSet) map[string]bool {
	names := map[string]bool{}
	var strip func(string, []*descriptorpb.DescriptorProto)
	strip = func(scope string, list []*descriptorpb.DescriptorProto) {
		for _, m := range list {
			name := scope + m.GetName()
			if m.GetOptions().GetMessageSetWireFormat() {
				names[name] = true
				m.Options, m.ExtensionRange = nil, nil
			}
			strip(name+".", m.NestedType)
		}
	}
	for _, file := range set.File {
		strip(file.GetPackage()+".", file.MessageType)
	}
	var drop func([]*descriptorpb.DescriptorProto)
	drop = func(list []*descriptorpb.DescriptorProto) {
		for _, m := range list {
			var kept []*descriptorpb.FieldDescriptorProto
			for _, extension := range m.Extension {
				if !names[strings.TrimPrefix(extension.GetExtendee(), ".")] {
					kept = append(kept, extension)
				}
			}
			m.Extension = kept
			drop(m.NestedType)
		}
	}
	for _, file := range set.File {
		drop(file.MessageType)
	}
	return names
}

func (r *reference) message(t *testing.T, name string) *dynamicpb.Message {
	t.Helper()
	found, err := r.files.FindDescriptorByName(protoreflect.FullName(name))
	if err != nil {
		t.Fatal(err)
	}
	return dynamicpb.NewMessage(found.(protoreflect.MessageDescriptor))
}

// The notation of fixtures/typed.xsh.
func scalar(fd protoreflect.FieldDescriptor, v protoreflect.Value) string {
	switch fd.Kind() {
	case protoreflect.BoolKind:
		return fmt.Sprint(v.Bool())
	case protoreflect.EnumKind:
		return fmt.Sprintf("e%d", v.Enum())
	case protoreflect.StringKind:
		return "s" + hex.EncodeToString([]byte(v.String()))
	case protoreflect.BytesKind:
		return "b" + hex.EncodeToString(v.Bytes())
	case protoreflect.FloatKind, protoreflect.DoubleKind:
		if math.IsNaN(v.Float()) {
			return "nan"
		}
		return fmt.Sprintf("d%016x", math.Float64bits(v.Float()))
	case protoreflect.Uint32Kind, protoreflect.Uint64Kind, protoreflect.Fixed32Kind, protoreflect.Fixed64Kind:
		return fmt.Sprintf("u%016x", v.Uint())
	}
	return fmt.Sprint(v.Int())
}

func single(fd protoreflect.FieldDescriptor, v protoreflect.Value) string {
	if fd.Message() != nil {
		return dump(v.Message())
	}
	return scalar(fd, v)
}

func dump(m protoreflect.Message) string {
	type entry struct {
		number int
		text   string
	}
	var fields []entry
	m.Range(func(fd protoreflect.FieldDescriptor, v protoreflect.Value) bool {
		var text string
		switch {
		case fd.IsMap():
			var keys []string
			items := map[string]string{}
			v.Map().Range(func(k protoreflect.MapKey, item protoreflect.Value) bool {
				shown := scalar(fd.MapKey(), k.Value())
				order := shown
				if fd.MapKey().Kind() == protoreflect.StringKind {
					order = "s" + k.String()
				}
				keys = append(keys, order)
				items[order] = shown + ":" + single(fd.MapValue(), item)
				return true
			})
			sort.Strings(keys)
			for i, key := range keys {
				keys[i] = items[key]
			}
			text = "<" + strings.Join(keys, ",") + ">"
		case fd.IsList():
			var items []string
			for i := 0; i < v.List().Len(); i++ {
				items = append(items, single(fd, v.List().Get(i)))
			}
			text = "[" + strings.Join(items, ",") + "]"
		default:
			text = single(fd, v)
		}
		fields = append(fields, entry{int(fd.Number()), text})
		return true
	})
	sort.Slice(fields, func(i, j int) bool { return fields[i].number < fields[j].number })
	var out strings.Builder
	out.WriteByte('{')
	for _, f := range fields {
		fmt.Fprintf(&out, "%d=%s;", f.number, f.text)
	}
	if len(m.GetUnknown()) > 0 {
		out.WriteString("?" + hex.EncodeToString(m.GetUnknown()))
	}
	out.WriteByte('}')
	return out.String()
}

type row struct {
	kind string
	data []byte
}

type result struct {
	ok   bool
	data []byte
	text string
}

func parseResults(t *testing.T, out []byte, want int) []result {
	t.Helper()
	var results []result
	scan := bufio.NewScanner(bytes.NewReader(out))
	scan.Buffer(nil, 1<<26)
	for scan.Scan() {
		parts := strings.SplitN(scan.Text(), " ", 3)
		if parts[0] == "error" {
			results = append(results, result{text: scan.Text()})
			continue
		}
		if parts[0] != "ok" || len(parts) != 3 {
			t.Fatalf("unexpected XSH line %q", scan.Text())
		}
		data, err := base64.StdEncoding.DecodeString(parts[1])
		if err != nil {
			t.Fatal(err)
		}
		results = append(results, result{ok: true, data: data, text: parts[2]})
	}
	if len(results) != want {
		t.Fatalf("XSH returned %d rows, want %d", len(results), want)
	}
	return results
}

func (r *reference) xsh(t *testing.T, rows []row) []result {
	t.Helper()
	var input strings.Builder
	for _, item := range rows {
		fmt.Fprintf(&input, "%s %s\n", item.kind, base64.StdEncoding.EncodeToString(item.data))
	}
	path := filepath.Join(t.TempDir(), "rows")
	if err := os.WriteFile(path, []byte(input.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	return parseResults(t, run(t, project(t), "xsh", "fixtures/typed.xsh", "decode", r.set, path), len(rows))
}

func (r *reference) golang(t *testing.T, item row) result {
	m := r.message(t, item.kind)
	if err := proto.Unmarshal(item.data, m); err != nil {
		return result{text: err.Error()}
	}
	data, err := proto.Marshal(m)
	if err != nil {
		return result{text: err.Error()}
	}
	return result{ok: true, data: data, text: dump(m)}
}

// python parses and re-encodes every row with upstream's conformance testee.
func (r *reference) python(t *testing.T, rows []row) []result {
	t.Helper()
	source := filepath.Join(r.work, "source")
	args := []string{"-Isrc", "-I.", "--experimental_editions", "--python_out=python",
		"conformance/conformance.proto", "src/google/protobuf/test_messages_proto2.proto",
		"editions/golden/test_messages_proto2_editions.proto", "editions/golden/test_messages_proto3_editions.proto",
		"conformance/test_protos/test_messages_edition2023.proto", "conformance/test_protos/test_messages_edition_unstable.proto"}
	run(t, source, filepath.Join(r.work, "bin", "protoc"), args...)
	// The testee also imports the edition 2026 schema, which the pinned protoc
	// release rejects. An empty module satisfies the import, and no row here
	// asks for that type.
	unused := filepath.Join(source, "python/conformance/test_protos/test_messages_edition2026_pb2.py")
	if err := os.WriteFile(unused, nil, 0o600); err != nil {
		t.Fatal(err)
	}

	var input bytes.Buffer
	for _, item := range rows {
		request := protowire.AppendBytes(protowire.AppendTag(nil, 1, protowire.BytesType), item.data)
		request = protowire.AppendVarint(protowire.AppendTag(request, 3, protowire.VarintType), 1)
		request = protowire.AppendString(protowire.AppendTag(request, 4, protowire.BytesType), item.kind)
		input.Write(binary.LittleEndian.AppendUint32(nil, uint32(len(request))))
		input.Write(request)
	}
	cmd := exec.Command("python3.14", "conformance/conformance_python.py")
	cmd.Dir = source
	cmd.Env = append(os.Environ(), "PYTHONPATH="+filepath.Join(source, "python"), "PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION=python")
	cmd.Stdin = &input
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("python testee: %v\n%s", err, stderr.String())
	}
	reader := bytes.NewReader(out)
	var results []result
	for range rows {
		var size uint32
		if err := binary.Read(reader, binary.LittleEndian, &size); err != nil {
			t.Fatal(err)
		}
		body := make([]byte, size)
		if _, err := io.ReadFull(reader, body); err != nil {
			t.Fatal(err)
		}
		number, _, n := protowire.ConsumeTag(body)
		value, used := protowire.ConsumeBytes(body[n:])
		if n < 0 || used < 0 || n+used != len(body) {
			t.Fatalf("unexpected testee response %x", body)
		}
		if number == 3 {
			results = append(results, result{ok: true, data: value})
		} else {
			results = append(results, result{text: string(value)})
		}
	}
	return results
}

// view gives two encodings a common form. It parses them with Go, whose
// open treatment of proto2 enums sees through a value kept as unknown.
func (r *reference) view(t *testing.T, kind string, data []byte) string {
	got := r.golang(t, row{kind, data})
	if !got.ok {
		return "unreadable: " + got.text
	}
	return got.text
}

// againstGo returns how XSH and Go differ on one row, or "".
func (r *reference) againstGo(t *testing.T, item row, got result) string {
	want := r.golang(t, item)
	switch {
	case want.ok != got.ok:
		return fmt.Sprintf("verdict: go %t %s, xsh %t %s", want.ok, want.text, got.ok, got.text)
	case !want.ok:
		return ""
	case want.text != got.text:
		return fmt.Sprintf("value:\n go  %s\n xsh %s", want.text, got.text)
	case r.view(t, item.kind, got.data) != want.text:
		return fmt.Sprintf("encoding:\n go  %s\n xsh %s", want.text, r.view(t, item.kind, got.data))
	}
	return ""
}

func (r *reference) againstPython(t *testing.T, item row, got, want result) string {
	switch {
	case want.ok != got.ok:
		return fmt.Sprintf("verdict: python %t %s, xsh %t %s", want.ok, want.text, got.ok, got.text)
	case want.ok && r.view(t, item.kind, got.data) != r.view(t, item.kind, want.data):
		return fmt.Sprintf("encoding:\n python %s\n xsh    %s", r.view(t, item.kind, want.data), r.view(t, item.kind, got.data))
	}
	return ""
}

func official(kind string) bool { return kind == allTypes2 || kind == allTypes3 }

func TestTypedSchemas(t *testing.T) {
	r := open(t)
	var lines []string
	add := func(format string, args ...any) { lines = append(lines, fmt.Sprintf(format, args...)) }
	messages, enums, services := map[string]protoreflect.MessageDescriptor{}, map[string]protoreflect.EnumDescriptor{}, map[string]protoreflect.ServiceDescriptor{}
	addEnums := func(list protoreflect.EnumDescriptors) {
		for i := 0; i < list.Len(); i++ {
			enums[string(list.Get(i).FullName())] = list.Get(i)
		}
	}
	var walk func(protoreflect.MessageDescriptors)
	walk = func(list protoreflect.MessageDescriptors) {
		for i := 0; i < list.Len(); i++ {
			messages[string(list.Get(i).FullName())] = list.Get(i)
			addEnums(list.Get(i).Enums())
			walk(list.Get(i).Messages())
		}
	}
	r.files.RangeFiles(func(file protoreflect.FileDescriptor) bool {
		walk(file.Messages())
		addEnums(file.Enums())
		for i := 0; i < file.Services().Len(); i++ {
			services[string(file.Services().Get(i).FullName())] = file.Services().Get(i)
		}
		return true
	})
	fields := 0
	for _, name := range sorted(messages) {
		md := messages[name]
		add("message %s set=%t", name, r.sets[name])
		var numbers []int
		for i := 0; i < md.Fields().Len(); i++ {
			numbers = append(numbers, int(md.Fields().Get(i).Number()))
		}
		sort.Ints(numbers)
		fields += len(numbers)
		for _, number := range numbers {
			fd := md.Fields().ByNumber(protoreflect.FieldNumber(number))
			var flags []string
			for _, flag := range []struct {
				name string
				set  bool
			}{
				{"repeated", fd.Cardinality() == protoreflect.Repeated}, {"packed", fd.IsPacked()},
				{"required", fd.Cardinality() == protoreflect.Required}, {"presence", fd.HasPresence()},
				{"group", fd.Kind() == protoreflect.GroupKind}, {"map", fd.IsMap()},
			} {
				if flag.set {
					flags = append(flags, flag.name)
				}
			}
			kind, typeName, oneof := fd.Kind().String(), "", ""
			if fd.Message() != nil {
				kind, typeName = "message", string(fd.Message().FullName())
			} else if fd.Enum() != nil {
				typeName = string(fd.Enum().FullName())
			}
			if fd.ContainingOneof() != nil {
				oneof = string(fd.ContainingOneof().Name())
			}
			add("field %d %s %s %s [%s] %s", number, fd.Name(), kind, typeName, strings.Join(flags, ","), oneof)
		}
	}
	for _, name := range sorted(enums) {
		ed := enums[name]
		add("enum %s closed=%t", name, ed.IsClosed())
		names := map[int]string{}
		var numbers []int
		for i := 0; i < ed.Values().Len(); i++ {
			value := ed.Values().Get(i)
			if _, found := names[int(value.Number())]; !found {
				names[int(value.Number())] = string(value.Name())
				numbers = append(numbers, int(value.Number()))
			}
		}
		sort.Ints(numbers)
		for _, number := range numbers {
			add("value %d %s", number, names[number])
		}
	}
	for _, name := range sorted(services) {
		add("service %s", name)
		methods := services[name].Methods()
		for i := 0; i < methods.Len(); i++ {
			m := methods.Get(i)
			add("method %s %s %s %t %t", m.Name(), m.Input().FullName(), m.Output().FullName(), m.IsStreamingClient(), m.IsStreamingServer())
		}
	}
	got := strings.Split(strings.TrimSuffix(string(run(t, project(t), "xsh", "fixtures/typed.xsh", "schema", r.set)), "\n"), "\n")
	for i := 0; i < len(got) || i < len(lines); i++ {
		if i >= len(got) || i >= len(lines) || got[i] != lines[i] {
			t.Fatalf("schema line %d differs, xsh has %d lines, go %d:\n%q", i+1, len(got), len(lines), append(got[min(i, len(got)):min(i+1, len(got))], lines[min(i, len(lines)):min(i+1, len(lines))]...))
		}
	}
	t.Logf("%d messages, %d fields, %d enums and %d service agree with Go protodesc", len(messages), fields, len(enums), len(services))
}

func sorted[T any](items map[string]T) []string {
	var names []string
	for name := range items {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// some builds random messages through reflection, like the XSH generator.
type some struct{ *rand.Rand }

func (s some) number() int64 {
	edges := []int64{0, 1, -1, 127, 128, math.MaxInt32, math.MinInt32, math.MaxInt64, math.MinInt64}
	if s.Intn(2) == 0 {
		return edges[s.Intn(len(edges))]
	}
	return int64(s.Uint64())
}

func (s some) scalar(fd protoreflect.FieldDescriptor) protoreflect.Value {
	n := s.number()
	reals := []float64{0, math.Copysign(0, -1), 1.5, -2.25, math.Inf(1), math.Inf(-1), math.NaN(), 1e-40, 1e30}
	texts := []string{"", "a", "naïve", "\x00\x7f", "日本語", "😀"}
	switch fd.Kind() {
	case protoreflect.BoolKind:
		return protoreflect.ValueOfBool(n&1 == 1)
	case protoreflect.EnumKind:
		values := fd.Enum().Values()
		if !fd.Enum().IsClosed() && s.Intn(4) == 0 {
			return protoreflect.ValueOfEnum(protoreflect.EnumNumber(n))
		}
		return protoreflect.ValueOfEnum(values.Get(s.Intn(values.Len())).Number())
	case protoreflect.Int32Kind, protoreflect.Sint32Kind, protoreflect.Sfixed32Kind:
		return protoreflect.ValueOfInt32(int32(n))
	case protoreflect.Int64Kind, protoreflect.Sint64Kind, protoreflect.Sfixed64Kind:
		return protoreflect.ValueOfInt64(n)
	case protoreflect.Uint32Kind, protoreflect.Fixed32Kind:
		return protoreflect.ValueOfUint32(uint32(n))
	case protoreflect.Uint64Kind, protoreflect.Fixed64Kind:
		return protoreflect.ValueOfUint64(uint64(n))
	case protoreflect.FloatKind:
		return protoreflect.ValueOfFloat32(float32(reals[s.Intn(len(reals))]))
	case protoreflect.DoubleKind:
		return protoreflect.ValueOfFloat64(reals[s.Intn(len(reals))])
	case protoreflect.StringKind:
		return protoreflect.ValueOfString(strings.Repeat(texts[s.Intn(len(texts))], 1+s.Intn(40)))
	}
	return protoreflect.ValueOfBytes(binary.LittleEndian.AppendUint64(nil, uint64(n))[:s.Intn(9)])
}

func (s some) fill(m protoreflect.Message, depth int) {
	fields := m.Descriptor().Fields()
	count := 0
	if fields.Len() > 0 && depth < 4 {
		count = 1 + s.Intn(14/(depth+1))
	}
	set := func(fd protoreflect.FieldDescriptor) {
		if fd.Message() != nil && fd.Message().Name() == "MessageSetCorrect" {
			return
		}
		switch {
		case fd.IsMap():
			items := m.Mutable(fd).Map()
			for range s.Intn(4) {
				key := s.scalar(fd.MapKey()).MapKey()
				if fd.MapValue().Message() != nil {
					value := items.NewValue()
					s.fill(value.Message(), depth+1)
					items.Set(key, value)
				} else {
					items.Set(key, s.scalar(fd.MapValue()))
				}
			}
		case fd.IsList():
			items := m.Mutable(fd).List()
			for range s.Intn(4) {
				if fd.Message() != nil {
					s.fill(items.AppendMutable().Message(), depth+1)
				} else {
					items.Append(s.scalar(fd))
				}
			}
		case fd.Message() != nil:
			s.fill(m.Mutable(fd).Message(), depth+1)
		default:
			m.Set(fd, s.scalar(fd))
		}
	}
	for range count {
		set(fields.Get(s.Intn(fields.Len())))
	}
	for i := 0; i < fields.Len(); i++ {
		if fields.Get(i).Cardinality() == protoreflect.Required && !m.Has(fields.Get(i)) {
			set(fields.Get(i))
		}
	}
}

// rearrange rewrites the top level of an encoding without leaving the wire
// format: it flips packed lists to single items and back, splits them,
// shuffles fields and inserts unknown ones.
func (s some) rearrange(md protoreflect.MessageDescriptor, data []byte) []byte {
	var parts [][]byte
	for len(data) > 0 {
		number, kind, head := protowire.ConsumeTag(data)
		size := head + protowire.ConsumeFieldValue(number, kind, data[head:])
		part := data[:size]
		data = data[size:]
		fd := md.Fields().ByNumber(number)
		if fd == nil || !fd.IsList() || s.Intn(2) == 0 {
			parts = append(parts, part)
			continue
		}
		width := protowire.VarintType
		switch fd.Kind() {
		case protoreflect.StringKind, protoreflect.BytesKind, protoreflect.MessageKind, protoreflect.GroupKind:
			parts = append(parts, part)
			continue
		case protoreflect.Fixed32Kind, protoreflect.Sfixed32Kind, protoreflect.FloatKind:
			width = protowire.Fixed32Type
		case protoreflect.Fixed64Kind, protoreflect.Sfixed64Kind, protoreflect.DoubleKind:
			width = protowire.Fixed64Type
		}
		if kind != protowire.BytesType {
			parts = append(parts, protowire.AppendBytes(protowire.AppendTag(nil, number, protowire.BytesType), part[head:]))
			continue
		}
		body, _ := protowire.ConsumeBytes(part[head:])
		for len(body) > 0 {
			n := protowire.ConsumeFieldValue(number, width, body)
			parts = append(parts, append(protowire.AppendTag(nil, number, width), body[:n]...))
			body = body[n:]
		}
	}
	s.Shuffle(len(parts), func(i, j int) { parts[i], parts[j] = parts[j], parts[i] })
	if s.Intn(2) == 0 {
		parts = append(parts, protowire.AppendVarint(protowire.AppendTag(nil, 5000, protowire.VarintType), s.Uint64()))
		group := protowire.AppendString(protowire.AppendTag(protowire.AppendTag(nil, 5001, protowire.StartGroupType), 1, protowire.BytesType), "x")
		parts = append([][]byte{protowire.AppendTag(group, 5001, protowire.EndGroupType)}, parts...)
	}
	return bytes.Join(parts, nil)
}

func (r *reference) generated(t *testing.T, s some, kind string) []byte {
	t.Helper()
	var out []byte
	// Two encodings in a row merge into one message.
	for range 1 + s.Intn(2) {
		m := r.message(t, kind)
		s.fill(m, 0)
		data, err := proto.MarshalOptions{Deterministic: true}.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, s.rearrange(m.Descriptor(), data)...)
	}
	return out
}

var generatedKinds = []string{allTypes3, allTypes2, "xgrpc.lane3.Presence", "xgrpc.lane2.Shape"}

// The ways in which a reference may differ from XSH. Every other
// difference fails the test.
const (
	// Go keeps invalid UTF-8 in proto2 strings. Python rejects it as XSH does.
	proto2Text = "invalid UTF-8 in a proto2 string"
	// Python drops the bits of a varint above 64. Go rejects it as XSH does.
	wideVarint = "varint above 64 bits"
	// Go treats closed enums as open. Python keeps the number as an unknown
	// field, as XSH does.
	closedEnum = "unrecognized number of a closed enum"
	// Python also replaces the number by zero in a map value. XSH makes the
	// whole entry unknown, like Proto2UnknownEnumThrowsAwayUnknownData in the
	// C++ map_test.inc at the pinned commit.
	closedMapEnum = "unrecognized number of a closed enum in a map"
	// Go allows 10,000 levels. Python stops at the same depth as XSH.
	nesting = "nesting above 100 levels"
	// Python counts one level more than XSH for unknown groups.
	deepGroup = "unknown group at level 100"
	// Python reads any tag number. Go rejects it as XSH does.
	largeNumber = "field number above 536870911"
)

// foreignEnums looks for closed enum numbers without a name.
func foreignEnums(m protoreflect.Message) (found, inMap bool) {
	check := func(fd protoreflect.FieldDescriptor, v protoreflect.Value) bool {
		if fd.Message() != nil {
			inner, nested := foreignEnums(v.Message())
			found, inMap = found || inner, inMap || nested
			return false
		}
		return fd.Enum() != nil && fd.Enum().IsClosed() && fd.Enum().Values().ByNumber(v.Enum()) == nil
	}
	m.Range(func(fd protoreflect.FieldDescriptor, v protoreflect.Value) bool {
		switch {
		case fd.IsMap():
			v.Map().Range(func(_ protoreflect.MapKey, item protoreflect.Value) bool {
				if check(fd.MapValue(), item) {
					found, inMap = true, true
				}
				return true
			})
		case fd.IsList():
			for i := 0; i < v.List().Len(); i++ {
				found = check(fd, v.List().Get(i)) || found
			}
		default:
			found = check(fd, v) || found
		}
		return true
	})
	return found, inMap
}

// classify names the known reason for a difference, or returns "".
func (r *reference) classify(t *testing.T, item row, got result, goDiff, pythonDiff string) string {
	m := r.message(t, item.kind)
	goOK := proto.Unmarshal(item.data, m) == nil
	switch {
	case !got.ok && goOK && pythonDiff == "" && strings.HasPrefix(got.text, "error TypedError.BadUtf8") && item.kind != allTypes3:
		return proto2Text
	case !got.ok && goOK && pythonDiff == "" && strings.HasPrefix(got.text, "error TypedError.TooDeep"):
		return nesting
	case !got.ok && goDiff == "" && strings.HasPrefix(got.text, "error Wire.WireError.TooLong"):
		return wideVarint
	case !got.ok && goDiff == "" && strings.HasPrefix(got.text, "error Wire.WireError.BadFieldNumber"):
		return largeNumber
	case got.ok && goDiff == "" && strings.Contains(pythonDiff, "too many levels of nesting"):
		return deepGroup
	case got.ok && goOK:
		found, inMap := foreignEnums(m)
		if !found {
			// A later known number hides it from Go until XSH writes the
			// unknown field last.
			again := r.message(t, item.kind)
			if err := proto.Unmarshal(got.data, again); err != nil {
				return ""
			}
			found, inMap = foreignEnums(again)
		}
		if inMap {
			return closedMapEnum
		}
		if found && pythonDiff == "" {
			return closedEnum
		}
	}
	return ""
}

// compare checks every row against Go and, for official types, Python. It
// returns the class of each row that differs for a known reason.
func (r *reference) compare(t *testing.T, rows []row, got []result) (classes []string, python int) {
	t.Helper()
	var subset []row
	var index []int
	for i, item := range rows {
		if official(item.kind) {
			subset, index = append(subset, item), append(index, i)
		}
	}
	pythonDiffs := make([]string, len(rows))
	for i, want := range r.python(t, subset) {
		pythonDiffs[index[i]] = r.againstPython(t, subset[i], got[index[i]], want)
	}
	classes = make([]string, len(rows))
	for i, item := range rows {
		goDiff := r.againstGo(t, item, got[i])
		if goDiff == "" && pythonDiffs[i] == "" {
			continue
		}
		classes[i] = r.classify(t, item, got[i], goDiff, pythonDiffs[i])
		if classes[i] == "" {
			t.Errorf("row %d %s %x\n%s\n%s", i, item.kind, item.data, goDiff, pythonDiffs[i])
		}
	}
	return classes, len(subset)
}

func summary(classes []string) string {
	counts := map[string]int{}
	for _, class := range classes {
		if class != "" {
			counts[class]++
		}
	}
	var parts []string
	for _, class := range sorted(counts) {
		parts = append(parts, fmt.Sprintf("%d %s", counts[class], class))
	}
	if parts == nil {
		return "no differences"
	}
	return strings.Join(parts, ", ")
}

func nested(depth int) string {
	var body []byte
	for range depth {
		body = protowire.AppendBytes(protowire.AppendTag(nil, 27, protowire.BytesType), body)
	}
	return hex.EncodeToString(body)
}

// nestedMaps puts an entry, its value and that value's message in each step.
func nestedMaps(steps int) string {
	var body []byte
	for range steps {
		body = protowire.AppendBytes(protowire.AppendTag(nil, 2, protowire.BytesType), body)
		body = protowire.AppendBytes(protowire.AppendTag(nil, 2, protowire.BytesType), body)
		body = protowire.AppendBytes(protowire.AppendTag(nil, 71, protowire.BytesType), body)
	}
	return hex.EncodeToString(body)
}

func nestedGroups(depth int) string {
	return strings.Repeat("cbb802", depth) + strings.Repeat("ccb802", depth)
}

const (
	presence = "xgrpc.lane3.Presence"
	shape    = "xgrpc.lane2.Shape"
)

type typedCase struct {
	name, kind, data string
	accepted         bool
	class            string
}

var typedCases = []typedCase{
	{"empty", allTypes3, "", true, ""},
	{"last scalar wins", allTypes3, "08010802", true, ""},
	{"implicit zero clears", allTypes3, "08010800", true, ""},
	{"explicit zero stays", allTypes2, "0800", true, ""},
	{"optional zero stays", presence, "0800100022003100000000000000003a004200", true, ""},
	{"implicit negative zero stays", allTypes3, "5d00000080610000000000000080", true, ""},
	{"int32 keeps low bits", allTypes3, "088180808010", true, ""},
	{"int32 from five bytes", allTypes3, "08ffffffff0f", true, ""},
	{"uint32 keeps low bits", allTypes3, "188180808010", true, ""},
	{"sint32 keeps low bits", allTypes3, "288380808010", true, ""},
	{"bool from high bits", allTypes3, "688080808010", true, ""},
	{"bool from two", allTypes3, "6802", true, ""},
	{"open enum number", allTypes3, "a80163", true, ""},
	{"closed enum number", allTypes2, "a80163", true, closedEnum},
	{"closed enum number before a known one", allTypes2, "a80163a80101", true, closedEnum},
	{"closed enum in packed", allTypes2, "c20503000163", true, closedEnum},
	{"closed enum in unpacked", allTypes2, "980301980363980302", true, closedEnum},
	{"closed enum in map", allTypes2, "ca04050a01611063", true, closedMapEnum},
	{"closed enum in map with unknown fields", allTypes2, "ca04070a016110631805", true, closedMapEnum},
	{"closed enum in map replaced", allTypes2, "ca04070a016110631001", true, ""},
	{"nested merge", allTypes3, "920102080192010412020802", true, ""},
	{"nested lists append", allTypes3, "da0103f80101da0103f80102", true, ""},
	{"nested scalar replaced", allTypes3, "920102080192010208059201021200", true, ""},
	{"oneof last member", allTypes3, "f806058a070161", true, ""},
	{"oneof zero member", allTypes3, "8a070161f80600", true, ""},
	{"oneof message merges", allTypes3, "820702080182070412020802", true, ""},
	{"oneof message restarts", allTypes3, "8207020801f8060582070412020802", true, ""},
	{"map entry defaults", allTypes3, "c20300", true, ""},
	{"map message default", allTypes3, "ba04030a0161", true, ""},
	{"map key repeated", allTypes3, "c2030408011002c2030408011003", true, ""},
	{"map entry out of order with unknown", allTypes3, "c20306100208011805", true, ""},
	{"map value split", allTypes3, "ba040d0a016112020801120412020802", true, ""},
	{"map entry wrong wire type", allTypes3, "c00301", true, ""},
	{"packed for unpacked", allTypes3, "ca0503010203", true, ""},
	{"unpacked for packed", allTypes3, "d80401d80402", true, ""},
	{"mixed packing", allTypes3, "d80401da04020203d80404", true, ""},
	{"empty packed", allTypes3, "da0400", true, ""},
	{"packed fixed32 length", allTypes3, "8a0503010203", false, ""},
	{"packed fixed64 length", allTypes3, "92050401020304", false, ""},
	{"packed truncated varint", allTypes3, "da040180", false, ""},
	{"scalar wrong wire type", allTypes3, "0d01000000", true, ""},
	{"string wrong wire type", allTypes3, "7001", true, ""},
	{"message wrong wire type", allTypes3, "900101", true, ""},
	{"unknown fields keep order", allTypes3, "c5b80201020304c0b80201c1b8020102030405060708c2b8020161", true, ""},
	{"unknown nested group", allTypes3, "cbb802d3b8020801d4b802ccb802", true, ""},
	{"unknown inside nested", allTypes3, "920104c0b80201", true, ""},
	{"extension stays unknown", allTypes2, "c00705", true, ""},
	{"group mismatched end", allTypes3, "cbb802d4b802", false, ""},
	{"group unclosed", allTypes3, "cbb802", false, ""},
	{"group stray end", allTypes3, "ccb802", false, ""},
	{"group field", allTypes2, "cb0cd00c01cc0c", true, ""},
	{"group field merges", allTypes2, "cb0cd00c01cc0ccb0cd80c02cc0c", true, ""},
	{"group field unclosed", allTypes2, "cb0cd00c01", false, ""},
	{"group field length delimited", allTypes2, "ca0c03d00c01", true, ""},
	{"field zero", allTypes3, "0001", false, ""},
	{"field above range", allTypes3, "808080801000", false, largeNumber},
	{"wire type six", allTypes3, "0e", false, ""},
	{"wire type seven", allTypes3, "0f", false, ""},
	{"no value", allTypes3, "08", false, ""},
	{"truncated varint", allTypes3, "0880", false, ""},
	{"truncated text", allTypes3, "720561", false, ""},
	{"truncated fixed32", allTypes3, "0d0102", false, ""},
	{"truncated inside nested", allTypes3, "9201020880", false, ""},
	{"length above data", allTypes3, "72ffffffffff7f", false, ""},
	{"eleven byte varint", allTypes3, "088080808080808080808001", false, ""},
	{"wide varint", allTypes3, "08ffffffffffffffffff02", false, wideVarint},
	{"long form tag", allTypes3, "88800001", true, ""},
	{"long form zero", allTypes2, "08808000", true, ""},
	{"proto3 text", allTypes3, "7201ff", false, ""},
	{"proto3 surrogate", allTypes3, "7203eda080", false, ""},
	{"proto3 map key text", allTypes3, "aa04030a01ff", false, ""},
	{"proto2 text", allTypes2, "7201ff", false, proto2Text},
	{"100 levels", allTypes3, nested(100), true, ""},
	{"101 levels", allTypes3, nested(101), false, nesting},
	{"99 unknown groups", allTypes3, nestedGroups(99), true, ""},
	{"100 unknown groups", allTypes3, nestedGroups(100), true, deepGroup},
	{"101 unknown groups", allTypes3, nestedGroups(101), false, nesting},
	{"33 nested map entries", allTypes3, nestedMaps(33), true, ""},
	{"34 nested map entries", allTypes3, nestedMaps(34), false, nesting},
	{"required present", shape, "0a0161", true, ""},
	{"required missing", shape, "", false, ""},
	{"nested required missing", shape, "0a016112020802", false, ""},
	{"nested required completed by a merge", shape, "0a01611a0208021a021004", true, ""},
	{"required missing in group", shape, "0a01613b3c", false, ""},
	{"required missing in map value", shape, "0a016132020801", false, ""},
	{"required present in map value", shape, "0a016132080801120408021004", true, ""},
	{"enum alias", shape, "0a01612203000100", true, ""},
	{"optional enum zero", presence, "48005000", true, ""},
	{"oneof enum zero", presence, "60057000", true, ""},
}

func TestTypedCases(t *testing.T) {
	r := open(t)
	var rows []row
	for _, c := range typedCases {
		data, err := hex.DecodeString(c.data)
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		rows = append(rows, row{c.kind, data})
	}
	got := r.xsh(t, rows)
	classes, python := r.compare(t, rows, got)
	for i, c := range typedCases {
		if got[i].ok != c.accepted || classes[i] != c.class {
			t.Errorf("%s: accepted %t (%s), class %q", c.name, got[i].ok, got[i].text, classes[i])
		}
	}
	t.Logf("%d cases against Go, %d also against Python: %s", len(rows), python, summary(classes))
}

func requireAccepted(t *testing.T, got []result) {
	t.Helper()
	for i, item := range got {
		if !item.ok {
			t.Errorf("row %d was rejected: %s", i, item.text)
		}
	}
}

func TestTypedReadsReferenceMessages(t *testing.T) {
	r := open(t)
	s := some{rand.New(rand.NewSource(seed))}
	var rows []row
	for _, kind := range generatedKinds {
		for range 250 {
			rows = append(rows, row{kind, r.generated(t, s, kind)})
		}
	}
	got := r.xsh(t, rows)
	classes, python := r.compare(t, rows, got)
	requireAccepted(t, got)
	t.Logf("%d messages from Go: %d checked against Go, %d also against Python: %s", len(rows), len(rows), python, summary(classes))
}

func TestTypedMessagesReadByReferences(t *testing.T) {
	r := open(t)
	var rows []row
	var got []result
	for _, kind := range generatedKinds {
		out := run(t, project(t), "xsh", "fixtures/typed.xsh", "generate", r.set, kind, fmt.Sprint(seed), "150")
		for _, item := range parseResults(t, out, 150) {
			rows, got = append(rows, row{kind, item.data}), append(got, item)
		}
	}
	classes, python := r.compare(t, rows, got)
	requireAccepted(t, got)
	t.Logf("%d messages from XSH: %d checked against Go, %d also against Python: %s", len(rows), len(rows), python, summary(classes))
}

func TestTypedDamagedMessages(t *testing.T) {
	r := open(t)
	s := some{rand.New(rand.NewSource(seed + 1))}
	var rows []row
	for _, kind := range []string{allTypes3, allTypes2} {
		for range 300 {
			data := r.generated(t, s, kind)
			for range 1 + s.Intn(2) {
				at := s.Intn(len(data) + 1)
				switch s.Intn(3) {
				case 0:
					data = data[:at]
				case 1:
					data = append(data[:at:at], append([]byte{byte(s.Intn(256))}, data[at:]...)...)
				default:
					if at < len(data) {
						data[at] = byte(s.Intn(256))
					}
				}
			}
			rows = append(rows, row{kind, data})
		}
	}
	got := r.xsh(t, rows)
	classes, _ := r.compare(t, rows, got)
	accepted := 0
	for _, item := range got {
		if item.ok {
			accepted++
		}
	}
	t.Logf("%d damaged messages, %d accepted and %d rejected: %s", len(rows), accepted, len(rows)-accepted, summary(classes))
}

// TestTypedGoldens keeps the files that tests/typed.xsh reads equal to what
// the pinned protoc and Go produce. XGRPC_UPDATE=1 rewrites them.
func TestTypedGoldens(t *testing.T) {
	r := open(t)
	typed := filepath.Join(project(t), "fixtures", "typed")
	set := filepath.Join(t.TempDir(), "lane.binpb")
	run(t, typed, filepath.Join(r.work, "bin", "protoc"), "-I.", "--include_imports", "--descriptor_set_out="+set, "lane2.proto", "lane3.proto")
	descriptors, err := os.ReadFile(set)
	if err != nil {
		t.Fatal(err)
	}
	var lines strings.Builder
	rows := 0
	add := func(item row) {
		want := r.golang(t, item)
		text := "error"
		if want.ok {
			text = want.text
		}
		fmt.Fprintf(&lines, "%s %s %s\n", item.kind, base64.StdEncoding.EncodeToString(item.data), text)
		rows++
	}
	for _, c := range typedCases {
		if !official(c.kind) && c.class == "" {
			data, err := hex.DecodeString(c.data)
			if err != nil {
				t.Fatal(err)
			}
			add(row{c.kind, data})
		}
	}
	s := some{rand.New(rand.NewSource(seed + 2))}
	for range 20 {
		add(row{presence, r.generated(t, s, presence)})
		add(row{shape, r.generated(t, s, shape)})
	}
	for name, want := range map[string][]byte{"lane.binpb": descriptors, "goldens.txt": []byte(lines.String())} {
		path := filepath.Join(typed, name)
		if os.Getenv("XGRPC_UPDATE") != "" {
			if err := os.WriteFile(path, want, 0o644); err != nil {
				t.Fatal(err)
			}
		}
		got, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, want) {
			t.Errorf("%s is stale", name)
		}
	}
	t.Logf("lane.binpb and %d golden rows are current", rows)
}

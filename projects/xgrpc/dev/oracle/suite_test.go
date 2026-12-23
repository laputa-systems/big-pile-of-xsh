package oracle

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"maps"
	"math"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/dynamicpb"
)

// This is not the official conformance runner. That program needs the headers
// of abseil-cpp and jsoncpp, which are not in the pinned archives. suite below
// copies, by hand, the cases that build a Protobuf payload in
// conformance/binary_json_conformance_suite.cc at the pinned commit, with
// upstream's test names, input bytes and levels. json_cases_test.go reads the
// JSON cases from that file. Go's dynamicpb and protojson take the place of the
// C++ runtime when an answer is judged. The opt-in performance cases are left out.
//
// Upstream's own Python testee is run on the cases. Those it fails must be
// those that conformance/failure_list_python.txt names, and all others must
// pass. That checks the copied cases and the judging. It cannot show that no
// case of the C++ file is missing. The counts below are pinned so that a case
// cannot get lost later.

const (
	editions2    = "protobuf_test_messages.editions.proto2.TestAllTypesProto2"
	editions3    = "protobuf_test_messages.editions.proto3.TestAllTypesProto3"
	edition2023  = "protobuf_test_messages.editions.TestAllTypesEdition2023"
	edition2026  = "protobuf_test_messages.editions.TestAllTypesEdition2026"
	unstable     = "protobuf_test_messages.edition_unstable.TestAllTypesEditionUnstable"
	unknownField = 666
)

// judgement says what a correct answer is.
type judgement int

const (
	mustFail     judgement = iota // parse_error
	sameMessage                   // a payload equal to want as a message
	sameBytes                     // exactly the bytes of want
	failOrSame                    // parse_error, or as sameMessage
	mustNotWrite                  // serialize_error
	validated                     // JSON that valid accepts
	sameSet                       // the MessageSet want in field 500, which Go cannot read
	noReference                   // Go has no such type, only "skipped" is understood here
)

type suiteCase struct {
	name, kind string
	data, want []byte
	judge      judgement
	fromJSON   bool // data is JSON
	asJSON     bool // JSON was asked for
	ignore     bool // unknown fields in JSON input are ignored
	valid      func(object) bool
}

type pair struct{ in, out []byte }

type suite struct {
	t     *testing.T
	r     *reference
	kind  string
	id    string // Proto2, Proto3, Editions_Proto2 ...
	md    protoreflect.MessageDescriptor
	cases []suiteCase
	used  map[string]bool // validators
}

func cat(parts ...[]byte) []byte { return bytes.Join(parts, nil) }
func varint(v uint64) []byte     { return protowire.AppendVarint(nil, v) }
func longVarint(v uint64, extra int) []byte {
	out := varint(v)
	if extra == 0 {
		return out
	}
	out[len(out)-1] |= 0x80
	for ; extra > 1; extra-- {
		out = append(out, 0x80)
	}
	return append(out, 0)
}
func delim(v []byte) []byte      { return cat(varint(uint64(len(v))), v) }
func text(v string) []byte       { return delim([]byte(v)) }
func u32(v uint32) []byte        { return protowire.AppendFixed32(nil, v) }
func u64(v uint64) []byte        { return protowire.AppendFixed64(nil, v) }
func flt(v float32) []byte       { return u32(math.Float32bits(v)) }
func dbl(v float64) []byte       { return u64(math.Float64bits(v)) }
func zz32(v int32) []byte        { return varint(uint64(uint32(v)<<1 ^ uint32(v>>31))) }
func zz64(v int64) []byte        { return varint(protowire.EncodeZigZag(v)) }
func num(n int, v uint64) []byte { return cat(tag(n, 0), varint(v)) }
func length(n int, v ...[]byte) []byte {
	return cat(tag(n, 2), delim(cat(v...)))
}
func tag(n int, wire protowire.Type) []byte { return varint(uint64(n)<<3 | uint64(wire)) }
func group(n int, v ...[]byte) []byte       { return cat(tag(n, 3), cat(v...), tag(n, 4)) }

func wireOf(kind protoreflect.Kind) protowire.Type {
	switch kind {
	case protoreflect.Fixed32Kind, protoreflect.Sfixed32Kind, protoreflect.FloatKind:
		return protowire.Fixed32Type
	case protoreflect.Fixed64Kind, protoreflect.Sfixed64Kind, protoreflect.DoubleKind:
		return protowire.Fixed64Type
	case protoreflect.StringKind, protoreflect.BytesKind, protoreflect.MessageKind:
		return protowire.BytesType
	}
	return protowire.VarintType
}

// sample is GetDefaultValue for n = 0 and GetNonDefaultValue for n = 1.
func sample(kind protoreflect.Kind, n int) []byte {
	switch kind {
	case protoreflect.Sint32Kind, protoreflect.Sint64Kind:
		return zz32(int32(n))
	case protoreflect.Fixed32Kind, protoreflect.Sfixed32Kind:
		return u32(uint32(n))
	case protoreflect.Fixed64Kind, protoreflect.Sfixed64Kind:
		return u64(uint64(n))
	case protoreflect.FloatKind:
		return flt(float32(n))
	case protoreflect.DoubleKind:
		return dbl(float64(n))
	case protoreflect.StringKind, protoreflect.BytesKind:
		return text(strings.Repeat("a", n))
	case protoreflect.MessageKind:
		return delim(bytes.Repeat(num(1, 1234), n))
	}
	return varint(uint64(n))
}

func label(kind protoreflect.Kind) string { return "." + strings.ToUpper(kind.String()) }

func (s *suite) proto3() bool { return s.kind == allTypes3 || s.kind == editions3 }

func (s *suite) add(level, name, suffix string, data, want []byte, judge judgement) {
	name = level + "." + s.id + ".ProtobufInput." + name + suffix
	s.cases = append(s.cases, suiteCase{name: name, kind: s.kind, data: data, want: want, judge: judge})
}

func (s *suite) fails(name string, data ...[]byte) {
	s.add("Required", name, "", cat(data...), nil, mustFail)
}

// valid is RunValidProtobufTest, which asks for Protobuf and for JSON.
func (s *suite) valid(level, name string, data, want []byte) {
	s.add(level, name, ".ProtobufOutput", data, want, sameMessage)
	s.asJSON(level, name, data, want, sameMessage)
}

func (s *suite) asJSON(level, name string, data, want []byte, judge judgement) {
	s.json(level, "ProtobufInput."+name+".JsonOutput", suiteCase{data: data, want: want, judge: judge, asJSON: true})
}

func (s *suite) exact(level, name string, data, want []byte) {
	s.add(level, name, ".ProtobufOutput", data, want, sameBytes)
}

func (s *suite) find(what string, match func(protoreflect.FieldDescriptor) bool) protoreflect.FieldDescriptor {
	for i := 0; i < s.md.Fields().Len(); i++ {
		if fd := s.md.Fields().Get(i); match(fd) {
			return fd
		}
	}
	s.t.Fatalf("%s has no %s", s.kind, what)
	return nil
}

func (s *suite) field(kind protoreflect.Kind, repeated bool) protoreflect.FieldDescriptor {
	return s.find("field "+kind.String(), func(fd protoreflect.FieldDescriptor) bool {
		return fd.Kind() == kind && (fd.Cardinality() == protoreflect.Repeated) == repeated
	})
}

func (s *suite) packing(kind protoreflect.Kind, packed bool) protoreflect.FieldDescriptor {
	return s.find("repeated field "+kind.String(), func(fd protoreflect.FieldDescriptor) bool {
		return fd.Kind() == kind && fd.IsList() && fd.IsPacked() == packed
	})
}

func (s *suite) mapping(key, value protoreflect.Kind) int {
	return int(s.find("map field", func(fd protoreflect.FieldDescriptor) bool {
		return fd.IsMap() && fd.MapKey().Kind() == key && fd.MapValue().Kind() == value
	}).Number())
}

func (s *suite) member(kind protoreflect.Kind, other bool) protoreflect.FieldDescriptor {
	return s.find("oneof field", func(fd protoreflect.FieldDescriptor) bool {
		return fd.ContainingOneof() != nil && (fd.Kind() == kind) != other
	})
}

// parsed gives the bytes of a message in text format.
func (s *suite) parsed(source string) []byte {
	m := dynamicpb.NewMessage(s.md)
	if err := (prototext.UnmarshalOptions{Resolver: dynamicpb.NewTypes(s.r.files)}).Unmarshal([]byte(source), m); err != nil {
		s.t.Fatalf("%s: %v", source, err)
	}
	raw, err := proto.Marshal(m)
	if err != nil {
		s.t.Fatal(err)
	}
	return raw
}

func (s *suite) prematureEOF(kind protoreflect.Kind) {
	one, many := int(s.field(kind, false).Number()), int(s.field(kind, true).Number())
	wire, name := wireOf(kind), label(kind)
	incomplete := map[protowire.Type][]byte{0: {0x80}, 1: []byte("abcdefg"), 2: {0x80}, 5: []byte("abc")}[wire]
	s.fails("PrematureEofBeforeKnownNonRepeatedValue"+name, tag(one, wire))
	s.fails("PrematureEofBeforeKnownRepeatedValue"+name, tag(many, wire))
	s.fails("PrematureEofBeforeUnknownValue"+name, tag(unknownField, wire))
	s.fails("PrematureEofInsideKnownNonRepeatedValue"+name, tag(one, wire), incomplete)
	s.fails("PrematureEofInsideKnownRepeatedValue"+name, tag(many, wire), incomplete)
	s.fails("PrematureEofInsideUnknownValue"+name, tag(unknownField, wire), incomplete)
	if wire != protowire.BytesType {
		s.fails("PrematureEofInPackedFieldValue"+name, length(many, incomplete))
		s.fails("PrematureEofInPackedField"+name, tag(many, 2), varint(1))
		return
	}
	s.fails("PrematureEofInDelimitedDataForKnownNonRepeatedValue"+name, tag(one, 2), varint(1))
	s.fails("PrematureEofInDelimitedDataForKnownRepeatedValue"+name, tag(many, 2), varint(1))
	s.fails("PrematureEofInDelimitedDataForUnknownValue"+name, tag(unknownField, 2), varint(1))
	if kind == protoreflect.MessageKind {
		s.fails("PrematureEofInSubmessageValue"+name, length(one, tag(5, 0), []byte{0x80}))
	}
}

func (s *suite) illegal() {
	for i, data := range []string{"\x01DEADBEEF", "\x02\x01\x01", "\x03\x04", "\x05DEAD"} {
		s.fails(fmt.Sprintf("IllegalZeroFieldNum_Case_%d", i), []byte(data))
	}
	high := func(tail string) []byte { return cat([]byte("\x88"+tail), varint(1234)) }
	s.fails("BadTag_FieldNumberTooHigh", high("\x80\x80\x80\x80\x80\x0f"))
	s.fails("BadTag_FieldNumberSlightlyTooHigh", high("\x80\x80\x80\x40"))
	s.fails("BadTag_OverlongVarint", high(strings.Repeat("\x80", 7)+"\x00"))
	s.fails("BadTag_VarintMoreThanTenBytes", high(strings.Repeat("\x80", 11)+"\x00"))
	s.fails("BadLength_Varint32BitOverflow", tag(int(s.field(protoreflect.StringKind, false).Number()), 2),
		[]byte("\x80\x80\x80\x80\x10"))

	hello := length(2, []byte("hello world"))
	s.fails("UnmatchedEndGroup", tag(201, 4))
	s.fails("UnmatchedEndGroupUnknown", tag(1234, 4))
	s.fails("UnmatchedEndGroupWrongType", tag(1, 4))
	s.fails("UnmatchedEndGroupNestedLen", length(18, tag(1234, 4)))
	s.fails("UnmatchedEndGroupNested", group(201, tag(202, 4)))
	s.fails("UnmatchedEndGroupWithData", tag(1, 4), hello)
	s.fails("UnmatchedStartGroup", tag(201, 3))
	s.fails("UnmatchedStartGroupUnknown", tag(1234, 3))
	s.fails("UnmatchedStartGroupWrongType", tag(1, 3))
	s.fails("UnmatchedStartGroupNestedLen", length(18, tag(1234, 3)))
	s.fails("UnmatchedStartGroupNested", group(201, tag(202, 3)))
	s.fails("UnmatchedStartGroupWithData", tag(1, 3), hello)
	s.fails("UnmatchedStartGroupWithValidField", tag(201, 3), num(202, 5))
	s.fails("UnmatchedStartGroupUnknownWithValidField", tag(1234, 3), num(1, 5))
	s.fails("UnmatchedStartGroupNestedSameFieldNumber", tag(201, 3), group(201, num(202, 5)))
	s.fails("UnmatchedStartGroupUnknownNestedSameFieldNumber", tag(1234, 3), group(1234, num(1, 5)))
	s.fails("UnmatchedStartGroupWithValidFieldNestedLen", length(18, tag(201, 3), num(1, 5)))
	s.fails("UnmatchedStartGroupInSubmessage", length(18, length(2, tag(201, 3), num(202, 5))))
	s.fails("MismatchedGroupTags", tag(201, 3), hello, tag(202, 4))
	s.fails("MismatchedNestedGroupTags", group(201, tag(202, 3), hello, tag(203, 4)))

	for _, wire := range []int{6, 7} {
		for number := range 4 {
			for value := range 4 {
				s.fails(fmt.Sprintf("UnknownWireType%d_Field%d_Version%d", wire, number, value),
					[]byte{byte(number<<3 | wire), byte(value)})
			}
		}
	}

	if s.proto3() {
		bad := []byte("\xa0\xb0\xc0\xd0")
		reject := func(name string, data []byte) {
			s.add("Recommended", "RejectInvalidUtf8.String."+name, "", data, nil, mustFail)
		}
		reject("Singular", length(14, bad))
		reject("Repeated", length(44, bad))
		reject("Oneof", length(113, bad))
		reject("MapKey", length(69, length(1, bad), length(2, []byte("foo"))))
		reject("MapValue", length(69, length(1, []byte("foo")), length(2, bad)))
	}
}

// values is TestValidDataForType.
func (s *suite) values(kind protoreflect.Kind, values ...pair) {
	wire, name := wireOf(kind), label(kind)
	one, many := int(s.field(kind, false).Number()), s.field(kind, true)
	var all []byte
	for i, v := range values {
		data, want := cat(tag(one, wire), v.in), cat(tag(one, wire), v.out)
		if s.proto3() && kind != protoreflect.MessageKind && bytes.Equal(v.out, sample(kind, 0)) {
			want = nil
		}
		s.valid("Required", fmt.Sprintf("ValidDataScalar%s[%d]", name, i), data, want)
		s.exact("Recommended", fmt.Sprintf("ValidDataScalarBinary%s[%d]", name, i), data, want)
		all = append(all, data...)
	}
	if kind != protoreflect.MessageKind {
		s.valid("Required", "RepeatedScalarSelectsLast"+name, all, cat(tag(one, wire), values[len(values)-1].out))
	}

	spread := func(number int, expected bool) (out []byte) {
		for _, v := range values {
			item := v.in
			if expected {
				item = v.out
			}
			out = append(out, cat(tag(number, wire), item)...)
		}
		return out
	}
	packed := func(number int, expected bool) []byte {
		var body []byte
		for _, v := range values {
			if expected {
				body = append(body, v.out...)
			} else {
				body = append(body, v.in...)
			}
		}
		return length(number, body)
	}
	number := int(many.Number())
	if wire == protowire.BytesType {
		s.valid("Required", "ValidDataRepeated"+name, spread(number, false), spread(number, true))
		return
	}
	s.valid("Required", "ValidDataRepeated"+name+".UnpackedInput", spread(number, false), packed(number, true))
	s.valid("Required", "ValidDataRepeated"+name+".PackedInput", packed(number, false), packed(number, true))
	usual := spread(number, true)
	if many.IsPacked() {
		usual = packed(number, true)
	}
	dense, loose := int(s.packing(kind, true).Number()), int(s.packing(kind, false).Number())
	output := func(form string, data, want []byte) {
		s.exact("Recommended", "ValidDataRepeated"+name+"."+form, data, want)
	}
	output("UnpackedInput.DefaultOutput", spread(number, false), usual)
	output("PackedInput.DefaultOutput", packed(number, false), usual)
	output("UnpackedInput.PackedOutput", spread(dense, false), packed(dense, true))
	output("PackedInput.PackedOutput", packed(dense, false), packed(dense, true))
	output("UnpackedInput.UnpackedOutput", spread(loose, false), spread(loose, true))
	output("PackedInput.UnpackedOutput", packed(loose, false), spread(loose, true))
	s.valid("Required", "ValidDataRepeated"+name+".EmptyPackedInput", length(dense), nil)
}

func same(values ...[]byte) (out []pair) {
	for _, v := range values {
		out = append(out, pair{v, v})
	}
	return out
}

func (s *suite) allValues() {
	const (
		min64, max64 = uint64(1) << 63, uint64(math.MaxInt64)
		all32, two33 = uint64(math.MaxUint32), uint64(1) << 33
		neg          = uint64(math.MaxUint64)
	)
	odd := min64 + 1
	s.values(protoreflect.DoubleKind, same(dbl(0), dbl(0.1), dbl(math.MaxFloat64), dbl(2.22507385850720138309e-308))...)
	s.values(protoreflect.FloatKind, same(flt(0), flt(0.1), flt(1.00000075e-36), flt(3.402823e+38), flt(1.17549435e-38))...)
	s.values(protoreflect.Int64Kind, same(varint(0), varint(12345), varint(max64), varint(min64))...)
	s.values(protoreflect.Uint64Kind, same(varint(0), varint(12345), varint(neg))...)
	long := []pair{{longVarint(12345, 2), varint(12345)}, {longVarint(12345, 7), varint(12345)}}
	int32s := append(same(varint(0), varint(12345)), long...)
	int32s = append(int32s, same(varint(math.MaxInt32), varint(uint64(math.MaxUint64-math.MaxInt32)))...)
	s.values(protoreflect.Int32Kind, append(int32s, pair{varint(two33), varint(0)}, pair{varint(two33 - 1), varint(neg)},
		pair{varint(max64), varint(neg)}, pair{varint(odd), varint(1)})...)
	uint32s := append(same(varint(0), varint(12345)), long...)
	s.values(protoreflect.Uint32Kind, append(uint32s, pair{varint(all32), varint(all32)}, pair{varint(two33), varint(0)},
		pair{varint(two33 + 1), varint(1)}, pair{varint(two33 - 1), varint(all32)},
		pair{varint(max64), varint(all32)}, pair{varint(odd), varint(1)})...)
	s.values(protoreflect.Fixed64Kind, same(u64(0), u64(12345), u64(neg))...)
	s.values(protoreflect.Fixed32Kind, same(u32(0), u32(12345), u32(math.MaxUint32))...)
	s.values(protoreflect.Sfixed64Kind, same(u64(0), u64(12345), u64(max64), u64(min64))...)
	s.values(protoreflect.Sfixed32Kind, same(u32(0), u32(12345), u32(math.MaxInt32), u32(1<<31))...)
	s.values(protoreflect.BoolKind, append(same(varint(0), varint(1)), pair{varint(neg), varint(1)},
		pair{varint(12345678), varint(1)}, pair{varint(two33), varint(1)}, pair{varint(max64), varint(1)},
		pair{varint(min64), varint(1)})...)
	s.values(protoreflect.Sint32Kind, append(same(zz32(0), zz32(12345), zz32(math.MaxInt32), zz32(math.MinInt32)),
		pair{zz64(math.MaxInt32 + 2), zz32(1)})...)
	s.values(protoreflect.Sint64Kind, same(zz64(0), zz64(12345), zz64(math.MaxInt64), zz64(math.MinInt64))...)
	s.values(protoreflect.StringKind, same(text(""), text("Hello world!"), text("'\"?\\\a\b\f\n\r\t\v"),
		text("\xe8\xb0\xb7\xe6\xad\x8c"), text("\xf0\x9f\x98\x81"))...)
	s.values(protoreflect.BytesKind, same(text(""), text("Hello world!"), text("\x01\x02"), text("\xfb"))...)
	s.values(protoreflect.EnumKind, append(same(varint(0), varint(1), varint(2), varint(neg)),
		pair{varint(max64), varint(neg)}, pair{varint(odd), varint(1)})...)

	child := s.field(protoreflect.MessageKind, false)
	s.valid("Required", "RepeatedScalarMessageMerge",
		cat(length(int(child.Number()), length(2, num(1, 1234), num(2, 1234), num(31, 1234))),
			length(int(child.Number()), length(2, num(1, 4321), num(3, 4321), num(31, 4321)))),
		s.parsed(string(child.Name())+`: {corecursive: {optional_int32: 4321, optional_int64: 1234,
			optional_uint32: 4321, repeated_int32: [1234, 4321]}}`))
	s.values(protoreflect.MessageKind, same(delim(nil), delim(num(1, 1234)))...)
}

func (s *suite) maps(key, value protoreflect.Kind) {
	number, name := s.mapping(key, value), "ValidDataMap"+label(key)+label(value)
	key1, key2 := cat(tag(1, wireOf(key)), sample(key, 0)), cat(tag(1, wireOf(key)), sample(key, 1))
	value1, value2 := cat(tag(2, wireOf(value)), sample(value, 0)), cat(tag(2, wireOf(value)), sample(value, 1))
	check := func(form string, data, want []byte) { s.valid("Required", name+form, data, want) }
	both := length(number, key2, value2)
	check(".Default", length(number, key1, value1), length(number, key1, value1))
	check(".MissingDefault", length(number), length(number))
	check(".NonDefault", both, both)
	check(".Unordered", length(number, value2, key2), both)
	check(".DuplicateKey", cat(length(number, key2, value1), both), both)
	check(".DuplicateKeyInMapEntry", length(number, key1, key2, value2), both)
	// Two message values in one entry merge, so the input is its own reference.
	double := length(number, key2, value1, value2)
	check(".DuplicateValueInMapEntry", double, double)
}

func (s *suite) wrongMaps(key, value protoreflect.Kind) {
	number, name := s.mapping(key, value), "ValidDataMap"+label(key)+label(value)
	check := func(form string, entry ...[]byte) {
		data := length(number, entry...)
		s.add("Recommended", name+form, ".ProtobufOutput", data, data, failOrSame)
	}
	wrong := func(n int, kind protoreflect.Kind) []byte {
		if wireOf(kind) == protowire.BytesType {
			return num(n, 1)
		}
		return length(n, []byte("a"))
	}
	fixed := func(n int, data []byte) []byte {
		return cat(tag(n, 1), data, tag(3, 0), longVarint(0, 8-len(data)-2))
	}
	goodKey, goodValue := cat(tag(1, wireOf(key)), sample(key, 1)), cat(tag(2, wireOf(value)), sample(value, 1))
	check(".KeyWireTypeMismatch", wrong(1, key), goodValue)
	check(".ValueWireTypeMismatch", goodKey, wrong(2, value))
	check(".MapEntryKeyWrongTagType", fixed(1, goodKey), goodValue)
	check(".MapEntryValueWrongTagType", goodKey, fixed(2, goodValue))
	if key == protoreflect.Int32Kind {
		check(".MapEntryWrongTagTypeFixed32", tag(1, 5), num(1, 5), num(2, 7))
		check(".MapEntryWrongTagTypeLengthDelimited", length(1, varint(5), num(2, 7), tag(3, 0), longVarint(0, 3)))
	}
}

func (s *suite) oneofs(kind protoreflect.Kind) {
	number, wire := int(s.member(kind, false).Number()), wireOf(kind)
	zero, other := cat(tag(number, wire), sample(kind, 0)), s.member(kind, true)
	full := cat(tag(number, wire), sample(kind, 1))
	check := func(form string, data, want []byte) {
		s.valid("Required", "ValidDataOneof"+label(kind)+form, data, want)
		s.exact("Recommended", "ValidDataOneofBinary"+label(kind)+form, data, want)
	}
	check(".DefaultValue", zero, zero)
	check(".NonDefaultValue", full, full)
	check(".MultipleValuesForSameField", cat(zero, full), full)
	check(".MultipleValuesForDifferentField",
		cat(tag(int(other.Number()), wireOf(other.Kind())), sample(other.Kind(), 0), full), full)
}

func (s *suite) composite() {
	k := func(kinds ...protoreflect.Kind) []protoreflect.Kind { return kinds }
	for _, kind := range k(protoreflect.Int32Kind, protoreflect.Int64Kind, protoreflect.Uint32Kind, protoreflect.Uint64Kind,
		protoreflect.Sint32Kind, protoreflect.Sint64Kind, protoreflect.Fixed32Kind, protoreflect.Fixed64Kind,
		protoreflect.Sfixed32Kind, protoreflect.Sfixed64Kind) {
		s.maps(kind, kind)
	}
	s.maps(protoreflect.Int32Kind, protoreflect.FloatKind)
	s.maps(protoreflect.Int32Kind, protoreflect.DoubleKind)
	s.maps(protoreflect.BoolKind, protoreflect.BoolKind)
	for _, kind := range k(protoreflect.StringKind, protoreflect.BytesKind, protoreflect.EnumKind, protoreflect.MessageKind) {
		s.maps(protoreflect.StringKind, kind)
	}
	messages := s.mapping(protoreflect.StringKind, protoreflect.MessageKind)
	first := length(messages, length(1), length(2, length(2, num(1, 1), num(31, 1))))
	last := length(messages, length(1), length(2, length(2, num(2, 1), num(31, 1))))
	s.valid("Required", "ValidDataMap.STRING.MESSAGE.MergeValue", cat(first, last), last)
	for _, kind := range k(protoreflect.Int32Kind, protoreflect.Fixed32Kind, protoreflect.BoolKind, protoreflect.StringKind) {
		s.wrongMaps(kind, kind)
	}
	s.wrongMaps(protoreflect.StringKind, protoreflect.EnumKind)
	s.wrongMaps(protoreflect.StringKind, protoreflect.MessageKind)

	for _, kind := range k(protoreflect.Uint32Kind, protoreflect.BoolKind, protoreflect.Uint64Kind, protoreflect.FloatKind,
		protoreflect.DoubleKind, protoreflect.StringKind, protoreflect.BytesKind, protoreflect.EnumKind, protoreflect.MessageKind) {
		s.oneofs(kind)
	}
	number := int(s.member(protoreflect.MessageKind, false).Number())
	data := cat(length(number, length(2, num(1, 1), num(2, 1), num(89, 1))), length(number, length(2, num(2, 1), num(89, 1))))
	want := length(number, length(2, num(1, 1), num(2, 1), num(89, 1), num(89, 1)))
	s.valid("Required", "ValidDataOneof.MESSAGE.Merge", data, want)
	s.exact("Recommended", "ValidDataOneofBinary.MESSAGE.Merge", data, want)

	unknown := []byte("\xa8\x1f\x01")
	s.exact("Required", "UnknownVarint", unknown, unknown)
	// Upstream asks for the same four unknown fields in the same order. An
	// answer with these bytes is the only one that also adds nothing.
	order := cat(length(unknownField, []byte("abc")), num(unknownField, 123), length(unknownField, []byte("def")), num(unknownField, 456))
	s.exact("Required", "UnknownOrdering", order, order)

	for _, c := range [][2]string{{"Uint32", "oneof_uint32: 0"}, {"Message", "oneof_nested_message: {a: 0}"},
		{"MessageSetTwice", "oneof_nested_message: {a: 1}"}, {"String", `oneof_string: ""`}, {"Bytes", `oneof_bytes: ""`},
		{"Bool", "oneof_bool: false"}, {"Uint64", "oneof_uint64: 0"}, {"Float", "oneof_float: 0"},
		{"Double", "oneof_double: 0"}, {"Enum", "oneof_enum: FOO"}} {
		raw := s.parsed(c[1])
		s.valid("Recommended", "OneofZero"+c[0], raw, raw)
	}
}

func (s *suite) messageSets() {
	item := func(id uint64, body ...[]byte) []byte { return group(1, num(2, id), length(3, body...)) }
	const known = 4135312
	usual := item(known, num(9, 99))
	merged := item(known, num(9, 99), length(10))
	accept := func(level, name string, want []byte, body ...[]byte) {
		s.add(level, "ValidMessageSetEncoding"+name, ".ProtobufOutput", length(500, body...), want, sameSet)
	}
	accept("Required", "", usual, usual)
	accept("Required", ".OutOfOrderGroupsEntries", usual, group(1, length(3, num(9, 99)), num(2, known)))
	unknown := length(500, item(4135300, num(0, 99)))
	s.exact("Required", "MessageSetEncoding.UnknownExtension", unknown, unknown)
	accept("Recommended", ".SubmessageEncoding", usual, length(known, num(9, 99)))
	accept("Recommended", ".SubmessageEncoding.NotUnknown", item(123456789, num(2, 99)), length(123456789, num(1, 42)), item(123456789, num(2, 99)))
	accept("Required", ".DuplicateItems", merged, usual, item(known, length(10)), item(known))
	accept("Recommended", ".SubmessageEncoding.Merge", merged, length(known, num(9, 99)), item(known, length(10)))
	accept("Recommended", ".DuplicateDifferentTypeId", usual, group(1, num(2, known), length(3, num(9, 99)), num(2, 1547769)))
	accept("Recommended", ".DuplicateValue", usual, group(1, num(2, known), length(3, num(9, 99)), length(3, num(9, 88))))
	accept("Recommended", ".DuplicateValueOutOfOrder", usual, group(1, length(3, num(9, 99)), num(2, known), length(3, num(9, 88))))
	reject := func(name string, body ...[]byte) {
		s.fails("InvalidMessageSetEncoding."+name, length(500, tag(1, 3), cat(body...)))
	}
	reject("TruncatedEmptyItem")
	reject("TruncatedItemAfterTypeId", num(2, known))
	reject("TruncatedItemCompletePayload", num(2, known), length(3, num(9, 99)))
	reject("TruncatedItemFollowedByValidItem", num(2, 1547769), length(3, length(25, []byte("foo"))), item(known, num(9, 99)))
}

func (s *suite) all() {
	kinds := []protoreflect.Kind{protoreflect.DoubleKind, protoreflect.FloatKind, protoreflect.Int64Kind, protoreflect.Uint64Kind,
		protoreflect.Int32Kind, protoreflect.Fixed64Kind, protoreflect.Fixed32Kind, protoreflect.BoolKind, protoreflect.StringKind,
		protoreflect.MessageKind, protoreflect.BytesKind, protoreflect.Uint32Kind, protoreflect.EnumKind, protoreflect.Sfixed32Kind,
		protoreflect.Sfixed64Kind, protoreflect.Sint32Kind, protoreflect.Sint64Kind}
	for _, kind := range kinds {
		s.prematureEOF(kind)
	}
	s.illegal()
	s.allValues()
	s.composite()
}

// edition holds the cases of RunDelimitedFieldTests and RunUtf8ValidationTests.
func (s *suite) edition() {
	keep := func(name string, data []byte) { s.valid("Required", name, data, data) }
	binary := func(name string, data []byte) {
		s.add("Required", name, ".ProtobufOutput", data, data, sameMessage)
	}
	keep("ValidNonMessage", num(1, 99))
	keep("ValidLengthPrefixedField", length(18, num(1, 99)))
	keep("ValidMap.Integer", length(56, num(1, 99), num(2, 87)))
	keep("ValidMap.LengthPrefixed", length(71, length(1, []byte("a")), length(2, num(1, 87))))
	keep("ValidDelimitedField.GroupLike", group(201, num(202, 99)))
	keep("ValidDelimitedField.NotGroupLike", group(202, num(202, 99)))
	binary("ValidDelimitedExtension.GroupLike", group(121, num(1, 99)))
	binary("ValidDelimitedExtension.NotGroupLike", group(122, num(1, 99)))
	bad := []byte("\xa0\xb0\xc0\xd0")
	s.add("Recommended", "RejectInvalidUtf8.String.Extension", "", length(133, bad), nil, mustFail)
	binary("AcceptInvalidUtf8.Bytes.Extension", length(134, bad))
}

// openSuite builds every case, and one descriptor set for Go and for XSH.
func openSuite(t *testing.T) (*reference, []suiteCase) {
	r := open(t)
	source := filepath.Join(r.work, "source")
	protoc := filepath.Join(r.work, "bin", "protoc")
	r.set = filepath.Join(t.TempDir(), "suite.binpb")
	run(t, source, protoc, "-Isrc", "-I.", "--include_imports", "--descriptor_set_out="+r.set,
		"conformance/conformance.proto", "conformance/test_protos/test_messages_edition2023.proto",
		"editions/golden/test_messages_proto2_editions.proto", "editions/golden/test_messages_proto3_editions.proto",
		"src/google/protobuf/test_messages_proto2.proto", "src/google/protobuf/test_messages_proto3.proto")
	r.files, r.sets = load(t, r.set)

	var cases []suiteCase
	build := func(kind, id string, fill func(*suite)) {
		s := &suite{t: t, r: r, kind: kind, id: id}
		if kind != edition2026 && kind != unstable {
			s.md = r.message(t, kind).Descriptor()
		}
		fill(s)
		cases = append(cases, s.cases...)
	}
	build(allTypes3, "Proto3", (*suite).all)
	build(allTypes2, "Proto2", (*suite).all)
	build(allTypes2, "Proto2", (*suite).messageSets)
	build(editions3, "Editions_Proto3", (*suite).all)
	build(editions2, "Editions_Proto2", (*suite).all)
	build(edition2023, "Editions", (*suite).edition)
	later := func(level, name string, data []byte) func(*suite) {
		return func(s *suite) {
			s.add(level, name, ".ProtobufOutput", data, data, noReference)
			s.asJSON(level, name, data, data, noReference)
		}
	}
	build(edition2026, "Edition2026", later("Required", "ValidInt32", num(1, 99)))
	build(edition2026, "Edition2026", later("Recommended", "ValidEnumEmptyJsonOption", cat(num(2, 7), num(6, 1), num(7, 1))))
	build(unstable, "EditionUnstable", later("Required", "ValidBytes", length(13, []byte("foo"))))
	build(unstable, "EditionUnstable", later("Required", "ValidMap.Bytes", length(15, length(1, []byte("foo")), length(2, []byte("barbaz")))))
	cases = append(cases, r.jsonCases(t)...)
	names := map[string]bool{}
	for _, c := range cases {
		if names[c.name] {
			t.Fatalf("duplicate test name %s", c.name)
		}
		names[c.name] = true
	}
	return r, cases
}

// A testee is a process on the other end of the length-prefixed pipe.
type testee struct {
	cmd *exec.Cmd
	in  io.WriteCloser
	out *bufio.Reader
}

func start(t *testing.T, cmd *exec.Cmd) *testee {
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	return &testee{cmd, in, bufio.NewReader(out)}
}

// ask sends one ConformanceRequest and returns the field number and the body
// of the ConformanceResponse, whose only field is one string or bytes.
func (p *testee) ask(request []byte) (int, []byte, error) {
	if _, err := p.in.Write(cat(u32(uint32(len(request))), request)); err != nil {
		return 0, nil, err
	}
	var size uint32
	if err := binary.Read(p.out, binary.LittleEndian, &size); err != nil {
		return 0, nil, err
	}
	body := make([]byte, size)
	if _, err := io.ReadFull(p.out, body); err != nil {
		return 0, nil, err
	}
	number, wire, n := protowire.ConsumeTag(body)
	if n < 0 || wire != protowire.BytesType {
		return 0, nil, fmt.Errorf("response %x", body)
	}
	value, used := protowire.ConsumeBytes(body[n:])
	if used < 0 || n+used != len(body) {
		return 0, nil, fmt.Errorf("response %x", body)
	}
	return int(number), value, nil
}

func (p *testee) stop(t *testing.T) {
	p.in.Close()
	if err := p.cmd.Wait(); err != nil {
		t.Errorf("testee: %v", err)
	}
}

func (c suiteCase) request() []byte {
	payload, format, category := 1, uint64(1), uint64(1)
	if c.asJSON {
		format = 2
	}
	if c.fromJSON {
		payload, category = 2, 2
	}
	if c.ignore {
		category = 3
	}
	return cat(length(payload, c.data), num(3, format), length(4, []byte(c.kind)), num(5, category))
}

// Response fields of conformance.proto.
const (
	parseError      = 1
	protobufPayload = 3
	jsonPayload     = 4
	skipped         = 5
	serializeError  = 6
)

// verdict returns why an answer is wrong, or "".
func (r *reference) verdict(t *testing.T, c suiteCase, number int, value []byte) string {
	if number == parseError && (c.judge == mustFail || c.judge == failOrSame) {
		return ""
	}
	if number == serializeError && c.judge == mustNotWrite {
		return ""
	}
	asked := protobufPayload
	if c.asJSON {
		asked = jsonPayload
	}
	if number != asked || c.judge == mustFail || c.judge == mustNotWrite {
		return fmt.Sprintf("answered field %d: %.60q", number, value)
	}
	if c.judge == noReference {
		return "answered a case that this runner cannot judge"
	}
	if c.asJSON {
		return r.judgeJSON(t, c, value)
	}
	if c.judge == sameSet {
		return r.judgeSet(t, c, value)
	}
	if c.judge == sameBytes {
		if !bytes.Equal(value, c.want) {
			return fmt.Sprintf("bytes %x, want %x", value, c.want)
		}
		return ""
	}
	got, want := r.message(t, c.kind), r.message(t, c.kind)
	if err := proto.Unmarshal(c.want, want); err != nil {
		t.Fatalf("%s: reference: %v", c.name, err)
	}
	if err := proto.Unmarshal(value, got); err != nil {
		return "unparseable output: " + err.Error()
	}
	if !proto.Equal(got, want) {
		return fmt.Sprintf("message %x, want %x", value, c.want)
	}
	return ""
}

func (c suiteCase) level() string {
	level, _, _ := strings.Cut(c.name, ".")
	return level
}

// setItem takes one MessageSet item, in the form that serializers write.
func setItem(data []byte) (id uint64, body []byte, ok bool) {
	id, n := protowire.ConsumeVarint(bytes.TrimPrefix(data, []byte{0x0b, 0x10}))
	if n < 0 || len(data) < n+3 {
		return 0, nil, false
	}
	body, size := protowire.ConsumeBytes(bytes.TrimPrefix(data[2+n:], []byte{0x1a}))
	return id, body, size > 0 && bytes.Equal(data, group(1, num(2, id), length(3, body)))
}

// judgeSet compares a message whose only content is a MessageSet with one item
// in field 500. Go rejects MessageSet types, so the item is taken apart here,
// and Go compares the messages of the extension.
func (r *reference) judgeSet(t *testing.T, c suiteCase, value []byte) string {
	id, want, ok := setItem(c.want)
	if !ok {
		t.Fatalf("%s: reference %x", c.name, c.want)
	}
	kind := map[uint64]string{4135312: "MessageSetCorrectExtension2", 123456789: "ExtensionWithOneof"}[id]
	number, _, n := protowire.ConsumeTag(value)
	if n < 0 || number != 500 {
		return fmt.Sprintf("message %x", value)
	}
	set, size := protowire.ConsumeBytes(value[n:])
	gotID, got, ok := setItem(set)
	if !ok || gotID != id || n+size != len(value) {
		return fmt.Sprintf("set %x, want %x", set, c.want)
	}
	left, right := r.message(t, c.kind+"."+kind), r.message(t, c.kind+"."+kind)
	if proto.Unmarshal(got, left) != nil || proto.Unmarshal(want, right) != nil || !proto.Equal(left, right) {
		return fmt.Sprintf("item %x, want %x", got, want)
	}
	return ""
}

// Pinned results: passed, then skipped by the reason given.
var (
	xshTally = tally{passed: map[string]int{"Recommended": 1590, "Required": 4697}, skipped: map[string]int{
		"no message type " + edition2026: 64,
		"no message type " + unstable:    4,
	}}
	pythonTally = tally{passed: map[string]int{"Recommended": 1462, "Required": 4647}, skipped: map[string]int{}}
)

func (o tally) requireCounts(t *testing.T, want tally, failed, total int) {
	t.Helper()
	if !maps.Equal(o.passed, want.passed) || len(o.failed) != failed || !maps.Equal(o.skipped, want.skipped) {
		t.Errorf("passed %v, %d failed, skipped %v; want %v, %d, %v", o.passed, len(o.failed), o.skipped, want.passed, failed, want.skipped)
	}
	sum := failed
	for _, counts := range []map[string]int{want.passed, want.skipped} {
		for _, n := range counts {
			sum += n
		}
	}
	if total != sum {
		t.Errorf("%d cases, want %d", total, sum)
	}
}

type tally struct {
	passed  map[string]int // by level
	skipped map[string]int
	failed  map[string]string
}

func (r *reference) runSuite(t *testing.T, p *testee, cases []suiteCase) tally {
	out := tally{passed: map[string]int{}, skipped: map[string]int{}, failed: map[string]string{}}
	for _, c := range cases {
		number, value, err := p.ask(c.request())
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if number == skipped {
			if c.judge == noReference {
				out.skipped[string(value)]++
			} else {
				out.failed[c.name] = "skipped: " + string(value)
			}
			continue
		}
		if problem := r.verdict(t, c, number, value); problem != "" {
			out.failed[c.name] = problem
		} else {
			out.passed[c.level()]++
		}
	}
	p.stop(t)
	return out
}

func (o tally) log(t *testing.T, who string, total int) {
	sum := 0
	for _, reason := range sorted(o.skipped) {
		t.Logf("%s skipped %d: %s", who, o.skipped[reason], reason)
		sum += o.skipped[reason]
	}
	t.Logf("%s: %d cases, passed %v, %d skipped, %d failed", who, total, o.passed, sum, len(o.failed))
}

// Extensions are unknown fields in xgrpc, so nothing tells that the first one is
// text, and the others have no JSON name.
var suiteFailures = map[string]bool{
	"Recommended.Editions.ProtobufInput.RejectInvalidUtf8.String.Extension": true,
	"Recommended.Editions_Proto2.JsonInput.FieldNameExtension.JsonOutput":   true,
	"Recommended.Proto2.JsonInput.FieldNameExtension.JsonOutput":            true,
}

// TestSuiteSchemas compares the edition 2023 schemas with Go protodesc.
func TestSuiteSchemas(t *testing.T) {
	r, _ := openSuite(t)
	r.compareSchemas(t)
}

// TestSuiteEditions exchanges seeded messages of edition 2023 types with Go in
// both directions.
func TestSuiteEditions(t *testing.T) {
	r, _ := openSuite(t)
	s := some{rand.New(rand.NewSource(seed + 3))}
	var fromGo, fromXSH []row
	var built []result
	for _, kind := range []string{editions2, editions3, edition2023} {
		for range 100 {
			fromGo = append(fromGo, row{kind, r.generated(t, s, kind)})
		}
		out := run(t, project(t), "xsh", "fixtures/typed.xsh", "generate", r.set, kind, fmt.Sprint(seed), "50")
		for _, item := range parseResults(t, out, 50) {
			fromXSH, built = append(fromXSH, row{kind, item.data}), append(built, item)
		}
	}
	read := r.xsh(t, fromGo)
	requireAccepted(t, append(read, built...))
	classes, _ := r.compare(t, append(fromGo, fromXSH...), append(read, built...))
	t.Logf("%d messages from Go and %d from XSH: %s", len(fromGo), len(fromXSH), summary(classes))
}

func TestSuiteXSH(t *testing.T) {
	r, cases := openSuite(t)
	cmd := exec.Command("xsh", "fixtures/conformance.xsh", r.set)
	cmd.Dir = project(t)
	cmd.Stderr = os.Stderr
	result := r.runSuite(t, start(t, cmd), cases)
	for _, name := range sorted(result.failed) {
		if suiteFailures[name] {
			t.Logf("expected failure %s: %s", name, result.failed[name])
		} else {
			t.Errorf("%s: %s", name, result.failed[name])
		}
	}
	for name := range suiteFailures {
		if _, failed := result.failed[name]; !failed {
			t.Errorf("%s is listed as a failure, but it passed", name)
		}
	}
	result.log(t, "xgrpc", len(cases))
	result.requireCounts(t, xshTally, len(suiteFailures), len(cases))
}

// TestSuitePython checks the copied cases and the judging. Upstream's testee
// must fail exactly the copied cases that upstream's failure list names, and
// pass the others.
func TestSuitePython(t *testing.T) {
	r, all := openSuite(t)
	var cases []suiteCase
	for _, c := range all {
		if c.judge != noReference {
			cases = append(cases, c)
		}
	}
	result := r.runSuite(t, start(t, r.pythonTestee(t)), cases)

	raw, err := os.ReadFile(filepath.Join(r.work, "source", "conformance", "failure_list_python.txt"))
	if err != nil {
		t.Fatal(err)
	}
	expected := map[string]bool{}
	for _, line := range strings.Split(string(raw), "\n") {
		name, _, _ := strings.Cut(line, "#")
		name = strings.TrimSpace(name)
		if name == "" {
			continue
		}
		pattern := regexp.MustCompile("^" + strings.ReplaceAll(regexp.QuoteMeta(name), `\*`, `[^.]*`) + "$")
		matched := false
		for _, c := range cases {
			if pattern.MatchString(c.name) {
				expected[c.name], matched = true, true
			}
		}
		if !matched {
			t.Errorf("no copied case matches %s of the failure list", name)
		}
	}
	for name := range expected {
		if _, failed := result.failed[name]; !failed {
			t.Errorf("%s passed, but upstream's list says that it fails", name)
		}
	}
	for name, problem := range result.failed {
		if !expected[name] {
			t.Errorf("%s failed, which upstream's list does not say: %s", name, problem)
		}
	}
	result.log(t, "upstream Python", len(cases))
	result.requireCounts(t, pythonTally, 181, len(cases))
}

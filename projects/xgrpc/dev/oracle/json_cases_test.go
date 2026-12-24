package oracle

import (
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/dynamicpb"
)

// The JSON cases are not copied by hand. cppCases reads them from the pinned
// binary_json_conformance_suite.cc: the calls of these functions, with their
// names, levels and texts, in the order of RunJsonTests. It fails on a call or
// an expression that it does not understand. Two loops, five calls with a
// message built in C++, and the validators, which are C++ lambdas, are written
// in Go below.
var caseFunctions = map[string]bool{
	"RunValidJsonTest":                       true,
	"RunValidJsonTestWithValidator":          true,
	"RunValidJsonTestWithExpectedJson":       true,
	"RunValidJsonTestWithProtobufInput":      true,
	"RunValidJsonIgnoreUnknownTest":          true,
	"RunValidJsonTestOrParseFailure":         true,
	"ExpectParseFailureForJson":              true,
	"ExpectParseFailureForJsonIgnoreUnknown": true,
	"ExpectSerializeFailureForJson":          true,
	"RunValidProtobufTest":                   true,
}

// A token is an identifier, a decoded string literal, or one other character.
type token struct {
	kind byte // 'a', 's' or 'c'
	text string
	line int
}

func cppTokens(t *testing.T, source string) (out []token) {
	line := 1
	add := func(kind byte, text string, size int) {
		out = append(out, token{kind, text, line})
		line += strings.Count(source[:size], "\n")
		source = source[size:]
	}
	isWord := func(c byte) bool {
		return c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
	}
	for source != "" {
		c := source[0]
		switch {
		case c == ' ' || c == '\n':
			if c == '\n' {
				line++
			}
			source = source[1:]
		case strings.HasPrefix(source, "//") || c == '#':
			end := strings.IndexByte(source, '\n')
			if strings.HasSuffix(source[:end], `\`) {
				t.Fatalf("line %d continues", line)
			}
			source = source[end:]
		case strings.HasPrefix(source, `R"`):
			open := strings.IndexByte(source, '(')
			mark := ")" + source[2:open] + `"`
			end := strings.Index(source, mark)
			add('s', source[open+1:end], end+len(mark))
		case c == '"':
			end := 1
			for source[end] != '"' {
				if source[end] == '\\' {
					end++
				}
				end++
			}
			add('s', unescape(t, source[1:end]), end+1)
		case c == '\'':
			end := strings.IndexByte(source[2:], '\'') + 3
			add('c', source[:end], end)
		case isWord(c):
			end := 1
			for end < len(source) && isWord(source[end]) {
				end++
			}
			add('a', source[:end], end)
		default:
			add('c', source[:1], 1)
		}
	}
	return out
}

// unescape decodes the inside of a C++ string literal.
func unescape(t *testing.T, source string) string {
	const simple, values = `abfnrtv"'\?`, "\a\b\f\n\r\t\v\"'\\?"
	digits := func(base, most int) byte {
		end := 0
		for end < most && end < len(source) && strings.Contains("0123456789abcdef"[:base], strings.ToLower(source[end:end+1])) {
			end++
		}
		n, err := strconv.ParseUint(source[:end], base, 8)
		if err != nil {
			t.Fatal(err)
		}
		source = source[end:]
		return byte(n)
	}
	var out []byte
	for source != "" {
		c := source[0]
		source = source[1:]
		if c != '\\' {
			out = append(out, c)
			continue
		}
		c = source[0]
		if c >= '0' && c <= '7' {
			out = append(out, digits(8, 3))
			continue
		}
		source = source[1:]
		if c == 'x' {
			out = append(out, digits(16, len(source)))
		} else if i := strings.IndexByte(simple, c); i >= 0 {
			out = append(out, values[i])
		} else {
			t.Fatalf("unknown escape %c", c)
		}
	}
	return string(out)
}

// closing gives the index of the bracket that closes the one at start.
func closing(tokens []token, start int) int {
	depth := 0
	for i := start; ; i++ {
		if tokens[i].kind != 'c' {
			continue
		}
		switch tokens[i].text {
		case "(", "{", "[":
			depth++
		case ")", "}", "]":
			depth--
		}
		if depth == 0 {
			return i
		}
	}
}

func arguments(tokens []token) (out [][]token) {
	start := 0
	for i := 0; i < len(tokens); i++ {
		if tokens[i].kind != 'c' {
			continue
		}
		switch tokens[i].text {
		case "(", "{", "[":
			i = closing(tokens, i)
		case ",":
			out, start = append(out, tokens[start:i]), i+1
		}
	}
	return append(out, tokens[start:])
}

type cppReader struct {
	t       *testing.T
	bodies  map[string][]token // function bodies by name
	calls   int
	byHand  map[string]int
	typeURL string
}

func newCppReader(t *testing.T, path string) *cppReader {
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	tokens := cppTokens(t, string(raw))
	c := &cppReader{t: t, bodies: map[string][]token{}, byHand: map[string]int{}}
	for i := 0; i+3 < len(tokens); i++ {
		if tokens[i].text == ":" && tokens[i+1].text == ":" && strings.HasPrefix(tokens[i+2].text, "Run") && tokens[i+3].text == "(" {
			if end := closing(tokens, i+3); tokens[end+1].text == "{" {
				c.bodies[tokens[i+2].text] = tokens[end+2 : closing(tokens, end+1)]
			}
		}
	}
	return c
}

// text gives the value of a string expression.
func (c *cppReader) text(tokens []token) string {
	if len(tokens) == 0 {
		c.t.Fatal("empty expression")
	}
	head := tokens[0]
	if head.kind == 's' {
		if len(tokens) == 1 {
			return head.text
		}
		return head.text + c.text(tokens[1:])
	}
	var names []string
	open := 0
	for ; open < len(tokens) && tokens[open].text != "("; open++ {
		names = append(names, tokens[open].text)
	}
	name := strings.Join(names, "")
	if name == "type_url" {
		return c.typeURL
	}
	if open == len(tokens) || closing(tokens, open) != len(tokens)-1 {
		c.t.Fatalf("line %d: unknown expression %s", head.line, name)
	}
	args := arguments(tokens[open+1 : len(tokens)-1])
	switch name {
	case "GetTypeUrl":
		return c.typeURL
	case "absl::StrCat":
		out := ""
		for _, arg := range args {
			out += c.text(arg)
		}
		return out
	case "absl::Substitute":
		if len(args) != 2 {
			c.t.Fatalf("line %d: %d arguments", head.line, len(args))
		}
		return strings.ReplaceAll(c.text(args[0]), "$0", c.text(args[1]))
	case "std::string":
		return strings.Repeat(args[1][0].text[1:2], c.count(args[0]))
	case "str_repeat":
		return strings.Repeat(c.text(args[0]), c.count(args[1]))
	}
	c.t.Fatalf("line %d: unknown function %s", head.line, name)
	return ""
}

func (c *cppReader) count(tokens []token) int {
	n, err := strconv.Atoi(tokens[0].text)
	if err != nil || len(tokens) != 1 {
		c.t.Fatalf("line %d: not a count", tokens[0].line)
	}
	return n
}

// walk runs one function body. Loops, and blocks other than the condition on
// proto3, are left to loop.
func (c *cppReader) walk(s *suite, body []token) {
	for i := 0; i < len(body); i++ {
		word := body[i].text
		switch {
		case word == "[" && body[i+1].text == "]" && body[i+2].text == "(":
			// A validator with a name.
			i = closing(body, closing(body, i+2)+1)
		case body[i].kind != 'a':
		case word == "if":
			end := closing(body, i+1)
			test := ""
			for _, item := range body[i+2 : end] {
				test += item.text
			}
			if test != "run_proto3_tests_" || body[end+1].text != "{" {
				c.t.Fatalf("line %d: unknown condition %s", body[i].line, test)
			}
			last := closing(body, end+1)
			if s.proto3() {
				c.walk(s, body[end+2:last])
			}
			if last+1 < len(body) && body[last+1].text == "else" {
				otherwise := closing(body, last+2)
				if !s.proto3() {
					c.walk(s, body[last+3:otherwise])
				}
				last = otherwise
			}
			i = last
		case word == "for":
			i = closing(body, closing(body, i+1)+1)
			c.byHand["loop"]++
		case strings.HasPrefix(word, "RunJsonTestsFor"):
			inner, ok := c.bodies[word]
			if !ok {
				c.t.Fatalf("no function %s", word)
			}
			c.walk(s, inner)
			switch word {
			case "RunJsonTestsForUnknownEnumStringValues":
				s.unknownEnumNames()
			case "RunJsonTestsForOutOfRangeEnumValues":
				s.outOfRangeEnums()
			}
		case caseFunctions[word]:
			open := i + 1
			for body[open].text != "(" {
				open++
			}
			end := closing(body, open)
			c.call(s, word, arguments(body[open+1:end]))
			c.calls++
			i = end
		case strings.HasPrefix(word, "Run") || strings.HasPrefix(word, "Expect"):
			c.t.Fatalf("line %d: unknown call %s", body[i].line, word)
		}
	}
}

func (c *cppReader) call(s *suite, function string, args [][]token) {
	name := c.text(args[0])
	level := map[string]string{"REQUIRED": "Required", "RECOMMENDED": "Recommended"}[args[1][0].text]
	if level == "" {
		c.t.Fatalf("%s has no level", name)
	}
	switch function {
	case "RunValidJsonTestWithProtobufInput":
		c.byHand[name]++
		s.builtMessage(level, name)
		return
	case "RunValidProtobufTest":
		// The Protobuf cases are copied in suite_test.go.
		c.byHand[name]++
		return
	case "ExpectSerializeFailureForJson":
		data := s.parsed(c.text(args[2]))
		s.json(level, "ProtobufInput."+name+".JsonOutput", suiteCase{data: data, asJSON: true, judge: mustNotWrite})
		return
	}
	var input string
	if name == "FieldNameExtension" {
		input = fmt.Sprintf(`{"[%s]": 1}`, s.extension())
	} else {
		input = c.text(args[2])
	}
	base := suiteCase{data: []byte(input), fromJSON: true}
	add := func(suffix string, judge judgement, asJSON bool) *suiteCase {
		item := base
		item.judge, item.asJSON = judge, asJSON
		return s.json(level, "JsonInput."+name+suffix, item)
	}
	if s.md == nil {
		// Upstream runs these on a type that Go cannot load.
		add(".JsonOutput", noReference, true)
		if function == "RunValidJsonTest" {
			add(".ProtobufOutput", noReference, false)
		}
		return
	}
	switch function {
	case "RunValidJsonTest":
		base.want = s.parsed(c.text(args[3]))
		add(".ProtobufOutput", sameMessage, false)
		add(".JsonOutput", sameMessage, true)
	case "RunValidJsonIgnoreUnknownTest":
		base.want, base.ignore = s.parsed(c.text(args[3])), true
		add(".ProtobufOutput", sameMessage, false)
	case "RunValidJsonTestOrParseFailure":
		base.want = s.parsed(c.text(args[3]))
		add("", failOrSame, false)
	case "ExpectParseFailureForJson":
		add("", mustFail, true)
	case "ExpectParseFailureForJsonIgnoreUnknown":
		base.ignore = true
		add("", mustFail, true)
	case "RunValidJsonTestWithValidator":
		add(".JsonOutput", validated, true).valid = s.validator(name)
	default:
		c.t.Fatalf("%s: %s is not known for this type", name, function)
	}
}

// json adds a case whose name has the input format in it.
func (s *suite) json(level, name string, c suiteCase) *suiteCase {
	c.name, c.kind = level+"."+s.id+"."+name, s.kind
	s.cases = append(s.cases, c)
	return &s.cases[len(s.cases)-1]
}

// extension names the extension with the lowest number, extensions[0] of
// RunJsonTestsForStoresDefaultPrimitive.
func (s *suite) extension() string {
	var first protoreflect.ExtensionDescriptor
	s.r.files.RangeFiles(func(file protoreflect.FileDescriptor) bool {
		for i := 0; i < file.Extensions().Len(); i++ {
			x := file.Extensions().Get(i)
			if x.ContainingMessage().FullName() == s.md.FullName() && (first == nil || x.Number() < first.Number()) {
				first = x
			}
		}
		return true
	})
	if first == nil || first.Kind() != protoreflect.Int32Kind || first.IsList() {
		s.t.Fatalf("%s has no int32 extension", s.kind)
	}
	return string(first.FullName())
}

// unknownEnumNames is the loop of RunJsonTestsForUnknownEnumStringValues.
func (s *suite) unknownEnumNames() {
	for _, c := range [][2]string{
		{"InOptionalField", `{"optional_nested_enum": "UNKNOWN_ENUM_VALUE"}`},
		{"InRepeatedField", `{"repeated_nested_enum": ["UNKNOWN_ENUM_VALUE"]}`},
		{"InMapValue", `{"map_string_nested_enum": {"key": "UNKNOWN_ENUM_VALUE"}}`},
	} {
		data := []byte(c[1])
		s.json("Recommended", "JsonInput.RejectUnknownEnumStringValue"+c[0], suiteCase{data: data, fromJSON: true, asJSON: true, judge: mustFail})
		s.json("Recommended", "JsonInput.IgnoreUnknownEnumStringValue"+c[0]+".ProtobufOutput",
			suiteCase{data: data, fromJSON: true, ignore: true, judge: sameMessage})
	}
}

// outOfRangeEnums is the loop of RunJsonTestsForOutOfRangeEnumValues.
func (s *suite) outOfRangeEnums() {
	for _, field := range [][2]string{
		{"EnumField", `{"optionalNestedEnum": $0}`},
		{"EnumRepeatedField", `{"repeatedNestedEnum": [$0]}`},
		{"EnumMapField", `{"mapStringNestedEnum": {"key": $0}}`},
	} {
		for _, bound := range [][2]string{{"TooLarge", "2147483648"}, {"TooSmall", "-2147483649"}} {
			c := suiteCase{data: []byte(strings.Replace(field[1], "$0", bound[1], 1)), fromJSON: true, asJSON: true, judge: mustFail}
			s.json("Required", "JsonInput."+field[0]+bound[0], c)
			c.ignore = true
			s.json("Required", "JsonInput."+field[0]+bound[0]+"IgnoreUnknown", c)
		}
	}
}

// builtMessage has the cases of RunValidJsonTestWithProtobufInput.
func (s *suite) builtMessage(level, name string) {
	number := func(field string) int { return int(s.md.Fields().ByName(protoreflect.Name(field)).Number()) }
	c := suiteCase{asJSON: true, judge: sameMessage}
	switch name {
	case "FloatFieldNormalizeQuietNan":
		c.data = cat(tag(number("optional_float"), 5), u32(0x7FA12345))
	case "FloatFieldNormalizeSignalingNan":
		c.data = cat(tag(number("optional_float"), 5), u32(0xFFB54321))
	case "DoubleFieldNormalizeQuietNan":
		c.data = cat(tag(number("optional_double"), 1), u64(0x7FFA123456789ABC))
	case "DoubleFieldNormalizeSignalingNan":
		c.data = cat(tag(number("optional_double"), 1), u64(0xFFFBCBA987654321))
	case "DoubleRepeatedFieldNanAndInfinityValidator":
		c.data = s.parsed("repeated_double: [0, inf, -inf, nan, 1]")
		c.judge, c.valid = validated, s.validator(name)
	default:
		s.t.Fatalf("unknown message %s", name)
	}
	c.want = c.data
	s.json(level, "ProtobufInput."+name+".JsonOutput", c)
}

type object = map[string]any

func has(names ...string) func(object) bool {
	return func(v object) bool {
		for _, name := range names {
			if _, ok := v[name]; !ok {
				return false
			}
		}
		return true
	}
}

func is(name, want string) func(object) bool {
	return func(v object) bool { return v[name] == want }
}

// Numbers are json.Number, so the text "1" is not equal to the number 1.
var validators = map[string]func(object) bool{
	"FieldNameInLowerCamelCase":               has("fieldname1", "fieldName2", "FieldName3", "fieldName4"),
	"FieldNameWithNumbersValidator":           has("field0name5", "field0Name6"),
	"FieldNameWithMixedCasesValidator":        has("fieldName7", "FieldName8", "fieldName9", "FieldName10", "FIELDNAME11", "FIELDName12"),
	"FieldNameWithDoubleUnderscoresValidator": has("FieldName13", "FieldName14", "fieldName15", "fieldName16", "fieldName17", "FieldName18"),
	"StoresDefaultPrimitive":                  has("FieldName13"),
	"SkipsDefaultPrimitive":                   func(v object) bool { return !has("FieldName13")(v) },
	"Int64FieldBeString":                      is("optionalInt64", "1"),
	"Uint64FieldBeString":                     is("optionalUint64", "1"),
	"FloatFieldNanValidator":                  is("optionalFloat", "NaN"),
	"FloatFieldInfinityValidator":             is("optionalFloat", "Infinity"),
	"FloatFieldNegativeInfinityValidator":     is("optionalFloat", "-Infinity"),
	"DoubleFieldNanValidator":                 is("optionalDouble", "NaN"),
	"DoubleFieldInfinityValidator":            is("optionalDouble", "Infinity"),
	"DoubleFieldNegativeInfinityValidator":    is("optionalDouble", "-Infinity"),
	"EnumFieldUnknownValue":                   func(v object) bool { return v["optionalNestedEnum"] == json.Number("123") },
	"DurationHasZeroFractionalDigit":          is("optionalDuration", "1s"),
	"DurationHas3FractionalDigits":            is("optionalDuration", "1.010s"),
	"DurationHas6FractionalDigits":            is("optionalDuration", "1.000010s"),
	"DurationHas9FractionalDigits":            is("optionalDuration", "1.000000010s"),
	"TimestampZeroNormalized":                 is("optionalTimestamp", "1970-01-01T00:00:00Z"),
	"TimestampHasZeroFractionalDigit":         is("optionalTimestamp", "1970-01-01T00:00:00Z"),
	"TimestampHas3FractionalDigits":           is("optionalTimestamp", "1970-01-01T00:00:00.010Z"),
	"TimestampHas6FractionalDigits":           is("optionalTimestamp", "1970-01-01T00:00:00.000010Z"),
	"TimestampHas9FractionalDigits":           is("optionalTimestamp", "1970-01-01T00:00:00.000000010Z"),
	"NullValueInOtherOneofOldFormat":          func(v object) bool { return has("oneofNullValue")(v) && v["oneofNullValue"] == nil },
	"NullValueInOtherOneofNewFormat":          func(v object) bool { return has("oneofNullValue")(v) && v["oneofNullValue"] == nil },
	"NullValueInNormalMessage":                func(v object) bool { return len(v) == 0 },
	"DoubleRepeatedFieldNanAndInfinityValidator": func(v object) bool {
		items, _ := v["repeatedDouble"].([]any)
		if len(items) != 5 {
			return false
		}
		for i, want := range map[int]float64{0: 0, 4: 1} {
			n, ok := items[i].(json.Number)
			if f, err := n.Float64(); !ok || err != nil || f != want {
				return false
			}
		}
		return items[1] == "Infinity" && items[2] == "-Infinity" && items[3] == "NaN"
	},
}

func (s *suite) validator(name string) func(object) bool {
	if name == "FieldNameExtension" {
		return has("[" + s.extension() + "]")
	}
	found, ok := validators[name]
	if !ok {
		s.t.Fatalf("no validator %s", name)
	}
	s.used[name] = true
	return found
}

// strictJSON is ParseStrictJson: one document, without duplicate names. The
// jsoncpp of upstream compares each validated text as this does.
func strictJSON(text []byte) (object, error) {
	decoder := json.NewDecoder(strings.NewReader(string(text)))
	var check func() error
	check = func() error {
		next, err := decoder.Token()
		if err != nil {
			return err
		}
		seen := map[string]bool{}
		for next == json.Delim('{') || next == json.Delim('[') {
			if !decoder.More() {
				_, err := decoder.Token()
				return err
			}
			if next == json.Delim('{') {
				key, err := decoder.Token()
				if err != nil {
					return err
				}
				if seen[key.(string)] {
					return fmt.Errorf("duplicate name %s", key)
				}
				seen[key.(string)] = true
			}
			if err := check(); err != nil {
				return err
			}
		}
		return nil
	}
	if err := check(); err != nil {
		return nil, err
	}
	// Unmarshal refuses anything after the document.
	if !json.Valid(text) {
		return nil, fmt.Errorf("not one document")
	}
	var out object
	decoder = json.NewDecoder(strings.NewReader(string(text)))
	decoder.UseNumber()
	return out, decoder.Decode(&out)
}

// judgeJSON returns why a JSON answer is wrong, or "". Upstream parses the
// answer with the C++ JsonStringToMessage and compares two messages, or parses
// it with jsoncpp and runs a validator. Here protojson and encoding/json do so.
func (r *reference) judgeJSON(t *testing.T, c suiteCase, value []byte) string {
	if c.judge == validated {
		found, err := strictJSON(value)
		if err != nil {
			return "not strict JSON: " + err.Error()
		}
		if !c.valid(found) {
			return fmt.Sprintf("JSON payload validation failed: %s", value)
		}
		return ""
	}
	got, want := r.message(t, c.kind), r.message(t, c.kind)
	if err := proto.Unmarshal(c.want, want); err != nil {
		t.Fatalf("%s: reference: %v", c.name, err)
	}
	if err := (protojson.UnmarshalOptions{Resolver: dynamicpb.NewTypes(r.files)}).Unmarshal(value, got); err != nil {
		return "unparseable output: " + err.Error()
	}
	if !proto.Equal(got, want) {
		return fmt.Sprintf("JSON %s, want %s", value, prototext.MarshalOptions{EmitUnknown: true}.Format(want))
	}
	return ""
}

// jsonCases adds the cases of RunJsonTests, and those with JSON input of
// RunEdition2026Tests.
func (r *reference) jsonCases(t *testing.T) (out []suiteCase) {
	c := newCppReader(t, filepath.Join(r.work, "source", "conformance", "binary_json_conformance_suite.cc"))
	used := map[string]bool{}
	for _, item := range [][2]string{{allTypes3, "Proto3"}, {allTypes2, "Proto2"}, {editions3, "Editions_Proto3"}, {editions2, "Editions_Proto2"}} {
		s := &suite{t: t, r: r, kind: item[0], id: item[1], md: r.message(t, item[0]).Descriptor(), used: used}
		c.typeURL = "type.googleapis.com/" + s.kind
		c.walk(s, c.bodies["RunJsonTests"])
		out = append(out, s.cases...)
	}
	if len(used) != len(validators) {
		t.Errorf("%d of %d validators are used", len(used), len(validators))
	}
	later := &suite{t: t, r: r, kind: edition2026, id: "Edition2026", used: used}
	c.walk(later, c.bodies["RunEdition2026Tests"])
	out = append(out, later.cases...)
	t.Logf("%d calls read from upstream's C++, by hand: %v", c.calls, c.byHand)
	want := map[string]int{"loop": 8, "FloatFieldNormalizeQuietNan": 4, "FloatFieldNormalizeSignalingNan": 4,
		"DoubleFieldNormalizeQuietNan": 4, "DoubleFieldNormalizeSignalingNan": 4,
		"DoubleRepeatedFieldNanAndInfinityValidator": 4, "ValidInt32": 1, "ValidEnumEmptyJsonOption": 1}
	if !maps.Equal(c.byHand, want) {
		t.Errorf("by hand %v, want %v", c.byHand, want)
	}
	return out
}

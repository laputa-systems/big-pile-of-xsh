package oracle

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protodesc"
	"google.golang.org/protobuf/types/descriptorpb"
)

// schemaCase is a descriptor set, as text, and who accepts it.
type schemaCase struct {
	name           string
	goOK, protocOK bool
	xshOK          bool
	set            string
}

var schemaCases = []schemaCase{
	{"presence of a message", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" options{features{field_presence:IMPLICIT}} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"enum type of a message", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" options{features{enum_type:CLOSED}} field{name:"a" number:1 type:TYPE_ENUM label:LABEL_OPTIONAL type_name:".M.E"} enum_type{name:"E" value{name:"A" number:0} value{name:"B" number:1} } } }`},
	{"message encoding of a message", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" options{features{message_encoding:DELIMITED}} field{name:"a" number:1 type:TYPE_MESSAGE label:LABEL_OPTIONAL type_name:".M"} } }`},
	{"repeated encoding of a message", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" options{features{repeated_field_encoding:EXPANDED}} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_REPEATED } } }`},
	{"presence of a oneof", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" oneof_decl{name:"o" options{features{field_presence:IMPLICIT}} } field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL oneof_index:0} } }`},
	{"implicit field with a closed enum", false, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 options{features{field_presence:IMPLICIT}} enum_type{name:"E" value{name:"A" number:0} value{name:"B" number:1} options{features{enum_type:CLOSED}} } message_type{name:"M" field{name:"a" number:1 type:TYPE_ENUM label:LABEL_OPTIONAL type_name:".E"} } }`},
	{"proto3 field with a closed enum", false, false, false, `file{name:"g.proto" syntax:"proto2" enum_type{name:"E" value{name:"A" number:0} value{name:"B" number:1} } } file{name:"f.proto" syntax:"proto3" dependency:"g.proto" message_type{name:"M" field{name:"a" number:1 type:TYPE_ENUM label:LABEL_OPTIONAL type_name:".E"} } }`},
	{"required repeated field", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_REPEATED options{features{field_presence:LEGACY_REQUIRED}} } } }`},
	{"required field in a oneof", false, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" oneof_decl{name:"o"} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL oneof_index:0 options{features{field_presence:LEGACY_REQUIRED}} } } }`},
	{"required field", true, true, true, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL options{features{field_presence:LEGACY_REQUIRED}} } } }`},
	{"implicit message field", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_MESSAGE label:LABEL_OPTIONAL type_name:".M" options{features{field_presence:IMPLICIT}} } } }`},
	{"implicit field in a oneof", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" oneof_decl{name:"o"} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL oneof_index:0 options{features{field_presence:IMPLICIT}} } } }`},
	{"packed strings", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_STRING label:LABEL_REPEATED options{features{repeated_field_encoding:PACKED}} } } }`},
	{"packed singular field", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL options{features{repeated_field_encoding:PACKED}} } } }`},
	{"group in an edition", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_GROUP label:LABEL_OPTIONAL type_name:".M"} } }`},
	{"delimited number", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL options{features{message_encoding:DELIMITED}} } } }`},
	{"feature value zero", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL options{features{field_presence:FIELD_PRESENCE_UNKNOWN}} } } }`},
	{"unchecked UTF-8", true, true, true, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_STRING label:LABEL_OPTIONAL options{features{utf8_validation:NONE}} } } }`},
	{"proto3_optional in an edition", false, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL proto3_optional:true} } }`},
	{"packed option in an edition", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_REPEATED options{packed:false}} } }`},
	{"required label in an edition", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_REQUIRED } } }`},
	{"file name twice", false, true, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } } file{name:"f.proto" syntax:"proto3" message_type{name:"N" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"missing import", false, false, false, `file{name:"f.proto" syntax:"proto3" dependency:"zz.proto" message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"name with a hyphen", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M-1" field{name:"a b" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"name with a dot", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M.N" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"package and message share a name", false, false, false, `file{name:"g.proto" syntax:"proto3" message_type{name:"x" } } file{name:"f.proto" syntax:"proto3" package:"x" message_type{name:"M" } }`},
	{"extension and message share a name", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:10 end:20}} extension{name:"M" number:10 type:TYPE_INT32 label:LABEL_OPTIONAL extendee:".M"}}`},
	{"package with an empty part", false, false, false, `file{name:"f.proto" syntax:"proto3" package:"a..b" message_type{name:"M" } }`},
	{"import of a later file", true, true, true, `file{name:"f.proto" syntax:"proto3" dependency:"g.proto" message_type{name:"M" field{name:"a" number:1 type:TYPE_MESSAGE label:LABEL_OPTIONAL type_name:".G"} } } file{name:"g.proto" syntax:"proto3" message_type{name:"G" } }`},
	{"proto3_optional in proto2", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" oneof_decl{name:"_a"} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL proto3_optional:true oneof_index:0} } }`},
	{"map", true, true, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} } }`},
	{"map entry with other field names", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"k" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } field{name:"v" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} } }`},
	{"two maps with one entry type", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} field{name:"y" number:2 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} } }`},
	{"map entry with a required key", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_REQUIRED } field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} } }`},
	{"map entry with a oneof", false, true, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} oneof_decl{name:"o"} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL oneof_index:0} field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL oneof_index:0} } field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"} } }`},
	{"field in an extension range", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:1 end:5} field{name:"a" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"type name of a number", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL type_name:".Nope"} } }`},
	{"overlapping reserved ranges", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" reserved_range{start:1 end:5} reserved_range{start:4 end:6}}}`},
	{"reserved and extension ranges overlap", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" reserved_range{start:1 end:5} extension_range{start:4 end:6}}}`},
	{"empty extension range", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:4 end:4}}}`},
	{"extension range above the last number", false, false, false, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:4 end:536870913}}}`},
	{"extension range up to the last number", true, true, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:4 end:536870912}}}`},
	{"adjacent ranges and fields", true, true, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" extension_range{start:4 end:6} reserved_range{start:2 end:4} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL} field{name:"b" number:6 type:TYPE_INT32 label:LABEL_OPTIONAL}}}`},
	{"extension range in proto3", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" extension_range{start:4 end:6}}}`},
	{"presence of an enum", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 enum_type{name:"E" value{name:"A" number:0} options{ features{field_presence:IMPLICIT}}}}`},
	{"enum type of a field", true, false, false, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL options{features{enum_type:CLOSED}}}}}`},
	{"JSON format of a message", true, true, true, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" options{features{json_format:LEGACY_BEST_EFFORT}}}}`},
	{"map field with entry in another message", false, false, false, `file{name:"f.proto" syntax:"proto3" message_type{name:"N" nested_type{name:"XEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL} field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL}}} message_type{name:"M" field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".N.XEntry"}}}`},
	{"map of a field with underscores", true, true, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"FooBar1xAEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL} field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL}} field{name:"_foo__bar_1x_A" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.FooBar1xAEntry"}}}`},
	// Not checked by xgrpc.schema, see PARITY.md.
	{"type of a file that is not imported", false, false, true, `file{name:"g.proto" syntax:"proto3" message_type{name:"G" } } file{name:"f.proto" syntax:"proto3" message_type{name:"M" field{name:"a" number:1 type:TYPE_MESSAGE label:LABEL_OPTIONAL type_name:".G"} } }`},
	{"MessageSet with a field", false, false, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" options{message_set_wire_format:true} field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"two fields with one JSON name", true, false, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" field{name:"a_b" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL } field{name:"aB" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL } } }`},
	{"unused map entry without a key", true, false, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"q" number:7 type:TYPE_INT32 label:LABEL_OPTIONAL } } } }`},
	{"proto3_optional without a oneof", true, false, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL proto3_optional:true} } }`},
	{"files that import each other", false, false, true, `file{name:"f.proto" syntax:"proto3" dependency:"g.proto"} file{name:"g.proto" syntax:"proto3" dependency:"f.proto"}`},
	{"import twice", false, false, true, `file{name:"g.proto" syntax:"proto3"} file{name:"f.proto" syntax:"proto3" dependency:"g.proto" dependency:"g.proto"}`},
	{"allow_alias without an alias", false, true, true, `file{name:"f.proto" syntax:"proto2" enum_type{name:"E" value{name:"A" number:0} options{allow_alias:true}}}`},
	{"enum value without a number", false, true, true, `file{name:"f.proto" syntax:"proto2" enum_type{name:"E" value{name:"A"}}}`},
	{"enum values that differ by the enum's name", false, false, true, `file{name:"f.proto" syntax:"proto3" enum_type{name:"Foo" value{name:"FOO_A" number:0} value{name:"A" number:1}}}`},
	{"reserved enum number", false, false, true, `file{name:"f.proto" syntax:"proto2" enum_type{name:"E" value{name:"A" number:0} reserved_range{start:0 end:1}}}`},
	{"extension outside the ranges", false, false, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" } extension{name:"x" number:10 type:TYPE_INT32 label:LABEL_OPTIONAL extendee:".M"}}`},
	{"group with another name", false, true, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"G"} message_type{name:"M" field{name:"a" number:1 type:TYPE_GROUP label:LABEL_OPTIONAL type_name:".G"}}}`},
	{"default that is not a number", false, false, true, `file{name:"f.proto" syntax:"proto2" message_type{name:"M" field{name:"a" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL default_value:"x"}}}`},
	{"feature of a service", true, false, true, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 service{name:"S" options{ features{field_presence:IMPLICIT}}}}`},
	{"message encoding of a map field", true, false, true, `file{name:"f.proto" syntax:"editions" edition:EDITION_2023 message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL} field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL}} field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry" options{features{message_encoding:DELIMITED}}}}}`},
	{"map entry with a nested message", false, false, true, `file{name:"f.proto" syntax:"proto3" message_type{name:"M" nested_type{name:"XEntry" options{map_entry:true} nested_type{name:"Q"} field{name:"key" number:1 type:TYPE_INT32 label:LABEL_OPTIONAL} field{name:"value" number:2 type:TYPE_INT32 label:LABEL_OPTIONAL}} field{name:"x" number:1 type:TYPE_MESSAGE label:LABEL_REPEATED type_name:".M.XEntry"}}}`},
}

// TestTypedSchemaVerdicts compares the verdicts of Go protodesc, of protoc,
// which reads a set through its C++ descriptor pool, and of xgrpc.schema.
func TestTypedSchemaVerdicts(t *testing.T) {
	r := open(t)
	dir := t.TempDir()
	args := []string{"fixtures/typed.xsh", "load"}
	var goErrors, protocErrors []string
	for i, c := range schemaCases {
		set := &descriptorpb.FileDescriptorSet{}
		if err := (prototext.UnmarshalOptions{AllowPartial: true}).Unmarshal([]byte(c.set), set); err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		raw, err := proto.MarshalOptions{AllowPartial: true}.Marshal(set)
		if err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(dir, string(rune('a'+i/26))+string(rune('a'+i%26)))
		if err := os.WriteFile(path, raw, 0o600); err != nil {
			t.Fatal(err)
		}
		args = append(args, path)

		text := ""
		if _, err := protodesc.NewFiles(set); err != nil {
			text = err.Error()
		}
		goErrors = append(goErrors, text)
		text = ""
		out, err := exec.Command(filepath.Join(r.work, "bin", "protoc"), "--descriptor_set_in="+path, "--descriptor_set_out="+os.DevNull, "f.proto").CombinedOutput()
		if _, exited := err.(*exec.ExitError); exited {
			text = "refused: " + string(out)
		} else if err != nil {
			t.Fatal(err)
		}
		protocErrors = append(protocErrors, text)
	}
	lines := strings.Split(strings.TrimSpace(string(run(t, project(t), "xsh", args...))), "\n")
	if len(lines) != len(schemaCases) {
		t.Fatalf("%d answers for %d sets", len(lines), len(schemaCases))
	}
	refused, unchecked := 0, 0
	for i, c := range schemaCases {
		goOK, protocOK, xshOK := goErrors[i] == "", protocErrors[i] == "", lines[i] == "ok"
		if goOK != c.goOK || protocOK != c.protocOK || xshOK != c.xshOK {
			t.Errorf("%s: go %q, protoc %q, xsh %s", c.name, goErrors[i], protocErrors[i], lines[i])
		}
		if !xshOK && goOK && protocOK {
			t.Errorf("%s: only xgrpc refuses it", c.name)
		}
		if !xshOK {
			refused++
		} else if !goOK || !protocOK {
			unchecked++
		}
	}
	t.Logf("%d sets, %d refused and %d accepted that Go or protoc refuses", len(lines), refused, unchecked)
}

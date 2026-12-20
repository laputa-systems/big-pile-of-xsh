package oracle

import (
	"encoding/hex"
	"testing"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/descriptorpb"
)

const descriptorGolden = "0a1764657363726970746f725f676f6c64656e2e70726f746f" +
	"120d6f7261636c652e676f6c64656e" +
	"22460a054f75746572120a0a026964180120012805120c0a047461677318022003280912230a056368696c6418032001280b32142e6f7261636c652e676f6c64656e2e4368696c64" +
	"22130a054368696c64120a0a026f6b180120012808" +
	"620670726f746f33"

const descriptorProto2Golden = "0a0c6c65676163792e70726f746f" +
	"22170a064c6567616379120d0a0576616c7565180720022812" +
	"620670726f746f32"

const descriptorDefaultGolden = "0a0d64656661756c742e70726f746f"

func TestDescriptorGoldens(t *testing.T) {
	field := func(name string, number int32, label descriptorpb.FieldDescriptorProto_Label, typ descriptorpb.FieldDescriptorProto_Type, typeName string) *descriptorpb.FieldDescriptorProto {
		f := &descriptorpb.FieldDescriptorProto{
			Name:   proto.String(name),
			Number: proto.Int32(number),
			Label:  label.Enum(),
			Type:   typ.Enum(),
		}
		if typeName != "" {
			f.TypeName = proto.String(typeName)
		}
		return f
	}
	cases := []struct {
		name  string
		file  *descriptorpb.FileDescriptorProto
		golden string
	}{
		{
			name:   "proto3_messages_and_fields",
			golden: descriptorGolden,
			file: &descriptorpb.FileDescriptorProto{
				Name:    proto.String("descriptor_golden.proto"),
				Package: proto.String("oracle.golden"),
				Syntax:  proto.String("proto3"),
				MessageType: []*descriptorpb.DescriptorProto{
					{
						Name: proto.String("Outer"),
						Field: []*descriptorpb.FieldDescriptorProto{
							field("id", 1, descriptorpb.FieldDescriptorProto_LABEL_OPTIONAL, descriptorpb.FieldDescriptorProto_TYPE_INT32, ""),
							field("tags", 2, descriptorpb.FieldDescriptorProto_LABEL_REPEATED, descriptorpb.FieldDescriptorProto_TYPE_STRING, ""),
							field("child", 3, descriptorpb.FieldDescriptorProto_LABEL_OPTIONAL, descriptorpb.FieldDescriptorProto_TYPE_MESSAGE, ".oracle.golden.Child"),
						},
					},
					{
						Name: proto.String("Child"),
						Field: []*descriptorpb.FieldDescriptorProto{
							field("ok", 1, descriptorpb.FieldDescriptorProto_LABEL_OPTIONAL, descriptorpb.FieldDescriptorProto_TYPE_BOOL, ""),
						},
					},
				},
			},
		},
		{
			name:   "proto2_required_and_absent_package",
			golden: descriptorProto2Golden,
			file: &descriptorpb.FileDescriptorProto{
				Name:   proto.String("legacy.proto"),
				Syntax: proto.String("proto2"),
				MessageType: []*descriptorpb.DescriptorProto{
					{
						Name: proto.String("Legacy"),
						Field: []*descriptorpb.FieldDescriptorProto{
							field("value", 7, descriptorpb.FieldDescriptorProto_LABEL_REQUIRED, descriptorpb.FieldDescriptorProto_TYPE_SINT64, ""),
						},
					},
				},
			},
		},
		{
			name:   "absent_syntax_and_package",
			golden: descriptorDefaultGolden,
			file: &descriptorpb.FileDescriptorProto{
				Name: proto.String("default.proto"),
			},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			encoded, err := (proto.MarshalOptions{Deterministic: true}).Marshal(tc.file)
			if err != nil {
				t.Fatal(err)
			}
			if got := hex.EncodeToString(encoded); got != tc.golden {
				t.Fatalf("marshal = %s, want %s", got, tc.golden)
			}
			input, err := hex.DecodeString(tc.golden)
			if err != nil {
				t.Fatal(err)
			}
			decoded := new(descriptorpb.FileDescriptorProto)
			if err := proto.Unmarshal(input, decoded); err != nil {
				t.Fatal(err)
			}
			if !proto.Equal(decoded, tc.file) {
				t.Fatalf("unmarshal(%s) did not match original descriptor", tc.golden)
			}
		})
	}
}

package oracle

import (
	"encoding/hex"
	"testing"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protodesc"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/descriptorpb"
	"google.golang.org/protobuf/types/dynamicpb"
	"google.golang.org/protobuf/types/known/wrapperspb"
)

const packedFixedGolden = "0a0801000000ffffffff" +
	"12100100000000000000ffffffffffffffff" +
	"1a0cffffffff00000080ffffff7f" +
	"2220fffffffffffffffffffffffffeffffff0000000000000080ffffffffffffff7f" +
	"2a0c0000c03f000000c000005040" +
	"3210000000000000f83f00000000000000c0"

func packedFixedDescriptor(t *testing.T) protoreflect.MessageDescriptor {
	t.Helper()
	field := func(name string, number int32, typ descriptorpb.FieldDescriptorProto_Type) *descriptorpb.FieldDescriptorProto {
		label := descriptorpb.FieldDescriptorProto_LABEL_REPEATED
		return &descriptorpb.FieldDescriptorProto{
			Name:     proto.String(name),
			Number:   proto.Int32(number),
			Label:    &label,
			Type:     &typ,
			JsonName: proto.String(name),
		}
	}
	file := &descriptorpb.FileDescriptorProto{
		Name:    proto.String("packed_fixed.proto"),
		Package: proto.String("oracle"),
		Syntax:  proto.String("proto3"),
		MessageType: []*descriptorpb.DescriptorProto{{
			Name: proto.String("PackedFixed"),
			Field: []*descriptorpb.FieldDescriptorProto{
				field("f32s", 1, descriptorpb.FieldDescriptorProto_TYPE_FIXED32),
				field("f64s", 2, descriptorpb.FieldDescriptorProto_TYPE_FIXED64),
				field("sf32s", 3, descriptorpb.FieldDescriptorProto_TYPE_SFIXED32),
				field("sf64s", 4, descriptorpb.FieldDescriptorProto_TYPE_SFIXED64),
				field("floats", 5, descriptorpb.FieldDescriptorProto_TYPE_FLOAT),
				field("doubles", 6, descriptorpb.FieldDescriptorProto_TYPE_DOUBLE),
			},
		}},
	}
	fd, err := protodesc.NewFile(file, nil)
	if err != nil {
		t.Fatal(err)
	}
	return fd.Messages().ByName("PackedFixed")
}

func TestPackedFixedWidthGoldens(t *testing.T) {
	md := packedFixedDescriptor(t)
	msg := dynamicpb.NewMessage(md)
	appendValues := func(name string, values ...protoreflect.Value) {
		fd := md.Fields().ByName(protoreflect.Name(name))
		if fd == nil {
			t.Fatalf("missing field %s", name)
		}
		list := msg.Mutable(fd).List()
		for _, value := range values {
			list.Append(value)
		}
	}
	appendValues("f32s",
		protoreflect.ValueOfUint32(1),
		protoreflect.ValueOfUint32(4294967295),
	)
	appendValues("f64s",
		protoreflect.ValueOfUint64(1),
		protoreflect.ValueOfUint64(18446744073709551615),
	)
	appendValues("sf32s",
		protoreflect.ValueOfInt32(-1),
		protoreflect.ValueOfInt32(-2147483648),
		protoreflect.ValueOfInt32(2147483647),
	)
	appendValues("sf64s",
		protoreflect.ValueOfInt64(-1),
		protoreflect.ValueOfInt64(-4294967297),
		protoreflect.ValueOfInt64(-9223372036854775808),
		protoreflect.ValueOfInt64(9223372036854775807),
	)
	appendValues("floats",
		protoreflect.ValueOfFloat32(1.5),
		protoreflect.ValueOfFloat32(-2.0),
		protoreflect.ValueOfFloat32(3.25),
	)
	appendValues("doubles",
		protoreflect.ValueOfFloat64(1.5),
		protoreflect.ValueOfFloat64(-2.0),
	)

	encoded, err := (proto.MarshalOptions{Deterministic: true}).Marshal(msg)
	if err != nil {
		t.Fatal(err)
	}
	if got := hex.EncodeToString(encoded); got != packedFixedGolden {
		t.Fatalf("marshal = %s, want %s", got, packedFixedGolden)
	}

	input, err := hex.DecodeString(packedFixedGolden)
	if err != nil {
		t.Fatal(err)
	}
	decoded := dynamicpb.NewMessage(md)
	if err := proto.Unmarshal(input, decoded); err != nil {
		t.Fatal(err)
	}
	if !proto.Equal(decoded, msg) {
		t.Fatalf("unmarshal(%s) did not match original message", packedFixedGolden)
	}
}

func TestNegativeInt64(t *testing.T) {
	for value, want := range map[int64]string{
		-4294967296:          "0880808080f0ffffffff01",
		-4294967297:          "08ffffffffefffffffff01",
		-9223372036854775808: "0880808080808080808001",
	} {
		got, err := proto.Marshal(wrapperspb.Int64(value))
		if err != nil {
			t.Fatal(err)
		}
		if hex.EncodeToString(got) != want {
			t.Errorf("%d encoded as %x, want %s", value, got, want)
		}
	}
}

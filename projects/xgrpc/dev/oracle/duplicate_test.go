package oracle

import (
	"encoding/hex"
	"testing"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/descriptorpb"
	"google.golang.org/protobuf/types/known/wrapperspb"
)

func TestDuplicateSingular(t *testing.T) {
	for _, tc := range []struct {
		wire string
		msg  proto.Message
		want string
	}{
		{"08010802", new(wrapperspb.Int32Value), "0802"},
		{"4202100142021801", new(descriptorpb.FieldDescriptorProto), "420410011801"},
	} {
		input, err := hex.DecodeString(tc.wire)
		if err != nil {
			t.Fatal(err)
		}
		if err := proto.Unmarshal(input, tc.msg); err != nil {
			t.Fatal(err)
		}
		got, err := proto.Marshal(tc.msg)
		if err != nil {
			t.Fatal(err)
		}
		if hex.EncodeToString(got) != tc.want {
			t.Errorf("%s decoded and encoded as %x, want %s", tc.wire, got, tc.want)
		}
	}
}

func TestRepeatedPackedRegardlessOfPreference(t *testing.T) {
	for _, wire := range []string{"520201025003", "500152020203"} {
		input, err := hex.DecodeString(wire)
		if err != nil {
			t.Fatal(err)
		}
		msg := new(descriptorpb.FileDescriptorProto)
		if err := proto.Unmarshal(input, msg); err != nil {
			t.Fatal(err)
		}
		if len(msg.PublicDependency) != 3 || msg.PublicDependency[0] != 1 || msg.PublicDependency[1] != 2 || msg.PublicDependency[2] != 3 {
			t.Fatalf("%s: public dependency = %v", wire, msg.PublicDependency)
		}
	}
}

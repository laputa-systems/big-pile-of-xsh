package oracle

import (
	"encoding/hex"
	"math"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/wrapperspb"
)

func TestUnsignedBoundaries(t *testing.T) {
	for _, tc := range []struct {
		value uint64
		wire  string
	}{
		{1 << 32, "088080808010"},
		{1 << 63, "0880808080808080808001"},
		{math.MaxUint64, "08ffffffffffffffffff01"},
	} {
		data, err := proto.Marshal(wrapperspb.UInt64(tc.value))
		if err != nil || hex.EncodeToString(data) != tc.wire {
			t.Fatalf("%d: got %x, %v", tc.value, data, err)
		}
	}
	data := protowire.AppendVarint(nil, 1<<35)
	data = protowire.AppendVarint(data, 1)
	if hex.EncodeToString(data) != "80808080800101" {
		t.Fatalf("oversized tag fixture: %x", data)
	}
	if err := proto.Unmarshal(data, new(wrapperspb.UInt64Value)); err == nil {
		t.Fatal("accepted out-of-range field number")
	}
}

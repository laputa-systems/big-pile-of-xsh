package oracle

import (
	"encoding/hex"
	"math"
	"testing"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/dynamicpb"
)

const floatBoundaryGolden = "2a24ffff7f7fffff7fff0000807f000080ff0000803f000080bf0000000000000080ffff7f00" +
	"3228ffffffffffffef7ff0ace1486db3ea7ff0ace1486db3eaffffffffffffffefffffffffffffff8f40"

func TestFloatBoundaryBits(t *testing.T) {
	f32Cases := []struct {
		value float64
		want  uint32
	}{
		{3.4028234663852886e38, 0x7f7fffff},
		{3.40282355e38, 0x7f7fffff},
		{3.4028235677973366e38, 0x7f800000},
		{-3.4028234663852886e38, 0xff7fffff},
		{-3.40282355e38, 0xff7fffff},
		{-3.4028235677973366e38, 0xff800000},
		{1.000000059604644775390625, 0x3f800000},
		{-1.000000059604644775390625, 0xbf800000},
		{1.000000178813934326171875, 0x3f800002},
		{7.006492321624085e-46, 0x00000000},
		{-7.006492321624085e-46, 0x80000000},
		{2.1019476964872256e-45, 0x00000002},
		{1.1754943508222875e-38, 0x00800000},
		{1.1754942106924411e-38, 0x007fffff},
		{1.401298464324817e-45, 0x00000001},
	}
	for _, tc := range f32Cases {
		if got := math.Float32bits(float32(tc.value)); got != tc.want {
			t.Errorf("float32(%g) = %08x, want %08x", tc.value, got, tc.want)
		}
	}

	f64Cases := []struct {
		value float64
		want  uint64
	}{
		{1.7976931348623157e308, 0x7fefffffffffffff},
		{1.5e308, 0x7feab36d48e1acf0},
		{-1.5e308, 0xffeab36d48e1acf0},
		{-1.7976931348623157e308, 0xffefffffffffffff},
		{1023.9999999999999, 0x408fffffffffffff},
		{5e-324, 0x0000000000000001},
	}
	for _, tc := range f64Cases {
		if got := math.Float64bits(tc.value); got != tc.want {
			t.Errorf("float64(%g) = %016x, want %016x", tc.value, got, tc.want)
		}
	}
}

func TestFloatBoundaryMessageGolden(t *testing.T) {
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
	floats := []float64{
		3.40282355e38,
		-3.40282355e38,
		3.4028235677973366e38,
		-3.4028235677973366e38,
		1.000000059604644775390625,
		-1.000000059604644775390625,
		7.006492321624085e-46,
		-7.006492321624085e-46,
		1.1754942106924411e-38,
	}
	f32Values := make([]protoreflect.Value, 0, len(floats))
	for _, value := range floats {
		f32Values = append(f32Values, protoreflect.ValueOfFloat32(float32(value)))
	}
	appendValues("floats", f32Values...)
	doubles := []float64{
		1.7976931348623157e308,
		1.5e308,
		-1.5e308,
		-1.7976931348623157e308,
		1023.9999999999999,
	}
	d64Values := make([]protoreflect.Value, 0, len(doubles))
	for _, value := range doubles {
		d64Values = append(d64Values, protoreflect.ValueOfFloat64(value))
	}
	appendValues("doubles", d64Values...)

	encoded, err := (proto.MarshalOptions{Deterministic: true}).Marshal(msg)
	if err != nil {
		t.Fatal(err)
	}
	if got := hex.EncodeToString(encoded); got != floatBoundaryGolden {
		t.Fatalf("marshal = %s, want %s", got, floatBoundaryGolden)
	}
}

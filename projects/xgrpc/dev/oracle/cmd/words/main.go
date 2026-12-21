package main

import (
	"fmt"

	"google.golang.org/protobuf/encoding/protowire"
)

func main() {
	for i := uint64(0); i < 4096; i++ {
		hi := uint32(i * 2654435761)
		lo := uint32(i*2246822519 + 1)
		value := uint64(hi)<<32 | uint64(lo)
		zigzag := protowire.EncodeZigZag(int64(value))
		fmt.Printf("%x %x\n", protowire.AppendVarint(nil, value), protowire.AppendVarint(nil, zigzag))
	}
}

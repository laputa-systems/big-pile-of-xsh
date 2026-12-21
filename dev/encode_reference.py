"""Independent wire vectors for the codec benchmarks."""

import argparse
import struct
import sys
from collections.abc import Iterator


def rows(lane: str, copies: int) -> Iterator[str]:
    floats = (0.0, -0.0, 5e-324, -sys.float_info.min, 1.5, -1.25, sys.float_info.max, -1.5e308)
    integers = (-2147483648, -65537, -32768, -1, 0, 32767, 65536, 2147483647)
    for index in range(copies * 64):
        value = floats[index % len(floats)]
        match lane:
            case "xarrow":
                yield struct.pack("<qd", index - 256, value).hex()
            case "xgrpc":
                yield struct.pack("<BdBf", 9, value, 21, (index - 256) / 8).hex()
            case "xpg":
                number = integers[index % len(integers)]
                raw = struct.pack(">i", number)
                half = struct.unpack_from(">h", raw, 2)[0]
                yield f"{raw.hex()} {half} {number}"
            case _:
                raise ValueError(lane)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lane", choices=("xarrow", "xgrpc", "xpg"))
    parser.add_argument("copies", type=int)
    args = parser.parse_args()
    if args.copies < 1:
        parser.error("copies must be positive")
    for row in rows(args.lane, args.copies):
        print(row)

"""Independent wire vectors for the codec benchmarks."""

import argparse
import hashlib
import struct
import sys
from collections.abc import Iterator
from enum import StrEnum
from pathlib import Path
from typing import Never


class Lane(StrEnum):
    ARROW = "xarrow"
    PROTOBUF = "xgrpc"
    POSTGRES = "xpg"


def rows(lane: Lane, copies: int) -> Iterator[str]:
    floats = (0.0, -0.0, 5e-324, -sys.float_info.min, 1.5, -1.25, sys.float_info.max, -1.5e308)
    integers = (-2147483648, -65537, -32768, -1, 0, 32767, 65536, 2147483647)
    for index in range(copies * 64):
        value = floats[index % len(floats)]
        match lane:
            case Lane.ARROW:
                yield struct.pack("<qd", index - 256, value).hex()
            case Lane.PROTOBUF:
                yield struct.pack("<BdBf", 9, value, 21, (index - 256) / 8).hex()
            case Lane.POSTGRES:
                number = integers[index % len(integers)]
                raw = struct.pack(">i", number)
                half = struct.unpack_from(">h", raw, 2)[0]
                yield f"{raw.hex()} {half} {number}"


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> Never:
        super().error(f"{message}. See {self.prog} -h")


if __name__ == "__main__":
    parser = Parser(
        description=__doc__,
        epilog="Example: python3.14 dev/encode_reference.py xarrow 1",
        color=False,
    )
    revision = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:12]
    parser.add_argument("-v", "--version", action="version", version=f"%(prog)s 1 (sha256 {revision})")
    parser.add_argument("lane", type=Lane, choices=Lane, help="wire format to generate")
    parser.add_argument("copies", type=int, help="positive number of 64-row blocks")
    args = parser.parse_args(sys.argv[1:] or ["-h"])
    if args.copies < 1:
        parser.error("copies must be positive")
    for row in rows(args.lane, args.copies):
        print(row)

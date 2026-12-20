"""Independent little-endian Int64 and Float64 wire vectors."""

import struct
import sys


def rows(copies):
    floats = (0.0, -0.0, 5e-324, -sys.float_info.min, 1.5, -1.25, sys.float_info.max, -1.5e308)
    for index in range(copies * 64):
        yield struct.pack("<qd", index - 256, floats[index % len(floats)]).hex()


if __name__ == "__main__":
    for row in rows(int(sys.argv[1])):
        print(row)

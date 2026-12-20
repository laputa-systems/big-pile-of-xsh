#!/usr/bin/env python3
"""Independent (non-XSH) verification of an xarrow IPC stream fixture.

Parses the FlatBuffers metadata and record-batch body from scratch using only
`struct`, following the pinned Apache Arrow format/Schema.fbs + Message.fbs
definitions and the Columnar IPC framing rules. This is a dev-only oracle:
production code is native XSH. Run with the hex fixture produced by the XSH
writer (see tests/t_golden.xsh, which regenerates and compares bytes).

Usage: python3 fixtures/verify.py fixtures/expected_stream.hex
"""
import struct
import sys


def u16(d, o):
    return struct.unpack('<H', d[o:o + 2])[0]


def u32(d, o):
    return struct.unpack('<I', d[o:o + 4])[0]


def i32(d, o):
    return struct.unpack('<i', d[o:o + 4])[0]


def i64(d, o):
    return struct.unpack('<q', d[o:o + 8])[0]


def soff(d, p):
    return p - i32(d, p)


def field(d, t, fid):
    vt = soff(d, t)
    if u16(d, vt) < 4 + fid * 2 + 2:
        return None
    off = u16(d, vt + 4 + fid * 2)
    return None if off == 0 else t + off


def uoff(d, p):
    return p + u32(d, p)


def resolve(d, t, fid):
    s = field(d, t, fid)
    return None if s is None else uoff(d, s)


def read_str(d, t, fid):
    p = resolve(d, t, fid)
    if p is None:
        return None
    return d[p + 4:p + 4 + u32(d, p)].decode('utf-8')


def main():
    hex_text = open(sys.argv[1]).read().splitlines()[0].strip()
    data = bytes.fromhex(hex_text)
    assert data[:4] == b'\xff\xff\xff\xff', "bad continuation"
    mlen = u32(data, 4)
    meta = data[8:8 + mlen]
    root = u32(meta, 0)
    assert struct.unpack('<h', meta[field(meta, root, 0):field(meta, root, 0) + 2])[0] == 4, "version != V5"
    assert struct.unpack('<h', meta[field(meta, root, 1):field(meta, root, 1) + 2])[0] == 1, "not a Schema"
    hdr = resolve(meta, root, 2)
    schema = resolve(meta, hdr, 1)
    vec = resolve(meta, schema, 0)
    expected = [("id", 2, 32, True), ("score", 3, None, True), ("name", 5, None, True),
                ("active", 6, None, True), ("big", 2, 64, True)]
    assert u32(meta, vec) == len(expected), "schema field count"
    for k, (name, tid, bw, nul) in enumerate(expected):
        f = uoff(meta, vec + 4 + k * 4)
        assert read_str(meta, f, 0) == name
        assert bool(meta[field(meta, f, 1)]) == nul
        assert struct.unpack('<h', meta[field(meta, f, 2):field(meta, f, 2) + 2])[0] == tid
        tp = resolve(meta, f, 3)
        if bw is not None:
            assert i32(meta, field(meta, tp, 0)) == bw and meta[field(meta, tp, 1)] == 1
        if tid == 3:
            assert struct.unpack('<h', meta[field(meta, tp, 0):field(meta, tp, 0) + 2])[0] == 2
    print("schema OK")
    pos = 8 + ((mlen + 7) // 8) * 8
    assert data[pos:pos + 4] == b'\xff\xff\xff\xff'
    mlen2 = u32(data, pos + 4)
    meta2 = data[pos + 8:pos + 8 + mlen2]
    root2 = u32(meta2, 0)
    assert struct.unpack('<h', meta2[field(meta2, root2, 1):field(meta2, root2, 1) + 2])[0] == 3
    blen = i64(meta2, field(meta2, root2, 3))
    hdr2 = resolve(meta2, root2, 2)
    rb = resolve(meta2, hdr2, 1)
    assert i64(meta2, field(meta2, rb, 0)) == 3
    nodes = resolve(meta2, rb, 1)
    bufs = resolve(meta2, rb, 2)
    assert u32(meta2, nodes) == 5 and u32(meta2, bufs) == 11
    for k, (ln, nc) in enumerate([(3, 1), (3, 1), (3, 1), (3, 0), (3, 0)]):
        assert (i64(meta2, nodes + 4 + k * 16), i64(meta2, nodes + 4 + k * 16 + 8)) == (ln, nc)
    body_start = pos + 8 + ((mlen2 + 7) // 8) * 8
    body = data[body_start:body_start + blen]
    assert len(body) == blen == 136
    exp_bufs = [(0, 1), (8, 12), (24, 1), (32, 24), (56, 1), (64, 16), (80, 5),
                (88, 1), (96, 3), (104, 1), (112, 24)]
    for k, (o, l) in enumerate(exp_bufs):
        assert (i64(meta2, bufs + 4 + k * 16), i64(meta2, bufs + 4 + k * 16 + 8)) == (o, l), k
    assert body[0] == 0b101 and body[24] == 0b011 and body[56] == 0b101
    assert body[8:12] == struct.pack('<i', 1) and body[16:20] == struct.pack('<i', 3)
    assert body[32:40] == struct.pack('<d', 1.5) and body[40:48] == struct.pack('<d', 2.5)
    assert [i32(body, 64 + 4 * k) for k in range(4)] == [0, 2, 2, 5]
    assert body[80:85] == b'abcde'
    assert body[88] == 0b111 and list(body[96:99]) == [1, 0, 1]
    assert i64(body, 112) == -9223372036854775808 and i64(body, 128) == 9223372036854775807
    assert body_start + blen == len(data)
    print("record batch OK; independent decode PASSED")


if __name__ == "__main__":
    main()

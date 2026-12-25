"""Verify XSH output and regenerate independent PyArrow streams.

Usage: interop.py [--write | CORPUS], where CORPUS is an unpacked apache/arrow-testing.
"""

from pathlib import Path
import sys

import pyarrow as pa

fixtures = Path(__file__).parent
write = sys.argv[1:] == ["--write"]
corpus = None if write or not sys.argv[1:] else Path(sys.argv[1]).resolve()

schema = pa.schema([
    ("id", pa.int32()), ("score", pa.float64()), ("name", pa.string()),
    ("active", pa.bool_()), ("big", pa.int64()),
])
batch = pa.record_batch([
    [1, None, 3], [1.5, 2.5, None], ["ab", None, "cde"],
    [True, False, True], [-(2**63), 0, 2**63 - 1],
], schema=schema)
stream = bytes.fromhex((fixtures / "expected_stream.hex").read_text())
with pa.ipc.open_stream(stream) as reader:
    assert reader.schema.equals(schema)
    actual, = reader
    actual.validate(full=True)
    assert actual.equals(batch)

sink = pa.BufferOutputStream()
with pa.ipc.new_stream(sink, schema) as writer:
    writer.write_batch(batch)
reference = sink.getvalue().to_pybytes()
if write:
    (fixtures / "pyarrow.stream").write_bytes(reference)
else:
    assert (fixtures / "pyarrow.stream").read_bytes() == reference
print(f"PyArrow {pa.__version__} verified all five columns and {len(reference)} reference bytes")

prefixed = bytearray(reference)
offsets = bytes.fromhex("00000000 02000000 02000000 05000000")
assert prefixed.count(offsets) == 1
prefixed[prefixed.index(offsets)] = 1
with pa.ipc.open_stream(prefixed) as reader:
    actual, = reader
    actual.validate(full=True)
    assert actual.column(2).to_pylist() == ["b", None, "cde"]

source: pa.RecordBatch = pa.record_batch([
    pa.array([1, 2, 3, 4, 5], type=pa.int32()),
    pa.array([True, False, True, None, True]),
    pa.array(["a", "b", None, "cd", "e"]),
], names=["i", "b", "s"])
sink = pa.BufferOutputStream()
ranges: tuple[tuple[int, int], ...] = ((0, 0), (0, 2), (1, 3), (4, 1))
with pa.ipc.new_stream(sink, source.schema) as writer:
    for offset, length in ranges:
        writer.write_batch(source.slice(offset, length))
slices: bytes = sink.getvalue().to_pybytes()
with pa.ipc.open_stream(slices) as reader:
    assert reader.schema.equals(source.schema)
    for actual, (offset, length) in zip(reader, ranges, strict=True):
        actual.validate(full=True)
        assert actual.equals(source.slice(offset, length))
fixture = fixtures / "pyarrow-slices.stream"
if write:
    fixture.write_bytes(slices)
else:
    assert fixture.read_bytes() == slices
print(f"PyArrow {pa.__version__} verified four slices and {len(slices)} reference bytes")

nullable_schema = pa.schema([
    ("id", pa.int32()), ("flag", pa.bool_()), ("text", pa.string()),
    ("ratio", pa.float64()), ("big", pa.int64()),
])
nullable_source: pa.RecordBatch = pa.record_batch([
    pa.array([0, None, -1, 7, 2147483647, -2147483648, None, None, None,
              42, -100, None, 100, None, 11, 12, None, 13], type=pa.int32()),
    pa.array([None, True, False, None, True, False, None, None, None,
              True, False, True, None, False, True, None, False, True]),
    pa.array(["a", "héllo", None, "日本語", None, "é", None, None, None,
              "😀", "é", None, "x", "zz", None, "ü", "", None]),
    pa.array([1.5, None, -2.5, 0.0, None, 3.25, None, None, None,
              1.25, -4.5, None, None, -7.5, 8.5, None, 0.25, -1.25]),
    pa.array([0, -1, -(2**63), 2**63 - 1, 42, None, None, None, None,
              -1234567890123, 99, None, -99, 0, 7, None, -(2**63 - 1), -2], type=pa.int64()),
], schema=nullable_schema)
nullable_ranges: tuple[tuple[int, int], ...] = (
    (0, 0), (1, 10), (5, 4), (6, 3), (9, 5), (12, 4), (14, 4),
)
sink = pa.BufferOutputStream()
with pa.ipc.new_stream(sink, nullable_schema) as writer:
    for offset, length in nullable_ranges:
        writer.write_batch(nullable_source.slice(offset, length))
nullable_reference: bytes = sink.getvalue().to_pybytes()
with pa.ipc.open_stream(nullable_reference) as reader:
    assert reader.schema.equals(nullable_schema)
    for actual, (offset, length) in zip(reader, nullable_ranges, strict=True):
        actual.validate(full=True)
        assert actual.equals(nullable_source.slice(offset, length))
nullable_fixture = fixtures / "pyarrow-nullable-slices.stream"
if write:
    nullable_fixture.write_bytes(nullable_reference)
else:
    assert nullable_fixture.read_bytes() == nullable_reference
print(
    f"PyArrow {pa.__version__} verified {len(nullable_ranges)} nullable sliced batches "
    f"and {len(nullable_reference)} reference bytes"
)

nullable_xsh = bytes.fromhex((fixtures / "expected_nullable_stream.hex").read_text().strip())
with pa.ipc.open_stream(nullable_xsh) as reader:
    assert reader.schema.equals(nullable_schema)
    for actual, (offset, length) in zip(reader, nullable_ranges, strict=True):
        actual.validate(full=True)
        assert actual.equals(nullable_source.slice(offset, length))
print(
    f"PyArrow {pa.__version__} verified {len(nullable_ranges)} XSH nullable sliced batches "
    f"and {len(nullable_xsh)} reference bytes"
)

# Temporal columns: every unit, with and without a zone, over the same slice shapes.
# table.xsh copy decodes the PyArrow stream and writes it again with the XSH writer.
from base64 import b64encode
from struct import pack_into, unpack_from
import subprocess
from tempfile import TemporaryDirectory

import pyarrow.compute as pc


def write_stream(batches, options=None):
    sink = pa.BufferOutputStream()
    with pa.ipc.new_stream(sink, batches[0].schema, options=options) as writer:
        for item in batches:
            writer.write_batch(item)
    return sink.getvalue().to_pybytes()


def read_stream(data):
    with pa.ipc.open_stream(data) as reader:
        batches = list(reader)
    for item in batches:
        item.validate(full=True)
    return batches


def table(*arguments):
    return subprocess.run(["xsh", "fixtures/table.xsh", *map(str, arguments)],
                          capture_output=True, text=True, cwd=fixtures.parent)


def assert_same(actual, expected):
    assert len(actual) == len(expected)
    for left, right in zip(actual, expected, strict=True):
        assert left.schema.equals(right.schema, check_metadata=True)
        assert left.equals(right)


days = [0, None, -1, 19000, -(2**31), 2**31 - 1, None, None, None, 1, 2, None]
ticks = [0, -1, None, 2**63 - 1, -(2**63), 1700000000123456789, None, None, None, 5, None, 7]
units = [("s", None), ("ms", "UTC"), ("us", "America/New_York"), ("ns", "+05:30"), ("ns", None)]
temporal = pa.record_batch(
    [pa.array(days, pa.date32())] + [pa.array(ticks, pa.timestamp(*unit)) for unit in units],
    names=["day", "s", "ms_utc", "us_named", "ns_offset", "ns"])
parts = [temporal.slice(offset, length) for offset, length in
         ((0, 12), (0, 0), (1, 10), (6, 3), (9, 3), (11, 1))]
reference = write_stream(parts)
fixture = fixtures / "pyarrow-temporal.stream"
if write:
    fixture.write_bytes(reference)
else:
    assert fixture.read_bytes() == reference


def field(data, table_at, number):
    """Absolute position of a FlatBuffers table field and of its vtable entry."""
    vtable = table_at - unpack_from("<i", data, table_at)[0]
    entry = vtable + 4 + 2 * number
    return table_at + unpack_from("<H", data, entry)[0], entry


def follow(data, position):
    return position + unpack_from("<I", data, position)[0]


def edited(array, form, value, locate):
    """The stream of one column with one metadata value changed, 8 bytes into the message."""
    data = bytearray(write_stream([pa.record_batch([array], names=["a"])]))
    pack_into(form, data, locate(data), value)
    return bytes(data)


def column(data):
    schema_at = follow(data, field(data, follow(data, 8), 2)[0])
    return follow(data, follow(data, field(data, schema_at, 1)[0]) + 4)


def kind(data):
    return follow(data, field(data, column(data), 3)[0])


def zone(data):
    return follow(data, field(data, kind(data), 1)[0])


def batch_table(data):
    start = 8 + unpack_from("<I", data, 4)[0] + 8
    return follow(data, field(data, follow(data, start), 2)[0])


def name(data):
    return follow(data, field(data, column(data), 0)[0])


def batch_message(data):
    return follow(data, 8 + unpack_from("<I", data, 4)[0] + 8)


stamp = pa.array([1, None, 3], pa.timestamp("ms", "UTC"))
day = pa.array([1, None, 3], pa.date32())
values_length = lambda data: follow(data, field(data, batch_table(data), 2)[0]) + 4 + 16 + 8
null_count = lambda data: follow(data, field(data, batch_table(data), 1)[0]) + 4 + 8
one = lambda array, options=None: write_stream([pa.record_batch([array], names=["a"])], options)


def body(data):
    """Start of the body of the first message after the schema."""
    start = 8 + unpack_from("<I", data, 4)[0]
    return start + 8 + unpack_from("<I", data, start + 4)[0]


def batch_buffer(number):
    """Position of a Buffer entry: its offset, then its length."""
    return lambda data: follow(data, field(data, batch_table(data), 2)[0]) + 4 + 16 * number


def batch_node(number):
    return lambda data: follow(data, field(data, batch_table(data), 1)[0]) + 4 + 16 * number


def inside(number, at=0):
    """Position AT bytes into a buffer of the body."""
    return lambda data: body(data) + unpack_from("<q", data, batch_buffer(number)(data))[0] + at


def nested(depth):
    kind, value = pa.int32(), 1
    for _ in range(depth):
        kind, value = pa.list_(kind), [value]
    return pa.array([value], kind)


def messages(data):
    """The messages of a stream, without the end marker."""
    parts, at = [], 0
    while (size := unpack_from("<I", data, at + 4)[0]):
        end = at + 8 + size
        if parts:  # The schema message has no body.
            end += unpack_from("<q", data, field(data, follow(data, at + 8), 3)[0])[0]
        parts.append(data[at:end])
        at = end
    return parts


def index_position(data):
    """Position of the first index, in the body of the message after the dictionary."""
    schema_part, dictionary, batch, *_ = messages(data)
    return len(dictionary) + inside(1)(schema_part + batch)


blob = pa.array([b"ab", b"cde", None, b""], pa.binary())
listed = pa.array([[1, 2], [], None, [3]], pa.list_(pa.int32()))
pair = pa.array([{"x": 1, "y": 2}, None, {"x": 3, "y": 4}], pa.struct([("x", pa.int32()), ("y", pa.int32())]))
coded = pa.array(["a", "b", None, "a"]).dictionary_encode()
moment = pa.array([1, None, 3], pa.time32("s"))
fixed = pa.array([b"abcd", None, b"efgh"], pa.binary(4))
short = pa.array([1, None, 3], pa.int16())
words = lambda *items: pa.record_batch([pa.array(items).dictionary_encode()], names=["w"])
deltas = pa.ipc.IpcWriteOptions(emit_dictionary_deltas=True)
steps = [words("a", None, "b"), words("a", "b", "c", "c"), words("a", "b", "c", "d")]
growing = write_stream(steps, deltas)
twins = write_stream([pa.record_batch([words("a", "b").column(0), words("c", "c").column(0)], names=["v", "w"])])
many = pa.DictionaryArray.from_arrays(
    pa.array([255, None, 128, 127, 0], pa.uint8()), pa.array([f"v{i}" for i in range(256)]), ordered=True)
keyed = write_stream([pa.record_batch([pa.array([1])], schema=pa.schema([("a", pa.int64())], metadata={"k": "v"}))])


def keyless(number):
    """The stream with custom metadata whose entry has no key (0) or no value (1)."""
    schema_at = follow(keyed, field(keyed, follow(keyed, 8), 2)[0])
    entry = follow(keyed, follow(keyed, field(keyed, schema_at, 2)[0]) + 4)
    data = bytearray(keyed)
    pack_into("<H", data, field(keyed, entry, number)[1], 0)
    return bytes(data)


def unpadded():
    """A stream whose batch metadata is 4 bytes longer than a multiple of 8, and its body right after it."""
    data = bytearray(one(pa.array([1, 2, 3, 4], pa.int64())))
    start, end = 8 + unpack_from("<I", data, 4)[0], body(data)
    pack_into("<I", data, start + 4, end - start - 8 + 4)
    return bytes(data[:end] + bytes(4) + data[end:-8] + bytes(4))


cases = {
    "timestamp unit 4": edited(stamp, "<h", 4, lambda d: field(d, kind(d), 0)[0]),
    "timestamp unit -1": edited(stamp, "<h", -1, lambda d: field(d, kind(d), 0)[0]),
    "timestamp unit outside its table": edited(stamp, "<H", 400, lambda d: field(d, kind(d), 0)[1]),
    "timestamp type table absent": edited(stamp, "<H", 0, lambda d: field(d, column(d), 3)[1]),
    "zone longer than the metadata": edited(stamp, "<I", 1 << 30, zone),
    "zone is not UTF-8": edited(stamp, "<B", 255, lambda d: zone(d) + 4),
    "zone offset 0": edited(stamp, "<I", 0, lambda d: field(d, kind(d), 1)[0]),
    "zone without its zero byte": edited(stamp, "<I", 2, zone),
    "field name offset 0": edited(stamp, "<I", 0, lambda d: field(d, column(d), 0)[0]),
    "field name without its zero byte": edited(stamp, "<I", 0, name),
    "fields offset 0": edited(stamp, "<I", 0, lambda d: field(d, follow(d, field(d, follow(d, 8), 2)[0]), 1)[0]),
    "big-endian schema": edited(stamp, "<H", 4, lambda d: field(d, follow(d, field(d, follow(d, 8), 2)[0]), 0)[1]),
    "timestamp values one byte short": edited(stamp, "<q", 23, values_length),
    "timestamp null count 0": edited(stamp, "<q", 0, null_count),
    "date unit 2": edited(day, "<h", 2, lambda d: field(d, kind(d), 0)[0]),
    "date unit -1": edited(day, "<h", -1, lambda d: field(d, kind(d), 0)[0]),
    "date values one byte short": edited(day, "<q", 11, values_length),
    **{f"batch metadata version {version}": edited(
        day, "<h", version, lambda d: field(d, batch_message(d), 0)[0]) for version in (0, 2, 5, 99)},
    "V4 metadata": one(day, pa.ipc.IpcWriteOptions(metadata_version=pa.ipc.MetadataVersion.V4)),
    "legacy framing": one(day, pa.ipc.IpcWriteOptions(use_legacy_format=True)),
    "legacy end marker": one(day)[:-8] + bytes(4),
    "int width 24": edited(short, "<i", 24, lambda d: field(d, kind(d), 0)[0]),
    "int16 values one byte short": edited(short, "<q", 5, values_length),
    "time32 in microseconds": edited(moment, "<h", 2, lambda d: field(d, kind(d), 0)[0]),
    "time64 of 32 bits": edited(pa.array([1], pa.time64("us")), "<i", 32, lambda d: field(d, kind(d), 1)[0]),
    "time of a whole day": edited(moment, "<i", 86400, inside(1)),
    "negative time": edited(moment, "<i", -1, inside(1)),
    "date64 within a day": edited(pa.array([0], pa.date64()), "<q", 1, inside(1)),
    "duration unit 4": edited(pa.array([1], pa.duration("s")), "<h", 4, lambda d: field(d, kind(d), 0)[0]),
    "binary offsets go backwards": edited(blob, "<i", 6, inside(1, 4)),
    "binary offset past the data": edited(blob, "<i", 100, inside(1, 16)),
    "binary first offset negative": edited(blob, "<i", -1, inside(1)),
    "binary offsets one entry short": edited(blob, "<q", 16, lambda d: batch_buffer(1)(d) + 8),
    "binary null count 0": edited(blob, "<q", 0, null_count),
    "fixed-size binary width 0": edited(fixed, "<i", 0, lambda d: field(d, kind(d), 0)[0]),
    "fixed-size binary width -1": edited(fixed, "<i", -1, lambda d: field(d, kind(d), 0)[0]),
    "fixed-size binary width past the values": edited(fixed, "<i", 2**31 - 1, lambda d: field(d, kind(d), 0)[0]),
    "list offsets go backwards": edited(listed, "<i", 0, inside(1, 16)),
    "list offset past the child": edited(listed, "<i", 4, inside(1, 16)),
    "list first offset negative": edited(listed, "<i", -1, inside(1)),
    "list offsets one entry short": edited(listed, "<q", 16, lambda d: batch_buffer(1)(d) + 8),
    "list null count 0": edited(listed, "<q", 0, null_count),
    "list child longer than its values": edited(listed, "<q", 400, batch_node(1)),
    "list child length past the body": edited(listed, "<q", 1 << 60, batch_node(1)),
    "list child length negative": edited(listed, "<q", -1, batch_node(1)),
    "list without a child": edited(listed, "<I", 0, lambda d: follow(d, field(d, column(d), 5)[0])),
    "list with two children": edited(pair, "<B", 12, lambda d: field(d, column(d), 2)[0]),
    "int with a child": edited(listed, "<B", 6, lambda d: field(d, column(d), 2)[0]),
    "struct child shorter than the struct": edited(pair, "<q", 2, batch_node(1)),
    "struct null count 0": edited(pair, "<q", 0, null_count),
    "struct bitmap cut off": edited(pair, "<q", 0, lambda d: batch_buffer(0)(d) + 8),
    "struct without fields": one(pa.array([{}], pa.struct([]))),
    "dictionary index past its end": edited(coded, "<i", 2, index_position),
    "dictionary index negative": edited(coded, "<i", -1, index_position),
    "dictionary message missing": b"".join(messages(one(coded))[::2]),
    "dictionary under another id": b"".join([messages(one(coded))[0], messages(twins)[2], messages(one(coded))[2]]),
    "dictionary delta comes first": b"".join(messages(growing)[:1] + messages(growing)[3:]),
    "dictionary of int64": one(pa.array([5, 6]).dictionary_encode()),
    "33 lists": one(nested(33)),
    "60 lists": one(nested(60)),
    "null type": one(pa.nulls(2)),
    "float16": one(pa.array([1.0], pa.float16())),
    "decimal": one(pa.array([1], pa.decimal128(5))),
    "month interval": one(pa.array([(1, 2, 3)], pa.month_day_nano_interval())),
    "large string": one(pa.array(["a"], pa.large_string())),
    "large binary": one(pa.array([b"a"], pa.large_binary())),
    "string view": one(pa.array(["a"], pa.string_view())),
    "large list": one(pa.array([[1]], pa.large_list(pa.int32()))),
    "fixed-size list": one(pa.array([[1]], pa.list_(pa.int32(), 1))),
    "map": one(pa.array([[("a", 1)]], pa.map_(pa.string(), pa.int32()))),
    "union": one(pa.UnionArray.from_sparse(pa.array([0], pa.int8()), [pa.array([1])])),
    "run-end encoded": one(pa.RunEndEncodedArray.from_arrays([1], [7])),
    "large string in a list": one(pa.array([["a"]], pa.list_(pa.large_string()))),
    "lz4 body": one(pa.array([7] * 100, pa.int64()), pa.ipc.IpcWriteOptions(compression="lz4")),
    "metadata length no multiple of 8": unpadded(),
    "custom metadata without a key": keyless(0),
    "custom metadata without a value": keyless(1),
    "int8 index -1 of 256 strings": edited(
        pa.DictionaryArray.from_arrays(pa.array([127], pa.int8()), many.dictionary), "<b", -1, index_position),
    "rows without columns": write_stream([pa.RecordBatch.from_struct_array(pa.array([{}] * 5, pa.struct([])))]),
}


def verdict(data):
    try:
        read_stream(data)
    except (pa.ArrowException, OSError, UnicodeDecodeError):
        return "rejects"
    return "accepts"


lines = "".join(f"{name}\t{verdict(data)}\t{b64encode(data).decode()}\n" for name, data in cases.items())
fixture = fixtures / "rejected.tsv"
if write:
    fixture.write_text(lines)
else:
    assert fixture.read_text() == lines


def workload(rows):
    """The table that table.xsh builds, from the same formulas."""
    index = range(rows)
    return pa.record_batch([
        pa.array([None if i % 7 == 3 else i * 31 - 1000000 for i in index], pa.int32()),
        pa.array([None if i % 11 == 5 else (i * 1000003 % 2000003 - 1000001) * 1000003 for i in index], pa.int64()),
        pa.array([None if i % 13 == 0 else (i % 1000) / 8.0 - 50.0 for i in index], pa.float64()),
        pa.array([None if i % 17 == 1 else i % 3 == 0 for i in index], pa.bool_()),
        pa.array([None if i % 5 == 4 else f"row-{i % 1000}-é" for i in index], pa.string()),
        pa.array([None if i % 19 == 2 else i % 40000 - 10000 for i in index], pa.date32()),
        pa.array([None if i % 23 == 3 else 1700000000000000 + i * 1000001 for i in index], pa.timestamp("us", "UTC")),
    ], names=["id", "big", "price", "flag", "name", "day", "at"])


def totals(item):
    return " ".join(f"{pc.sum(values).as_py()} {len(values) - values.null_count}"
                    for values in (item.column(0), item.column(1))) + "\n"


with TemporaryDirectory() as directory:
    source, output = Path(directory, "in"), Path(directory, "out")

    def rewritten(data):
        source.write_bytes(data)
        done = table("copy", source, output)
        assert done.returncode == 0, done.stderr
        return read_stream(output.read_bytes())

    assert_same(rewritten(reference), parts)
    print(f"PyArrow {pa.__version__} verified {len(parts)} temporal batches read and rewritten by XSH")

    # Bytes after the end marker are not part of the stream, and an empty string column may
    # omit its only offset.
    bare = pa.record_batch([pa.StringArray.from_buffers(0, pa.py_buffer(b""), pa.py_buffer(b""))], names=["a"])
    for data in (reference + b"junkjunk", reference + reference[-8:], reference + b"\0", write_stream([bare])):
        assert_same(rewritten(data), read_stream(data))
    print("XSH and PyArrow read bytes after the end marker and an empty column without offsets alike")

    for name, data in cases.items():
        source.write_bytes(data)
        done = table("copy", source, output)
        assert done.returncode == 3 and "err: " in done.stderr, (name, done)
    print(f"XSH rejected {len(cases)} malformed or unsupported streams; "
          f"PyArrow rejects {lines.count(chr(9) + 'rejects' + chr(9))} of them")

    for rows in (0, 1, 1000, 10000, 100000):
        expected = workload(rows)
        done = table("encode", rows, output)
        assert done.returncode == 0, done.stderr
        assert_same(read_stream(output.read_bytes()), [expected])
        data = write_stream([expected])
        assert_same(rewritten(data), [expected])
        if rows > 1:
            offset, length = rows // 3 + 1, rows // 2
            assert table("total", source).stdout == totals(expected)
            piece = expected.slice(offset, length)
            assert table("slice", source, offset, length, output).stdout == totals(piece)
            assert_same(read_stream(output.read_bytes()), [piece])
        print(f"PyArrow {pa.__version__} matched the {rows}-row table: encode, decode, sums and slice")


# The other types: every value, read by XSH from PyArrow and by PyArrow from XSH.
from json import loads
from math import isnan
from random import Random
from struct import pack

SAMPLE = {
    pa.int8(): (-128, 127, 0), pa.int16(): (-32768, 32767, 256), pa.int32(): (-(2**31), 2**31 - 1, -1),
    pa.int64(): (-(2**63), 2**63 - 1, -1), pa.uint8(): (255, 128, 0), pa.uint16(): (65535, 32768, 255),
    pa.uint32(): (2**32 - 1, 2**31, 0), pa.uint64(): (2**64 - 1, 2**63, 2**63 - 1, 10**19, 0),
    pa.float32(): (0.1, -0.0, float("inf"), float("nan"), 1e-45, 3.4028234663852886e38),
    pa.float64(): (0.1, -0.0, float("-inf"), float("nan"), 5e-324), pa.bool_(): (True, False),
    pa.date32(): (0, -1, 19000), pa.date64(): (0, -86400000, 86400000 * 19000),
    pa.time32("s"): (0, 86399), pa.time32("ms"): (0, 86399999), pa.time64("us"): (0, 86399999999),
    pa.time64("ns"): (0, 86399999999999), pa.timestamp("us", "UTC"): (0, -(2**63), 2**63 - 1),
    **{pa.duration(unit): (0, -1, 2**63 - 1, -(2**63)) for unit in ("s", "ms", "us", "ns")},
    pa.string(): ("", "é", "😀 text", "a\tb"), pa.binary(): (b"", b"\0", b"\xff\xfe", b"abc"),
    pa.binary(1): (b"\0", b"\xff"), pa.binary(16): (bytes(16), bytes(range(16))),
    **{pa.dictionary(index, pa.string()): ("", "é", "one", "two")
       for index in (pa.int8(), pa.int32(), pa.uint8(), pa.uint16(), pa.uint32(), pa.uint64())},
}


def texts(array):
    """The text that show.xsh prints for each value."""
    kind = array.type
    if isinstance(kind, pa.BaseExtensionType):
        return texts(array.storage)
    if pa.types.is_dictionary(kind):
        return texts(array.dictionary_decode())
    if pa.types.is_struct(kind):
        if not kind.num_fields:
            return ["{}" if valid else "null" for valid in array.is_valid().to_pylist()]
        inner = list(zip(*(texts(array.field(i)) for i in range(kind.num_fields)), strict=True))
        out = ["{" + ",".join(item) + "}" for item in inner]
    elif pa.types.is_list(kind):
        inner, ends = texts(array.values), array.offsets.to_pylist()
        out = ["[" + ",".join(inner[start:end]) + "]" for start, end in zip(ends, ends[1:])]
    else:
        if pa.types.is_temporal(kind):
            array = array.view(pa.int32() if kind.bit_width == 32 else pa.int64())
        out = [show(value) for value in array.to_pylist()]
    return [text if valid else "null" for text, valid in zip(out, array.is_valid().to_pylist(), strict=True)]


def show(value):
    match value:
        case None: return "null"
        case bool(): return str(value).lower()
        case float(): return pack("<d", float("nan") if isnan(value) else value).hex()
        case str(): return "s" + value.encode().hex()
        case bytes(): return "x" + value.hex()
    return str(value)


def described(batches):
    return ";".join(";".join([f"{name.encode().hex()}={' '.join(texts(values))}"
                              for name, values in zip(item.schema.names, item.columns)] + ["."]) for item in batches)


def write_file(batches):
    sink = pa.BufferOutputStream()
    with pa.ipc.new_file(sink, batches[0].schema) as writer:
        for item in batches:
            writer.write_batch(item)
    return sink.getvalue().to_pybytes()


def read_any(data):
    if not data.startswith(b"ARROW1"):
        return read_stream(data)
    with pa.ipc.open_file(data) as reader:
        batches = [reader.get_batch(i) for i in range(reader.num_record_batches)]
    for item in batches:
        item.validate(full=True)
    return batches


def plain(kind):
    """The type with strings in place of dictionary-encoded strings."""
    if pa.types.is_dictionary(kind):
        return kind.value_type
    if pa.types.is_list(kind):
        return pa.list_(kind.value_field.with_type(plain(kind.value_type)))
    if pa.types.is_struct(kind):
        return pa.struct([part.with_type(plain(part.type)) for part in kind])
    return kind


def values_of(inputs, directory):
    source = Path(directory, "values")
    source.write_text("".join(b64encode(data).decode() + "\n" for data in inputs))
    done = subprocess.run(["xsh", "fixtures/show.xsh", "values", source],
                          capture_output=True, text=True, cwd=fixtures.parent)
    assert done.returncode == 0, done.stderr
    lines = [line.split("\t", 1) for line in done.stdout.splitlines()]
    assert len(lines) == len(inputs)
    return lines


def random_type(random, depth):
    if depth and random.random() < 0.6:
        if random.random() < 0.5:
            return pa.list_(random_type(random, depth - 1))
        return pa.struct([pa.field(f"f{i}", random_type(random, depth - 1), random.random() < 0.8)
                          for i in range(random.randint(1, 3))])
    return random.choice(list(SAMPLE))


def random_array(random, kind, count, nulls):
    if pa.types.is_struct(kind):
        children = [random_array(random, part.type, count, nulls if part.nullable else 0) for part in kind]
        mask = pa.array([random.random() < nulls for _ in range(count)], pa.bool_())
        return pa.StructArray.from_arrays(children, fields=list(kind), mask=mask)
    if pa.types.is_list(kind):
        ends = [0]
        for _ in range(count):
            ends.append(ends[-1] + random.choice((0, 0, 1, 2, 5)))
        # Values before the first offset, after the last one and under null lists stay in the child.
        spare = random.choice((0, 0, 3))
        child = random_array(random, kind.value_type, ends[-1] + 2 * spare, nulls)
        mask = pa.array([random.random() < nulls for _ in range(count)], pa.bool_())
        return pa.ListArray.from_arrays(pa.array([end + spare for end in ends], pa.int32()), child, type=kind, mask=mask)
    values = [None if random.random() < nulls else random.choice(SAMPLE[kind]) for _ in range(count)]
    if pa.types.is_temporal(kind):
        return pa.array(values, pa.int32() if kind.bit_width == 32 else pa.int64()).view(kind)
    return pa.array(values, kind)


def random_batches(seed, kinds=None):
    random = Random(seed)
    kinds = kinds or [random_type(random, seed % 5) for _ in range(random.randint(1, 4))]
    count = random.choice((1, 9, 40))
    nulls = random.choice((0, 0.3, 1))
    whole = pa.record_batch([random_array(random, kind, count, nulls) for kind in kinds],
                            schema=pa.schema([pa.field(f"c{i}", kind) for i, kind in enumerate(kinds)]))
    start = random.randint(0, count)
    whole.validate(full=True)
    return [whole, whole.slice(start), whole.slice(0, 0), whole.slice(start // 2, count // 2)]


tables = {f"every flat type {seed}": random_batches(seed, list(SAMPLE)) for seed in (1, 2, 3)}
tables |= {f"random {seed}": random_batches(seed) for seed in range(80)}
inputs = {name: write_stream(batches) for name, batches in tables.items()}
inputs["dictionary replaced"] = write_stream([words("a", "b"), words("c", None), words("b")])
inputs["dictionary deltas"] = growing
hole = pa.DictionaryArray.from_arrays(pa.array([1, 0, None]), pa.array(["a", None]))
inputs["null in a dictionary"] = write_stream([pa.record_batch([hole], names=["w"])])
inputs["two dictionaries"] = twins
inputs["31 lists"] = one(nested(31))
inputs["uint8 indices of 256 strings"] = one(many)
sink = pa.BufferOutputStream()
with pa.ipc.new_file(sink, steps[0].schema, options=deltas) as writer:
    for item in steps:
        writer.write_batch(item)
inputs["file with dictionary deltas"] = sink.getvalue().to_pybytes()
inputs |= {"file " + name: write_file(batches) for name, batches in tables.items()}
assert len(messages(growing)) == 7

# A few of them, with the values as PyArrow reads them, for the native tests.
kept = ("every flat type 1", "random 3", "random 4", "random 14", "random 24", "dictionary replaced",
        "dictionary deltas", "null in a dictionary", "31 lists", "file every flat type 2", "file with dictionary deltas",
        "uint8 indices of 256 strings")
lines = "".join(f"{name}\t{described(read_any(inputs[name]))}\t{b64encode(inputs[name]).decode()}\n" for name in kept)
fixture = fixtures / "values.tsv"
if write:
    fixture.write_text(lines)
else:
    assert fixture.read_text() == lines

with TemporaryDirectory() as directory:
    count = batch_count = 0
    for (name, data), (verdict, text) in zip(inputs.items(), values_of(inputs.values(), directory), strict=True):
        original = read_any(data)
        expected = described(original)
        assert (verdict, text) == ("ok", expected), (name, text[:300], expected[:300])
        batch_count += len(original)
        count += sum(item.num_rows * item.num_columns for item in original)
    print(f"PyArrow {pa.__version__} and XSH read the same {count} column values in {batch_count} batches "
          f"from {len(inputs)} streams and files")

    source, output = Path(directory, "in"), Path(directory, "out")
    for name, data in inputs.items():
        source.write_bytes(data)
        original = read_any(data)
        for form in ("rewrite", "archive"):
            done = subprocess.run(["xsh", "fixtures/show.xsh", form, source, output],
                                  capture_output=True, text=True, cwd=fixtures.parent)
            assert done.returncode == 0, (name, done.stderr)
            written = output.read_bytes()
            assert written.startswith(b"ARROW1") == (form == "archive")
            again = read_any(written)
            assert described(again) == described(original), name
            for left, right in zip(again, original, strict=True):
                assert left.schema.equals(pa.schema([part.with_type(plain(part.type)) for part in right.schema])), name
    print(f"PyArrow {pa.__version__} read those values back from {2 * len(inputs)} streams and files written by XSH")

    # Damage. Whatever PyArrow's full validation refuses, XSH has to refuse, and where both
    # accept they have to read the same values.
    random = Random(7)
    damaged = []
    bases = [inputs[name] for name in kept] + [one(item) for item in (blob, listed, pair, coded, moment, fixed)]
    for number in range(4000):
        data = bytearray(random.choice(bases))
        for _ in range(random.randint(1, 3)):
            at = random.randrange(len(data))
            data[at] = random.choice((0, 1, 4, 127, 128, 255, data[at] ^ (1 << random.randrange(8))))
        if random.random() < 0.05:
            del data[random.randrange(len(data)):]
        damaged.append(bytes(data))
    both = neither = stricter = 0
    reasons = {}
    for data, (verdict, text) in zip(damaged, values_of(damaged, directory), strict=True):
        try:
            expected = described(read_any(data))
        except (pa.ArrowException, OSError, UnicodeDecodeError) as problem:
            assert verdict == "err", (str(problem), text[:300], b64encode(data))
            neither += 1
            continue
        if verdict == "ok":
            assert text == expected, (text[:300], expected[:300], b64encode(data))
            both += 1
        else:
            stricter += 1
            reasons[text] = reasons.get(text, 0) + 1
    print(f"Of {len(damaged)} damaged inputs PyArrow and XSH refused {neither} and read {both} alike; "
          f"XSH alone refused {stricter}")
    for reason, times in sorted(reasons.items(), key=lambda item: -item[1]):
        print(f"  {times} {reason}")


def grouped(batches):
    """What PyArrow's group_by gives for each key."""
    whole = pa.Table.from_batches(batches)
    whole = whole.set_column(0, "key", whole["key"].cast(pa.string()))
    result = whole.group_by("key", use_threads=False).aggregate([
        ([], "count_all"), ("value", "count", pc.CountOptions(mode="only_null")), ("value", "sum"), ("value", "mean")])
    return {row[0]: list(row) for row in zip(*(result[name].to_pylist() for name in (
        "key", "count_all", "value_count", "value_sum", "value_mean")), strict=True)}


def demo(data, directory):
    source = Path(directory, "groups")
    source.write_bytes(data)
    return subprocess.run(["xsh", "demo/group.xsh", source, "key", "value"],
                          capture_output=True, text=True, cwd=fixtures.parent)


with TemporaryDirectory() as directory:
    random = Random(11)
    count = groups = 0
    for rows in (0, 1, 50, 1000, 10000, 100000):
        for kind, top in ((pa.int8(), 127), (pa.uint32(), 2**32 - 1), (pa.int64(), 2**45), (pa.uint64(), 2**45)):
            if rows > 10000 and kind != pa.int64():
                continue
            low = 0 if pa.types.is_unsigned_integer(kind) else -top - 1
            names = [None, "", "é\t\"", *(f"group {i}" for i in range(rows // 20))]
            keys = [random.choice(names) for _ in range(rows)]
            values = [None if random.random() < 0.3 or key == "group 1" else random.randint(low, top) for key in keys]
            for key_kind in (pa.string(), pa.dictionary(pa.int32(), pa.string())):
                whole = pa.record_batch([pa.array(keys, key_kind), pa.array(values, kind)], names=["key", "value"])
                parts = [whole.slice(0, rows // 3), whole.slice(rows // 3)]
                done = demo(write_stream(parts), directory)
                assert done.returncode == 0, done.stderr
                lines = [line.split("\t") for line in done.stdout.splitlines()]
                actual = [[loads(line[0]), *map(loads, line[1:])] for line in lines]
                # PyArrow does not keep the order of appearance, which the demo promises.
                found = grouped(parts)
                expected = [found[key] for key in dict.fromkeys(keys)]
                assert len(expected) == len(found)
                assert actual == expected, [pair for pair in zip(actual, expected) if pair[0] != pair[1]][:3]
                count += 1
                groups += len(actual)
    print(f"PyArrow {pa.__version__} and demo/group.xsh gave the same {groups} groups for {count} tables")

    # PyArrow's sum wraps around where the demo stops, so these have no reference value.
    for values, message in (([2**63 - 1, 1], "integer sum overflow"), ([-(2**63), -1], "integer sum overflow")):
        whole = pa.record_batch([pa.array(["a", "a"]), pa.array(values, pa.int64())], names=["key", "value"])
        done = demo(write_stream([whole]), directory)
        assert done.returncode == 3 and message in done.stderr, done


def computed(batch, positions, mask):
    """What take, filter and min_max of PyArrow give, as show.xsh prints it."""
    extremes = []
    for name, values in zip(batch.schema.names, batch.columns):
        kind = values.type
        if pa.types.is_integer(kind) or pa.types.is_floating(kind) or pa.types.is_temporal(kind):
            # min_max has no kernel for durations, so times are compared as the integers they hold.
            if pa.types.is_temporal(kind):
                values = values.view(pa.int32() if kind.bit_width == 32 else pa.int64())
            found = pc.min_max(values)
            pair = pa.array([found["min"].as_py(), found["max"].as_py()], values.type).view(kind)
            extremes.append(described([pa.record_batch([pair], names=[name])]))
        else:
            extremes.append("-")
    taken = [batch.take(pa.array(positions, pa.int64())), batch.filter(pa.array(mask, pa.bool_()))]
    return described(taken) + "\t" + " ".join(extremes)


with TemporaryDirectory() as directory:
    random = Random(13)
    words_of = lambda items: " ".join("n" if item is None else str(int(item)) for item in items)
    lines, expected = [], []
    for name, batches in tables.items():
        for item in batches[:2]:
            rows = item.num_rows
            positions = [None if not rows or random.random() < 0.2 else random.randrange(rows)
                         for _ in range(random.choice((0, 3, rows + 5)))]
            mask = [random.choice((True, False, None)) for _ in range(rows)]
            lines.append("\t".join((b64encode(write_stream([item])).decode(), words_of(positions), words_of(mask))))
            expected.append(computed(item, positions, mask))
    source = Path(directory, "computed")
    source.write_text("\n".join(lines) + "\n")
    done = subprocess.run(["xsh", "fixtures/show.xsh", "compute", source],
                          capture_output=True, text=True, cwd=fixtures.parent)
    assert done.returncode == 0, done.stderr
    for actual, wanted in zip(done.stdout.splitlines(), expected, strict=True):
        assert actual == wanted, (actual, wanted)
    print(f"PyArrow {pa.__version__} and XSH took, filtered and compared the rows of {len(expected)} batches alike")

if corpus:
    # The integration files hold every type in many versions of the format; the others are
    # inputs that once broke the C++ reader.
    found = sorted(path for folder in ("arrow-ipc-file", "arrow-ipc-stream")
                   for path in (corpus / "data" / folder).rglob("*")
                   if path.is_file() and not path.name.endswith((".json.gz", ".md")))
    assert found, corpus
    data = [path.read_bytes() for path in found]
    alike = 0
    refused = {"integration": [], "fuzz": []}
    reasons = {}
    unsupported = {
        "big-endian streams are unsupported", "compressed record batches are unsupported",
        "invalid IPC continuation marker", "only utf8 dictionaries are supported",
        "unsupported metadata version", "unsupported type id in schema",
    }
    with TemporaryDirectory() as directory:
        for path, item, (verdict, text) in zip(found, data, values_of(data, directory), strict=True):
            group = "integration" if "integration" in path.parts else "fuzz"
            try:
                batches = read_any(item)
            except (pa.ArrowException, OSError, UnicodeDecodeError) as problem:
                assert verdict == "err", (path, str(problem), text[:300])
                refused[group].append(path)
                continue
            if verdict == "ok":
                assert text == described(batches), path
                alike += 1
            else:
                assert text in unsupported, (path, text)
                reasons.setdefault((text, group), []).append(path.name)
    print(f"arrow-testing: PyArrow and XSH refused {sum(map(len, refused.values()))} of {len(found)} files and read {alike} alike; "
          f"XSH alone refused {sum(map(len, reasons.values()))}")
    for (reason, group), names in sorted(reasons.items()):
        print(f"  {len(names)} {group}: {reason}: {' '.join(sorted({name.split('.')[0] for name in names}))}")
    print(f"  refused by both: {len(refused['fuzz'])} fuzz, {len(refused['integration'])} integration")

"""Verify XSH output and regenerate independent PyArrow streams."""

from pathlib import Path
import sys

import pyarrow as pa

fixtures = Path(__file__).parent
write = sys.argv[1:] == ["--write"]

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
    "date64": one(pa.array([86400000], pa.date64())),
    "time32": one(pa.array([1], pa.time32("s"))),
    "duration": one(pa.array([1], pa.duration("s"))),
    "uint32": one(pa.array([4000000000], pa.uint32())),
    "uint64": one(pa.array([2**64 - 1], pa.uint64())),
    "float32": one(pa.array([1.0], pa.float32())),
    "empty float32": one(pa.array([], pa.float32())),
    "list": one(pa.array([[1]], pa.list_(pa.int32()))),
    "dictionary": one(pa.array(["a", "b"]).dictionary_encode()),
    "lz4 body": one(pa.array([7] * 100, pa.int64()), pa.ipc.IpcWriteOptions(compression="lz4")),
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

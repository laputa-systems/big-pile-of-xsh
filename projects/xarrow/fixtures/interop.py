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

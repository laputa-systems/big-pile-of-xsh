"""Verify XSH output and regenerate an independent PyArrow stream."""

from pathlib import Path
import sys

import pyarrow as pa

fixtures = Path(__file__).parent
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
if sys.argv[1:] == ["--write"]:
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
if sys.argv[1:] == ["--write"]:
    fixture.write_bytes(slices)
else:
    assert fixture.read_bytes() == slices
print(f"PyArrow {pa.__version__} verified four slices and {len(slices)} reference bytes")

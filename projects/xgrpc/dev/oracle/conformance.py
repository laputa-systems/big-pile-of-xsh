"""Run the scoped wire vectors with the pinned pure Python reference."""

from google import protobuf
from google.protobuf import descriptor_pb2, test_messages_proto3_pb2
from google.protobuf.internal import api_implementation
from google.protobuf.message import DecodeError

assert protobuf.__version__ == "8.39.0"
assert api_implementation.Type() == "python"
message = test_messages_proto3_pb2.TestAllTypesProto3
assert message.FromString(bytes.fromhex("08010802")).optional_int32 == 2
try:
    message.FromString(bytes.fromhex("0880"))
except DecodeError:
    pass
else:
    raise AssertionError("accepted truncated singular int32")
for wire in ("520201025003", "500152020203"):
    data = descriptor_pb2.FileDescriptorProto.FromString(bytes.fromhex(wire))
    assert list(data.public_dependency) == [1, 2, 3]
merged = descriptor_pb2.FieldDescriptorProto.FromString(bytes.fromhex("4202100142021801"))
assert merged.options.packed and merged.options.deprecated
assert merged.SerializeToString() == bytes.fromhex("420410011801")
print("Scalar, truncation, two packed mixtures and nested merge passed")

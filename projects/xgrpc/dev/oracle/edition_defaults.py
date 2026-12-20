from pathlib import Path

print("_PROTOBUF_INTERNAL_PYTHON_EDITION_DEFAULTS =", repr(Path("defaults").read_bytes()))

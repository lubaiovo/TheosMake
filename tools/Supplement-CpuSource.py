"""Restore original archive example scaffolding after the first CMake failure."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import tarfile

archive, source = (Path(value).resolve() for value in sys.argv[1:])
expected = "fa0c18481eccd9d7a5e27b6a2bf428a1fd7175f88f7f23980fe2676637f3135d"
hasher = hashlib.sha256()
with archive.open("rb") as stream:
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        hasher.update(block)
if hasher.hexdigest() != expected:
    raise ValueError("Wrong fixed source archive")
records = []
with tarfile.open(archive, "r|gz") as bundle:
    for item in bundle:
        parts = PurePosixPath(item.name).parts
        if len(parts) < 4 or parts[1] not in {"clang", "llvm"}:
            continue
        if parts[2] != "examples" and not (
                parts[2] not in {"test", "tests", "unittests", "docs", "benchmarks"} and
                any(part in {"test", "tests", "unittests", "docs", "benchmarks"}
                    for part in parts[3:-1])):
            continue
        if ".." in parts or not item.isfile():
            continue
        target = source.joinpath(*parts[1:])
        data = bundle.extractfile(item).read()
        if target.exists():
            if target.read_bytes() != data:
                raise ValueError("Refuse overwriting existing source: " + str(target))
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        records.append({"path": str(target.relative_to(source)), "bytes": len(data),
                        "sha256": hashlib.sha256(data).hexdigest()})
record = {"schema": 1, "status": "original-example-scaffolding-restored",
          "reason": "CMake enters clang/examples and configures nested utility test files with top-level tests disabled. Retained failed configure logs.",
          "archiveSHA256": expected, "files": records,
          "limits": "Only original archive example files restored. No production patch or original extraction record overwritten."}
output = source.parent / "source-scaffolding-supplement.json"
number = 1
while output.exists():
    number += 1
    output = source.parent / ("source-scaffolding-supplement-" + str(number) + ".json")
with output.open("x", encoding="utf-8") as stream:
    json.dump(record, stream, indent=2)
    stream.write("\n")
print(json.dumps({"status": record["status"], "files": len(records)}))

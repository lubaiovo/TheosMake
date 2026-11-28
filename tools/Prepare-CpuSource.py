"""Extract a checksum-pinned, independent LLVM build subset without symlinks."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import tarfile

archive = Path(sys.argv[1]).resolve()
destination = Path(sys.argv[2]).resolve()
expected = "fa0c18481eccd9d7a5e27b6a2bf428a1fd7175f88f7f23980fe2676637f3135d"
root_name = "llvm-project-d2c98bfaf312d5301b91854992ccf64e9fbb3a0d"
hasher = hashlib.sha256()
with archive.open("rb") as stream:
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        hasher.update(block)
if hasher.hexdigest() != expected:
    raise ValueError("Pinned LLVM archive hash differs")
destination.mkdir(parents=True, exist_ok=False)
excluded = {"test", "tests", "unittests", "docs", "benchmarks"}
omitted_links, file_count, total_bytes = [], 0, 0
with tarfile.open(archive, "r|gz") as bundle:
    for item in bundle:
        name = PurePosixPath(item.name)
        if not name.parts or name.parts[0] != root_name or ".." in name.parts:
            raise ValueError("Unexpected archive member: " + item.name)
        parts = name.parts[1:]
        if not parts or parts[0] not in {"llvm", "clang", "cmake", "third-party"}:
            continue
        # Nested utility tests include CMake configure inputs even when LLVM's
        # top-level test targets are disabled (e.g. mlgo-utils lit.site.cfg.in).
        if len(parts) > 1 and parts[1] in excluded:
            continue
        target = destination.joinpath(*parts)
        if item.isdir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        if item.issym() or item.islnk():
            omitted_links.append({"member": item.name, "target": item.linkname})
            continue
        if not item.isfile():
            raise ValueError("Unexpected special build input: " + item.name)
        target.parent.mkdir(parents=True, exist_ok=True)
        with bundle.extractfile(item) as source, target.open("xb") as output:
            shutil.copyfileobj(source, output, 1024 * 1024)
        if target.stat().st_size != item.size:
            raise ValueError("Extracted member length mismatch")
        file_count += 1
        total_bytes += item.size
record = {"schema": 1, "status": "clean-build-subset-extracted",
          "archive": str(archive), "archiveSHA256": expected,
          "sourceCommit": root_name.removeprefix("llvm-project-"),
          "destination": str(destination), "regularFiles": file_count,
          "bytes": total_bytes, "excludedTopLevelDirectoryNames": sorted(excluded),
          "omittedLinks": omitted_links,
          "limits": "Build subset only; no tests/docs/benchmarks. Example build scaffolding retained because Clang CMake enters it even with example targets off. Source files extracted verbatim, no GPU tree or hook copied."}
(destination.parent / "source-extraction.json").write_text(
    json.dumps(record, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"status": record["status"], "files": file_count,
                  "bytes": total_bytes, "omittedLinks": len(omitted_links)}))

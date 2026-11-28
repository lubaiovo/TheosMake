"""Extract a checksum-pinned, independent LLVM build subset without symlinks."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import tarfile

archive = Path(sys.argv[1]).resolve()
destination = Path(sys.argv[2]).resolve()
expected = "7c23c357bd0ec1ad3e24d2db9966c1be8dfd1b04c5763a9ce97aecc5e0d37c16"
root_name = "llvm-project-964c17a1ac3e06c843470dcaf1a14becc2e4d735"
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
        if not parts or parts[0] not in {"llvm", "lld", "libc", "libunwind", "cmake", "third-party"}:
            continue
        # Nested utility tests include CMake configure inputs even when LLVM's
        # top-level test targets are disabled (e.g. mlgo-utils lit.site.cfg.in).
        if len(parts) > 1 and parts[1] in excluded and not (parts[0] == "lld" and parts[1] == "docs") and parts[0] != "libc":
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
          "limits": "LLVM/LLD build subset with libc common utilities and libunwind headers. LLD docs scaffolding and libc inputs retained for CMake. Other top-level tests/docs/benchmarks omitted. Source files extracted verbatim."}
(destination.parent / "source-extraction.json").write_text(
    json.dumps(record, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"status": record["status"], "files": file_count,
                  "bytes": total_bytes, "omittedLinks": len(omitted_links)}))

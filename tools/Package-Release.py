"""Build the release ZIPs from a previous, verified runtime payload.

Run tools/Build-Helpers.ps1 first, then:
  python tools/Package-Release.py --base DIR --version 0.2.3 --output DIR

--base is an extracted runtime ZIP: Install.ps1, metadata.json, prerequisites/
and runtime/. It is only read. The output receives two archives, the runtime
and the optional Swift component, plus release.json with sizes and SHA-256.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
HELPERS = ["theosmake", "make", "nic", "rsync", "dpkg-deb", "fakeroot", "ld", "clang", "clang++", "install.exec",
           "install.copyFile", "swiftc", "generate-output-file-map", "parse-swiftc-output"]
MUTABLE = ("home/", "tmp/", "theos/.theos/")
POWERSHELL = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"


def extended(path: Path) -> Path:
    # SDK header paths can exceed MAX_PATH below a staging directory.
    raw = str(path.resolve())
    return path if raw.startswith("\\\\") else Path("\\\\?\\" + raw)


def digest(path: Path) -> str:
    with open(path, "rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def files_below(root: Path) -> list[tuple[str, Path]]:
    base = extended(root)
    found = [(p.relative_to(base).as_posix(), p) for p in base.rglob("*") if p.is_file()]
    return sorted(found, key=lambda item: item[0])


def records(root: Path, skip) -> list[dict]:
    selected = [(name, path) for name, path in files_below(root) if not skip(name)]
    with ThreadPoolExecutor(8) as pool:
        hashes = list(pool.map(lambda item: digest(item[1]), selected))
    return [{"path": name, "size": path.stat().st_size, "sha256": value} for (name, path), value in zip(selected, hashes)]


def write_json(path: Path, value) -> None:
    path.write_text(json.dumps(value, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8-sig"))


def copy_tree(source: Path, target: Path, *excluded: Path) -> None:
    command = ["robocopy", str(source), str(target), "/E", "/MT:8", "/R:1", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP"]
    if excluded:
        command += ["/XD", *map(str, excluded)]
    if subprocess.run(command, stdout=subprocess.DEVNULL).returncode >= 8:
        raise SystemExit(f"Copy failed: {source}")


def compress(root: str, output: str) -> dict:
    base = extended(Path(root))
    with zipfile.ZipFile(output, "x", zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for path in sorted(base.rglob("*")):
            name = path.relative_to(base).as_posix()
            if path.is_file():
                archive.write(path, name)
            elif not any(path.iterdir()):
                archive.write(path, name + "/")
    with zipfile.ZipFile(output) as archive:
        broken = archive.testzip()
        names = [entry.filename.casefold() for entry in archive.infolist()]
        size = sum(entry.file_size for entry in archive.infolist())
    if broken or len(names) != len(set(names)):
        raise RuntimeError(f"Invalid archive {output}: {broken or 'duplicate names'}")
    path = Path(output)
    return {"asset": path.name, "bytes": path.stat().st_size, "sha256": digest(path), "uncompressedBytes": size, "entries": len(names)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", required=True, type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--allow-dirty", action="store_true", help="package uncommitted sources (test builds only)")
    args = parser.parse_args()
    base, output = args.base.resolve(), args.output.resolve()
    if output.exists():
        raise SystemExit("Choose a new output directory; nothing is overwritten.")
    if output.is_relative_to(base) or base.is_relative_to(output):
        raise SystemExit("Output and base must not contain each other.")
    git = lambda *a: subprocess.check_output(["git", "-C", str(PROJECT), *a], text=True).strip()
    if git("status", "--porcelain") and not args.allow_dirty:
        raise SystemExit("Commit the sources first, so the release names the code it was built from.")
    helper, settings = PROJECT / "build/theosmake.exe", PROJECT / "build/theosmake-settings.exe"
    reported = subprocess.check_output([str(helper), "version"], text=True).split()[-1]
    if reported != args.version:
        raise SystemExit(f"build/theosmake.exe is {reported}; run Build-Helpers.ps1 for {args.version}.")
    newest = max(p.stat().st_mtime for p in (PROJECT / "cmd").rglob("*") if p.is_file() and p.suffix != ".syso")
    if min(helper.stat().st_mtime, settings.stat().st_mtime) < newest:
        raise SystemExit("The helpers are older than cmd/; run Build-Helpers.ps1 again.")

    print("Checking the base payload...", flush=True)
    source = base / "runtime"
    recorded = read_json(source / "runtime-manifest.json")["files"]
    component = source / "toolchains/swift/component.json"
    if component.is_file():
        recorded += [{**entry, "path": "toolchains/swift/" + entry["path"]} for entry in read_json(component)["files"]]
    skip_base = lambda name: name in ("runtime-manifest.json", ".theosmake-install.json", "toolchains/swift/component.json") or name.startswith(MUTABLE)
    key = lambda entry: (entry["path"], entry["size"], entry["sha256"].lower())
    changed = {key(e) for e in recorded} ^ {key(e) for e in records(source, skip_base)}
    if changed:
        raise SystemExit(f"Base payload differs from its manifest: {sorted(changed)[:5]}")

    stage, swift = output / "stage-runtime", output / "stage-swift"
    runtime = stage / "runtime"
    print("Copying into staging...", flush=True)
    stage.mkdir(parents=True)
    copy_tree(source, runtime, source / "home", source / "tmp", source / "toolchains/swift", source / "toolchains/obfuscation")
    copy_tree(source / "toolchains/swift", swift)
    copy_tree(base / "prerequisites", stage / "prerequisites")
    for name in ("home", "tmp"):
        (runtime / name).mkdir(exist_ok=True)
    for name in ("runtime-manifest.json", ".theosmake-install.json"):
        (runtime / name).unlink(missing_ok=True)
    for name in HELPERS:
        shutil.copyfile(helper, runtime / "bin" / f"{name}.exe")
    for name in ("theosmake", "make", "nic"):
        shutil.copyfile(helper, runtime / "shims" / f"{name}.exe")
    for directory in ("bin", "shims"):
        shutil.copyfile(settings, runtime / directory / "theosmake-settings.exe")
    (runtime / "toolchain/windows/iphone/bin/clang++.exe").unlink(missing_ok=True)
    subprocess.run([str(POWERSHELL), "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(PROJECT / "tools/Patch-MakeSpeed.ps1"),
                    "-RuntimeDirectory", str(runtime)], check=True)
    for target in (stage, runtime):
        shutil.copyfile(PROJECT / "Uninstall.ps1", target / "Uninstall.ps1")
    shutil.copyfile(PROJECT / "Install.ps1", stage / "Install.ps1")
    (stage / "tools").mkdir()
    shutil.copyfile(PROJECT / "tools/Test-Prerequisites.ps1", stage / "tools/Test-Prerequisites.ps1")

    commit = git("rev-parse", "HEAD") + ("-dirty" if args.allow_dirty else "")
    marker = read_json(runtime / ".theosmake-runtime.json")
    swift_version = read_json(PROJECT / "native/swift-support/toolchain.lock.json")["swiftVersion"]
    marker.pop("swiftCompilerVersion", None)
    marker.update(version=args.version, prepared=datetime.now(timezone.utc).isoformat(), sourceCommit=commit, swiftComponent="optional")
    write_json(runtime / ".theosmake-runtime.json", marker)

    licenses = swift / "licenses"
    licenses.mkdir(exist_ok=True)
    for name in ("LICENSE-SWIFT.txt", "README.md", "toolchain.lock.json"):
        shutil.copyfile(PROJECT / "native/swift-support" / name, licenses / name)
    swift_files = records(swift, lambda name: name == "component.json")
    write_json(swift / "component.json", {"schema": 1, "id": "theosmake-swift", "version": swift_version, "files": swift_files})
    runtime_files = records(runtime, lambda name: name == "runtime-manifest.json" or name.startswith(MUTABLE))
    write_json(runtime / "runtime-manifest.json", {"schema": 1, "files": runtime_files})
    (stage / "README.txt").write_text(
        f"TheosMake {args.version} - Windows native iOS build environment.\n"
        "Install using TheosMake Manager 0.3.1 or later, or Install.ps1.\n"
        "Swift is an optional component, installed from the manager.\n"
        "https://github.com/lubaiovo/TheosMake\n", encoding="utf-8")
    metadata = read_json(base / "metadata.json")
    metadata.pop("swiftCompilerVersion", None)
    metadata.update(runtimeVersion=args.version, runtimeFiles=len(runtime_files), minimumFreeBytes=3 << 30, uncompressedBytes=0)
    content = sum(path.stat().st_size for _, path in files_below(stage) if path.name != "metadata.json" or path.parent.name != "stage-runtime")
    for _ in range(4):  # The file records a total which includes itself.
        write_json(stage / "metadata.json", metadata)
        metadata["uncompressedBytes"] = content + (stage / "metadata.json").stat().st_size

    print("Compressing...", flush=True)
    with ProcessPoolExecutor(2) as pool:
        jobs = [pool.submit(compress, str(stage), str(output / f"TheosMake-Runtime-{args.version}.zip")),
                pool.submit(compress, str(swift), str(output / f"TheosMake-Swift-{swift_version}-win-x64.zip"))]
        runtime_zip, swift_zip = [job.result() for job in jobs]
    if runtime_zip["uncompressedBytes"] != metadata["uncompressedBytes"]:
        raise SystemExit("Recorded uncompressed size is wrong.")
    release = {"schema": 1, "version": args.version, "sourceCommit": commit, "runtime": runtime_zip,
               "swift": {"version": swift_version, "files": len(swift_files), **swift_zip}}
    write_json(output / "release.json", release)
    print(json.dumps(release, indent=1))


if __name__ == "__main__":
    sys.exit(main())

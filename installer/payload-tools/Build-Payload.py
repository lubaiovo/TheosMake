"""Build an offline, ordinary ZIP for the native TheosMake installer.

Only reads the validated CPU runtime. Never packages an installed user's home,
credentials, device address, mutable build outputs or installation ownership.
Python is a build-time dependency only; it is not required on the target PC.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import zipfile


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while block := f.read(1024 * 1024):
            h.update(block)
    return h.hexdigest()


def json_write(path: Path, data: object) -> None:
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def long_path(path: Path) -> Path:
    # SDK paths can exceed MAX_PATH once placed under the staging directory.
    # Use Win32 extended paths even on systems without LongPathsEnabled.
    raw = str(path)
    if os.name == "nt" and not raw.startswith("\\\\?\\"):
        return Path("\\\\?\\UNC\\" + raw[2:]) if raw.startswith("\\\\") else Path("\\\\?\\" + raw)
    return path


def excluded(relative: str) -> bool:
    return relative in {
        "runtime-manifest.json", ".theosmake-install.json",
        ".theosmake-cpu-candidate.json", "theos/lib/libhello.dylib",
    } or relative.startswith(("home/", "tmp/", "theos/.theos/"))


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runtime", required=True, type=Path)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--vc-redist", required=True, type=Path)
    parser.add_argument("--stage", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    runtime, source, stage, output = [p.resolve() for p in (args.runtime, args.source, args.stage, args.output)]
    if stage.exists() or output.exists():
        raise SystemExit("Stage/output already exists; choose new paths (no files are overwritten).")
    for root in (runtime, source):
        if stage == root or stage.is_relative_to(root) or root.is_relative_to(stage):
            raise SystemExit("Stage must be separate from source/runtime.")
    runtime, source, stage, output = [long_path(p) for p in (runtime, source, stage, output)]
    marker = json.loads((runtime / ".theosmake-runtime.json").read_text(encoding="utf-8-sig"))
    if marker.get("backend") != "win32":
        raise SystemExit("Expected validated native Win32 runtime.")
    sdks = sorted((runtime / "theos/sdks").glob("iPhoneOS*.sdk/SDKSettings.plist"))
    if not sdks:
        raise SystemExit("Offline complete edition requires an existing Windows-ready SDK.")
    manifest = json.loads((runtime / "runtime-manifest.json").read_text(encoding="utf-8-sig"))
    print("Validating source runtime manifest...", flush=True)
    for entry in manifest["files"]:
        relative = entry["path"]
        path = runtime / relative
        if excluded(relative):
            continue
        if not path.is_file() or path.is_symlink() or path.stat().st_size != entry["size"] or digest(path).lower() != entry["sha256"].lower():
            raise SystemExit(f"Source runtime differs from validated manifest: {relative}")
    declared = {entry["path"] for entry in manifest["files"] if not excluded(entry["path"])}
    actual = {p.relative_to(runtime).as_posix() for p in runtime.rglob("*") if p.is_file() and not excluded(p.relative_to(runtime).as_posix())}
    if declared != actual:
        raise SystemExit(f"Unmanifested/missing source files: {sorted(declared ^ actual)[:10]}")
    # Verify the redistributable before copying. Never execute its installer here.
    vc_path = args.vc_redist.resolve()
    ps = os.path.join(os.environ["SystemRoot"], "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
    signature_script = "$ErrorActionPreference='Stop'; Import-Module ($PSHOME+'/Modules/Microsoft.PowerShell.Security/Microsoft.PowerShell.Security.psd1'); $s=Get-AuthenticodeSignature -LiteralPath $env:THEOSMAKE_BUILD_VC; if($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation(?:,|$)'){throw 'Redistributable signature invalid'}; [ordered]@{status=[string]$s.Status;subject=$s.SignerCertificate.Subject;thumbprint=$s.SignerCertificate.Thumbprint}|ConvertTo-Json -Compress"
    env = dict(os.environ, THEOSMAKE_BUILD_VC=str(vc_path))
    signature = json.loads(subprocess.check_output([ps, "-NoProfile", "-NonInteractive", "-Command", signature_script], env=env, text=True, encoding="utf-8-sig"))
    stage.mkdir(parents=True)
    target = stage / "runtime"
    target.mkdir()
    print("Copying payload into isolated staging directory...", flush=True)
    for path in sorted(runtime.rglob("*")):
        if path.is_symlink() or path.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise SystemExit(f"Reparse point cannot be packaged: {path}")
        relative = path.relative_to(runtime).as_posix()
        if excluded(relative):
            continue
        destination = target / relative
        if path.is_dir():
            destination.mkdir(parents=True, exist_ok=True)
        else:
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(path, destination)
    (target / "home").mkdir(exist_ok=True)
    (target / "tmp").mkdir(exist_ok=True)
    marker["sdk"] = sdks[0].parent.name
    marker["sdkRequired"] = False
    marker["distribution"] = "local-offline-installer"
    json_write(target / ".theosmake-runtime.json", marker)
    shutil.copy2(Path(__file__).resolve().parent / "Install.ps1", stage / "Install.ps1")
    shutil.copy2(source / "Uninstall.ps1", stage / "Uninstall.ps1")
    (stage / "tools").mkdir()
    shutil.copy2(source / "tools/Test-Prerequisites.ps1", stage / "tools/Test-Prerequisites.ps1")
    (stage / "prerequisites").mkdir()
    shutil.copy2(vc_path, stage / "prerequisites/vc_redist.x64.exe")
    vc_hash = digest(vc_path)
    vc_source = {
        "url": "https://aka.ms/vc14/vc_redist.x64.exe",
        "documentation": "https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist",
        "sha256": vc_hash, "signature": signature,
        "note": "Unmodified Microsoft redistributable. Install only if the required native C++ runtime is missing; no .NET runtime is bundled.",
    }
    json_write(stage / "prerequisites/source.json", vc_source)
    json_write(target / "licenses/installer-runtime-provenance.json", {
        "schema": 1, "sourceRuntimeManifestSHA256": digest(runtime / "runtime-manifest.json"),
        "theosCommit": marker.get("theosCommit"), "runtimeVersion": marker["version"],
        "sdkSource": "User-provided Windows-ready SDK copied unchanged from the validated local CPU candidate.",
        "sdkDirectory": sdks[0].parent.name,
        "excluded": ["mutable home/tmp/build state", "installation ownership", "old local CPU candidate record", "test libhello.dylib"],
    })
    sdk_settings = plistlib.loads(sdks[0].read_bytes())
    metadata = {
        "schema": 1, "runtimeVersion": marker["version"], "containsSDK": True,
        "sdkName": sdks[0].parent.name, "sdkSettingsVersion": sdk_settings.get("Version"),
        "uncompressedBytes": 0, "runtimeFiles": 0,
        "vcRedistSHA256": vc_hash, "vcRedistSignaturePublisher": "Microsoft Corporation",
        "minimumFreeBytes": 3 * 1024 ** 3,
        "distribution": "local-private-offline", "sdkRedistributionAuthorizationVerified": False,
    }
    (stage / "README-LOCAL.txt").write_text(
        "TheosMake native Windows offline environment\n"
        "This local complete edition includes the user's existing iPhoneOS SDK without changing its files.\n"
        "SDK directory name and SDKSettings.plist version can differ; inspect metadata.json for both.\n"
        "This is a local/private build. Before publishing a package, check redistribution permissions for all bundled components, including the SDK.\n"
        "A no-SDK public edition must offer SDK selection instead of claiming a complete offline environment.\n"
        "No credentials, SSH known_hosts, device IP or .NET runtime are included.\n"
        "Install.ps1 uses Windows PowerShell 5.1 already included in supported Windows 10/11 x64.\n",
        encoding="utf-8")
    files = sorted(p for p in target.rglob("*") if p.is_file())
    runtime_entries = [{"path": p.relative_to(target).as_posix(), "size": p.stat().st_size, "sha256": digest(p)} for p in files]
    json_write(target / "runtime-manifest.json", {"schema": 1, "files": runtime_entries})
    metadata["runtimeFiles"] = len(runtime_entries)
    all_files = sorted(p for p in stage.rglob("*") if p.is_file())
    base_size = sum(p.stat().st_size for p in all_files)
    for _ in range(6):
        json_write(stage / "metadata.json", metadata)
        metadata["uncompressedBytes"] = base_size + (stage / "metadata.json").stat().st_size
    json_write(stage / "metadata.json", metadata)
    print(json.dumps(metadata, ensure_ascii=False), flush=True)
    output.parent.mkdir(parents=True, exist_ok=True)
    print("Compressing one stream (one CPU core)...", flush=True)
    with zipfile.ZipFile(output, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as archive:
        for p in sorted(stage.rglob("*")):
            relative = p.relative_to(stage).as_posix()
            if p.is_file():
                archive.write(p, relative)
            elif not any(p.iterdir()):
                archive.write(p, relative + "/")
    print("Verifying archive CRCs and paths...", flush=True)
    with zipfile.ZipFile(output) as archive:
        failed = archive.testzip()
        if failed:
            raise SystemExit(f"Archive CRC error: {failed}")
        names = [i.filename.casefold() for i in archive.infolist()]
        if len(names) != len(set(names)):
            raise SystemExit("Windows case-insensitive duplicate archive entries.")
        recorded_size = sum(i.file_size for i in archive.infolist())
        if recorded_size != metadata["uncompressedBytes"]:
            raise SystemExit("Uncompressed metadata size mismatch.")
    result = {"schema": 1, "payloadSHA256": digest(output), "payloadBytes": output.stat().st_size,
              "uncompressedBytes": recorded_size, "archiveEntries": len(names), "crcVerified": True,
              "runtimeManifestFiles": len(runtime_entries), "vcSignature": signature,
              "sourceRuntimeManifestSHA256": digest(runtime / "runtime-manifest.json")}
    json_write(output.with_suffix(".verification.json"), result)
    output.with_suffix(output.suffix + ".sha256").write_text(result["payloadSHA256"] + "  " + output.name + "\n", encoding="ascii")
    print(json.dumps(result), flush=True)


if __name__ == "__main__":
    main()

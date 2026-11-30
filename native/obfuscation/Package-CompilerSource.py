# SPDX-License-Identifier: LicenseRef-Hikari-AGPL-3.0-Exceptions
"""Prepare and verify a complete compiler source release, without building LLVM."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import datetime
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import uuid
import zipfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--base', type=Path, required=True)
parser.add_argument('--development', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--powershell', required=True)
args = parser.parse_args()
BASE, DEV, OUTPUT = args.base.resolve(), args.development.resolve(), args.output.resolve()
NAME = 'TheosMake-Obfuscation-0.2.0-source'
LICENSE = 'LicenseRef-Hikari-AGPL-3.0-Exceptions'
PINNED_BASE = {
    'llvm/lib/Analysis/ScalarEvolution.cpp': '05BAC8BF9719B4F381CAC193FC27B4877B029BA564428B580A3E2EB632C80BF6',
    'llvm/lib/Analysis/TheosSCEVFlatEqCache.h': '68C069380D5174DE3FD88C2E78485E4134289E03C7B8692E7890E4197EA4AC7F',
    'clang/lib/CodeGen/CGExprConstant.cpp': '95B9F88D7580E5A0B08A47A5ACFA4D30AE1D50936E72779B80AEFEAB6B1563FC',
}
EDITED = {'clang/lib/CodeGen/BackendUtil.cpp', 'clang/lib/CodeGen/CMakeLists.txt'}


def sha(path, algorithm='sha256'):
    h = hashlib.new(algorithm)
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest().upper()


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def source_hashes(directory):
    paths = sorted(p for p in directory.rglob('*') if p.is_file())
    with ThreadPoolExecutor(max_workers=8) as pool:
        checks = list(pool.map(sha, paths))
    return {p.relative_to(directory).as_posix(): h for p, h in zip(paths, checks)}


def copy_file(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)


if OUTPUT.exists():
    raise RuntimeError('Refusing to overwrite an existing source archive')
for relative, expected in PINNED_BASE.items():
    if sha(BASE / relative) != expected:
        raise RuntimeError('CPU/PAC source identity changed: ' + relative)
print('Hashing complete original compiler source', flush=True)
base_files = source_hashes(BASE)
if set(p.parts[0] for p in map(Path, base_files)) != {'llvm', 'clang', 'cmake', 'third-party'}:
    raise RuntimeError('Unexpected top-level compiler source layout')
record_path = DEV.parent.parent / '.work/obfuscation/compiler/build-record.json'
record = json.loads(record_path.read_text(encoding='utf-8-sig'))
for kind, stem in [('ollvm', 'TheosOLLVM'), ('hikari', 'TheosHikari')]:
    current = sha(DEV / kind / (stem + '.cpp'))
    entries = [item for item in record['inputs'] if Path(item['path']).name == stem + '.cpp']
    if len(entries) != 1 or current != entries[0]['sha256'].upper():
        raise RuntimeError('Pass source does not match the recorded release compiler: ' + stem)
if sha(BASE / 'clang/lib/CodeGen/BackendUtil.cpp') != record['backendSourceSHA256'].upper():
    raise RuntimeError('Base BackendUtil does not match recorded compiler')
if sha(Path(record['compiler'])) != record['sha256'].upper():
    raise RuntimeError('Recorded compiler executable hash changed')
OUTPUT.parent.mkdir(parents=True, exist_ok=True)
STAGING = OUTPUT.parent / ('.source-staging-' + datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%d-%H%M%S') + '-' + uuid.uuid4().hex[:8])
ROOT = STAGING / NAME
ROOT.mkdir(parents=True, exist_ok=False)
print('Snapshotting port sources and licenses', flush=True)
for kind in ('ollvm', 'hikari'):
    for source in (DEV / kind).rglob('*'):
        relative = source.relative_to(DEV / kind)
        if not source.is_file() or any(part in ('reports', '__pycache__') for part in relative.parts):
            continue
        if source.suffix.lower() not in ('.cpp', '.h', '.c', '.mm', '.ps1', '.py', '.md', '.txt', '.json'):
            continue
        copy_file(source, ROOT / 'ports' / kind / relative)
for name in ('Build-Compiler.ps1', 'Prepare-CompilerSource.ps1', 'Build-Obfuscation.ps1', 'Build-CompilerSource.ps1', 'Package-CompilerSource.py'):
    copy_file(DEV / name, ROOT / name)
copy_file(DEV / 'CompilerSource-README.md', ROOT / 'README.md')
copy_file(DEV / 'CompilerSource-README.md', ROOT / 'CompilerSource-README.md')
for kind in ('llvm-cpu', 'llvm-arm64e-vptr'):
    origin = DEV / 'source/native' / kind
    for source in origin.rglob('*'):
        if source.is_file() and '__pycache__' not in source.parts and source.name != 'applied-source.json':
            copy_file(source, ROOT / 'patches' / kind / source.relative_to(origin))
copy_file(DEV / 'hikari/LICENSE-HIKARI.md', ROOT / 'licenses/HIKARI.md')
copy_file(DEV / 'ollvm/LICENSE-OBFUSCATOR.TXT', ROOT / 'licenses/OLLVM.txt')
copy_file(DEV / 'ollvm/LLVM-LICENSE.TXT', ROOT / 'licenses/OLLVM-LLVM.txt')
copy_file(BASE / 'llvm/LICENSE.TXT', ROOT / 'licenses/LLVM.txt')
copy_file(BASE / 'clang/LICENSE.TXT', ROOT / 'licenses/Clang.txt')
print(f'Copying {len(base_files):,} LLVM/Clang/CMake/third-party source files to an isolated staging tree', flush=True)
process = subprocess.run([args.powershell, '-NoProfile', '-File', str(ROOT / 'Prepare-CompilerSource.ps1'), '-BaseSourceDirectory', str(BASE), '-OutputSourceDirectory', str(ROOT / 'llvm-project'), '-PassDirectory', str(ROOT / 'ports')], capture_output=True, encoding='utf-8', errors='replace')
if process.returncode:
    raise RuntimeError('Source preparation failed: ' + process.stdout + process.stderr)
print(process.stdout.strip(), flush=True)
prepared = ROOT / 'llvm-project'
prepared_hashes = source_hashes(prepared)
for relative, expected in base_files.items():
    if relative not in EDITED and prepared_hashes[relative] != expected:
        raise RuntimeError('Unexpected staged base-source mutation: ' + relative)
for relative, expected in PINNED_BASE.items():
    if sha(prepared / relative) != expected:
        raise RuntimeError('Staging changed a CPU/PAC fix: ' + relative)
backend = (prepared / 'clang/lib/CodeGen/BackendUtil.cpp').read_text(encoding='utf-8')
cmake = (prepared / 'clang/lib/CodeGen/CMakeLists.txt').read_text(encoding='utf-8')
for stem in ('TheosOLLVM', 'TheosHikari'):
    if f'register{stem}(PB);' not in backend or f'TheosObfuscation/{stem}.cpp' not in cmake:
        raise RuntimeError('Incomplete conventional CMake pass integration: ' + stem)
    match = 'ollvm' if stem == 'TheosOLLVM' else 'hikari'
    if sha(prepared / f'clang/lib/CodeGen/TheosObfuscation/{stem}.cpp') != sha(ROOT / f'ports/{match}/{stem}.cpp'):
        raise RuntimeError('Pass copy mismatch: ' + stem)
manifest = {
    'schema': 1, 'name': NAME, 'version': '0.2.0',
    'scope': 'Every existing source file in llvm, clang, cmake and third-party from the recorded compiler base; no prebuilt archives required for a full CMake build.',
    'upstream': {'repository': 'https://github.com/L1ghtmann/llvm-project', 'commit': 'd2c98bfaf312d5301b91854992ccf64e9fbb3a0d'},
    'combinedCompilerLicense': LICENSE, 'baseSourceFileCount': len(base_files),
    'recordedCompilerSHA256': record['sha256'].upper(),
    'recordedBaseCompilerSHA256': record['baseCompilerSHA256'].upper(),
    'sourceChangesAlreadyIncluded': PINNED_BASE,
    'integration': {p: {'baseSHA256': base_files[p], 'packagedSHA256': sha(prepared / p)} for p in sorted(EDITED)},
    'passes': {kind: {'sourceSHA256': sha(ROOT / f'ports/{kind}/{stem}.cpp'), 'headerSHA256': sha(ROOT / f'ports/{kind}/{stem}.h')} for kind, stem in [('ollvm', 'TheosOLLVM'), ('hikari', 'TheosHikari')]},
    'validationScope': 'Source completeness, exact hashes, isolated integration, ZIP CRC/content verification and personal-path exclusion. Full fresh LLVM build is not claimed.',
    'excluded': ['original LLVM/Clang test/docs trees absent from the build-source extraction', 'unrelated monorepo projects', 'SDKs', 'executables and build archives', 'private reports', 'separately distributed TheosMake helper/install source'],
}
write_json(ROOT / 'source-manifest.json', manifest)
(ROOT / 'LICENSE.md').write_text('# Compiler integration license\n\nThe combined Hikari-containing compiler and new integration are distributed under the exact Hikari AGPLv3 terms and exceptions in [licenses/HIKARI.md](licenses/HIKARI.md). Hikari: https://github.com/HikariObfuscator/Hikari ; upstream terms: https://github.com/HikariObfuscator/Hikari/wiki/License . SPDX reference: `'+LICENSE+'`.\n\nOriginal LLVM, Clang, OLLVM and third-party source retain all respective notices. See their LICENSE files and `source.spdx.json`. This does not override the license of the separately distributed MIT TheosMake helper.\n', encoding='utf-8')

# Do not silently sanitize source code. If a private path is accidentally
# selected, fail and correct the allowlist before producing a release ZIP.
personal_path = re.compile(rb'(?i)c:[/\\]+users[/\\]+' + re.escape(Path.home().name.encode('utf-8')) + rb'(?:[/\\]|\b)')
files = sorted(p for p in ROOT.rglob('*') if p.is_file())
for path in files:
    if personal_path.search(path.read_bytes()):
        raise RuntimeError('Personal source-workspace path found in payload: ' + path.relative_to(ROOT).as_posix())
    if path.suffix.lower() in ('.exe', '.dll', '.pdb', '.obj', '.lib', '.pyc'):
        relative = path.relative_to(ROOT).as_posix()
        original = relative.removeprefix('llvm-project/')
        # Upstream lit includes Python/empty test fixtures with .exe names.
        # Preserve those original source files exactly, but no build outputs.
        if not (relative.startswith('llvm-project/llvm/utils/lit/tests/') and original in base_files and not path.read_bytes().startswith(b'MZ')):
            raise RuntimeError('Unexpected compiled artifact: ' + relative)
print('Generating source checksums and SPDX document', flush=True)
hashes = {p.relative_to(ROOT).as_posix(): {'sha256': sha(p), 'sha1': sha(p, 'sha1'), 'bytes': p.stat().st_size} for p in files}
namespace = 'https://theosmake.invalid/spdx/obfuscation-0.2.0/' + hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
components = [
    ('compiler', NAME, LICENSE, 'NOASSERTION', lambda p: True),
    ('llvm', 'LLVM-Clang-base', 'Apache-2.0 WITH LLVM-exception', 'https://github.com/L1ghtmann/llvm-project', lambda p: p.startswith('llvm-project/') and '/TheosObfuscation/' not in p),
    ('ollvm', 'OLLVM-adaptation', 'NCSA', 'https://github.com/obfuscator-llvm/obfuscator', lambda p: p.startswith('ports/ollvm/') or p.endswith('/TheosOLLVM.cpp') or p.endswith('/TheosOLLVM.h')),
    ('hikari', 'Hikari-adaptation', LICENSE, 'https://github.com/HikariObfuscator/Hikari', lambda p: p.startswith('ports/hikari/') or p.endswith('/TheosHikari.cpp') or p.endswith('/TheosHikari.h')),
]
spdx_files = []
for index, (name, checks) in enumerate(hashes.items()):
    spdx_files.append({'fileName': './' + name, 'SPDXID': f'SPDXRef-File-{index}', 'checksums': [{'algorithm': 'SHA256', 'checksumValue': checks['sha256'].lower()}, {'algorithm': 'SHA1', 'checksumValue': checks['sha1'].lower()}], 'licenseConcluded': 'NOASSERTION', 'copyrightText': 'NOASSERTION'})
packages, relationships = [], [{'spdxElementId': 'SPDXRef-DOCUMENT', 'relationshipType': 'DESCRIBES', 'relatedSpdxElement': 'SPDXRef-Package-compiler'}]
for ident, name, license_id, download, predicate in components:
    selected = [(i, path, info) for i, (path, info) in enumerate(hashes.items()) if predicate(path)]
    verification = hashlib.sha1(''.join(sorted(info['sha1'].lower() for _, _, info in selected)).encode('ascii')).hexdigest()
    packages.append({'name': name, 'SPDXID': 'SPDXRef-Package-' + ident, 'versionInfo': '0.2.0' if ident == 'compiler' else 'pinned-source', 'downloadLocation': download, 'filesAnalyzed': True, 'packageVerificationCode': {'packageVerificationCodeValue': verification}, 'licenseDeclared': license_id, 'licenseConcluded': 'NOASSERTION', 'copyrightText': 'NOASSERTION'})
    for i, _, _ in selected:
        relationships.append({'spdxElementId': 'SPDXRef-Package-' + ident, 'relationshipType': 'CONTAINS', 'relatedSpdxElement': f'SPDXRef-File-{i}'})
    if ident != 'compiler':
        relationships.append({'spdxElementId': 'SPDXRef-Package-compiler', 'relationshipType': 'CONTAINS', 'relatedSpdxElement': 'SPDXRef-Package-' + ident})
spdx = {'spdxVersion': 'SPDX-2.3', 'dataLicense': 'CC0-1.0', 'SPDXID': 'SPDXRef-DOCUMENT', 'name': NAME, 'documentNamespace': namespace, 'creationInfo': {'creators': ['Tool: TheosMake-Package-CompilerSource'], 'created': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}, 'packages': packages, 'files': spdx_files, 'relationships': relationships, 'hasExtractedLicensingInfos': [{'licenseId': LICENSE, 'name': 'Hikari AGPLv3 with original upstream exceptions and attribution conditions', 'extractedText': (ROOT / 'licenses/HIKARI.md').read_text(encoding='utf-8'), 'seeAlsos': ['https://github.com/HikariObfuscator/Hikari/wiki/License']}]}
write_json(ROOT / 'source.spdx.json', spdx)
hashes['source.spdx.json'] = {'sha256': sha(ROOT / 'source.spdx.json')}
(ROOT / 'SHA256SUMS').write_text(''.join(f"{info['sha256'].lower()}  {name}\n" for name, info in sorted(hashes.items())), encoding='utf-8')
print(f'Compressing {len(hashes)+1:,} source-package files', flush=True)
with zipfile.ZipFile(OUTPUT, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as archive:
    for i, path in enumerate(sorted(p for p in ROOT.rglob('*') if p.is_file()), 1):
        archive.write(path, NAME + '/' + path.relative_to(ROOT).as_posix())
        if i % 3000 == 0:
            print(f'Compressed {i:,} files', flush=True)
print('Verifying every ZIP entry and source hash', flush=True)
with zipfile.ZipFile(OUTPUT) as archive:
    for info in archive.infolist():
        relative = info.filename[len(NAME) + 1:]
        expected = hashes[relative]['sha256'] if relative in hashes else sha(ROOT / relative)
        if hashlib.sha256(archive.read(info)).hexdigest().upper() != expected:
            raise RuntimeError('ZIP content mismatch: ' + relative)
after_base_hashes = source_hashes(BASE)
for relative, expected in base_files.items():
    if after_base_hashes.get(relative) != expected:
        raise RuntimeError('Original build source changed while packaging: ' + relative)
if set(after_base_hashes) != set(base_files):
    raise RuntimeError('Original source file inventory changed while packaging')
result = {'schema': 1, 'status': 'pass', 'archive': OUTPUT.name, 'sha256': sha(OUTPUT), 'bytes': OUTPUT.stat().st_size, 'payloadFiles': len(hashes) + 1, 'baseSourceFilesPreserved': len(base_files), 'originalSourceUnchanged': True, 'cpuAndPACSourceHashesVerified': True, 'allZipEntriesHashVerified': True, 'privateWorkspacePathsFound': 0, 'fullLLVMBuildRun': False, 'compilerSHA256': record['sha256'].upper(), 'spdxFile': 'source.spdx.json', 'stagingDirectoryName': STAGING.name}
write_json(OUTPUT.with_suffix('.verification.json'), result)
OUTPUT.with_suffix('.zip.sha256').write_text(result['sha256'].lower() + '  ' + OUTPUT.name + '\n', encoding='ascii')
print(json.dumps(result, indent=2), flush=True)

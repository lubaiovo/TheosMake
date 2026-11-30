# TheosMake Obfuscation 0.2.0 — compiler corresponding source

This archive contains the complete locally used LLVM/Clang build-source trees
for the separate native Windows obfuscation compiler, including the CPU SCEV
storage change, arm64e constant-vptr signing fix, and adapted OLLVM/Hikari passes.
It is a source release, not an SDK, installer, or prebuilt compiler.

The LLVM base is L1ghtmann/llvm-project commit
`d2c98bfaf312d5301b91854992ccf64e9fbb3a0d` (Clang 19.0.0git).
`source-manifest.json` records the compiler identity and exact source hashes.
`SHA256SUMS` checks every payload file; `source.spdx.json` records SPDX component
identities, checksums, and license references. Upstream license notices remain
in their original source locations.

## Contents

- `llvm-project/llvm`, `clang`, `cmake`, `third-party`: every file in the
  compiler's existing extracted build-source trees, with the two documented
  integration edits applied only to this archive's staged copy.
- `llvm-project/clang/lib/CodeGen/TheosObfuscation`: the real adapted pass source
  compiled into clangCodeGen by the included normal CMake configuration.
- `ports/ollvm` and `ports/hikari`: pass source, fixed upstream references,
  licenses, original algorithm/reference files, and finite test programs.
- `patches/llvm-cpu` and `patches/llvm-arm64e-vptr`: the existing CPU/PAC patch
  provenance and source scaffolding; both patches are already present in
  `llvm-project` and must not be applied a second time.
- `Build-Compiler.ps1`: normal full CMake/Ninja build entry point.
- `Prepare-CompilerSource.ps1`: optional integration into a **new copy** of a
  compatible source tree. It refuses to modify an existing output directory.
- `Build-Obfuscation.ps1`: the original incremental-link construction script,
  for the historical workspace layout with existing matching LLVM libraries.
  The full build below does not require those libraries.

The original extraction omits LLVM/Clang `test` and `docs` trees and unrelated
monorepo projects. Those are not build inputs for this configuration. No source
file is omitted from any of the four locally used build-source trees. The CMake
configuration disables tests, examples, documentation, ARC migration and the
static analyzer to match the released compiler's base configuration. LLVM's
individual tools and backends in the existing source trees remain present.

The archive excludes personal build reports, caches, private paths, binaries,
Apple SDKs, Microsoft SDK/compiler binaries, and the separately distributed
TheosMake helper/install source. The standalone Mach-O linker is a separate
component and is not linked into this Hikari-containing Clang compiler.

## Build on Windows

Requirements: native x64 Windows, Visual Studio C++ x64 tools and a compatible
Windows SDK/UCRT, CMake, Ninja, Python 3, and sufficient disk/RAM for a full LLVM
build. No POSIX runtime or virtual machine is required. These normal system
build prerequisites are not bundled in the source archive.

Open an **x64 Native Tools PowerShell** with `cl`, the SDK include/lib paths,
`cmake`, `ninja` and `python` available, then run from the extracted directory:

```powershell
./Build-Compiler.ps1 -Jobs 8
```

To inspect generation first:

```powershell
./Build-Compiler.ps1 -Jobs 8 -ConfigureOnly
cmake --build build --target clang --parallel 8
```

Alternatively, pass `-MsvcDirectory` and `-WindowsSdkPackages` when using the
Microsoft NuGet SDK layout. The script accepts explicit CMake, Ninja, Python
paths and `-WindowsSdkVersion`. With NuGet packages, the directory must contain
`microsoft.windows.sdk.cpp/c` and `microsoft.windows.sdk.cpp.x64/c`.

Equivalent ordinary CMake invocation from an initialized x64 MSVC environment:

```powershell
cmake -S llvm-project/llvm -B build -G Ninja `
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS=/utf-8 -DCMAKE_CXX_FLAGS=/utf-8 `
  -DLLVM_ENABLE_PROJECTS=clang '-DLLVM_TARGETS_TO_BUILD=AArch64;X86' `
  -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_DOCS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF `
  -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_ENABLE_ASSERTIONS=OFF `
  -DLLVM_ENABLE_EH=OFF -DLLVM_ENABLE_RTTI=OFF `
  -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF `
  -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_TERMINFO=OFF `
  -DCLANG_ENABLE_ARCMT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF `
  -DCLANG_BUILD_EXAMPLES=OFF
cmake --build build --target clang --parallel 8
```

Result: `build/bin/clang.exe`. For an Apple target, provide a separately obtained
iOS SDK and suitable Mach-O linker. arm64e code generation uses the source's
existing PAC support. A host compiler build is not an iPhone execution test.

The prepared tree contains the integrated CMake source list and both PassBuilder
registrations. A second copy can be prepared without touching that tree:

```powershell
./Prepare-CompilerSource.ps1 -BaseSourceDirectory ./llvm-project `
  -OutputSourceDirectory ./new-source -PassDirectory ./ports
```

## Licensing

The combined compiler and newly supplied integration are distributed under the
Hikari AGPLv3 terms and the exact upstream Hikari exceptions/conditions preserved
in `licenses/HIKARI.md`. Hikari is acknowledged with links in
`ports/hikari/SOURCE.md`; the license document is also preserved beside its
source. This is represented by the custom SPDX identifier
`LicenseRef-Hikari-AGPL-3.0-Exceptions`; it does not invent a standard SPDX
exception identifier or replace the actual text.

LLVM/Clang retain their Apache-2.0 WITH LLVM-exception notices and their nested
third-party licenses. OLLVM retains its University of Illinois/NCSA and HEIG-VD
notices. These notices are preserved rather than overwritten. New integration
licensing does not relicense the separately distributed MIT TheosMake helper.
The Hikari text includes its ordinary compiled-user-program exception.

This package was assembled and checked without a new full LLVM compile. The
release compiler was constructed from the recorded matching LLVM libraries plus
independent replacement integration/pass objects. CMake source generation and
translation-unit checks must be reported separately from a complete fresh LLVM
build; no bit-for-bit rebuild is asserted.

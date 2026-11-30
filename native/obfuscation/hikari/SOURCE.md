# Hikari LLVM 19 port

This directory contains a TheosMake adaptation of four Hikari transformations,
not the complete historical Hikari compiler. The official project is
<https://github.com/HikariObfuscator/Hikari>.

Pinned upstream:

- Hikari release_80: `ecdf30fa1a4635a76c3b528a41eb48d791f4be95`.
- Hikari Core: `077f07964aa5cbdaf4efaa48ed5d7939596d9a0c`.
- Hikari Headers: `02526ac3f771d4861c7a20a44aa5a7c49e0d3af3`.
- Hikari wiki license snapshot: `3d8326120100bd17de01740512ebbb601198a03e`.

`upstream/` preserves the original four implementation files used as the
porting reference. `LICENSE-HIKARI.md` preserves the official wiki license text:
AGPLv3 with the Hikari exceptions and attribution conditions. The compiler
component containing these transformations retains these terms; the existing
TheosMake MIT notice does not replace them. The upstream exception leaves
ordinary compiled user programs unrestricted.

## Implemented transformations

`llvm::registerTheosHikari(PassBuilder&)` installs a module pass in LLVM 19's new
pass manager. It runs once: pipeline start at O0, optimizer last at other levels.

| Option | Behavior |
| --- | --- |
| `-mllvm -hikari` | C string encryption and eligible direct call wrappers |
| `-mllvm -enable-strcry` | C string encryption only |
| `-mllvm -enable-funcwra` | Call wrappers only |
| `-mllvm -enable-splitobf` | Basic block splitting |
| `-mllvm -enable-indibran` | Volatile indirect branch tables |
| `-mllvm -enable-allobf` | All four transformations above |
| `-mllvm -fw_prob=100` | Percentage of eligible calls wrapped; default 30 |
| `-mllvm -fw_times=2` | Wrapper layers; 1..4, default 2 |
| `-mllvm -split_num=2` | Maximum splits per eligible block; 1..10 |
| `-mllvm -hikari-seed=4919` | Reproducible PRNG seed; default 4919 |
| `-mllvm -hikari-stats` | Print actual transformation counts |

This port intentionally does not register unsupported historical options such
as AntiClassDump or function-call configuration files. It does not silently
treat unsupported options as implemented.

## Changes from historical Hikari

- Replaced legacy ModulePass/CallSite and typed-pointer APIs with LLVM 19 APIs.
- Call wrappers preserve the function type, calling convention, parameter and
  return ABI attributes. Intrinsics, variadic calls, musttail calls, operand
  bundles, convergent calls, and special inalloca/preallocated/Swift arguments
  are skipped. Generated functions copy target and pointer authentication
  attributes from the caller. This addresses important defects in the old
  implementation marked broken in its own scheduler.
- Indirect branches use per-branch tables without shared cross-function mutable
  pass state. Both CFG transformations skip EH-personality functions and all
  functions lacking `nounwind`, preserving unwind state ranges. Indirect
  branches also skip entry-block targets. Generated functions inherit unwind
  table, frame-pointer, target and pointer-authentication settings.
- String encryption only accepts local ordinary C strings whose entire use
  graph can be traced to eligible instructions. It excludes ObjC/CFString
  metadata, vtables, global initializer tables, aliases, TLS, annotations,
  custom sections and non-byte strings.
- A generated per-string helper lazily decrypts the original static storage
  before a consuming function uses it. Acquire/release atomics coordinate
  concurrent calls; the helper makes no library or operating-system calls.
  There is no dependency on constructor ordering or a worker thread. Decrypted
  pointers retain static lifetime. The decoder is not designed for reentrant
  asynchronous signal handlers that interrupt their own first decryption.
- The old string pass's racy per-function status and plaintext duplication are
  not retained. Since lazy decoding adds synchronization and writes, inferred
  memory/nosync/speculatable attributes are conservatively removed from module
  functions and call sites. ABI attributes are retained.
- `__attribute__((annotate("nohikari")))` opts a function out. The historical
  `nofw`, `nosplit`, `noindibr`, and `nostrenc` annotations also opt out of the
  corresponding transformation. A string shared with an opted-out function is
  conservatively left unchanged.

No changes are made to existing authenticated pointer constants or the Mach-O
arm64e ABI. Compiler/linker tests still need to confirm each target and final
Theos package; successful compilation alone is not iPhone execution validation.

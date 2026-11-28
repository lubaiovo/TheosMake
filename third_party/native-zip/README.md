# Native ZIP provenance

`tools/Install-NativeZip.ps1` installs only the exact `zip.exe` from the locked
w64devkit 2.11.0 x64 distribution. It checks the binary, original Dockerfile,
version file and manual against `provenance.json` before changing a candidate.
The optional distribution archive is checked against its existing lock hash.
The original recipe pins tugz 1.3.0 and its source archive SHA-256; this is a
copy of that distribution's binary, not a claim that TheosMake rebuilt it.

The candidate receives the exact `zip -L` license output, upstream Dockerfile,
version and manual, this provenance record, and the adaptation script under
`licenses/native-zip/`. Its PE imports are KERNEL32 and SHELL32, with no MSYS,
Cygwin or Linux runtime.

The Windows build rejects `-y` (POSIX symlink storage) with exit status 16.
The precise IPA rule adaptation removes that unsupported option, preserves
the upstream filename and compression-level selection, includes hidden/system
resources (`-S`), and always creates a new archive. It recreates `Payload`
before copying `Applications` to avoid nested or stale files, propagates shell
errors, cleans a failed temporary archive and replaces the final IPA only
after ZIP succeeds. Existing valid IPAs survive a failed replacement.

ZIPOPT/ZIP environment defaults are cleared for this recipe so they cannot
change its required options. The normal `zip` command keeps its upstream CLI.
The IPA is a standard ZIP containing `Payload/<app>.app`, not a renamed Debian
archive. Validation covers host-side archive contents and the Mach-O signature;
it does not establish device installation, provisioning, or POSIX symlink
preservation. Win32 archive metadata uses Windows attributes rather than
claiming Unix executable-mode equivalence.

The pinned upstream Theos selects this format with `make package
PACKAGE_FORMAT=ipa`. Its internal `_THEOS_PACKAGE_FORMAT` is derived from
`PACKAGE_FORMAT` or the target-specific `iphone_PACKAGE_FORMAT`;
`THEOS_PACKAGE_FORMAT` is not an upstream selector. The test checks a dry-run
IPA recipe before compiling so a successful default Debian package cannot pass
as IPA coverage.

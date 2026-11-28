This is a standard Theos `library.mk` fixture. Its two C translation units use
one shared header and expose two external functions. The default
`NativeArchive_LINKAGE_TYPE=both` requests a dylib and a static archive; passing
`NativeArchive_LINKAGE_TYPE=static` requests only the archive.

The Makefile does not substitute an `ar` recipe. Theos's archive rule uses its
normal `TARGET_LIBTOOL -static` command and normal architecture handling.

`tools/Test-ArchiveCompatibility.ps1` prepares isolated build/package/no-op and
header-dependency verification. Support remains pending until that script has
actually passed against the candidate runtime; this fixture is not proof of
device execution.

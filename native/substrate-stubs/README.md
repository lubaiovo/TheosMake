# Substrate link declarations

The two `*.upstream.tbd` files are unmodified declarations from Theos' pinned
`theos/lib` commit. `source.lock.json` records the original Git blobs, SHA256,
install names, architectures and all 11 exports.

`tools/Repair-SubstrateSdk.ps1` translates these inputs to TAPI v4 for both
framework lookup and `-lsubstrate`, preserving all upstream declarations. It
removes only the recognized old four-symbol Mach-O placeholder from an explicit
uninstalled 0.1.3 candidate. It refuses unknown binaries or older installs.
The single Theos vendor preflight is changed to require the text declaration,
so removing the old placeholder does not trigger a false missing-vendor error.

These are **link-time declarations**, not implementations of any hooking API.
The real compatible hook runtime must exist on the target iPhone. The TAPI files
are not copied to a tweak's package. No ElleKit runtime is required on the
Windows host to perform this linking; a project that explicitly calls additional
ElleKit APIs must provide those declarations separately.

`tools/Test-SubstrateCompatibility.ps1` creates an isolated test runtime, applies
the repair, and tests rootful/rootless framework and `-lsubstrate` links against
all 11 declarations. It verifies unresolved imports and dylib dependency names,
then checks that an undeclared symbol fails. It does not install a package or
test an iPhone. Two isolated DEBs are inspected to ensure they contain only the
probe dylib and no framework implementation or text link declaration.
The tested architecture is arm64; the other upstream target
declarations are preserved but are not claimed runtime-tested.

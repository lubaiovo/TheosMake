# Third-party provenance

TheosMake uses the components pinned in `dependencies.lock.json`. The generated
runtime `licenses/` directory contains upstream notices, license texts, Theos
submodule notices, the w64devkit build recipe, and its Make/BusyBox patches.

| Component | Source and status |
| --- | --- |
| Theos and Logos | https://github.com/theos/theos at the locked revision; local changes are made by `tools/Patch-Theos.ps1` and the Perl wrappers in `tools/Prepare-DevelopmentRuntime.ps1`. |
| Native GNU Make / BusyBox | BusyBox and the Make compiler / two execution patches come from https://github.com/skeeto/w64devkit v2.11.0. Make 4.4.1 is built from the locked GNU source archive using UCRT, the retained execution patches, the UTF-8 directory adapter in `native/make`, and `assets/utf8.manifest`. Its build recipe is `tools/Build-NativeMake.ps1`. The upstream Dockerfile describes the original w64devkit build, not this modified Make binary. |
| LLVM / LLD / ldid / OpenSSL binaries | https://github.com/Leeksov/theos-windows/releases/tag/v1.0.0. The archive is pinned by SHA-256. The bundled Clang reports L1ghtmann fork revision d2c98bfaf312d5301b91854992ccf64e9fbb3a0d. Exact binary-to-source correspondence and all transitive notices still need a distribution review. The collected LLVM, OpenSSL and ldid license texts are reference texts; they do not by themselves establish that correspondence. |
| Strawberry Perl | Locked portable release; complete upstream `licenses/` tree retained, including notices for components not included in this reduced runtime. |
| Go runtime / howett.net/plist | Included in the native helper; license texts retained. Go toolchain is a build dependency only. |
| Apple SDK | Supplied by the user. Default local release omits it. No SDK redistribution permission is asserted. |

This is a local experimental build, not a legally reviewed public binary release.
Source links are provenance, not a substitute for fulfilling corresponding-source
obligations when redistributing copyleft binaries. Do not treat this file as
permission to redistribute Apple SDKs or third-party binaries.

License text reference URLs:

- https://raw.githubusercontent.com/rmyorston/busybox-w32/FRP-6354-g5f09fb446/LICENSE
- https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-19.1.0/llvm/LICENSE.TXT
- https://raw.githubusercontent.com/openssl/openssl/openssl-3.0.0/LICENSE.txt
- https://raw.githubusercontent.com/ProcursusTeam/ldid/master/COPYING

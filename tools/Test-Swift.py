"""Build fresh Swift fixtures without writing libraries into the runtime."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import zipfile

PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--runtime", required=True, type=Path)
parser.add_argument("--output", type=Path, default=PROJECT / ".work/swift-tests")
parser.add_argument("--with-obfuscation", action="store_true")
options = parser.parse_args()
WORK = options.output.resolve()
RUNTIME = options.runtime.resolve()
RUN = WORK / "tests" / time.strftime("matrix-%Y%m%d-%H%M%S")
REPORT = WORK / "reports" / RUN.name
RUN.mkdir(parents=True)
REPORT.mkdir(parents=True)
PRIVATE_LIB = RUN / "private-theos-lib"
shutil.copytree(RUNTIME / "theos/lib", PRIVATE_LIB)
ENV = dict(os.environ)
ENV.pop("THEOSMAKE_SWIFT_ROOT", None)
ENV.update(THEOSMAKE_COMPILER="standard", THEOSMAKE_SETTINGS=str(WORK / "test-settings.json"))
RESULTS: list[dict] = []


def save(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8", newline="\n")


def command(name: str, args: list[str], cwd=RUN, expected=0) -> str:
    started = time.monotonic()
    process = subprocess.run(args, cwd=cwd, env=ENV, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, timeout=360)
    data = process.stdout.decode("utf-8", errors="replace")
    save(REPORT / f"{name}.log", data)
    item = dict(name=name, exit=process.returncode, expected=expected,
                seconds=round(time.monotonic()-started, 3), command=args)
    RESULTS.append(item)
    print(f"{name}: exit={process.returncode}, {item['seconds']}s", flush=True)
    save(REPORT / "results.json", json.dumps(RESULTS, indent=2, ensure_ascii=False))
    if (expected == 0 and process.returncode != 0) or (expected != 0 and process.returncode == 0):
        raise AssertionError(f"{name} failed\n{data[-9000:]}")
    return data


def make(name: str, folder: Path, *args: str, expected=0) -> str:
    return command(name, [str(RUNTIME / "shims/make.exe"), "-j2",
                         f"THEOS_LIBRARY_PATH={PRIVATE_LIB.as_posix()}", *args], folder, expected)


def objects(folder: Path) -> dict[str, tuple[str, int]]:
    return {str(p.relative_to(folder)): (hashlib.sha256(p.read_bytes()).hexdigest(), p.stat().st_mtime_ns)
            for p in (folder / ".theos/obj").rglob("*.o")}


def inspect(name: str, path: Path, minimum="14.0.0") -> dict:
    data = json.loads(command(name, [str(RUNTIME / "bin/theosmake.exe"), "inspect-macho", str(path)]))
    architectures = data["architectures"]
    assert {a["architecture"] for a in architectures} == {"arm64", "arm64e"}, data
    for a in architectures:
        assert a["minimumOS"] == minimum and a["platform"] == 2, a
        assert a["signed"] and a["signature"]["pageHashesValid"], a
        assert "/usr/lib/swift/libswiftCore.dylib" in a["libraries"], a
    return data


pure = RUN / "pure"
save(pure / "Makefile", """TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
THEOSMAKE_COMPILER = standard
include $(THEOS)/makefiles/common.mk
LIBRARY_NAME = SwiftHello
SwiftHello_FILES = Logic.swift 目录/运算.swift
include $(THEOS)/makefiles/library.mk
""")
save(pure / "Logic.swift", """@_cdecl("theos_swift_add")
public func add(_ a: Int32, _ b: Int32) -> Int32 { a + b }
@_cdecl("theos_swift_sum")
public func sum(_ n: Int32) -> Int32 { Array(0..<n).reduce(0,+) }
""")
save(pure / "目录/运算.swift", """@_cdecl("theos_swift_identity")
public func identity(_ x: Int32) -> Int32 { x }
""")
make("pure-clean-build", pure)
inspect("pure-inspect", pure / ".theos/obj/debug/theosmake-standard/SwiftHello.dylib")
before = objects(pure)
make("pure-noop", pure)
assert objects(pure) == before, "No-op rebuilt objects"

save(pure / "Logic.swift", (pure / "Logic.swift").read_text(encoding="utf-8").replace("a + b", "a + b + 1"))
make("pure-edit", pure)
after = objects(pure)
assert after != before, "Source edit did not rebuild"
assert {k: v for k, v in before.items() if "运算.swift" in k} == {k: v for k, v in after.items() if "运算.swift" in k}, "Unchanged Chinese source was recompiled"
assert not any("malformed dependencies file" in p.read_text(encoding="utf-8") for p in REPORT.glob("*.log")), "Swift incremental dependency reader failed"
before = after
save(pure / "目录/运算.swift", (pure / "目录/运算.swift").read_text(encoding="utf-8").replace("{ x }", "{ x + 1 }"))
make("pure-chinese-source-edit", pure)
after = objects(pure)
assert after != before, "Chinese source edit did not rebuild"
assert {k: v for k, v in before.items() if "Logic.swift" in k} == {k: v for k, v in after.items() if "Logic.swift" in k}, "Unchanged ASCII source was recompiled"
missing = next(p for p in (pure / ".theos/obj").rglob("*.o") if "arm64e" in str(p))
missing.unlink()
make("pure-deleted-object", pure)
assert missing.exists(), "Deleted object was not recovered"
save(pure / "Bad.swift", "public func broken() { this_does_not_exist() }\n")
original = (pure / "Makefile").read_text(encoding="utf-8")
save(pure / "Makefile", original.replace("Logic.swift 目录/运算.swift", "Logic.swift 目录/运算.swift Bad.swift"))
errors = make("pure-invalid-source", pure, expected=1)
assert "this_does_not_exist" in errors and "error:" in errors, errors
save(pure / "Makefile", original)
make("pure-error-recovery", pure)
make("pure-release-multiple-files", pure, "FINALPACKAGE=1")
inspect("pure-release-inspect", pure / ".theos/obj/theosmake-standard/SwiftHello.dylib")

unicode_project = RUN / "中文 工程"
shutil.copytree(pure, unicode_project, ignore=shutil.ignore_patterns(".theos", "packages", "Bad.swift"))
make("unicode-project-build", unicode_project)
before = objects(unicode_project)
save(unicode_project / "Logic.swift", (unicode_project / "Logic.swift").read_text(encoding="utf-8").replace("a + b + 1", "a + b + 2"))
log = make("unicode-project-edit", unicode_project)
assert "malformed dependencies file" not in log
after = objects(unicode_project)
assert after != before
assert {k: v for k, v in before.items() if "运算.swift" in k} == {k: v for k, v in after.items() if "运算.swift" in k}, "Unicode project disabled incremental compilation"

mixed = RUN / "mixed"
save(mixed / "Makefile", """TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
THEOSMAKE_COMPILER = standard
include $(THEOS)/makefiles/common.mk
LIBRARY_NAME = SwiftMixed
SwiftMixed_FILES = Entry.m Features.swift
SwiftMixed_SWIFT_BRIDGING_HEADER = Bridge.h
SwiftMixed_FRAMEWORKS = UIKit Foundation
SwiftMixed_CFLAGS = -fobjc-arc
include $(THEOS)/makefiles/library.mk
""")
save(mixed / "Bridge.h", """#include <stdint.h>
static inline int32_t bridgeIncrement(int32_t value) { return value + 1; }
""")
save(mixed / "Entry.m", """#import <Foundation/Foundation.h>
#import "SwiftMixed-Swift.h"
int32_t call_swift_from_objc(int32_t n) { return [SwiftGreeter compute:n]; }
""")
save(mixed / "Features.swift", """import Foundation
import UIKit
@objc(SwiftGreeter)
public final class SwiftGreeter: NSObject {
    @objc(compute:) public static func compute(_ value: Int32) -> Int32 { bridgeIncrement(value) }
    @objc public static func title() -> NSString { "Native Swift" }
    @objc public static func makeView() -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 120, height: 60))
        view.backgroundColor = UIColor.systemBlue
        return view
    }
    @objc public static func timestamp() -> Double { Date().timeIntervalSince1970 }
}
""")
make("mixed-clean-build", mixed)
inspect("mixed-inspect", mixed / ".theos/obj/debug/theosmake-standard/SwiftMixed.dylib")
before = objects(mixed)
make("mixed-noop", mixed)
assert objects(mixed) == before, "Mixed no-op rebuilt objects"
save(mixed / "Bridge.h", (mixed / "Bridge.h").read_text().replace("value + 1", "value + 2"))
make("mixed-bridge-change", mixed)
assert objects(mixed) != before, "Bridge header change did not rebuild Swift"
save(mixed / "control", """Package: dev.theosmake.swift-mixed
Name: SwiftMixed
Version: 1.0.0
Architecture: iphoneos-arm
Description: Native Windows Swift integration test
Maintainer: TheosMake
Author: TheosMake
Section: Development
""")
make("mixed-release-package", mixed, "package", "FINALPACKAGE=1")
packages = list((mixed / "packages").glob("*.deb"))
assert packages
command("mixed-deb-inspect", [str(RUNTIME / "bin/theosmake.exe"), "inspect-deb", str(packages[-1])])
if options.with_obfuscation:
    make("mixed-hikari", mixed, "THEOSMAKE_COMPILER=hikari")
    inspect("mixed-hikari-inspect", mixed / ".theos/obj/debug/theosmake-hikari/SwiftMixed.dylib")
    make("mixed-ollvm", mixed, "THEOSMAKE_COMPILER=ollvm")
    inspect("mixed-ollvm-inspect", mixed / ".theos/obj/debug/theosmake-ollvm/SwiftMixed.dylib")
make("mixed-rootless", mixed, "package", "THEOS_PACKAGE_SCHEME=rootless", "FINALPACKAGE=1")
packages = list((mixed / "packages").glob("*iphoneos-arm64.deb"))
assert packages
deb = json.loads(command("mixed-rootless-inspect", [str(RUNTIME / "bin/theosmake.exe"), "inspect-deb", str(packages[-1])]))
assert any(e["name"].endswith("/var/jb/usr/lib/SwiftMixed.dylib") for e in deb["entries"]["data.tar.gz"])

tool = RUN / "swift-tool"
save(tool / "Makefile", """TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
THEOSMAKE_COMPILER = standard
include $(THEOS)/makefiles/common.mk
TOOL_NAME = SwiftTool
SwiftTool_FILES = main.swift
include $(THEOS)/makefiles/tool.mk
""")
save(tool / "main.swift", 'import Foundation\nprint("TheosMake Swift", Date().timeIntervalSince1970)\n')
make("swift-tool-build", tool, "FINALPACKAGE=1")
inspect("swift-tool-inspect", tool / ".theos/obj/theosmake-standard/SwiftTool")

app = RUN / "swift-app"
shutil.copytree(PROJECT / "examples/hello-application/Resources", app / "Resources")
save(app / "Makefile", """TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
THEOSMAKE_COMPILER = standard
include $(THEOS)/makefiles/common.mk
APPLICATION_NAME = SwiftApp
SwiftApp_FILES = App.swift
SwiftApp_FRAMEWORKS = UIKit Foundation
SwiftApp_RESOURCE_DIRS = Resources
include $(THEOS)/makefiles/application.mk
""")
plist = (app / "Resources/Info.plist").read_text()
save(app / "Resources/Info.plist", plist.replace("NativeHelloApp", "SwiftApp"))
save(app / "App.swift", """import UIKit
@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        controller.view.backgroundColor = UIColor.systemBlue
        window?.rootViewController = controller
        window?.makeKeyAndVisible()
        return true
    }
}
""")
save(app / "control", """Package: dev.theosmake.swift-app
Name: SwiftApp
Version: 1.0.0
Architecture: iphoneos-arm
Description: Native Windows Swift application test
Maintainer: TheosMake
Author: TheosMake
Section: Development
""")
make("swift-app-ipa", app, "package", "FINALPACKAGE=1", "PACKAGE_FORMAT=ipa")
ipas=list((app / "packages").glob("*.ipa"))
assert ipas
with zipfile.ZipFile(ipas[-1]) as archive:
    binary=next(n for n in archive.namelist() if n.endswith(".app/SwiftApp"))
    extracted=REPORT / "SwiftApp"
    extracted.write_bytes(archive.read(binary))
inspect("swift-app-inspect", extracted)

# Regress existing native C/C++/Objective-C/Logos build and packaging paths.
for fixture in ("hello-tweak", "hello-tool", "hello-library"):
    folder = RUN / fixture
    shutil.copytree(PROJECT / "examples" / fixture, folder,
                    ignore=shutil.ignore_patterns(".theos", "packages"))
    make(f"regression-{fixture}", folder, "package", "ARCHS=arm64 arm64e", "FINALPACKAGE=1")
    assert list((folder / "packages").glob("*.deb"))

swift_tweak = RUN / "swift-tweak"
shutil.copytree(PROJECT / "examples/swift-tweak", swift_tweak)
make("logos-swift-package", swift_tweak, "package", "FINALPACKAGE=1")
inspect("logos-swift-inspect", swift_tweak / ".theos/obj/theosmake-standard/SwiftTweak.dylib")
make("logos-swift-rootless", swift_tweak, "package", "THEOS_PACKAGE_SCHEME=rootless", "FINALPACKAGE=1")
assert list((swift_tweak / "packages").glob("*iphoneos-arm64.deb"))

assert not any("malformed dependencies file" in p.read_text(encoding="utf-8") for p in REPORT.glob("*.log")), "Swift incremental dependency reader failed"
save(REPORT / "complete.json", json.dumps({"passed":True,"run":str(RUN),"cases":len(RESULTS)},indent=2))
print(f"Completed {len(RESULTS)} cases: {REPORT}", flush=True)

# Swift Windows host integration

The Swift compiler is extracted from Apple's signed Swift 6.1.2 Windows release;
the extension never executes its installer or modifies the user's global Swift
installation. TheosMake's C / Objective-C compiler remains separate.

`apinotes/Dispatch.apinotes` is from the Swift project's `swift-5.8-RELEASE` tag,
commit `f9611bc8e745b1b9a98d494236adb6d6c739fe97`, matching the Swift interfaces in
the bundled iPhoneOS16.5 SDK. It restores Swift import names such
as `DispatchQueue` when the SDK copy does not contain Dispatch API notes.

Source: https://github.com/swiftlang/swift/blob/f9611bc8e745b1b9a98d494236adb6d6c739fe97/apinotes/Dispatch.apinotes

SHA-256: `b354c48b4da0c515870e9e1c5280b0cb62e7cdb1302b91957048c17ff657481a`.
License: [Swift license](LICENSE-SWIFT.txt).

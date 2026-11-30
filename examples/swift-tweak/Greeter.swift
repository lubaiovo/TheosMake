import Foundation

@objc(TheosSwiftGreeter)
public final class Greeter: NSObject {
    @objc public static func message() -> String {
        "TheosMake native Swift"
    }
}

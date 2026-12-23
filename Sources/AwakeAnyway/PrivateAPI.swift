import AppKit

/// macOS has no public call for either of these, so they are looked up at run time. If Apple removes one, that feature
/// stops working and everything else carries on.
@MainActor
enum BuiltInDisplay {
    private typealias Getter = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let framework = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let getter = symbol("DisplayServicesGetBrightness", in: framework, as: Getter.self)
    private static let setter = symbol("DisplayServicesSetBrightness", in: framework, as: Setter.self)

    /// nil while the built-in display is off, for example when the lid is closed and an external display is in use.
    static var brightness: Float? {
        guard let id, let getter else { return nil }
        var value: Float = 0
        return getter(id, &value) == 0 ? value : nil
    }

    @discardableResult
    static func setBrightness(_ value: Float) -> Bool {
        guard let id, let setter else { return false }
        return setter(id, value) == 0
    }

    private static var id: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
}

@MainActor
enum LoginSession {
    private typealias Lock = @convention(c) () -> Int32
    private static let lockScreen = symbol(
        "SACLockScreenImmediate", in: "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", as: Lock.self)

    static var isLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static func lock() {
        _ = lockScreen?()
    }
}

private func symbol<Function>(_ name: String, in path: String, as type: Function.Type) -> Function? {
    guard let library = dlopen(path, RTLD_LAZY), let address = dlsym(library, name) else { return nil }
    return unsafeBitCast(address, to: type)
}

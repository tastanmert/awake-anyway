// Runs as root, started by launchd when the app connects. It can do one thing: turn system sleep off while the app
// keeps asking for it, and back on afterwards. It takes no paths, commands or values from the app.
import Foundation
import IOKit
import AwakeCore
import os

let log = Logger(subsystem: MugIdentity.helper, category: "helper")

struct PowerSetting: SleepSwitch {
    func isSleepDisabled() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }

    func setSleepDisabled(_ disabled: Bool) -> Bool {
        let pmset = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        pmset.standardOutput = FileHandle.nullDevice
        pmset.standardError = FileHandle.nullDevice
        do { try pmset.run() } catch {
            log.error("pmset did not start: \(error.localizedDescription, privacy: .public)")
            return false
        }
        pmset.waitUntilExit()
        let succeeded = pmset.terminationStatus == 0
        log.notice("disablesleep \(disabled ? 1 : 0, privacy: .public): \(succeeded ? "ok" : "failed", privacy: .public)")
        return succeeded
    }
}

struct MarkFile: OwnershipMark {
    let url = URL(fileURLWithPath: "/Library/Application Support/\(MugIdentity.app)/sleep-disabled")

    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    func write() -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            return true
        } catch {
            log.error("mark not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

// The app renews every 10 seconds. A minute and a half without a renewal means that it hangs.
let service = HelperService(lease: SleepLease(sleep: PowerSetting(), mark: MarkFile(), timeout: 90))

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
termination.setEventHandler {
    service.releaseEverything()
    exit(0)
}
termination.resume()

guard let requirement = appRequirement() else {
    log.fault("no Team ID in the helper's signature, so callers cannot be verified; refusing to run")
    exit(0)
}
let listener = NSXPCListener(machServiceName: MugIdentity.helper)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = service
listener.resume()
service.startExpiry(every: 15) { exit(0) }     // launchd starts the helper again when the app needs it
dispatchMain()

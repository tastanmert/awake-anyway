import AppKit
import CoreWLAN
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import AwakeCore

/// A power assertion that is held while `isHeld` is true. macOS drops it by itself if the app dies.
@MainActor
final class PowerAssertion {
    private let type: String
    private let reason: String
    private var id: IOPMAssertionID?

    init(_ type: String, reason: String) {
        self.type = type
        self.reason = reason
    }

    var isHeld: Bool {
        get { id != nil }
        set {
            if newValue, id == nil {
                var new = IOPMAssertionID(0)
                let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                         reason as CFString, &new)
                if result == kIOReturnSuccess { id = new }
            } else if !newValue, let held = id {
                IOPMAssertionRelease(held)
                id = nil
            }
        }
    }
}

enum Hardware {
    static func wifiIsOn() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: CWWiFiClient.shared().interface()?.powerOn() == true)
            }
        }
    }

    static func cycleWiFi(prepare: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let wifi = CWWiFiClient.shared().interface(), wifi.powerOn(),
                      DispatchQueue.main.sync(execute: prepare) else {
                    continuation.resume(returning: false)
                    return
                }
                if (try? wifi.setPower(false)) != nil { Thread.sleep(forTimeInterval: 2) }
                continuation.resume(returning: powerOn(wifi))
            }
        }
    }

    static func restoreWiFi() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let wifi = CWWiFiClient.shared().interface() else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: powerOn(wifi))
            }
        }
    }

    private static func powerOn(_ wifi: CWInterface) -> Bool {
        if wifi.powerOn() { return true }
        return (try? wifi.setPower(true)) != nil
    }

    static var hasLid: Bool { lid != .unknown }

    static var lid: Lid {
        switch registryValue("IOPMrootDomain", "AppleClamshellState") as? Bool {
        case true?: .closed
        case false?: .open
        case nil: .unknown
        }
    }

    static var secondsSinceInput: TimeInterval? {
        (registryValue("IOHIDSystem", "HIDIdleTime") as? NSNumber).map { $0.doubleValue / 1_000_000_000 }
    }

    static var isHot: Bool {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: true
        default: false
        }
    }

    static var battery: (percent: Int?, power: PowerSource) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, .unknown) }
        for source in sources {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let power: PowerSource = switch details[kIOPSPowerSourceStateKey] as? String {
            case kIOPSACPowerValue: .charger
            case kIOPSBatteryPowerValue: .battery
            default: .unknown
            }
            guard let current = details[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = details[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { return (nil, power) }
            return (current * 100 / maximum, power)
        }
        return (nil, .charger)      // a desktop Mac
    }

    private static func registryValue(_ service: String, _ key: String) -> Any? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    /// Puts the Mac to sleep. Needs no privileges.
    static func sleepNow() async {
        _ = await output(of: "/usr/bin/pmset", ["sleepnow"])
    }

    /// True when a physical display other than the built-in one is connected. Virtual displays, such as the ones that
    /// remote desktop tools create, do not count. Takes up to a second, so ask only when it matters.
    static func hasExternalDisplay() async -> Bool {
        guard let json = await output(of: "/usr/sbin/system_profiler", ["SPDisplaysDataType", "-json"]),
              let report = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let cards = report["SPDisplaysDataType"] as? [[String: Any]] else { return false }
        return cards
            .flatMap { $0["spdisplays_ndrvs"] as? [[String: Any]] ?? [] }
            .compactMap { $0["spdisplays_connection_type"] as? String }
            .contains { $0 != "spdisplays_internal" }
    }

    private nonisolated static func output(of path: String, _ arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? data : nil)
            }
        }
    }
}

/// Every process this user can inspect, with the processor time it has used so far.
func runningProcesses() -> [ProcessUsage] {
    var ids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
    let count = proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.stride))
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))

    return ids.prefix(max(0, Int(count))).compactMap { id in
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        guard proc_pidinfo(id, PROC_PIDTASKALLINFO, 0, &info, size) == size,
              proc_pidpath(id, &path, UInt32(path.count)) > 0 else { return nil }
        let ticks = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
        return ProcessUsage(id: id, parent: pid_t(info.pbsd.pbi_ppid),
                            path: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                            cpuSeconds: Double(ticks) * secondsPerTick)
    }
}

/// Read only bounded session files, then check that each still describes the same agent process.
func runningAgentSessions() -> [AgentSession] {
    let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
    let files = (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    let limit = 64 * 1_024
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))

    return files.compactMap { file in
        guard file.pathExtension == "json" else { return nil }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let session = AgentSession.decode(data), let start = session.processStart,
              proc_pidpath(session.pid, &path, UInt32(path.count)) > 0 else { return nil }
        let executable = String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard ProcessUsage.isAgent(path: executable),
              proc_pidinfo(session.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != SZOMB,
              abs(Double(info.pbi_start_tvsec) - start.timeIntervalSince1970) <= 2 else { return nil }
        return session
    }
}

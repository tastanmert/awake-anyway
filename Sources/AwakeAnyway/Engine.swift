import AppKit
import IOKit.pwr_mgt
import AwakeCore
import os
import ServiceManagement

/// Reads the hardware, asks `Policy` what to do and does it.
@MainActor
final class Engine {
    enum HelperState: Equatable {
        case idle
        case active
        case needsApproval
        case failed(String)
    }

    struct Event {
        let date: Date
        let text: String
    }

    let settings: Settings
    private(set) var policy: Policy
    private(set) var helperState = HelperState.idle
    private(set) var lastEvent: Event?
    var onChange: () -> Void = {}

    private let log = Logger(subsystem: MugIdentity.app, category: "engine")
    private let displayAssertion = PowerAssertion(kIOPMAssertionTypePreventUserIdleDisplaySleep, reason: "Keep Screen On")
    private let idleAssertion = PowerAssertion(kIOPMAssertionTypePreventUserIdleSystemSleep, reason: "Stay Awake with Lid Closed")
    private let service = SMAppService.daemon(plistName: MugIdentity.helperPlist)
    private let helper = HelperConnection {
        NSXPCConnection(machServiceName: MugIdentity.helper, options: .privileged)
    }

    private var agents = AgentMonitor(start: .now)
    private var anotherToolBlocksSleep = false
    private var lidSeenClosed = false
    private var lastLockCheck = Date.distantPast
    private var updateTimer: Timer?
    private var lidTimer: Timer?
    private var isUpdating = false
    private var needsAnotherUpdate = false

    init(settings: Settings) {
        self.settings = settings
        policy = Policy(batteryFloor: settings.batteryFloor)
        if settings.keepsScreenOn { policy.set(.screen, to: .untilTurnedOff) }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(macWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(macDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        if Hardware.lid != .closed { restoreBrightness() }
        update()
    }

    func set(_ mode: Mode, to term: Term?) {
        policy.set(mode, to: term)
        switch mode {
        case .screen:
            settings.keepsScreenOn = term == .untilTurnedOff
        case .lidClosed:
            lastEvent = nil
            if term == .whileAgentsWork { agents = AgentMonitor(start: .now) }
            if term != nil { registerHelper() }
        }
        update()
    }

    func setBatteryFloor(_ percent: Int) {
        settings.batteryFloor = percent
        policy.batteryFloor = percent
        update()
    }

    /// Undoes everything before the app quits.
    func shutDown() async {
        updateTimer?.invalidate()
        lidTimer?.invalidate()
        displayAssertion.isHeld = false
        idleAssertion.isHeld = false
        restoreBrightness()
        await helper.release()
    }

    // MARK: - Update loop

    func update() {
        // An update waits for the helper. Changes that come in meanwhile are picked up by one more round.
        guard !isUpdating else {
            needsAnotherUpdate = true
            return
        }
        isUpdating = true
        Task {
            repeat {
                needsAnotherUpdate = false
                await runUpdate()
            } while needsAnotherUpdate
            isUpdating = false
        }
    }

    private func runUpdate() async {
        let now = Date.now
        if policy.lidClosed == .whileAgentsWork, agents.needsSample(at: now) {
            agents.record(runningProcesses(), at: now)
        }
        let battery = Hardware.battery
        let pauseBefore = policy.pause
        let plan = policy.update(Readings(
            now: now, batteryPercent: battery.percent, power: battery.power, lid: Hardware.lid,
            isHot: Hardware.isHot, agentsAreWorking: agents.isWorking(at: now)))
        noteChanges(plan, pauseBefore: pauseBefore, battery: battery.percent)

        displayAssertion.isHeld = plan.keepDisplayOn
        idleAssertion.isHeld = plan.ignoreLid
        if plan.ignoreLid {
            await holdLid()
        } else {
            await letGoOfLid()
        }
        scheduleTimers(ignoringLid: plan.ignoreLid)
        onChange()

        if policy.owesSleep { await sleepIfAlone() }
    }

    private func holdLid() async {
        guard service.status == .enabled else {
            helperState = service.status == .requiresApproval
                ? .needsApproval
                : .failed(String(localized: "The helper is not installed"))
            return
        }
        let grant = await helper.hold()
        anotherToolBlocksSleep = grant == .heldByAnotherTool
        switch grant {
        case .granted, .heldByAnotherTool:
            helperState = .active
        case .failed:
            helperState = .failed(String(localized: "macOS refused to change the sleep setting"))
        case nil:
            helperState = .failed(String(localized: "The helper does not answer"))
        }
    }

    private func letGoOfLid() async {
        guard helperState != .idle else { return }
        await helper.release()
        // Only undo what this app did: if sleep was never blocked, or another tool blocks it, leave the Mac alone.
        if helperState != .active || anotherToolBlocksSleep { policy.forgetOwedSleep() }
        anotherToolBlocksSleep = false
        helperState = .idle
    }

    private func noteChanges(_ plan: Plan, pauseBefore: PauseReason?, battery: Int?) {
        if plan.ended.contains(.lidClosed) {
            note(String(localized: "Lid mode ended"))
        } else if policy.pause != pauseBefore, policy.lidClosed != nil {
            switch policy.pause {
            case .battery:
                let text = if let battery {
                    String(localized: "Paused, battery at \(battery)%")
                } else {
                    String(localized: "Paused, battery is low")
                }
                note(text)
            case .heat: note(String(localized: "Paused, the Mac got too hot with the lid closed"))
            case nil:
                let text = if let battery {
                    String(localized: "Resumed, battery at \(battery)%")
                } else {
                    String(localized: "Resumed")
                }
                note(text)
            }
        }
    }

    private func note(_ text: String) {
        lastEvent = Event(date: .now, text: text)
        log.notice("\(text, privacy: .public)")
    }

    private func scheduleTimers(ignoringLid: Bool) {
        // Saved brightness means that the screen is still dark: keep looking for the lid to open.
        if policy.isIdle && settings.savedBrightness == nil {
            updateTimer?.invalidate()
            updateTimer = nil
        } else if updateTimer == nil {
            updateTimer = repeatingTimer(every: 10) { $0.update() }
        }
        if !ignoringLid {
            lidTimer?.invalidate()
            lidTimer = nil
            lidSeenClosed = false
            if Hardware.lid == .open { restoreBrightness() }
        } else if lidTimer == nil {
            lidTimer = repeatingTimer(every: 0.5) { $0.checkLid() }
        }
    }

    private func repeatingTimer(every interval: TimeInterval, _ action: @escaping @MainActor @Sendable (Engine) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)       // keeps running while the menu is open
        return timer
    }

    // MARK: - Lid

    private func checkLid() {
        switch Hardware.lid {
        case .closed where helperState != .active:
            break
        case .closed where !lidSeenClosed:
            lidSeenClosed = true
            log.notice("lid closed, staying awake")
            dimBuiltInDisplay()
            Task { await lockIfAlone() }
            update()
        case .closed:
            dimBuiltInDisplay()
            // Someone unlocked it remotely and left.
            guard Date.now.timeIntervalSince(lastLockCheck) > 30 else { return }
            lastLockCheck = .now
            if let idle = Hardware.secondsSinceInput, idle > 300 { Task { await lockIfAlone() } }
        case .open where lidSeenClosed:
            lidSeenClosed = false
            log.notice("lid opened")
            restoreBrightness()
            update()
        default:
            break
        }
    }

    /// The panel stays lit when macOS does not notice the lid. Only the backlight goes down, so remote desktop tools
    /// still get a picture. macOS turns it up again by itself, about a second after the lid closed, so this repeats.
    private func dimBuiltInDisplay() {
        guard let brightness = BuiltInDisplay.brightness, brightness > 0.01 else { return }
        if settings.savedBrightness == nil { settings.savedBrightness = brightness }
        BuiltInDisplay.setBrightness(0)
    }

    private func restoreBrightness() {
        guard let brightness = settings.savedBrightness else { return }
        if BuiltInDisplay.setBrightness(brightness) { settings.savedBrightness = nil }
    }

    /// With an external display the closed lid just means that the Mac is used as a desktop.
    private func lockIfAlone() async {
        guard settings.lockWhenLidCloses, !LoginSession.isLocked else { return }
        guard await !Hardware.hasExternalDisplay(), Hardware.lid == .closed else { return }
        LoginSession.lock()
    }

    private func sleepIfAlone() async {
        guard await !Hardware.hasExternalDisplay() else {
            policy.forgetOwedSleep()
            return
        }
        // The lid may have opened, or the mode may have been turned back on, while the displays were being checked.
        guard Hardware.lid == .closed, policy.lidClosed == nil || policy.pause != nil else { return }
        log.notice("lid is closed and nothing keeps the Mac awake any more: sleeping")
        await Hardware.sleepNow()
    }

    @objc private func macWillSleep() {
        policy.forgetOwedSleep()
    }

    @objc private func macDidWake() {
        update()
    }

    // MARK: - Helper

    private func registerHelper() {
        guard service.status != .enabled else { return }
        do {
            try service.register()
        } catch {
            // Throws while approval is pending as well; `status` tells the two apart.
            log.error("register: \(error.localizedDescription, privacy: .public)")
        }
    }

    var helperNeedsApproval: Bool { service.status == .requiresApproval }

    func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

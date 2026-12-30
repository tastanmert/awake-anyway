import AppKit
import IOKit.pwr_mgt
import AwakeCore
import Network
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

    let settings: Settings
    private(set) var policy: Policy
    private(set) var helperState = HelperState.idle {
        didSet {
            if helperState != oldValue, case .failed(let reason) = helperState {
                note(String(localized: "Not working: \(reason)"))
            }
        }
    }
    private(set) var lastEvent: EventHistory.Event?
    var onChange: () -> Void = {}

    private let log = Logger(subsystem: MugIdentity.app, category: "engine")
    private let displayAssertion = PowerAssertion(kIOPMAssertionTypePreventUserIdleDisplaySleep, reason: "Keep Screen On")
    private let idleAssertion = PowerAssertion(kIOPMAssertionTypePreventUserIdleSystemSleep, reason: "Stay Awake with Lid Closed")
    private let service = SMAppService.daemon(plistName: MugIdentity.helperPlist)
    private let helper = HelperConnection {
        NSXPCConnection(machServiceName: MugIdentity.helper, options: .privileged)
    }

    private var agents = AgentMonitor()
    private var phoneAgents = AgentMonitor()
    private var workTracker = WorkTracker()
    private let phoneNotifier: PhoneNotifier
    private var autoStart = AutoStart()
    private var anotherToolBlocksSleep = false
    private var lidSeenClosed = false
    private var lidWasClosedWhileAwake = false
    private var lastLockCheck = Date.distantPast
    private var updateTimer: Timer?
    private var lidTimer: Timer?
    private let pathMonitor = NWPathMonitor()
    private var pathIsOnline: Bool?
    private var reconnector = Reconnector()
    private var reconnectTimer: Timer?
    private var updateTask: Task<Void, Never>?
    private var needsAnotherUpdate = false
    private var isShuttingDown = false

    init(settings: Settings) {
        self.settings = settings
        policy = Policy(batteryFloor: settings.batteryFloor)
        phoneNotifier = PhoneNotifier { settings.showsSessionNames }
        phoneNotifier.configure(topic: settings.phoneTopic)
        if settings.keepsScreenOn { policy.set(.screen, to: .untilTurnedOff) }

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(macWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(macDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        if Hardware.lid != .closed { restoreBrightness() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated {
                guard let self, !self.isShuttingDown else { return }
                self.pathIsOnline = path.status == .satisfied
                self.phoneNotifier.pathChanged(isOnline: path.status == .satisfied)
                if self.pathIsOnline == true, self.reconnector.connectionRestored() == .recovered {
                    self.note(String(localized: "Connection restored"))
                }
                self.update()
            }
        }
        pathMonitor.start(queue: .main)
        update()
    }

    func set(_ mode: Mode, to term: Term?) {
        let previous = policy.lidClosed
        policy.set(mode, to: term)
        switch mode {
        case .screen:
            settings.keepsScreenOn = term == .untilTurnedOff
        case .lidClosed:
            lastEvent = nil
            if term != nil {
                autoStart.clearHoldBack()
                if term == .whileAgentsWork { agents.giveQuietPeriod(from: .now) }
                registerHelper()
                record(String(localized: "Lid mode turned on by hand"))
            } else if previous != nil {
                autoStart.turnedOffByHand()
                reconnector = Reconnector()
                record(String(localized: "Lid mode turned off by hand"))
            }
        }
        update()
    }

    func setStartsWithAgents(_ enabled: Bool) {
        settings.startsWithAgents = enabled
        if enabled {
            autoStart.clearHoldBack()
            registerHelper()
        }
        update()
    }

    func setStaysAwakeForAnswers(_ enabled: Bool) {
        settings.staysAwakeForAnswers = enabled
        update()
    }

    func setPhoneNotifications(_ mode: PhoneNotificationMode) {
        guard settings.phoneNotifications != mode else { return }
        settings.phoneNotifications = mode
        if mode == .off {
            phoneNotifier.clear()
            phoneAgents = AgentMonitor()
            workTracker = WorkTracker()
        }
        update()
    }

    @discardableResult
    func newPhoneTopic() -> String {
        let topic = PhoneTopic.generate()
        settings.phoneTopic = topic
        phoneNotifier.configure(topic: topic)
        return topic
    }

    func sendPhoneTest(result: @escaping (Bool) -> Void) {
        guard !isShuttingDown else {
            result(false)
            return
        }
        phoneNotifier.enqueue(.test, result: result)
    }

    private func sendPhoneMessage(_ message: PhoneMessage, lid: Lid) {
        guard settings.phoneNotifications.allowsSending(lidClosed: lid == .closed) else { return }
        phoneNotifier.enqueue(message)
    }

    func setBatteryFloor(_ percent: Int) {
        settings.batteryFloor = percent
        policy.batteryFloor = percent
        update()
    }

    /// Undoes everything before the app quits.
    func shutDown() async {
        isShuttingDown = true
        phoneNotifier.clear()
        pathMonitor.cancel()
        updateTimer?.invalidate()
        lidTimer?.invalidate()
        reconnectTimer?.invalidate()
        // Finish a power cycle before restoring Wi-Fi or releasing the lid.
        await updateTask?.value
        await restoreWiFi()
        displayAssertion.isHeld = false
        idleAssertion.isHeld = false
        restoreBrightness()
        await helper.release()
    }

    // MARK: - Update loop

    func update() {
        guard !isShuttingDown else { return }
        // An update waits for the helper. Changes that come in meanwhile are picked up by one more round.
        guard updateTask == nil else {
            needsAnotherUpdate = true
            return
        }
        updateTask = Task {
            repeat {
                needsAnotherUpdate = false
                await runUpdate()
            } while needsAnotherUpdate && !isShuttingDown
            updateTask = nil
        }
    }

    private func runUpdate() async {
        let now = Date.now
        let automatically = settings.startsWithAgents
        let monitorsPolicy = automatically || policy.lidClosed == .whileAgentsWork
        let monitorsPhone = settings.phoneNotifications != .off
        let sessions = monitorsPolicy || monitorsPhone ? runningAgentSessions() : []
        let samplesPolicy = monitorsPolicy && agents.needsSample(at: now)
        let samplesPhone = monitorsPhone && phoneAgents.needsSample(at: now)
        let processes = samplesPolicy || samplesPhone ? runningProcesses() : []
        var busy = false
        if monitorsPolicy {
            busy = agents.recordSessions(sessions, at: now)
            if samplesPolicy {
                let cpuBusy = agents.record(processes, at: now)
                busy = busy || cpuBusy
            }
        } else {
            agents = AgentMonitor()
        }
        let working = agents.isWorking(at: now, staysAwakeForAnswers: settings.staysAwakeForAnswers)
        let helperEnabled = automatically && service.status == .enabled
        let lid = Hardware.lid
        if monitorsPhone {
            let cpu = samplesPhone ? phoneAgents.recordActivity(
                processes, sessionPIDs: Set(sessions.map(\.pid)), at: now) : nil
            for message in workTracker.update(now: now, sessions: sessions, cpu: cpu) {
                sendPhoneMessage(message, lid: lid)
            }
        }
        if autoStart.shouldStart(enabled: automatically && lid == .open, term: policy.lidClosed, now: now,
                                 busy: busy, working: working, lid: lid, helperEnabled: helperEnabled) {
            policy.set(.lidClosed, to: .whileAgentsWork)
            lastEvent = nil
            record(String(localized: "Lid mode turned on because agents are working"))
        }
        let battery = Hardware.battery
        let pauseBefore = policy.pause
        let endsWithAgents = policy.lidClosed == .whileAgentsWork
        let plan = policy.update(Readings(
            now: now, batteryPercent: battery.percent, power: battery.power, lid: lid,
            isHot: Hardware.isHot, agentsAreWorking: working))
        noteChanges(plan, pauseBefore: pauseBefore, battery: battery.percent, lid: lid)
        if monitorsPhone, endsWithAgents, plan.ended.contains(.lidClosed) {
            for message in workTracker.agentsWentQuiet() { sendPhoneMessage(message, lid: lid) }
        }
        if !plan.ignoreLid { reconnector = Reconnector() }

        displayAssertion.isHeld = plan.keepDisplayOn
        idleAssertion.isHeld = plan.ignoreLid
        if plan.ignoreLid {
            await holdLid()
        } else {
            await letGoOfLid()
        }
        guard !isShuttingDown else { return }
        await updateWiFi(ignoringLid: plan.ignoreLid)
        guard !isShuttingDown else { return }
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

    private func noteChanges(_ plan: Plan, pauseBefore: PauseReason?, battery: Int?, lid: Lid) {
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
                sendPhoneMessage(.pausedBattery, lid: lid)
            case .heat:
                note(String(localized: "Paused, the Mac got too hot with the lid closed"))
                sendPhoneMessage(.pausedHeat, lid: lid)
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
        lastEvent = EventHistory.Event(date: .now, text: text)
        record(text)
    }

    private func record(_ text: String) {
        var history = settings.eventHistory
        guard history.append(.init(date: .now, text: text)) else { return }
        settings.eventHistory = history
        log.notice("\(text, privacy: .public)")
    }

    private func scheduleTimers(ignoringLid: Bool) {
        // Saved brightness means that the screen is still dark: keep looking for the lid to open.
        if Hardware.lid == .open { noticeLidOpened() }
        if policy.isIdle && !settings.startsWithAgents && settings.phoneNotifications == .off &&
            settings.savedBrightness == nil && !settings.needsWiFiRestore {
            updateTimer?.invalidate()
            updateTimer = nil
        } else if updateTimer == nil {
            updateTimer = repeatingTimer(every: 10) { $0.update() }
        }
        if !ignoringLid {
            lidTimer?.invalidate()
            lidTimer = nil
            lidSeenClosed = false
        } else if lidTimer == nil {
            lidTimer = repeatingTimer(every: 0.5) { $0.checkLid() }
        }
    }

    // MARK: - Wi-Fi

    private func updateWiFi(ignoringLid: Bool) async {
        let restoringWiFi = settings.needsWiFiRestore
        if restoringWiFi { await restoreWiFi() }

        let active = ignoringLid && helperState == .active && policy.lidClosed != nil && policy.pause == nil
        var wifiIsOn = false
        if active && pathIsOnline == false && !restoringWiFi { wifiIsOn = await Hardware.wifiIsOn() }
        guard !isShuttingDown else { return }
        let lid = Hardware.lid
        let action = reconnector.update(.init(
            now: .now, lidModeIsActive: active && policy.lidClosed != nil, isOnline: pathIsOnline != false,
            wifiIsOn: wifiIsOn, lid: lid, secondsSinceInput: lid == .open ? Hardware.secondsSinceInput : nil))
        switch action {
        case .attempt:
            let nextCheck = reconnector.nextCheck
            let restored = await Hardware.cycleWiFi {
                guard !self.isShuttingDown, self.pathIsOnline == false, self.policy.lidClosed != nil,
                      self.reconnector.nextCheck == nextCheck else { return false }
                self.settings.needsWiFiRestore = true
                if self.reconnector.attemptStarted() {
                    self.note(String(localized: "Connection lost, reconnecting Wi-Fi"))
                    self.onChange()
                }
                return true
            }
            if restored { settings.needsWiFiRestore = false }
        case .recovered:
            note(String(localized: "Connection restored"))
        case .gaveUp:
            note(String(localized: "No connection after 5 minutes"))
        case .none:
            break
        }

        reconnectTimer?.invalidate()
        reconnectTimer = nil
        if !isShuttingDown, let nextCheck = reconnector.nextCheck {
            let timer = Timer(fire: nextCheck, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            reconnectTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func restoreWiFi() async {
        if settings.needsWiFiRestore, await Hardware.restoreWiFi() { settings.needsWiFiRestore = false }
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
            if !lidWasClosedWhileAwake {
                lidWasClosedWhileAwake = true
                record(String(localized: "Lid closed, staying awake"))
            }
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
            noticeLidOpened()
            update()
        default:
            break
        }
    }

    private func noticeLidOpened() {
        lidSeenClosed = false
        if lidWasClosedWhileAwake {
            lidWasClosedWhileAwake = false
            record(String(localized: "Lid opened"))
        }
        restoreBrightness()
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
        await phoneNotifier.flush(timeout: .seconds(10))
        guard await !Hardware.hasExternalDisplay() else {
            policy.forgetOwedSleep()
            return
        }
        guard !isShuttingDown, policy.owesSleep, Hardware.lid == .closed,
              policy.lidClosed == nil || policy.pause != nil else { return }
        record(String(localized: "Going to sleep because nothing keeps the Mac awake"))
        await Hardware.sleepNow()
    }

    @objc private func macWillSleep() {
        policy.forgetOwedSleep()
    }

    @objc private func macDidWake() {
        agents.discardCPUSample()
        phoneAgents.discardCPUSample()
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

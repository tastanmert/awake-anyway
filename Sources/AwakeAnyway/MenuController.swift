import AppKit
import AwakeCore
import ServiceManagement

/// The menu bar item. The menu is rebuilt each time it opens, so it never shows stale state.
@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let engine: Engine
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var shown: (look: MugIcon.Look, description: String)?

    init(engine: Engine) {
        self.engine = engine
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        engine.onChange = { [weak self] in self?.refreshIcon() }
        refreshIcon()
    }

    private func refreshIcon() {
        let (look, description) = status
        guard shown == nil || shown! != (look, description) else { return }
        shown = (look, description)
        statusItem.button?.image = MugIcon.image(look, description: description)
        statusItem.button?.toolTip = description
    }

    private var status: (MugIcon.Look, String) {
        if engine.policy.lidClosed != nil {
            engine.helperState == .active ? (.lidded, "Awake, even with the lid closed") : (.paused, "Lid mode is waiting")
        } else if engine.policy.screen != nil {
            (.full, "Screen stays on")
        } else {
            (.empty, "Your Mac sleeps as usual")
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in statusLines { menu.addItem(label(line)) }
        if engine.policy.lidClosed != nil, engine.helperState == .needsApproval {
            menu.addItem(ActionItem("Allow in System Settings…") { [engine] in engine.openApprovalSettings() })
        }
        menu.addItem(.separator())
        menu.addItem(modeItem("Keep Screen On", subtitle: "Until you close the lid", mode: .screen, term: engine.policy.screen))
        if Hardware.hasLid {
            menu.addItem(modeItem("Stay Awake with Lid Closed", subtitle: "Builds, downloads and agents carry on",
                                  mode: .lidClosed, term: engine.policy.lidClosed))
        }
        menu.addItem(.separator())
        menu.addItem(settingsItem())
        menu.addItem(ActionItem("About Awake Anyway") {
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel()
        })
        menu.addItem(ActionItem("Quit Awake Anyway", key: "q") { NSApp.terminate(nil) })
    }

    private var statusLines: [String] {
        var lines: [String] = []
        if engine.policy.screen == nil && engine.policy.lidClosed == nil { lines.append("Your Mac sleeps as usual") }
        if let term = engine.policy.screen { lines.append("Screen on \(describe(term))") }
        if let term = engine.policy.lidClosed {
            lines.append("Lid mode \(describe(term))")
            switch (engine.policy.pause, engine.helperState) {
            case (.battery, _):
                lines.append("Paused until \(engine.policy.batteryFloor + Policy.resumeMargin)% or a charger")
            case (.heat, _): lines.append("Paused, the Mac got too hot. Open the lid to resume")
            case (nil, .needsApproval): lines.append("Waiting for your permission")
            case (nil, .failed(let reason)): lines.append("Not working: \(reason)")
            case (nil, .active), (nil, .idle): break
            }
        }
        if let event = engine.lastEvent {
            lines.append("\(event.date.formatted(date: .omitted, time: .shortened)): \(event.text)")
        }
        return lines
    }

    private func describe(_ term: Term) -> String {
        switch term {
        case .untilTurnedOff: "until you turn it off"
        case .until(let end): "until \(end.formatted(date: .omitted, time: .shortened))"
        case .whileAgentsWork: "while Claude Code or Codex works"
        }
    }

    private func modeItem(_ title: String, subtitle: String, mode: Mode, term: Term?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if #available(macOS 14.4, *) { item.subtitle = subtitle }
        item.state = term == nil ? .off : .on
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if term != nil {
            submenu.addItem(ActionItem("Turn Off") { [engine] in engine.set(mode, to: nil) })
            submenu.addItem(.separator())
        }
        let forever = ActionItem("Until I Turn It Off") { [weak self] in self?.start(mode, .untilTurnedOff) }
        forever.state = term == .untilTurnedOff ? .on : .off
        submenu.addItem(forever)
        if mode == .lidClosed {
            let agents = ActionItem("While Claude Code or Codex Works") { [weak self] in self?.start(mode, .whileAgentsWork) }
            agents.state = term == .whileAgentsWork ? .on : .off
            submenu.addItem(agents)
        }
        submenu.addItem(.separator())
        for minutes in engine.settings.durations {
            submenu.addItem(ActionItem(Durations.title(minutes)) { [weak self] in
                self?.start(mode, .until(.now + TimeInterval(minutes * 60)))
            })
        }
        submenu.addItem(ActionItem("Other…") { [weak self] in self?.startOtherDuration(mode) })
        item.submenu = submenu
        return item
    }

    private func start(_ mode: Mode, _ term: Term) {
        engine.set(mode, to: term)
        if mode == .lidClosed, engine.helperNeedsApproval { askForApproval() }
    }

    private func startOtherDuration(_ mode: Mode) {
        let title = mode == .screen
            ? "Keep the screen on for how long?"
            : "Stay awake with the lid closed for how long?"
        guard let minutes = durationInput(
            title: title,
            message: "For example 45m, 2h or 1h 30m. Up to 24 hours.",
            confirm: "Start",
            fieldLabel: "Duration",
            error: "Enter a duration between 1 minute and 24 hours.",
            parse: Durations.minutes(from:)
        ) else { return }
        start(mode, .until(.now + TimeInterval(minutes * 60)))
    }

    private func editDurations() {
        let message = "Separate them with commas, for example 30m, 1h, 3h. Leave it empty to go back to the defaults."
        guard let durations = durationInput(
            title: "Durations in the menu",
            message: message,
            confirm: "Save",
            fieldLabel: "Menu durations",
            initial: Durations.text(engine.settings.durations),
            error: "Enter up to 10 durations between 1 minute and 24 hours.",
            parse: Durations.list(from:)
        ) else { return }
        engine.settings.durations = durations
    }

    /// Asks again, with what was typed, until the text can be read.
    private func durationInput<Value>(
        title: String, message: String, confirm: String, fieldLabel: String, initial: String = "",
        error: String, parse: (String) -> Value?
    ) -> Value? {
        var input = initial
        var details = message
        while true {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = details
            let confirmButton = alert.addButton(withTitle: confirm)
            alert.addButton(withTitle: "Cancel")
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            field.stringValue = input
            field.setAccessibilityLabel(fieldLabel)
            // Return confirms. Leaving the field any other way, such as clicking Cancel, must not.
            field.target = confirmButton
            field.action = #selector(NSButton.performClick(_:))
            field.cell?.sendsActionOnEndEditing = false
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            input = field.stringValue
            if let value = parse(input) { return value }
            details = "\(message)\n\n\(error)"
        }
    }

    private func askForApproval() {
        let alert = NSAlert()
        alert.messageText = "Allow Awake Anyway to ignore the lid"
        alert.informativeText = """
            Closing the lid puts a Mac to sleep unless a system setting says otherwise, and only an administrator can \
            change that setting. Awake Anyway has a small helper for it.

            Turn on Awake Anyway under Login Items & Extensions. macOS asks for this once.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            engine.openApprovalSettings()
        } else {
            engine.set(.lidClosed, to: nil)
        }
    }

    private func settingsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if Hardware.hasLid {
            let lock = ActionItem("Lock When the Lid Closes") { [engine] in engine.settings.lockWhenLidCloses.toggle() }
            lock.state = engine.settings.lockWhenLidCloses ? .on : .off
            submenu.addItem(lock)

            let floor = NSMenuItem(title: "Pause Lid Mode on Battery", action: nil, keyEquivalent: "")
            let floors = NSMenu()
            for percent in Settings.batteryFloors {
                let choice = ActionItem("At \(percent)%") { [engine] in engine.setBatteryFloor(percent) }
                choice.state = percent == engine.settings.batteryFloor ? .on : .off
                floors.addItem(choice)
            }
            floor.submenu = floors
            submenu.addItem(floor)
            submenu.addItem(.separator())
        }
        submenu.addItem(ActionItem("Edit Durations…") { [weak self] in self?.editDurations() })
        let login = ActionItem("Open at Login") {
            let app = SMAppService.mainApp
            do {
                try app.status == .enabled ? app.unregister() : app.register()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        submenu.addItem(login)
        item.submenu = submenu
        return item
    }

    private func label(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

/// A menu item that runs a closure.
@MainActor
private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func runAction() { run() }
}

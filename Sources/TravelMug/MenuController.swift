import AppKit
import MugCore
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
        menu.addItem(ActionItem("About Travel Mug") {
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel()
        })
        menu.addItem(ActionItem("Quit Travel Mug", key: "q") { NSApp.terminate(nil) })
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
        for (name, hours) in [("30 Minutes", 0.5), ("1 Hour", 1), ("3 Hours", 3), ("8 Hours", 8)] {
            submenu.addItem(ActionItem(name) { [weak self] in self?.start(mode, .until(.now + hours * 3600)) })
        }
        item.submenu = submenu
        return item
    }

    private func start(_ mode: Mode, _ term: Term) {
        engine.set(mode, to: term)
        if mode == .lidClosed, engine.helperNeedsApproval { askForApproval() }
    }

    private func askForApproval() {
        let alert = NSAlert()
        alert.messageText = "Allow Travel Mug to ignore the lid"
        alert.informativeText = """
            Closing the lid puts a Mac to sleep unless a system setting says otherwise, and only an administrator can \
            change that setting. Travel Mug has a small helper for it.

            Turn on Travel Mug under Login Items & Extensions. macOS asks for this once.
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

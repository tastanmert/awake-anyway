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
            engine.helperState == .active
                ? (.lidded, String(localized: "Awake, even with the lid closed"))
                : (.paused, String(localized: "Lid mode is waiting"))
        } else if engine.policy.screen != nil {
            (.full, String(localized: "Screen stays on"))
        } else {
            (.empty, String(localized: "Your Mac sleeps as usual"))
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in statusLines { menu.addItem(label(line)) }
        if engine.policy.lidClosed != nil, engine.helperState == .needsApproval {
            menu.addItem(ActionItem(String(localized: "Allow in System Settings…")) { [engine] in
                engine.openApprovalSettings()
            })
        }
        menu.addItem(.separator())
        menu.addItem(modeItem(
            String(localized: "Keep Screen On"), subtitle: String(localized: "Until you close the lid"),
            mode: .screen, term: engine.policy.screen))
        if Hardware.hasLid {
            menu.addItem(modeItem(
                String(localized: "Stay Awake with Lid Closed"),
                subtitle: String(localized: "Builds, downloads and agents carry on"),
                mode: .lidClosed, term: engine.policy.lidClosed))
        }
        menu.addItem(.separator())
        if let history = historyItem() { menu.addItem(history) }
        menu.addItem(settingsItem())
        menu.addItem(ActionItem(String(localized: "About Awake Anyway")) {
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel()
        })
        menu.addItem(ActionItem(String(localized: "Quit Awake Anyway"), key: "q") { NSApp.terminate(nil) })
    }

    private var statusLines: [String] {
        var lines: [String] = []
        if engine.policy.screen == nil && engine.policy.lidClosed == nil {
            lines.append(String(localized: "Your Mac sleeps as usual"))
        }
        if let term = engine.policy.screen {
            switch term {
            case .untilTurnedOff:
                lines.append(String(localized: "Screen on until you turn it off"))
            case .until(let end):
                let time = end.formatted(date: .omitted, time: .shortened)
                lines.append(String(localized: "Screen on until \(time)"))
            case .whileAgentsWork:
                lines.append(String(localized: "Screen on while Claude Code or Codex works"))
            }
        }
        if let term = engine.policy.lidClosed {
            switch term {
            case .untilTurnedOff:
                lines.append(String(localized: "Lid mode until you turn it off"))
            case .until(let end):
                let time = end.formatted(date: .omitted, time: .shortened)
                lines.append(String(localized: "Lid mode until \(time)"))
            case .whileAgentsWork:
                lines.append(String(localized: "Lid mode while Claude Code or Codex works"))
            }
            switch (engine.policy.pause, engine.helperState) {
            case (.battery, _):
                let percent = engine.policy.batteryFloor + Policy.resumeMargin
                lines.append(String(localized: "Paused until \(percent)% or a charger"))
            case (.heat, _): lines.append(String(localized: "Paused, the Mac got too hot. Open the lid to resume"))
            case (nil, .needsApproval): lines.append(String(localized: "Waiting for your permission"))
            case (nil, .failed(let reason)): lines.append(String(localized: "Not working: \(reason)"))
            case (nil, .active), (nil, .idle): break
            }
        }
        if Hardware.hasLid, engine.settings.startsWithAgents, engine.policy.lidClosed == nil {
            lines.append(String(localized: "Lid mode starts when Claude Code or Codex works"))
        }
        if let event = engine.lastEvent {
            lines.append(String(localized: "\(event.date.formatted(date: .omitted, time: .shortened)): \(event.text)"))
        }
        return lines
    }

    private func modeItem(_ title: String, subtitle: String, mode: Mode, term: Term?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if #available(macOS 14.4, *) { item.subtitle = subtitle }
        item.state = term == nil ? .off : .on
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if term != nil {
            submenu.addItem(ActionItem(String(localized: "Turn Off")) { [engine] in engine.set(mode, to: nil) })
            submenu.addItem(.separator())
        }
        let forever = ActionItem(String(localized: "Until I Turn It Off")) { [weak self] in
            self?.start(mode, .untilTurnedOff)
        }
        forever.state = term == .untilTurnedOff ? .on : .off
        submenu.addItem(forever)
        if mode == .lidClosed {
            let agents = ActionItem(String(localized: "While Claude Code or Codex Works")) { [weak self] in
                self?.start(mode, .whileAgentsWork)
            }
            agents.state = term == .whileAgentsWork ? .on : .off
            submenu.addItem(agents)
        }
        submenu.addItem(.separator())
        for minutes in engine.settings.durations {
            submenu.addItem(ActionItem(Durations.title(minutes)) { [weak self] in
                self?.start(mode, .until(.now + TimeInterval(minutes * 60)))
            })
        }
        submenu.addItem(ActionItem(String(localized: "Other…")) { [weak self] in self?.startOtherDuration(mode) })
        item.submenu = submenu
        return item
    }

    private func start(_ mode: Mode, _ term: Term) {
        engine.set(mode, to: term)
        if mode == .lidClosed, engine.helperNeedsApproval {
            askForApproval { engine.set(.lidClosed, to: nil) }
        }
    }

    private func startOtherDuration(_ mode: Mode) {
        let alert = NSAlert()
        alert.messageText = mode == .screen
            ? String(localized: "Keep the screen on for how long?")
            : String(localized: "Stay awake with the lid closed for how long?")
        let startButton = alert.addButton(withTitle: String(localized: "Start"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let picker = DurationPicker(startButton: startButton)
        let keepTitle = String(localized: "Keep this time in the menu")
        let keep = NSButton(checkboxWithTitle: keepTitle, target: nil, action: nil)
        keep.setAccessibilityLabel(keepTitle)

        let grid = NSGridView(views: [
            [picker.hours, NSTextField(labelWithString: String(localized: "hours")),
             picker.minutes, NSTextField(labelWithString: String(localized: "minutes"))],
            [keep, NSGridCell.emptyContentView, NSGridCell.emptyContentView, NSGridCell.emptyContentView],
        ])
        grid.row(at: 1).mergeCells(in: NSRange(location: 0, length: 4))
        grid.xPlacement = .leading
        grid.rowSpacing = 8
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid

        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let minutes = picker.totalMinutes
        guard Durations.allowed.contains(minutes) else { return }
        let end = Date.now + TimeInterval(minutes * 60)
        if keep.state == .on {
            engine.settings.durations = Set(engine.settings.durations).union([minutes]).sorted()
        }
        start(mode, .until(end))
    }

    private func chooseDurations() {
        let stored = engine.settings.durations
        let choices = Durations.choices(including: stored)
        let selected = Set(stored)
        let boxes = choices.map { minutes in
            let title = Durations.title(minutes)
            let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            box.setAccessibilityLabel(title)
            box.state = selected.contains(minutes) ? .on : .off
            return box
        }
        let rowCount = (boxes.count + 2) / 3
        let rows: [[NSView]] = (0..<rowCount).map { row in
            (0..<3).map { column in
                let index = column * rowCount + row
                return index < boxes.count ? boxes[index] : NSGridCell.emptyContentView
            }
        }
        let grid = NSGridView(views: rows)
        grid.xPlacement = .leading
        grid.columnSpacing = 16
        let size = grid.fittingSize
        grid.setFrameSize(size)

        let alert = NSAlert()
        alert.messageText = String(localized: "Times to show in the menu")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        if size.height > 300 {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: size.width + 20, height: 300))
            scroll.hasVerticalScroller = true
            scroll.documentView = grid
            scroll.contentView.scroll(to: NSPoint(x: 0, y: grid.isFlipped ? 0 : size.height - 300))
            alert.accessoryView = scroll
        } else {
            alert.accessoryView = grid
        }

        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        engine.settings.durations = zip(choices, boxes).compactMap { minutes, box in
            box.state == .on ? minutes : nil
        }
    }

    private func askForApproval(onDecline: () -> Void) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Allow Awake Anyway to ignore the lid")
        alert.informativeText = String(localized: """
            Closing the lid puts a Mac to sleep unless a system setting says otherwise, and only an administrator can \
            change that setting. Awake Anyway has a small helper for it.

            Turn on Awake Anyway under Login Items & Extensions. macOS asks for this once.
            """)
        alert.addButton(withTitle: String(localized: "Open System Settings"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            engine.openApprovalSettings()
        } else {
            onDecline()
        }
    }

    private func historyItem() -> NSMenuItem? {
        let events = engine.settings.eventHistory.events
        guard !events.isEmpty else { return nil }
        let item = NSMenuItem(title: String(localized: "History"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for event in events.reversed() {
            let date = event.date.formatted(date: .abbreviated, time: .shortened)
            submenu.addItem(label(String(localized: "\(date): \(event.text)")))
        }
        item.submenu = submenu
        return item
    }

    private func phoneNotificationsItem() -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Phone Notifications"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (mode, title) in [
            (PhoneNotificationMode.off, String(localized: "Off")),
            (.lidClosed, String(localized: "Only with the Lid Closed")),
            (.always, String(localized: "Always")),
        ] where mode != .lidClosed || Hardware.hasLid {
            let choice = ActionItem(title) { [engine] in
                let needsSetup = mode != .off && engine.settings.phoneTopic == nil
                if needsSetup { engine.newPhoneTopic() }
                engine.setPhoneNotifications(mode)
                if needsSetup { PhoneSetup(engine: engine).show() }
            }
            choice.state = engine.settings.phoneNotifications == mode ? .on : .off
            submenu.addItem(choice)
        }
        submenu.addItem(.separator())
        let names = ActionItem(String(localized: "Show Session Names")) { [engine] in
            engine.settings.showsSessionNames.toggle()
        }
        names.state = engine.settings.showsSessionNames ? .on : .off
        submenu.addItem(names)
        submenu.addItem(ActionItem(String(localized: "Set Up Phone…")) { [engine] in
            PhoneSetup(engine: engine).show()
        })
        item.submenu = submenu
        return item
    }

    private func settingsItem() -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Settings"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if Hardware.hasLid {
            let lock = ActionItem(String(localized: "Lock When the Lid Closes")) { [engine] in
                engine.settings.lockWhenLidCloses.toggle()
            }
            lock.state = engine.settings.lockWhenLidCloses ? .on : .off
            submenu.addItem(lock)

            let floor = NSMenuItem(
                title: String(localized: "Pause Lid Mode on Battery"), action: nil, keyEquivalent: "")
            let floors = NSMenu()
            for percent in Settings.batteryFloors {
                let choice = ActionItem(String(localized: "At \(percent)%")) { [engine] in
                    engine.setBatteryFloor(percent)
                }
                choice.state = percent == engine.settings.batteryFloor ? .on : .off
                floors.addItem(choice)
            }
            floor.submenu = floors
            submenu.addItem(floor)

            let auto = ActionItem(String(localized: "Turn On Lid Mode When Agents Work")) { [weak self] in
                guard let self else { return }
                let enabled = !engine.settings.startsWithAgents
                engine.setStartsWithAgents(enabled)
                if enabled, engine.helperNeedsApproval {
                    askForApproval { engine.setStartsWithAgents(false) }
                }
            }
            auto.state = engine.settings.startsWithAgents ? .on : .off
            submenu.addItem(auto)

            let waiting = ActionItem(String(localized: "Stay Awake 1 Hour for Your Answer")) { [engine] in
                engine.setStaysAwakeForAnswers(!engine.settings.staysAwakeForAnswers)
            }
            waiting.state = engine.settings.staysAwakeForAnswers ? .on : .off
            submenu.addItem(waiting)
            submenu.addItem(.separator())
        }
        submenu.addItem(phoneNotificationsItem())
        submenu.addItem(ActionItem(String(localized: "Choose Durations…")) { [weak self] in self?.chooseDurations() })
        let login = ActionItem(String(localized: "Open at Login")) {
            let app = SMAppService.mainApp
            do {
                try app.status == .enabled ? app.unregister() : app.register()
            } catch {
                NSApp.activate()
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

@MainActor
private final class DurationPicker: NSObject {
    let hours = NSPopUpButton(frame: .zero, pullsDown: false)
    let minutes = NSPopUpButton(frame: .zero, pullsDown: false)
    private let startButton: NSButton

    var totalMinutes: Int { hours.indexOfSelectedItem * 60 + minutes.indexOfSelectedItem * 5 }

    init(startButton: NSButton) {
        self.startButton = startButton
        super.init()
        hours.addItems(withTitles: (0...23).map { $0.formatted() })
        minutes.addItems(withTitles: stride(from: 0, through: 55, by: 5).map { $0.formatted() })
        hours.setAccessibilityLabel(String(localized: "Hours"))
        minutes.setAccessibilityLabel(String(localized: "Minutes"))
        for popup in [hours, minutes] {
            popup.target = self
            popup.action = #selector(updateStartButton)
        }
        hours.selectItem(at: 1)
        minutes.selectItem(at: 0)
        updateStartButton()
    }

    @objc private func updateStartButton() {
        startButton.isEnabled = totalMinutes > 0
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

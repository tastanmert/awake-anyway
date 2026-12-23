import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: Engine?
    private var menu: MenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let engine = Engine(settings: Settings())
        self.engine = engine
        menu = MenuController(engine: engine)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let engine else { return .terminateNow }
        Task {
            await engine.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        // The helper undoes everything when the connection drops, so a stuck reply must not keep the app open.
        RunLoop.main.add(Timer(timeInterval: 3, repeats: false) { _ in exit(0) }, forMode: .modalPanel)
        return .terminateLater
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)         // no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()

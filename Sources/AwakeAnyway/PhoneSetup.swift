import AppKit
import CoreImage.CIFilterBuiltins

@MainActor
final class PhoneSetup: NSObject {
    private let engine: Engine
    private let channel = NSTextField(labelWithString: "")
    private let qr = NSImageView()
    private let result = NSTextField(labelWithString: "")
    private var testID = UUID()

    init(engine: Engine) {
        self.engine = engine
    }

    func show() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Get notifications on your phone")
        alert.informativeText = String(localized: """
            1. Install the free ntfy app on your iPhone or Android phone.
            2. Subscribe to the channel below. Leave the server as ntfy.sh.
            3. Send a test.
            """)
        alert.addButton(withTitle: String(localized: "Done"))
        channel.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        channel.isSelectable = true
        qr.imageScaling = .scaleNone
        qr.setAccessibilityLabel(String(localized: "Channel QR code"))
        qr.setAccessibilityElement(true)

        let buttons = NSStackView(views: [
            NSButton(title: String(localized: "Copy Channel"), target: self, action: #selector(copyChannel)),
            NSButton(title: String(localized: "Send Test"), target: self, action: #selector(sendTest(_:))),
            NSButton(title: String(localized: "New Channel"), target: self, action: #selector(newChannel)),
        ])
        let note = NSTextField(wrappingLabelWithString: String(localized: """
            Anyone who knows the channel name can read the messages. They contain project and session names only if you turn on Show Session Names.
            """))
        let stack = NSStackView(views: [channel, qr, buttons, result, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        qr.widthAnchor.constraint(equalToConstant: 140).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 140).isActive = true
        result.widthAnchor.constraint(equalToConstant: 340).isActive = true
        note.widthAnchor.constraint(equalToConstant: 340).isActive = true
        showChannel(engine.settings.phoneTopic ?? engine.newPhoneTopic())
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack

        NSApp.activate()
        alert.runModal()
    }

    private func showChannel(_ topic: String) {
        channel.stringValue = topic
        result.stringValue = ""
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://ntfy.sh/\(topic)".utf8)
        guard let code = filter.outputImage else { return }
        let scale = floor(140 / (code.extent.width + 8))
        let offset = floor((140 - code.extent.width * scale) / 2)
        let bounds = CGRect(x: 0, y: 0, width: 140, height: 140)
        let image = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: offset, y: offset))
            .composited(over: CIImage(color: .white).cropped(to: bounds))
        if let bitmap = CIContext().createCGImage(image, from: bounds) {
            qr.image = NSImage(cgImage: bitmap, size: NSSize(width: 140, height: 140))
        }
    }

    @objc private func copyChannel() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(channel.stringValue, forType: .string)
    }

    @objc private func sendTest(_ sender: NSButton) {
        let id = UUID()
        testID = id
        result.stringValue = String(localized: "Sending test…")
        sender.isEnabled = false
        engine.sendPhoneTest { [weak self, weak sender] success in
            sender?.isEnabled = true
            guard let self, self.testID == id else { return }
            self.result.stringValue = success ? String(localized: "Sent. Check your phone.")
                : String(localized: "Could not send. Check your connection.")
        }
    }

    @objc private func newChannel() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Replace this channel?")
        alert.informativeText = String(localized: "Subscribe to the new channel on your phone to keep receiving notifications.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "New Channel"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        testID = UUID()
        showChannel(engine.newPhoneTopic())
    }
}

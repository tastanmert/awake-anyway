import AwakeCore
import Foundation

@MainActor
final class PhoneNotifier {
    private static let maxQueueSize = 20

    private struct Entry {
        let id = UUID()
        let order: UInt64
        let message: PhoneMessage
        let expires: ContinuousClock.Instant
        var retryAt: ContinuousClock.Instant
        var task: URLSessionDataTask?
        var result: ((Bool) -> Void)?
    }

    private let clock = ContinuousClock()
    private let showsSessionNames: () -> Bool
    private var nextOrder: UInt64 = 0
    private var queue: [PhoneMessage.Key: Entry] = [:]
    private var timer: Timer?
    private var isOnline = true
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.httpAdditionalHeaders = ["User-Agent": "AwakeAnyway"]
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private var topic: String?

    init(showsSessionNames: @escaping () -> Bool) {
        self.showsSessionNames = showsSessionNames
    }

    func configure(topic: String?) {
        guard self.topic != topic else { return }
        clear()
        self.topic = topic
    }

    func clear() {
        timer?.invalidate()
        timer = nil
        let entries = queue.values
        queue.removeAll()
        for entry in entries {
            entry.task?.cancel()
            entry.result?(false)
        }
    }

    func pathChanged(isOnline: Bool) {
        self.isOnline = isOnline
        process()
    }

    func enqueue(_ message: PhoneMessage, result: ((Bool) -> Void)? = nil) {
        process()
        let key = message.key
        guard topic != nil, queue[key] == nil else {
            result?(false)
            return
        }
        if queue.count >= Self.maxQueueSize,
           let oldest = queue.filter({ $0.key != .test }).min(by: { $0.value.order < $1.value.order }) {
            queue.removeValue(forKey: oldest.key)
            oldest.value.task?.cancel()
            oldest.value.result?(false)
        }
        let now = clock.now
        let order = nextOrder
        nextOrder &+= 1
        queue[key] = Entry(
            order: order, message: message, expires: now + .seconds(600),
            retryAt: now, result: isOnline ? result : nil)
        if !isOnline { result?(false) }
        process()
    }

    func flush(timeout: Duration) async {
        let deadline = clock.now + timeout
        process()
        while !queue.isEmpty, clock.now < deadline {
            do {
                try await clock.sleep(until: min(deadline, clock.now + .milliseconds(50)))
            } catch {
                return
            }
        }
    }

    private func process() {
        timer?.invalidate()
        timer = nil
        let now = clock.now
        for key in Array(queue.keys) {
            guard let entry = queue[key] else { continue }
            if now >= entry.expires {
                queue.removeValue(forKey: key)
                entry.task?.cancel()
                entry.result?(false)
            } else if isOnline, entry.task == nil, now >= entry.retryAt {
                send(key, entry: entry)
            }
        }
        let next = queue.values.map { entry in
            isOnline && entry.task == nil ? min(entry.retryAt, entry.expires) : entry.expires
        }.min()
        if let next {
            let delay = now.duration(to: next).components
            let interval = Double(delay.seconds) + Double(delay.attoseconds) / 1e18
            let timer = Timer(timeInterval: max(0, interval), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.process() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .modalPanel)
        }
    }

    private func send(_ key: PhoneMessage.Key, entry: Entry) {
        let layout = PhoneNotificationLayout(message: entry.message, showsSessionNames: showsSessionNames())
        guard let topic, PhoneTopic.isValid(topic), let body = try? PhoneTopic.body(
            topic: topic, title: layout.title.text, message: layout.body.text
        ) else {
            queue.removeValue(forKey: key)
            entry.result?(false)
            return
        }
        var request = URLRequest(url: URL(string: "https://ntfy.sh/")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let id = entry.id
        let task = session.dataTask(with: request) { [weak self] _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                MainActor.assumeIsolated { self?.completed(key, id: id, status: status) }
            }
        }
        queue[key]?.task = task
        queue[key]?.retryAt = clock.now + .seconds(30)
        task.resume()
    }

    private func completed(_ key: PhoneMessage.Key, id: UUID, status: Int?) {
        guard let entry = queue[key], entry.id == id else { return }
        let success = status == 200
        if success || (status.map { (400..<500).contains($0) && $0 != 429 } ?? false) {
            queue.removeValue(forKey: key)
        } else {
            queue[key]?.task = nil
            queue[key]?.result = nil
        }
        entry.result?(success)
        process()
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private extension PhoneNotificationLayout.Title {
    var text: String {
        switch self {
        case .app: String(localized: "Awake Anyway")
        case .finished(let label): String(localized: "\(label): done")
        case .waiting(let label): String(localized: "\(label): waiting for your answer")
        }
    }
}

private extension PhoneNotificationLayout.Body {
    var text: String {
        switch self {
        case .claudeFinished: String(localized: "Claude Code is done.")
        case .codexFinished: String(localized: "Codex is done.")
        case .waiting: String(localized: "Claude Code is waiting for your answer.")
        case .pausedBattery: String(localized: "Lid mode paused, battery is low.")
        case .pausedHeat: String(localized: "Lid mode paused, the Mac got too hot.")
        case .test: String(localized: "Test. Notifications work.")
        case .sessionName(let name): name
        }
    }
}

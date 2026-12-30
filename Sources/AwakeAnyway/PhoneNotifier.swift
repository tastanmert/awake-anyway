import AwakeCore
import Foundation

@MainActor
final class PhoneNotifier {
    private struct Entry {
        let id = UUID()
        let expires: ContinuousClock.Instant
        var retryAt: ContinuousClock.Instant
        var task: URLSessionDataTask?
        var result: ((Bool) -> Void)?
    }

    private let clock = ContinuousClock()
    private var queue: [PhoneMessage: Entry] = [:]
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
        guard topic != nil, queue[message] == nil else {
            result?(false)
            return
        }
        let now = clock.now
        queue[message] = Entry(expires: now + .seconds(600), retryAt: now, result: isOnline ? result : nil)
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
        for message in Array(queue.keys) {
            guard let entry = queue[message] else { continue }
            if now >= entry.expires {
                queue.removeValue(forKey: message)
                entry.task?.cancel()
                entry.result?(false)
            } else if isOnline, entry.task == nil, now >= entry.retryAt {
                send(message, entry: entry)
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

    private func send(_ message: PhoneMessage, entry: Entry) {
        guard let topic, PhoneTopic.isValid(topic), let body = try? PhoneTopic.body(
            topic: topic, title: String(localized: "Awake Anyway"), message: message.text
        ) else {
            queue.removeValue(forKey: message)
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
                MainActor.assumeIsolated { self?.completed(message, id: id, status: status) }
            }
        }
        queue[message]?.task = task
        queue[message]?.retryAt = clock.now + .seconds(30)
        task.resume()
    }

    private func completed(_ message: PhoneMessage, id: UUID, status: Int?) {
        guard let entry = queue[message], entry.id == id else { return }
        let success = status == 200
        if success || (status.map { (400..<500).contains($0) && $0 != 429 } ?? false) {
            queue.removeValue(forKey: message)
        } else {
            queue[message]?.task = nil
            queue[message]?.result = nil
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

private extension PhoneMessage {
    var text: String {
        switch self {
        case .finished: String(localized: "The agents are done.")
        case .waiting: String(localized: "Claude Code is waiting for your answer.")
        case .pausedBattery: String(localized: "Lid mode paused, battery is low.")
        case .pausedHeat: String(localized: "Lid mode paused, the Mac got too hot.")
        case .test: String(localized: "Test. Notifications work.")
        }
    }
}

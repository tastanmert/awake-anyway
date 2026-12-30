import Foundation
import AwakeCore

/// Choices that survive a restart. The lid mode is left out on purpose: a Mac that stays awake in a bag because of a
/// switch someone flipped last week is the accident this app tries to prevent.
@MainActor
struct Settings {
    static let batteryFloors = [50, 30, 20, 10]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["batteryFloor": 30, "lockWhenLidCloses": true])
    }

    var batteryFloor: Int {
        get { defaults.integer(forKey: "batteryFloor") }
        nonmutating set { defaults.set(newValue, forKey: "batteryFloor") }
    }

    var startsWithAgents: Bool {
        get { defaults.bool(forKey: "startsWithAgents") }
        nonmutating set { defaults.set(newValue, forKey: "startsWithAgents") }
    }

    var staysAwakeForAnswers: Bool {
        get { defaults.bool(forKey: "staysAwakeForAnswers") }
        nonmutating set { defaults.set(newValue, forKey: "staysAwakeForAnswers") }
    }

    var phoneNotifications: PhoneNotificationMode {
        get { defaults.string(forKey: "phoneNotifications").flatMap(PhoneNotificationMode.init(rawValue:)) ?? .off }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "phoneNotifications") }
    }

    var showsSessionNames: Bool {
        get { defaults.bool(forKey: "showsSessionNames") }
        nonmutating set { defaults.set(newValue, forKey: "showsSessionNames") }
    }

    var phoneTopic: String? {
        get {
            guard let topic = defaults.string(forKey: "phoneTopic"), PhoneTopic.isValid(topic) else { return nil }
            return topic
        }
        nonmutating set { defaults.set(newValue, forKey: "phoneTopic") }
    }

    var eventHistory: EventHistory {
        get { EventHistory(data: defaults.data(forKey: "eventHistory")) }
        nonmutating set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "eventHistory") }
        }
    }

    var lockWhenLidCloses: Bool {
        get { defaults.bool(forKey: "lockWhenLidCloses") }
        nonmutating set { defaults.set(newValue, forKey: "lockWhenLidCloses") }
    }

    /// Minutes offered in the menu. An empty selection is saved as such.
    var durations: [Int] {
        get {
            guard let stored = defaults.array(forKey: "durations") as? [Int] else { return Durations.defaults }
            if stored.isEmpty { return [] }
            let usable = Set(stored.filter(Durations.allowed.contains)).sorted()
            return usable.isEmpty ? Durations.defaults : usable
        }
        nonmutating set { defaults.set(newValue, forKey: "durations") }
    }

    /// Set while the screen was left on until turned off, so that it comes back after a restart.
    var keepsScreenOn: Bool {
        get { defaults.bool(forKey: "keepsScreenOn") }
        nonmutating set { defaults.set(newValue, forKey: "keepsScreenOn") }
    }

    /// Brightness to put back when the lid opens. Stored so that a crash cannot leave the screen black.
    var savedBrightness: Float? {
        get { defaults.object(forKey: "savedBrightness") as? Float }
        nonmutating set { defaults.set(newValue, forKey: "savedBrightness") }
    }

    var needsWiFiRestore: Bool {
        get { defaults.bool(forKey: "needsWiFiRestore") }
        nonmutating set { defaults.set(newValue, forKey: "needsWiFiRestore") }
    }
}

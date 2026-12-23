import Foundation

public enum Durations {
    public static let defaults = [30, 60, 180, 480]
    public static let allowed = 1...1440
    public static let presets = [15, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1440]

    public static func choices(including stored: [Int]) -> [Int] {
        Set(presets).union(stored.filter(allowed.contains)).sorted()
    }

    public static func title(_ minutes: Int, locale: Locale = .current) -> String {
        Duration.seconds(minutes * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(locale))
            .capitalized(with: locale)
    }
}

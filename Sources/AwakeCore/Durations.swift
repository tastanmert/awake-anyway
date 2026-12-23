import Foundation

public enum Durations {
    public static let defaults = [30, 60, 180, 480]
    public static let allowed = 1...1440

    public static func minutes(from text: String) -> Int? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let match = input.wholeMatch(of: /([0-9]+)\s*(?:minutes?|mins?|m)?/),
           let minutes = Int(match.1), allowed.contains(minutes) {
            return minutes
        }

        guard let match = input.wholeMatch(
            of: /([0-9]+)(?:\.([0-9]+))?\s*(?:hours?|hrs?|h)(?:\s*([0-9]+)\s*(?:minutes?|mins?|m)?)?/
        ), let hours = Int(match.1), hours <= allowed.upperBound / 60 else { return nil }

        var minutes = hours * 60
        if let fraction = match.2 {
            guard match.3 == nil else { return nil }
            // Whole minutes require hundredths of an hour in multiples of five.
            let digits = fraction.reversed().drop(while: { $0 == "0" }).reversed()
            guard digits.count <= 2 else { return nil }
            let hundredths = (Int(String(digits)) ?? 0) * (digits.count == 1 ? 10 : 1)
            guard hundredths.isMultiple(of: 5) else { return nil }
            minutes += hundredths * 60 / 100
        }
        if let remainder = match.3 {
            guard let extra = Int(remainder), extra <= allowed.upperBound - minutes else { return nil }
            minutes += extra
        }
        return allowed.contains(minutes) ? minutes : nil
    }

    public static func list(from text: String) -> [Int]? {
        if text.allSatisfy(\.isWhitespace) { return defaults }
        var durations = Set<Int>()
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            guard let minutes = minutes(from: String(part)) else { return nil }
            durations.insert(minutes)
            guard durations.count <= 10 else { return nil }
        }
        return durations.sorted()
    }

    public static func title(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        let hourTitle = "\(hours) \(hours == 1 ? "Hour" : "Hours")"
        let minuteTitle = "\(remainder) \(remainder == 1 ? "Minute" : "Minutes")"
        if hours == 0 { return minuteTitle }
        if remainder == 0 { return hourTitle }
        return "\(hourTitle) \(minuteTitle)"
    }

    public static func text(_ list: [Int]) -> String {
        list.map { minutes in
            let hours = minutes / 60
            let remainder = minutes % 60
            if hours == 0 { return "\(remainder)m" }
            if remainder == 0 { return "\(hours)h" }
            return "\(hours)h \(remainder)m"
        }.joined(separator: ", ")
    }
}

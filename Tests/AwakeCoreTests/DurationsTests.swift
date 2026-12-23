import AwakeCore
import Testing

struct DurationsTests {
    @Test(arguments: [
        ("45", 45), ("45m", 45), ("45 min", 45), ("45 minutes", 45),
        ("2h", 120), ("2 hours", 120), ("1.5h", 90), ("1h 30m", 90), ("1h30", 90),
        (" 1 H\t30 M ", 90), ("1.0500h", 63), ("1 minute", 1), ("1440m", 1440), ("24h", 1440),
    ])
    func `valid durations are read as minutes`(input: String, expected: Int) {
        #expect(Durations.minutes(from: input) == expected)
    }

    @Test(arguments: [
        "", " \t", "abc", "0", "-5", "25h", "1441m", "24h1", "1h 1h", "30m 1h", "0.01h",
        "1.50000000000000000000000000001h", "99999999999999999999999999999999m",
        "99999999999999999999999999999999h", "1h99999999999999999999999999999999",
    ])
    func `invalid durations are rejected`(input: String) {
        #expect(Durations.minutes(from: input) == nil)
    }

    @Test(arguments: [
        ("", [30, 60, 180, 480]), (" \n\t ", [30, 60, 180, 480]),
        ("1h, 30m, 60, 2h", [30, 60, 120]),
        ("10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 1", [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]),
    ])
    func `lists use defaults or sort unique durations`(input: String, expected: [Int]) {
        #expect(Durations.list(from: input) == expected)
    }

    @Test(arguments: ["30m,,1h", "30m, ,1h", ",30m", "1h,", "1h, abc", "1,2,3,4,5,6,7,8,9,10,11"])
    func `one invalid entry or more than ten durations rejects a list`(input: String) {
        #expect(Durations.list(from: input) == nil)
    }

    @Test(arguments: [
        (30, "30 Minutes"), (1, "1 Minute"), (60, "1 Hour"), (180, "3 Hours"), (90, "1 Hour 30 Minutes"),
        (121, "2 Hours 1 Minute"),
    ])
    func `menu titles spell out hours and minutes`(minutes: Int, expected: String) {
        #expect(Durations.title(minutes) == expected)
    }

    @Test(arguments: [
        ([30, 60, 90], "30m, 1h, 1h 30m"), ([1, 61, 1440], "1m, 1h 1m, 24h"),
        (Durations.defaults, "30m, 1h, 3h, 8h"),
    ])
    func `editable text round trips`(minutes: [Int], expected: String) {
        let text = Durations.text(minutes)
        #expect(text == expected)
        #expect(Durations.list(from: text) == minutes)
    }
}

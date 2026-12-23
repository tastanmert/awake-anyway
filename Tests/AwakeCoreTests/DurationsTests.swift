import AwakeCore
import Foundation
import Testing

struct DurationsTests {
    @Test(arguments: [
        (30, "30 Minutes", "30 Dakika"),
        (60, "1 Hour", "1 Saat"),
        (90, "1 Hour, 30 Minutes", "1 Saat 30 Dakika"),
        (180, "3 Hours", "3 Saat"),
        (1440, "24 Hours", "24 Saat"),
    ])
    func `menu titles spell out hours and minutes`(minutes: Int, english: String, turkish: String) {
        #expect(Durations.title(minutes, locale: Locale(identifier: "en_US")) == english)
        #expect(Durations.title(minutes, locale: Locale(identifier: "tr_TR")) == turkish)
    }

    @Test func `empty storage offers the presets`() {
        #expect(Durations.choices(including: []) == [15, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1440])
    }

    @Test func `choices include only unique valid minutes in ascending order`() {
        let choices = Durations.choices(including: [1441, 1440, 90, 17, 17, 1, 0, -1])
        #expect(choices == [1, 15, 17, 30, 45, 60, 90, 120, 180, 240, 360, 480, 720, 1440])
    }
}

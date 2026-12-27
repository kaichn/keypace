import Testing
@testable import KeyPace

@Suite("Usage count")
struct UsageCountTests {
    @Test("Each signal is due once per install, day and month")
    func due() {
        let sent: [UsageCount.Signal: String] = [.install: "2026-11-30", .day: "2026-12-26", .month: "2026-12-01"]
        #expect(UsageCount.due(today: "2026-12-27") { _ in nil } == [.install, .day, .month])
        #expect(UsageCount.due(today: "2026-12-26") { sent[$0] } == [])
        #expect(UsageCount.due(today: "2026-12-27") { sent[$0] } == [.day])
        #expect(UsageCount.due(today: "2027-01-01") { sent[$0] } == [.day, .month])
    }
}

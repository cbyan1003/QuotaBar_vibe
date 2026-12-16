import XCTest
@testable import QuotaCore

final class UsageLedgerTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    func testMonthsSumEachMonthThroughToday() {
        let june = date(2026, 6, 1)
        let july = date(2026, 7, 15)
        let august = date(2026, 8, 2)
        let later = date(2026, 8, 21)
        let today = date(2026, 8, 20, hour: 12)
        let ledger = UsageLedger(
            year: 2026,
            days: [
                day(june, claude: 100, codex: 50, usd: 1),
                day(july, claude: 10, codex: 0, usd: 2),
                day(date(2025, 7, 1), claude: 999, codex: 0, usd: 9),
                day(august, claude: 7, codex: 3, usd: 3),
                day(later, claude: 40, codex: 0, usd: 4),
            ],
            today: today)

        let months = ledger.months(calendar: calendar)
        XCTAssertEqual(months.map(\.month), Array(1...8))
        XCTAssertEqual(months[0].tokens, 0)
        XCTAssertEqual(months[5].tokens, 150)
        XCTAssertEqual(months[5].activeDays, 1)
        XCTAssertEqual(months[5].usd, 1, accuracy: 0.001)
        XCTAssertEqual(months[5].bySource, [
            UsageMonthSource(source: .claudeCode, tokens: 100),
            UsageMonthSource(source: .codexCLI, tokens: 50),
        ])
        XCTAssertEqual(months[6].tokens, 10)
        XCTAssertEqual(months[7].tokens, 10, "a day after today stays out of August")
        XCTAssertEqual(months[7].usd, 3, accuracy: 0.001)
    }

    func testAFutureYearHasNoMonths() {
        let ledger = UsageLedger(year: 2027, days: [day(date(2027, 1, 1), claude: 5, codex: 0, usd: 0)], today: date(2026, 8, 1))
        XCTAssertTrue(ledger.months(calendar: calendar).isEmpty)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func day(_ date: Date, claude: Int, codex: Int, usd: Double) -> UsageDay {
        var day = UsageDay(day: date)
        if claude > 0 { day.bySource[.claudeCode] = claude }
        if codex > 0 { day.bySource[.codexCLI] = codex }
        day.usd = usd
        return day
    }
}

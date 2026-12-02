// Run with:
//   swiftc app/MenuBarTitle.swift app/tests/menubar_title_check.swift -o "$TMPDIR/mbt" && "$TMPDIR/mbt"
// The entry point is @main (not top-level code) because swiftc only allows top-level
// statements in a file named main.swift when several files are compiled together.
import Foundation

@main
struct MenuBarTitleCheck {
    static func main() {
        precondition(menuBarTitle([("Work", 79)]) == " 79%", "one account")
        precondition(menuBarTitle([("Work", 79), ("Personal", 0)]) == " W 79% · P 0%", "two accounts")
        precondition(menuBarTitle([("Work", nil), ("Personal", 0)]) == " W — · P 0%", "expired first account")
        precondition(menuBarTitle([]) == " 0%", "no accounts")
        precondition(menuBarTitle([("Work", nil)]) == " —", "single expired account")

        precondition(mostConstrainedPercent(session: 42, weekly: 79) == 79, "weekly higher than session")
        precondition(mostConstrainedPercent(session: 90, weekly: 79) == 90, "session higher than weekly")
        precondition(mostConstrainedPercent(session: nil, weekly: 0) == 0, "no session, weekly only")
        precondition(mostConstrainedPercent(session: nil, weekly: 55) == 55, "no session follows weekly")

        // resetSummary: fixed UTC calendar so the dates do not depend on the machine's time zone.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func noon(_ day: Int, _ month: Int) -> Date {
            utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
        }
        precondition(resetSummary([(1, noon(5, 12))], calendar: utc) == "1 · expires 5 Dec 2026", "one grant")
        precondition(resetSummary([(1, noon(5, 12)), (1, noon(5, 12))], calendar: utc) == "2 · expires 5 Dec 2026", "same date")
        precondition(resetSummary([(1, noon(20, 12)), (2, noon(5, 12))], calendar: utc) == "3 · next expires 5 Dec 2026",
                     "several dates give the earliest")
        precondition(resetSummary([(1, noon(5, 12)), (0, noon(2, 12))], calendar: utc) == "1 · expires 5 Dec 2026", "zero-count grant ignored")
        precondition(resetSummary([(2, nil)], calendar: utc) == "2", "no expiry date")
        print("menubar_title_check: OK")
    }
}

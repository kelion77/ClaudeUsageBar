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
        precondition(menuBarTitle([("Work", 47), ("Personal", 0)], activeLabel: "Work") == " ●W 47% · P 0%", "active account marked")
        precondition(menuBarTitle([("Work", 47), ("Personal", 0)], activeLabel: "Personal") == " W 47% · ●P 0%", "active personal marked")
        precondition(menuBarTitle([("Work", 47)], activeLabel: "Work") == " 47%", "single account unmarked")
        let home = NSTemporaryDirectory() + "cub-org-\(getpid())"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try? #"{"projects":{},"oauthAccount":{"organizationUuid":"org-123"}}"#.write(toFile: home + "/.claude.json", atomically: true, encoding: .utf8)
        precondition(claudeCodeOrganizationId(home: home) == "org-123", "reads the login organization")
        precondition(claudeCodeOrganizationId(home: home + "/missing") == nil, "missing file gives nil")

        precondition(accountMenuBarPercent(session: 42, weekly: 79) == 42, "session shown even when weekly is higher")
        precondition(accountMenuBarPercent(session: 90, weekly: 79) == 90, "session shown when higher")
        precondition(accountMenuBarPercent(session: nil, weekly: 0) == 0, "no session, weekly only")
        precondition(accountMenuBarPercent(session: nil, weekly: 55) == 55, "no session follows weekly")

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
        // resetMoment: weekday and hour, rounded to the minute. 2026-12-04 is a Friday.
        let fri5am = utc.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 5))!
        precondition(resetMoment(fri5am, calendar: utc) == "FRI 5AM", "on the hour: \(resetMoment(fri5am, calendar: utc))")
        precondition(resetMoment(fri5am.addingTimeInterval(30 * 60), calendar: utc) == "FRI 5:30AM", "with minutes")
        precondition(resetMoment(fri5am.addingTimeInterval(-0.1), calendar: utc) == "FRI 5AM", "04:59:59.9 rounds to 5AM")
        precondition(resetMoment(fri5am.addingTimeInterval(9 * 3600), calendar: utc) == "FRI 2PM", "afternoon")
        precondition(resetMoment(fri5am.addingTimeInterval(19 * 3600), calendar: utc) == "SAT 12AM", "midnight")
        precondition(roundedToMinute(fri5am.addingTimeInterval(-15)) == fri5am, "04:59:45 rounds up to 05:00")
        precondition(roundedToMinute(fri5am.addingTimeInterval(20)) == fri5am, "05:00:20 rounds down to 05:00")
        // Cookies: a pasted trailing newline is removed; the claude.ai session never shares a cookie jar.
        precondition(cleanedCookie("sessionKey=abc; lastActiveOrg=x\n") == "sessionKey=abc; lastActiveOrg=x", "trailing newline")
        precondition(cleanedCookie("  sessionKey=abc \r\n") == "sessionKey=abc", "surrounding whitespace")
        let config = claudeAPISession.configuration
        precondition(config.httpCookieStorage == nil, "no cookie jar")
        precondition(config.httpShouldSetCookies == false, "stored cookies are never added")
        precondition(config.httpCookieAcceptPolicy == .never, "response cookies are never kept")
        print("menubar_title_check: OK")
    }
}

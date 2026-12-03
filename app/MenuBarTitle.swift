import Foundation

/// The percent shown for an account: its 5-hour session when the plan has one, else its weekly
/// limit. `session` is nil when the plan has no 5-hour limit (e.g. Personal on Ultra).
func accountMenuBarPercent(session: Int?, weekly: Int) -> Int {
    session ?? weekly
}

/// One-line summary of an account's banked limit resets for the popover: the total count and
/// the expiry. All grants expiring on one day give "2 · expires 5 Dec 2026"; several days give
/// "3 · next expires 5 Dec 2026" (the earliest). Grants without an expiry add to the count only.
func resetSummary(_ grants: [(count: Int, expiresAt: Date?)], calendar: Calendar = .current) -> String {
    let usable = grants.filter { $0.count > 0 }
    let total = usable.reduce(0) { $0 + $1.count }
    let ends = usable.compactMap { $0.expiresAt }
    guard let earliest = ends.min() else { return "\(total)" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "d MMM yyyy"
    // The last usable instant: an end at local midnight would otherwise read as the next day.
    func day(_ date: Date) -> String { formatter.string(from: date.addingTimeInterval(-1)) }
    let days = Set(ends.map(day))
    return days.count > 1 ? "\(total) · next expires \(day(earliest))" : "\(total) · expires \(day(earliest))"
}

/// A reset instant rounded to the nearest minute. The countdown, the weekday-hour and the hover
/// text all use it, so they name the same minute (an API value of 04:59:59.9 is 5:00).
func roundedToMinute(_ date: Date) -> Date {
    Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded() * 60)
}

/// Weekday and hour of a reset for the countdown label: "FRI 5AM", or "FRI 5:30AM" when the
/// minute is not zero. Rounded to the nearest minute, so an API value of 04:59:59.9 reads as 5AM.
func resetMoment(_ date: Date, calendar: Calendar = .current) -> String {
    let rounded = roundedToMinute(date)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = calendar.component(.minute, from: rounded) == 0 ? "EEE ha" : "EEE h:mma"
    return formatter.string(from: rounded).uppercased()
}

/// Builds the menu bar title text from one entry per configured account.
/// `percent == nil` means the account's cookie expired and is shown as an em dash.
/// - No entries: " 0%"
/// - One entry: " 20%"
/// - Two or more entries: " W 20% · P 45%" (first character of each label, uppercased)
func menuBarTitle(_ entries: [(label: String, percent: Int?)], activeLabel: String? = nil) -> String {
    switch entries.count {
    case 0:
        return " 0%"
    case 1:
        guard let percent = entries[0].percent else { return " —" }
        return " \(percent)%"
    default:
        let segments = entries.map { entry -> String in
            // "●" marks the account Claude Code is logged in to.
            let mark = entry.label == activeLabel ? "●" : ""
            let initial = mark + (entry.label.first.map { String($0).uppercased() } ?? "?")
            guard let percent = entry.percent else { return "\(initial) —" }
            return "\(initial) \(percent)%"
        }
        return " " + segments.joined(separator: " · ")
    }
}

/// The organization Claude Code is logged in to: `oauthAccount.organizationUuid` in
/// `<home>/.claude.json`. Read-only; nil when the file or the key cannot be read.
func claudeCodeOrganizationId(home: String = NSHomeDirectory()) -> String? {
    let url = URL(fileURLWithPath: home).appendingPathComponent(".claude.json")
    guard let data = try? Data(contentsOf: url),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let account = json["oauthAccount"] as? [String: Any],
          let org = account["organizationUuid"] as? String, !org.isEmpty else { return nil }
    return org
}

/// Session for claude.ai API calls. It keeps no cookie jar: each request sends only the Cookie header of its own
/// account. A shared jar stored one account's session cookie from a response and sent it with the other account's
/// requests, so claude.ai answered for the wrong login (HTTP 404 on the other org).
let claudeAPISession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    return URLSession(configuration: config)
}()

/// A pasted cookie without surrounding whitespace or newlines. A trailing newline makes CFNetwork drop the whole
/// Cookie header, which claude.ai answers with HTTP 403 ("cookie expired").
func cleanedCookie(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
}

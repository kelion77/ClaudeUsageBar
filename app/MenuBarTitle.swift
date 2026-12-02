import Foundation

/// The percent shown for an account: the most constrained limit, i.e. the highest percent
/// used. `session` is nil when the plan has no 5-hour limit, so only the weekly one counts.
func mostConstrainedPercent(session: Int?, weekly: Int) -> Int {
    guard let session = session else { return weekly }
    return max(session, weekly)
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

/// Builds the menu bar title text from one entry per configured account.
/// `percent == nil` means the account's cookie expired and is shown as an em dash.
/// - No entries: " 0%"
/// - One entry: " 20%"
/// - Two or more entries: " W 20% · P 45%" (first character of each label, uppercased)
func menuBarTitle(_ entries: [(label: String, percent: Int?)]) -> String {
    switch entries.count {
    case 0:
        return " 0%"
    case 1:
        guard let percent = entries[0].percent else { return " —" }
        return " \(percent)%"
    default:
        let segments = entries.map { entry -> String in
            let initial = entry.label.first.map { String($0).uppercased() } ?? "?"
            guard let percent = entry.percent else { return "\(initial) —" }
            return "\(initial) \(percent)%"
        }
        return " " + segments.joined(separator: " · ")
    }
}

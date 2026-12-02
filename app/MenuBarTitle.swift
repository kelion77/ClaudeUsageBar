import Foundation

/// Builds the menu bar title text from one entry per configured account.
/// `percent == nil` means the account's cookie expired and is shown as an em dash.
/// `resets` is the number of banked limit resets; a segment with a percent and
/// `resets > 0` gets a `↻N` suffix.
/// - No entries: " 0%"
/// - One entry: " 20%" or " 20% ↻1"
/// - Two or more entries: " W 20%↻1 · P 45%" (first character of each label, uppercased)
func menuBarTitle(_ entries: [(label: String, percent: Int?, resets: Int)]) -> String {
    switch entries.count {
    case 0:
        return " 0%"
    case 1:
        guard let percent = entries[0].percent else { return " —" }
        let badge = entries[0].resets > 0 ? " ↻\(entries[0].resets)" : ""
        return " \(percent)%\(badge)"
    default:
        let segments = entries.map { entry -> String in
            let initial = entry.label.first.map { String($0).uppercased() } ?? "?"
            guard let percent = entry.percent else { return "\(initial) —" }
            let badge = entry.resets > 0 ? "↻\(entry.resets)" : ""
            return "\(initial) \(percent)%\(badge)"
        }
        return " " + segments.joined(separator: " · ")
    }
}

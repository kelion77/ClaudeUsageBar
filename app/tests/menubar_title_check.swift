// Run with:
//   swiftc app/MenuBarTitle.swift app/tests/menubar_title_check.swift -o "$TMPDIR/mbt" && "$TMPDIR/mbt"
// The entry point is @main (not top-level code) because swiftc only allows top-level
// statements in a file named main.swift when several files are compiled together.
import Foundation

@main
struct MenuBarTitleCheck {
    static func main() {
        precondition(menuBarTitle([("Work", 20, 0)]) == " 20%", "one account")
        precondition(menuBarTitle([("Work", 20, 0), ("Personal", 45, 0)]) == " W 20% · P 45%", "two accounts")
        precondition(menuBarTitle([("Work", nil, 0), ("Personal", 45, 0)]) == " W — · P 45%", "expired first account")
        precondition(menuBarTitle([]) == " 0%", "no accounts")
        precondition(menuBarTitle([("Work", 20, 1)]) == " 20% ↻1", "one account with a banked reset")
        precondition(menuBarTitle([("Work", 20, 1), ("Personal", 76, 0)]) == " W 20%↻1 · P 76%", "two accounts, reset on first")
        precondition(menuBarTitle([("Work", nil, 0)]) == " —", "single expired account")
        print("menubar_title_check: OK")
    }
}

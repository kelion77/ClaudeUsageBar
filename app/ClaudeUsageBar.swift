import SwiftUI
import AppKit
import WebKit
import Carbon
import ServiceManagement


// Secondary text: system gray in dark; darker in light, where the vibrant
// ~50% gray over the white popover backing reads as washed out.
extension Color {
    static let secondaryText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .secondaryLabelColor
            : NSColor(white: 0.24, alpha: 1.0) // opaque: vibrancy washes out alpha grays
    })
}

/// Compact choice control with the accent-blue selection of the app's prominent
/// buttons. Native segmented pickers only tint while their window is key, which
/// the popover never is, so they read as flat gray.
struct ChoicePills: View {
    @Binding var selection: String
    let options: [(label: String, tag: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.tag) { option in
                let selected = selection == option.tag
                Button(action: { selection = option.tag }) {
                    Text(option.label)
                        .font(.caption)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundColor(selected ? .white : Color.secondaryText)
                        .frame(minWidth: 64)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.15)))
        .fixedSize()
    }
}

/// A banked limit reset the user can trigger (Claude grant or Codex reset credit).
struct ResetGrant: Equatable {
    let title: String
    let count: Int
    let expiresAt: Date?
}

/// Banked resets as a plain line: count on the left, expiry aligned right.
struct ResetRow: View {
    let title: String
    let detail: String?
    let help: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let detail = detail {
                Text(detail)
            }
        }
        .font(.caption)
        .foregroundColor(Color.secondaryText)
        .help(help)
    }
}

// Where usage "should" sit right now, given how far into the reset window we
// are. Built by the view layer from a Pace; the two fields travel together so a
// tick can never be drawn without the tooltip explaining it.
struct PaceMarker {
    let expected: Double   // 0...1
    let tooltip: String
}

// Deterministic usage bar: the native linear ProgressView ignores .tint() in
// light (aqua) and vibrant rendering and falls back to accent blue.
struct UsageBar: View {
    let value: Double
    let color: Color
    var pace: PaceMarker? = nil

    @State private var isHovering = false

    private let tickWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: max(0, min(1, value)) * geo.size.width)
                // Pace tick. Neutral rather than coloured so it stays legible over
                // both the saturated fill and the faint track, in either
                // appearance, without competing with the green/orange/red.
                if let pace = pace {
                    Rectangle()
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: tickWidth)
                        .offset(x: max(0, min(1, pace.expected)) * geo.size.width - tickWidth / 2)
                }
            }
            // Trims a tick near either end against the rounded cap instead of
            // letting it poke out past the bar.
            .clipShape(Capsule())
            // Drawn after the clip so the bubble isn't trimmed to the capsule, and
            // anchored to the bar's leading edge rather than centred on the tick:
            // the popup is only 360pt wide, so a bubble that tracks the tick runs
            // off the right-hand side.
            .overlay(alignment: .topLeading) {
                if let pace = pace, isHovering {
                    PaceTooltip(text: pace.tooltip)
                        .offset(y: -24)
                }
            }
        }
        .frame(height: 6)
        // Hover, not .help(): the popover is never the key window (nothing calls
        // NSApp.activate) and AppKit tooltips don't fire in an inactive one — the
        // same reason PasteableNSTextView implements Cmd-V by hand. Tracked on the
        // whole bar, since a 1.5pt tick is nothing to aim at.
        .onHover { isHovering = $0 }
    }
}

// Tooltip bubble for the pace marker.
//
// Solid backing rather than a material: over the popover's own translucent
// backing a material reads as muddy. Sized to its text, which is safe because
// the string is bounded — at its longest, "Under pace: 100% used, 100% expected by now"
// still sits comfortably inside the bar.
struct PaceTooltip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundColor(Color.primary)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .allowsHitTesting(false)
    }
}

// Main entry point
class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var popover: NSPopover!
    var usageManager: UsageManager!          // slot 0 (shortcut and login-item settings)
    var usageManagers: [UsageManager] = []   // one manager per account slot
    var statusManager: StatusManager!
    var updateManager: UpdateManager!
    var eventMonitor: Any?
    var hotKeyRef: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // NSUserNotification (deprecated but works without permissions for unsigned apps)
        NSLog("✅ App launched, notifications ready")

        // Create status bar item with variable length for compact display
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            // Create Claude logo as initial icon
            updateStatusIcon(percentage: 0)
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self

            // Force the button to be visible
            button.appearsDisabled = false
            button.isEnabled = true
        }

        // Initialize managers
        usageManagers = [
            UsageManager(slot: 0, statusItem: statusItem, delegate: self),
            UsageManager(slot: 1, statusItem: statusItem, delegate: self)
        ]
        usageManager = usageManagers[0]
        statusManager = StatusManager()
        updateManager = UpdateManager()

        // Create popover
        popover = NSPopover()
        // Initial guess; SwiftUI's intrinsic size (capped at 600) will drive the actual size.
        popover.contentSize = NSSize(width: 360, height: 320)
        popover.behavior = .transient
        var rootView = UsageView(
            primary: usageManagers[0],
            secondary: usageManagers[1],
            statusManager: statusManager,
            updateManager: updateManager
        )
        // Size the popover through contentSize, which keeps it anchored to the status item.
        // Letting the hosting view resize the window grows it upward past the menu bar.
        rootView.onHeightChange = { [weak self] height in
            DispatchQueue.main.async {
                guard let popover = self?.popover,
                      abs(popover.contentSize.height - height) > 0.5 else { return }
                popover.contentSize = NSSize(width: 360, height: height)
            }
        }
        let hostingController = NSHostingController(rootView: rootView)
        if #available(macOS 13.0, *) {
            hostingController.sizingOptions = []
        }
        popover.contentViewController = hostingController

        // Appearance preference: "system" (default) tracks the macOS light/dark
        // setting; "dark"/"light" force one (dark was hard-forced in v1.3.2 and
        // users complained about losing light mode). Applied after the popover
        // exists so both NSApp and the popover get styled.
        applyAppearancePreference()

        // Re-apply when macOS flips light/dark, so a forced mode that matches
        // the system switches back to the native (inherited) rendering.
        DistributedNotificationCenter.default.addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            // The defaults key can lag the notification; re-resolve a tick later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self?.applyAppearancePreference()
            }
        }

        // Fetch initial data
        usageManagers.forEach { $0.fetchUsage() }
        statusManager.fetch()
        updateManager.fetch()

        // Usage + Anthropic status are time-sensitive — poll every 5 min.
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            self.usageManagers.forEach { $0.fetchUsage() }
            self.statusManager.fetch()
        }

        // The active-account mark follows the Claude Code login: re-read its org when ~/.claude.json changes.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            self.refreshActiveAccountIfChanged()
        }

        // Adopt Claude Code's latest OAuth pair for the account it is logged in to, so a Claude Code refresh is
        // saved within 30 s and before a later account switch. No network call unless the access token changed.
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            self.usageManagers.forEach { $0.syncClaudeCodeLoginIfActive() }
        }

        // App updates are infrequent (new release at most weekly) — poll every 3 hours.
        Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { _ in
            self.updateManager.fetch()
        }

        // Set up Cmd+U keyboard shortcut
        setupKeyboardShortcut()
    }

    func applyAppearancePreference() {
        let mode = UserDefaults.standard.string(forKey: "appearance_mode") ?? "system"
        let systemIsDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        let isDark: Bool
        switch mode {
        case "dark":  isDark = true
        case "light": isDark = false
        default:      isDark = systemIsDark
        }
        // Always set an explicit, resolved appearance ("System" resolves to the
        // current macOS setting) so every mode uses the same rendering path:
        // inherited "vibrant" rendering drops ProgressView tints (bars turn
        // accent-blue) and shades colors slightly differently, which made
        // System and Dark look different. Set on the popover too — it doesn't
        // reliably restyle from NSApp.appearance alone once created.
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        popover?.appearance = appearance
    }

    func setupKeyboardShortcut() {
        // Check Accessibility permissions
        checkAccessibilityPermissions()

        // Only register if user has the shortcut enabled
        if usageManager.shortcutEnabled {
            registerGlobalHotKey()
        }
    }

    func setShortcutEnabled(_ enabled: Bool) {
        if enabled {
            registerGlobalHotKey()
        } else {
            unregisterGlobalHotKey()
        }
    }

    func checkAccessibilityPermissions() {
        // Check if app has Accessibility permissions
        let trusted = AXIsProcessTrusted()

        if !trusted {
            NSLog("⚠️ Accessibility permissions not granted")
            // Show alert to guide user
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let alert = NSAlert()
                alert.messageText = "Accessibility Permission Required"
                alert.informativeText = "ClaudeUsageBar needs Accessibility permission to use the Cmd+U keyboard shortcut.\n\nPlease enable it in:\nSystem Settings → Privacy & Security → Accessibility"
                alert.alertStyle = .informational
                alert.addButton(withTitle: "Open System Settings")
                alert.addButton(withTitle: "Skip for Now")

                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    // Open System Settings
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
        } else {
            NSLog("✅ Accessibility permissions granted")
        }
    }

    func registerGlobalHotKey() {
        // Guard against double registration
        if hotKeyRef != nil { return }

        var hotKeyID = EventHotKeyID()
        // Use simple numeric ID instead of FourCharCode
        hotKeyID.signature = 0x436C5542 // 'ClUB' as hex
        hotKeyID.id = 1

        // Cmd+U key code
        let keyCode: UInt32 = 32 // 'U' key
        let modifiers: UInt32 = UInt32(cmdKey)

        // Create event spec for hotkey
        var eventType = EventTypeSpec()
        eventType.eventClass = OSType(kEventClassKeyboard)
        eventType.eventKind = OSType(kEventHotKeyPressed)

        // Install event handler
        var handler: EventHandlerRef?
        let callback: EventHandlerUPP = { (nextHandler, event, userData) -> OSStatus in
            // Get the AppDelegate instance
            let appDelegate = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()

            // Toggle popover
            DispatchQueue.main.async {
                appDelegate.togglePopover()
            }

            return noErr
        }

        // Install the handler
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, selfPtr, &handler)

        // Register the hotkey
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)

        if status == noErr {
            NSLog("✅ Registered Cmd+U hotkey successfully")
        } else {
            NSLog("❌ Failed to register hotkey, status: \(status)")
        }
    }

    func unregisterGlobalHotKey() {
        if let hotKey = hotKeyRef {
            UnregisterEventHotKey(hotKey)
            hotKeyRef = nil
            NSLog("🗑️ Unregistered Cmd+U hotkey")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        unregisterGlobalHotKey()
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    @objc func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    @objc func handleClick() {
        guard let event = NSApp.currentEvent else { return }

        if event.type == .rightMouseUp {
            // Right click - show menu
            let menu = NSMenu()
            let toggleItem = NSMenuItem(title: "Toggle Usage (⌘U)", action: #selector(togglePopover), keyEquivalent: "u")
            toggleItem.keyEquivalentModifierMask = .command
            menu.addItem(toggleItem)
            menu.addItem(NSMenuItem.separator())
            menu.addItem(NSMenuItem(title: "Quit ClaudeUsageBar", action: #selector(quitApp), keyEquivalent: "q"))
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            // Left click - toggle popover
            togglePopover()
        }
    }

    func openPopover() {
        if let button = statusItem.button {
            // Force UI refresh by updating percentages
            DispatchQueue.main.async {
                self.usageManagers.forEach { $0.updatePercentages() }
            }

            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

            // Add event monitor to detect clicks outside the popover
            eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if self?.popover.isShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    func closePopover() {
        popover.performClose(nil)

        // Remove event monitor
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    /// Recomputes the menu bar icon colour and title from every configured account.
    /// Only configured managers (a pasted cookie or a Claude Code OAuth pair) take part; an expired account has no percent.
    func refreshStatusItem() {
        let configured = usageManagers.filter { $0.isConfigured }
        let entries = configured.map {
            (label: $0.label, percent: $0.authExpired ? nil : Optional($0.menuBarPercent))
        }
        let highest = entries.compactMap { $0.percent }.max() ?? 0
        updateStatusIcon(percentage: highest, title: menuBarTitle(entries, activeLabel: activeClaudeCodeLabel()))
        writeUsageSnapshot()
    }

    private var lastConfigModified: Date?
    private var lastActiveOrg: String?

    /// Redraws the menu bar when the Claude Code login's organisation changed (e.g. after /login or a switch).
    /// Parses ~/.claude.json only after its modification date changed; no network call.
    func refreshActiveAccountIfChanged() {
        let path = NSHomeDirectory() + "/.claude.json"
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        guard modified != lastConfigModified else { return }
        lastConfigModified = modified
        let org = claudeCodeOrganizationId()
        guard org != lastActiveOrg else { return }
        lastActiveOrg = org
        refreshStatusItem()
    }

    /// Label of the account Claude Code is logged in to (its org matches the login's), or nil.
    func activeClaudeCodeLabel() -> String? {
        guard let org = claudeCodeOrganizationId() else { return nil }
        return usageManagers.first { $0.isConfigured && $0.orgId == org }?.label
    }

    /// Rewrites ~/Library/Application Support/ClaudeUsageBar/usage-snapshot.json for KEL Pulse
    /// (contract in UsageSnapshot.swift). Directory 0700, temp file 0600, then an atomic rename.
    /// Never contains a cookie or header value; a failure is only logged.
    func writeUsageSnapshot() {
        let inputs = usageManagers.filter { $0.isConfigured }.map { $0.snapshotInput() }
        do {
            let data = try usageSnapshotJSON(inputs, writtenAt: Date())
            let fm = FileManager.default
            let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("ClaudeUsageBar", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let tmp = dir.appendingPathComponent("usage-snapshot.json.tmp")
            let final = dir.appendingPathComponent("usage-snapshot.json")
            try? fm.removeItem(at: tmp)
            guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                NSLog("❌ Snapshot: could not create temp file")
                return
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            if rename(tmp.path, final.path) != 0 {
                NSLog("❌ Snapshot: rename failed (errno \(errno))")
            }
        } catch {
            NSLog("❌ Snapshot: \(error.localizedDescription)")
        }
    }

    func updateStatusIcon(percentage: Int, title: String? = nil) {
        guard let button = statusItem.button else { return }

        // Determine color based on percentage
        let color: NSColor
        if percentage < 70 {
            color = NSColor(red: 0.13, green: 0.77, blue: 0.37, alpha: 1.0) // Green
        } else if percentage < 90 {
            color = NSColor(red: 1.0, green: 0.8, blue: 0.0, alpha: 1.0) // Yellow
        } else {
            color = NSColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0) // Red
        }

        // Create spark icon with color
        let sparkIcon = createSparkIcon(color: color)

        // Set image and title
        button.image = sparkIcon
        button.title = title ?? " \(percentage)%"
    }

    func createSparkIcon(color: NSColor) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)

        image.lockFocus()

        // SVG path: M8 1L9 6L13 3L10 7L15 8L10 9L13 13L9 10L8 15L7 10L3 13L6 9L1 8L6 7L3 3L7 6L8 1Z
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 8, y: 1))
        path.line(to: NSPoint(x: 9, y: 6))
        path.line(to: NSPoint(x: 13, y: 3))
        path.line(to: NSPoint(x: 10, y: 7))
        path.line(to: NSPoint(x: 15, y: 8))
        path.line(to: NSPoint(x: 10, y: 9))
        path.line(to: NSPoint(x: 13, y: 13))
        path.line(to: NSPoint(x: 9, y: 10))
        path.line(to: NSPoint(x: 8, y: 15))
        path.line(to: NSPoint(x: 7, y: 10))
        path.line(to: NSPoint(x: 3, y: 13))
        path.line(to: NSPoint(x: 6, y: 9))
        path.line(to: NSPoint(x: 1, y: 8))
        path.line(to: NSPoint(x: 6, y: 7))
        path.line(to: NSPoint(x: 3, y: 3))
        path.line(to: NSPoint(x: 7, y: 6))
        path.close()

        color.setFill()
        path.fill()

        image.unlockFocus()
        image.isTemplate = false

        return image
    }
}

// NSColor extension for hex conversion
extension NSColor {
    var hexString: String {
        guard let rgbColor = self.usingColorSpace(.deviceRGB) else {
            return "#000000"
        }
        let r = Int(rgbColor.redComponent * 255)
        let g = Int(rgbColor.greenComponent * 255)
        let b = Int(rgbColor.blueComponent * 255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

// Main entry point
@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

class UsageManager: ObservableObject {
    @Published var sessionUsage: Int = 0
    // False when the plan has no 5-hour limit (`five_hour: null`, e.g. Max 20x).
    @Published var hasSession: Bool = false
    @Published var sessionLimit: Int = 100
    @Published var weeklyUsage: Int = 0
    @Published var weeklyLimit: Int = 100
    @Published var weeklySonnetUsage: Int = 0
    @Published var weeklySonnetLimit: Int = 100
    @Published var weeklyFableUsage: Int = 0
    @Published var weeklyFableLimit: Int = 100
    // Extra usage spend (from /overage_spend_limit). Shown only when there's spend.
    @Published var extraSpentMinor: Int = 0
    @Published var extraLimitMinor: Int = 0
    @Published var extraResetsAt: Date?
    @Published var freeCreditsMinor: Int = 0   // remaining free/promo credits (/prepaid/credits)
    // Banked usage-limit resets the user can trigger on claude.ai (e.g. the Opus 5.5
    // launch grant). Read-only here: using one is a POST on /reset_rate_limits.
    @Published var limitResetsLeft: Int = 0
    @Published var limitResetGrants: [ResetGrant] = []
    @Published var creditCurrency: String = "USD"
    @Published var hasCreditUsage: Bool = false
    // Dollar allowance claude.ai calls `iguana_necktie` (e.g. $250, renews monthly).
    // nil when the account doesn't have it: the row is hidden entirely.
    @Published var sessionCreditsUsed: Double = 0
    @Published var sessionCreditsLimit: Double = 0
    @Published var sessionCreditsResetsAt: Date?
    @Published var sessionResetsAt: Date?
    @Published var weeklyResetsAt: Date?
    @Published var weeklySonnetResetsAt: Date?
    @Published var weeklyFableResetsAt: Date?
    @Published var lastUpdated: Date = Date()
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var usageNotificationsEnabled: Bool = true
    @Published var statusNotificationsEnabled: Bool = true
    @Published var openAtLogin: Bool = false
    @Published var hasWeeklySonnet: Bool = false
    @Published var hasWeeklyFable: Bool = false
    @Published var hasFetchedData: Bool = false
    @Published var isAccessibilityEnabled: Bool = false
    @Published var shortcutEnabled: Bool = true
    @Published var paceMarkerEnabled: Bool = false

    // Account slot (0 or 1). Slot 0 keeps the legacy UserDefaults keys so an existing
    // cookie and notification threshold carry over without migration.
    let slot: Int
    @Published var label: String = ""
    // True after a 401/403 on /usage; cleared by the next 200.
    @Published var authExpired: Bool = false

    private var statusItem: NSStatusItem?
    private var sessionCookie: String = ""
    private weak var delegate: AppDelegate?
    private var lastNotifiedThreshold: Int = 0
    private var settingsObserver: NSObjectProtocol?

    // Posted after saveSettings() so every manager reloads the global settings.
    static let settingsChangedNotification = Notification.Name("ClaudeUsageSettingsChanged")

    private var cookieKey: String { slot == 0 ? "claude_session_cookie" : "claude_session_cookie_\(slot)" }
    private var thresholdKey: String { slot == 0 ? "last_notified_threshold" : "last_notified_threshold_\(slot)" }
    private var labelKey: String { "account_label_\(slot)" }
    private var defaultLabel: String { slot == 0 ? "Work" : "Personal" }

    // Org id of the account this slot belongs to (from lastActiveOrg or bootstrap, kept in UserDefaults so the
    // slot's org is known without a working cookie); read by the snapshot and the Claude Code match.
    private(set) var orgId: String? {
        didSet {
            if let org = orgId, org != oldValue { UserDefaults.standard.set(org, forKey: orgKey) }
        }
    }
    private var orgKey: String { "account_org_\(slot)" }

    // Slot 1 (Personal) reads usage through a Claude Code OAuth pair kept in the app's own Keychain item.
    // Slot 0 (Work) stays cookie-only.
    var usesClaudeCodeLogin: Bool { slot == 1 }
    private var oauthAccount: OAuthAccount?
    // Whether the app's own Keychain item holds a pair. Read off the main thread, so it is a cached value.
    @Published private(set) var hasOAuthPair: Bool = false
    // Set while the OAuth sign-in needs Kel to log Claude Code in to this account again; the text names that step.
    @Published private(set) var oauthProblem: String?
    var oauthLost: Bool { oauthProblem != nil }

    var storedCookie: String { sessionCookie }
    var hasCookie: Bool { !sessionCookie.isEmpty }
    var isConfigured: Bool { hasCookie || hasOAuthPair }
    // Shown in place of the bars when the account cannot be read.
    var expiredMessage: String { oauthProblem ?? "\(label): cookie expired — paste a new one" }

    // Percent used of each limit. Plans without a 5-hour limit have no session percent.
    private var sessionPercentUsed: Int? {
        hasSession ? Int((Double(sessionUsage) / Double(sessionLimit)) * 100) : nil
    }
    private var weeklyPercentUsed: Int {
        Int((Double(weeklyUsage) / Double(weeklyLimit)) * 100)
    }

    // Percent shown in the menu bar: the 5-hour session when the plan has one, else the weekly limit.
    var menuBarPercent: Int {
        accountMenuBarPercent(session: sessionPercentUsed, weekly: weeklyPercentUsed)
    }

    init(slot: Int = 0, statusItem: NSStatusItem?, delegate: AppDelegate? = nil) {
        self.slot = slot
        self.statusItem = statusItem
        self.delegate = delegate
        loadSessionCookie()
        orgId = UserDefaults.standard.string(forKey: orgKey)
            ?? (usesClaudeCodeLogin ? Self.cookieOrganizationId(sessionCookie) : nil)
        if let org = orgId { UserDefaults.standard.set(org, forKey: orgKey) }  // didSet does not run in init
        loadLabel()
        loadSettings()
        checkAccessibilityStatus()
        if usesClaudeCodeLogin {
            let account = OAuthAccount.system(liveOrg: { claudeCodeOrganizationId() })
            oauthAccount = account
            account.hasOwnPair { [weak self] has in
                self?.hasOAuthPair = has
                self?.delegate?.refreshStatusItem()
            }
        }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UsageManager.settingsChangedNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self, (note.object as AnyObject?) !== self else { return }
            self.loadSettings()
        }
    }

    deinit {
        if let observer = settingsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Plain-value view of this account for the usage snapshot (no cookie, no headers).
    func snapshotInput() -> SnapshotAccountInput {
        SnapshotAccountInput(
            slot: slot, label: label, orgId: orgId,
            fetchedAt: hasFetchedData ? lastUpdated : nil,
            authExpired: authExpired, error: errorMessage,
            hasSession: hasSession, sessionPercent: sessionUsage, sessionResetsAt: sessionResetsAt,
            weeklyPercent: weeklyUsage, weeklyResetsAt: weeklyResetsAt,
            hasWeeklySonnet: hasWeeklySonnet, sonnetPercent: weeklySonnetUsage, sonnetResetsAt: weeklySonnetResetsAt,
            hasWeeklyFable: hasWeeklyFable, fablePercent: weeklyFableUsage, fableResetsAt: weeklyFableResetsAt,
            extraSpentMinor: extraSpentMinor, extraLimitMinor: extraLimitMinor, currency: creditCurrency,
            limitResets: limitResetGrants.map {
                SnapshotLimitReset(title: $0.title, count: $0.count, expiresAt: $0.expiresAt)
            })
    }

    func loadLabel() {
        let saved = UserDefaults.standard.string(forKey: labelKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        label = saved.isEmpty ? defaultLabel : saved
    }

    func saveLabel() {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        label = trimmed.isEmpty ? defaultLabel : trimmed
        UserDefaults.standard.set(label, forKey: labelKey)
        UserDefaults.standard.synchronize()
        delegate?.refreshStatusItem()
    }

    func checkAccessibilityStatus() {
        isAccessibilityEnabled = AXIsProcessTrusted()
    }

    func loadSessionCookie() {
        if let savedCookie = UserDefaults.standard.string(forKey: cookieKey) {
            // A pasted cookie can end with a newline; CFNetwork then drops the Cookie header (HTTP 403).
            sessionCookie = cleanedCookie(savedCookie)
        }
    }

    func loadSettings() {
        // Migrate from legacy single notifications_enabled flag (pre-v1.1) to split flags
        let hasUsageKey  = UserDefaults.standard.object(forKey: "usage_notifications_enabled")  != nil
        let hasStatusKey = UserDefaults.standard.object(forKey: "status_notifications_enabled") != nil

        if !hasUsageKey || !hasStatusKey {
            let legacyHasKey = UserDefaults.standard.object(forKey: "notifications_enabled") != nil
            let legacyValue  = legacyHasKey ? UserDefaults.standard.bool(forKey: "notifications_enabled") : true
            if !hasUsageKey {
                usageNotificationsEnabled = legacyValue
                UserDefaults.standard.set(legacyValue, forKey: "usage_notifications_enabled")
            }
            if !hasStatusKey {
                statusNotificationsEnabled = legacyValue
                UserDefaults.standard.set(legacyValue, forKey: "status_notifications_enabled")
            }
        }
        if hasUsageKey {
            usageNotificationsEnabled = UserDefaults.standard.bool(forKey: "usage_notifications_enabled")
        }
        if hasStatusKey {
            statusNotificationsEnabled = UserDefaults.standard.bool(forKey: "status_notifications_enabled")
        }

        // Reflect the real system login-item state, not just a stored bool.
        if #available(macOS 13.0, *) {
            openAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            openAtLogin = UserDefaults.standard.bool(forKey: "open_at_login")
        }
        lastNotifiedThreshold = UserDefaults.standard.integer(forKey: thresholdKey)
        // Default shortcut to enabled if not previously set
        if UserDefaults.standard.object(forKey: "shortcut_enabled") == nil {
            shortcutEnabled = true
        } else {
            shortcutEnabled = UserDefaults.standard.bool(forKey: "shortcut_enabled")
        }
        // Off unless switched on: an upgrade shouldn't change how the bars look
        // without being asked. bool(forKey:) already returns false when unset.
        paceMarkerEnabled = UserDefaults.standard.bool(forKey: "pace_marker_enabled")
    }

    func saveSettings() {
        UserDefaults.standard.set(usageNotificationsEnabled,  forKey: "usage_notifications_enabled")
        UserDefaults.standard.set(statusNotificationsEnabled, forKey: "status_notifications_enabled")
        UserDefaults.standard.set(openAtLogin, forKey: "open_at_login")
        UserDefaults.standard.set(shortcutEnabled, forKey: "shortcut_enabled")
        UserDefaults.standard.set(paceMarkerEnabled, forKey: "pace_marker_enabled")
        UserDefaults.standard.synchronize()
        NotificationCenter.default.post(name: UsageManager.settingsChangedNotification, object: self)
    }

    // Actually register/unregister the app as a macOS login item.
    func applyLoginItem(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            NSLog("🔑 Login item \(enabled ? "registered" : "unregistered")")
        } catch {
            NSLog("❌ Login item error: \(error.localizedDescription)")
        }
    }

    func saveSessionCookie(_ cookie: String) {
        let cookie = cleanedCookie(cookie)
        NSLog("ClaudeUsage: Saving cookie, length: \(cookie.count)")
        sessionCookie = cookie
        UserDefaults.standard.set(cookie, forKey: cookieKey)
        UserDefaults.standard.synchronize()
        NSLog("ClaudeUsage: Cookie saved successfully")
    }

    // Clears the cookie and the data only: `account_org_<slot>` and the OAuth Keychain item stay, so the slot keeps
    // reading through Claude Code.
    func clearSessionCookie() {
        NSLog("ClaudeUsage: Clearing cookie")
        sessionCookie = ""
        UserDefaults.standard.removeObject(forKey: cookieKey)
        UserDefaults.standard.synchronize()

        // The usage of a slot with an OAuth pair does not depend on the cookie; only these values do.
        extraSpentMinor = 0
        extraLimitMinor = 0
        extraResetsAt = nil
        freeCreditsMinor = 0
        hasCreditUsage = false
        if hasOAuthPair {
            fetchUsage()
            return
        }

        // Reset all data
        sessionUsage = 0
        weeklyUsage = 0
        weeklySonnetUsage = 0
        weeklyFableUsage = 0
        sessionResetsAt = nil
        weeklyResetsAt = nil
        weeklySonnetResetsAt = nil
        weeklyFableResetsAt = nil
        limitResetsLeft = 0
        limitResetGrants = []
        sessionCreditsLimit = 0
        sessionCreditsUsed = 0
        sessionCreditsResetsAt = nil
        hasFetchedData = false
        hasWeeklySonnet = false
        hasWeeklyFable = false
        errorMessage = nil
        authExpired = false
        lastNotifiedThreshold = 0
        UserDefaults.standard.set(0, forKey: thresholdKey)

        // Refresh the menu bar (this account no longer takes part in it)
        delegate?.refreshStatusItem()

        NSLog("ClaudeUsage: Cookie cleared, data reset")
    }

    func fetchOrganizationId(completion: @escaping (String?) -> Void) {
        // Get org ID from the lastActiveOrg cookie value
        let cookieParts = sessionCookie.components(separatedBy: ";")
        for part in cookieParts {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("lastActiveOrg=") {
                let orgId = trimmed.replacingOccurrences(of: "lastActiveOrg=", with: "")
                NSLog("📋 Found org ID in cookie: \(orgId)")
                completion(orgId)
                return
            }
        }

        // If not in cookie, fetch from bootstrap
        guard let url = URL(string: "https://claude.ai/api/bootstrap") else {
            completion(nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("sessionKey=\(sessionCookie)", forHTTPHeaderField: "Cookie")

        NSLog("📡 Fetching bootstrap to get org ID...")

        claudeAPISession.dataTask(with: request) { data, response, error in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let account = json["account"] as? [String: Any],
                  let lastActiveOrgId = account["lastActiveOrgId"] as? String else {
                NSLog("❌ Could not parse org ID from bootstrap")
                completion(nil)
                return
            }
            NSLog("✅ Got org ID from bootstrap: \(lastActiveOrgId)")
            completion(lastActiveOrgId)
        }.resume()
    }

    /// `lastActiveOrg` of a pasted cookie string, nil when it has none.
    private static func cookieOrganizationId(_ cookie: String) -> String? {
        for part in cookie.components(separatedBy: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("lastActiveOrg=") {
                let org = String(trimmed.dropFirst("lastActiveOrg=".count))
                return org.isEmpty ? nil : org
            }
        }
        return nil
    }

    func fetchUsage() {
        if usesClaudeCodeLogin, oauthAccount != nil {
            fetchUsageViaOAuth(forceRefresh: false, retried: false)
        } else {
            fetchUsageViaCookie()
        }
    }

    /// Adopts Claude Code's latest pair while it is logged in to this slot's account (the adoption timer).
    /// Never refreshes; no network call unless the live access token changed.
    func syncClaudeCodeLoginIfActive() {
        guard let account = oauthAccount, let org = orgId, claudeCodeOrganizationId() == org else { return }
        account.sync(slotOrg: org) { [weak self] result in
            if case .ready = result.outcome { self?.hasOAuthPair = true }
        }
    }

    // MARK: Claude Code OAuth (slot 1)

    private var oauthLostMessage: String {
        "\(label): Claude Code sign-in lost — log Claude Code in to \(label) once"
    }

    /// Reads usage with the OAuth pair: adopt or refresh as `oauthAction` decides (a refreshed pair is saved
    /// before it is used), then one GET on /api/oauth/usage. Without a pair the cookie flow runs.
    private func fetchUsageViaOAuth(forceRefresh: Bool, retried: Bool) {
        guard let account = oauthAccount else { fetchUsageViaCookie(); return }
        isLoading = true
        account.sync(slotOrg: orgId, forceRefresh: forceRefresh) { [weak self] result in
            guard let self = self else { return }
            // The org of the own pair, read once when the slot's org was unknown; kept (didSet) for the next syncs.
            if let learned = result.learnedOrg { self.orgId = learned }
            switch result.outcome {
            case .noPair:
                self.hasOAuthPair = false
                self.isLoading = false
                self.fetchUsageViaCookie()
            case .failed(let error):
                self.isLoading = false
                self.handleOAuthFailure(error)
            case .ready(let pair, let source):
                self.hasOAuthPair = true
                self.requestOAuthUsage(pair, source: source, retried: retried)
            }
        }
    }

    private func handleOAuthFailure(_ error: OAuthSyncError) {
        switch error {
        case .lost, .storeFailed:
            let message = error == .lost
                ? oauthLostMessage
                : "\(label): could not save the Claude Code sign-in — log Claude Code in to \(label) once"
            oauthProblem = message
            if hasCookie {
                // The cookie may still work; when it fails too, the message above stays (it names the fix).
                fetchUsageViaCookie()
                return
            }
            authExpired = true
            errorMessage = message
        case .accountUnknown:
            if hasCookie {
                fetchUsageViaCookie()
                return
            }
            let message = "\(label): account unknown — paste a session cookie once"
            oauthProblem = message
            authExpired = true
            errorMessage = message
        case .transport:
            errorMessage = "Network error"
        case .http(let code):
            errorMessage = "HTTP \(code)"
        }
        updateStatusBar()
    }

    private func requestOAuthUsage(_ pair: OAuthPair, source: OAuthSource, retried: Bool) {
        let request = oauthUsageRequest(accessToken: pair.accessToken)
        claudeAPISession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isLoading = false
                guard error == nil, let http = response as? HTTPURLResponse else {
                    self.errorMessage = "Network error"
                    self.updateStatusBar()
                    return
                }
                NSLog("📡 OAuth usage status: \(http.statusCode)")
                switch http.statusCode {
                case 200:
                    guard let data = data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        self.errorMessage = "Invalid JSON"
                        self.updateStatusBar()
                        return
                    }
                    self.authExpired = false
                    self.oauthProblem = nil
                    self.parseUsageData(data)
                    self.applyLimitResets(json)
                    self.updateStatusBar()
                case 401:
                    if source.claudeCodeHoldsGrant {
                        // Claude Code owns this grant: wait for it to refresh, never refresh from here.
                        self.errorMessage = "\(self.label): waiting for Claude Code to refresh"
                        self.updateStatusBar()
                    } else if !retried {
                        self.fetchUsageViaOAuth(forceRefresh: true, retried: true)
                    } else {
                        // Only an invalid_grant answer means the sign-in is lost; the next poll tries again.
                        self.errorMessage = "HTTP 401"
                        self.updateStatusBar()
                    }
                default:
                    self.errorMessage = "HTTP \(http.statusCode)"
                    self.updateStatusBar()
                }
            }
        }.resume()
    }

    private func fetchUsageViaCookie() {
        guard !sessionCookie.isEmpty else {
            DispatchQueue.main.async {
                self.errorMessage = "Session cookie not set"
                self.updateStatusBar()
            }
            return
        }

        isLoading = true
        errorMessage = nil

        // Extract org ID from cookie
        fetchOrganizationId { [weak self] orgId in
            guard let self = self, let orgId = orgId else {
                DispatchQueue.main.async {
                    self?.errorMessage = "Could not get org ID from cookie"
                    self?.isLoading = false
                }
                return
            }

            DispatchQueue.main.async {
                // The cookie can name another org of the same login; the OAuth pair is matched against the slot's org.
                if !self.usesClaudeCodeLogin || self.orgId == nil { self.orgId = orgId }
            }
            self.fetchUsageWithOrgId(orgId)
            self.fetchExtraUsage(orgId)
            self.fetchFreeCredits(orgId)
            self.fetchLimitResets(orgId)
        }
    }

    // Usage-limit resets the account can still use. claude.ai's Settings > Usage reads
    // the same `cedar_ember` object from /usage with `cedar_ember=1`; we only GET it.
    func fetchLimitResets(_ orgId: String) {
        guard let url = URL(string: "https://claude.ai/api/organizations/\(orgId)/usage?cedar_ember=1&skip_spend=1") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("claude.ai", forHTTPHeaderField: "authority")

        claudeAPISession.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self = self,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                self.applyLimitResets(json)
            }
        }.resume()
    }

    /// Takes the `cedar_ember` object of a usage response (claude.ai or /api/oauth/usage). Main thread.
    func applyLimitResets(_ json: [String: Any]) {
        let grants = Self.parseLimitResets(json["cedar_ember"])
        limitResetGrants = grants
        limitResetsLeft = grants.reduce(0) { $0 + $1.count }
        NSLog("🔄 Limit resets available: \(limitResetsLeft)")
        delegate?.writeUsageSnapshot()
    }

    /// Grants with resets still usable (not paused, inside their window).
    static func parseLimitResets(_ raw: Any?, now: Date = Date()) -> [ResetGrant] {
        guard let obj = raw as? [String: Any],
              (obj["eligible"] as? Bool) == true,
              let grants = obj["grants"] as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard let s = v as? String else { return nil }
            return iso.date(from: s) ?? isoNoFrac.date(from: s)
        }
        var out: [ResetGrant] = []
        for g in grants {
            let left = (g["resets_left"] as? Int) ?? 0
            guard left > 0, (g["paused"] as? Bool) != true,
                  let end = date(g["ends_at"]), end > now else { continue }
            if let start = date(g["starts_at"]), start > now { continue }
            out.append(ResetGrant(title: (g["label"] as? String) ?? "Usage-limit reset", count: left, expiresAt: end))
        }
        return out
    }

    // Remaining free/promo credits (balance) from /prepaid/credits.
    func fetchFreeCredits(_ orgId: String) {
        guard let url = URL(string: "https://claude.ai/api/organizations/\(orgId)/prepaid/credits") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("claude.ai", forHTTPHeaderField: "authority")

        claudeAPISession.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self = self,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                // `amount` is the current balance; fall back to summing remaining tranches.
                if let amount = json["amount"] as? Int {
                    self.freeCreditsMinor = amount
                } else {
                    var remaining = 0
                    for key in ["tranches", "promo_tranches"] {
                        if let arr = json[key] as? [[String: Any]] {
                            for t in arr { remaining += (t["remaining_amount_minor_units"] as? Int) ?? 0 }
                        }
                    }
                    self.freeCreditsMinor = remaining
                }
                if let cur = json["currency"] as? String { self.creditCurrency = cur }
                NSLog("🎁 Free credits left: \(self.freeCreditsMinor) \(self.creditCurrency)")
            }
        }.resume()
    }

    // Extra usage spend + monthly limit live on a separate endpoint (not /usage).
    func fetchExtraUsage(_ orgId: String) {
        guard let url = URL(string: "https://claude.ai/api/organizations/\(orgId)/overage_spend_limit") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("claude.ai", forHTTPHeaderField: "authority")

        claudeAPISession.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self = self,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

                let spent = (json["used_credits"] as? Int) ?? 0
                let limit = (json["monthly_credit_limit"] as? Int) ?? 0
                self.extraSpentMinor = spent
                self.extraLimitMinor = limit
                self.creditCurrency = (json["currency"] as? String) ?? "USD"
                if let resetStr = json["disabled_until"] as? String {
                    let f = ISO8601DateFormatter()
                    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    self.extraResetsAt = f.date(from: resetStr) ?? ISO8601DateFormatter().date(from: resetStr)
                }
                self.hasCreditUsage = spent > 0
                NSLog("💳 Extra usage: \(spent)/\(limit) \(self.creditCurrency)")
                self.delegate?.writeUsageSnapshot()
            }
        }.resume()
    }

    func fetchUsageWithOrgId(_ orgId: String) {
        let urlString = "https://claude.ai/api/organizations/\(orgId)/usage"

        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async {
                self.errorMessage = "Invalid URL"
                self.isLoading = false
            }
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        // Use the full cookie string (user provides all cookies, not just sessionKey)
        request.setValue(sessionCookie, forHTTPHeaderField: "Cookie")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Origin")
        request.setValue("https://claude.ai", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("claude.ai", forHTTPHeaderField: "authority")

        NSLog("🔍 Fetching from: \(urlString)")

        claudeAPISession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.isLoading = false

                if let error = error {
                    NSLog("❌ Error: \(error.localizedDescription)")
                    self?.errorMessage = "Network error"
                    self?.updateStatusBar()
                    return
                }

                guard let httpResponse = response as? HTTPURLResponse else {
                    self?.errorMessage = "Invalid response"
                    self?.updateStatusBar()
                    return
                }

                NSLog("📡 Status: \(httpResponse.statusCode)")

                if let data = data, let responseString = String(data: data, encoding: .utf8) {
                    NSLog("📦 Response: \(responseString)")
                }

                if httpResponse.statusCode == 200, let data = data {
                    self?.authExpired = false
                    self?.parseUsageData(data)
                } else if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                    self?.authExpired = true
                    self?.errorMessage = self?.expiredMessage ?? "Account: cookie expired — paste a new one"
                } else {
                    self?.errorMessage = "HTTP \(httpResponse.statusCode)"
                }

                self?.updateStatusBar()
            }
        }.resume()
    }

    func parseUsageData(_ data: Data) {
        do {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                errorMessage = "Invalid JSON"
                return
            }

            NSLog("📊 Parsing usage data...")

            // Parse the actual claude.ai response format
            if let fiveHour = json["five_hour"] as? [String: Any] {
                hasSession = true
                if let sessionUtil = fiveHour["utilization"] as? Double {
                    sessionUsage = Int(sessionUtil)
                    sessionLimit = 100
                }
                // Null while no session runs: the previous reset time is over and must not stay on the bar.
                sessionResetsAt = nil
                if let resetsAtString = fiveHour["resets_at"] as? String {
                    NSLog("🕐 Session resets_at string: \(resetsAtString)")
                    if let resetsAt = parseAPIDate(resetsAtString) {
                        sessionResetsAt = resetsAt
                        NSLog("✅ Parsed session reset time: \(resetsAt)")
                    } else {
                        NSLog("❌ Failed to parse session reset time")
                    }
                }
            } else {
                // No 5-hour limit on this plan. Re-checked on every fetch, so the
                // session comes back on its own if the plan gets one again.
                hasSession = false
                sessionUsage = 0
                sessionResetsAt = nil
            }

            if let credits = json["iguana_necktie"] as? [String: Any],
               let limit = (credits["limit_dollars"] as? NSNumber)?.doubleValue, limit > 0 {
                sessionCreditsLimit = limit
                sessionCreditsUsed = (credits["used_dollars"] as? NSNumber)?.doubleValue ?? 0
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let resets = credits["resets_at"] as? String
                sessionCreditsResetsAt = resets.flatMap { f.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            } else {
                sessionCreditsLimit = 0
                sessionCreditsUsed = 0
                sessionCreditsResetsAt = nil
            }

            if let sevenDay = json["seven_day"] as? [String: Any] {
                if let weeklyUtil = sevenDay["utilization"] as? Double {
                    weeklyUsage = Int(weeklyUtil)
                    weeklyLimit = 100
                }
                if let resetsAtString = sevenDay["resets_at"] as? String {
                    NSLog("🕐 Weekly resets_at string: \(resetsAtString)")
                    if let resetsAt = parseAPIDate(resetsAtString) {
                        weeklyResetsAt = resetsAt
                        NSLog("✅ Parsed weekly reset time: \(resetsAt)")
                    } else {
                        NSLog("❌ Failed to parse weekly reset time")
                    }
                }
            }

            // Check for seven_day_sonnet (Pro plan feature)
            if let sevenDaySonnet = json["seven_day_sonnet"] as? [String: Any] {
                hasWeeklySonnet = true
                if let sonnetUtil = sevenDaySonnet["utilization"] as? Double {
                    weeklySonnetUsage = Int(sonnetUtil)
                    weeklySonnetLimit = 100
                }
                if let resetsAtString = sevenDaySonnet["resets_at"] as? String {
                    NSLog("🕐 Weekly Sonnet resets_at string: \(resetsAtString)")
                    if let resetsAt = parseAPIDate(resetsAtString) {
                        weeklySonnetResetsAt = resetsAt
                        NSLog("✅ Parsed weekly Sonnet reset time: \(resetsAt)")
                    } else {
                        NSLog("❌ Failed to parse weekly Sonnet reset time")
                    }
                }
            } else {
                hasWeeklySonnet = false
            }

            // Fable is a new, separately-counted model. It isn't a top-level
            // key like seven_day_sonnet — it lives in the `limits` array as a
            // model-scoped weekly limit (scope.model.display_name == "Fable").
            // The bar is only surfaced in the UI when usage is above 1%.
            hasWeeklyFable = false
            if let limits = json["limits"] as? [[String: Any]] {
                let fableLimit = limits.first { entry in
                    let scope = entry["scope"] as? [String: Any]
                    let model = scope?["model"] as? [String: Any]
                    return (model?["display_name"] as? String) == "Fable"
                }
                if let fable = fableLimit {
                    hasWeeklyFable = true
                    // `percent` may decode as Int or Double depending on payload.
                    if let p = fable["percent"] as? Int {
                        weeklyFableUsage = p
                    } else if let p = fable["percent"] as? Double {
                        weeklyFableUsage = Int(p)
                    }
                    weeklyFableLimit = 100
                    if let resetsAtString = fable["resets_at"] as? String {
                        NSLog("🕐 Weekly Fable resets_at string: \(resetsAtString)")
                        if let resetsAt = parseAPIDate(resetsAtString) {
                            weeklyFableResetsAt = resetsAt
                            NSLog("✅ Parsed weekly Fable reset time: \(resetsAt)")
                        } else {
                            NSLog("❌ Failed to parse weekly Fable reset time")
                        }
                    }
                }
            }

            // (Prepaid usage credits are fetched separately from /prepaid/credits.)

            // Log what we found
            NSLog("✅ Parsed: Session \(sessionUsage)%, Weekly \(weeklyUsage)%\(hasWeeklySonnet ? ", Weekly Sonnet \(weeklySonnetUsage)%" : "")\(hasWeeklyFable ? ", Weekly Fable \(weeklyFableUsage)%" : "")")

            lastUpdated = Date()
            errorMessage = nil
            hasFetchedData = true

            // Update percentage values for progress bars
            updatePercentages()
        } catch {
            NSLog("❌ Parse error: \(error.localizedDescription)")
            errorMessage = "Parse error"
        }
    }

    func updateStatusBar() {
        // Plans without a 5-hour limit follow the weekly limit instead.
        let percent = menuBarPercent

        // Update the icon color and title (covers every account)
        delegate?.refreshStatusItem()

        // Check for notification thresholds
        checkNotificationThresholds(percentage: percent)
    }

    func checkNotificationThresholds(percentage: Int) {
        NSLog("🔔 Checking notifications: percentage=\(percentage)%, enabled=\(usageNotificationsEnabled), lastNotified=\(lastNotifiedThreshold)%")

        guard usageNotificationsEnabled else {
            NSLog("⚠️ Usage notifications disabled")
            return
        }

        let thresholds = [25, 50, 75, 90]

        for threshold in thresholds {
            if percentage >= threshold && lastNotifiedThreshold < threshold {
                NSLog("📬 Sending notification for \(threshold)% threshold")
                sendNotification(percentage: percentage, threshold: threshold)
                lastNotifiedThreshold = threshold
                // Persist the threshold
                UserDefaults.standard.set(lastNotifiedThreshold, forKey: thresholdKey)
                UserDefaults.standard.synchronize()
            }
        }

        // Reset if usage drops below current threshold
        if percentage < lastNotifiedThreshold {
            let newThreshold = thresholds.filter { $0 <= percentage }.last ?? 0
            NSLog("🔄 Resetting notification threshold from \(lastNotifiedThreshold)% to \(newThreshold)%")
            lastNotifiedThreshold = newThreshold
            UserDefaults.standard.set(lastNotifiedThreshold, forKey: thresholdKey)
            UserDefaults.standard.synchronize()
        }
    }

    func sendNotification(percentage: Int, threshold: Int) {
        let notification = NSUserNotification()
        notification.title = "Claude Usage Alert"
        // Name the account only when a second one is configured.
        let secondConfigured = delegate?.usageManagers.contains { $0.slot == 1 && $0.isConfigured } ?? false
        let prefix = secondConfigured ? "\(label): " : ""
        // Name the window that produced the menu bar percent.
        notification.informativeText = "\(prefix)You've reached \(percentage)% of your \(hasSession ? "5-hour session" : "weekly") limit"
        notification.soundName = NSUserNotificationDefaultSoundName

        NSUserNotificationCenter.default.deliver(notification)
        NSLog("📬 Sent notification for \(threshold)% threshold")
    }

    func sendTestNotification() {
        NSLog("🔔 Test notification button clicked")

        let notification = NSUserNotification()
        notification.title = "Claude Usage Alert"
        notification.informativeText = "Test notification - You've reached 75% of your 5-hour session limit"
        notification.soundName = NSUserNotificationDefaultSoundName

        NSUserNotificationCenter.default.deliver(notification)
        NSLog("📬 Test notification sent successfully")
    }

    @Published var sessionPercentage: Double = 0.0
    @Published var weeklyPercentage: Double = 0.0
    @Published var weeklySonnetPercentage: Double = 0.0
    @Published var weeklyFablePercentage: Double = 0.0

    func updatePercentages() {
        sessionPercentage = Double(sessionUsage) / Double(sessionLimit)
        weeklyPercentage = Double(weeklyUsage) / Double(weeklyLimit)
        weeklySonnetPercentage = Double(weeklySonnetUsage) / Double(weeklySonnetLimit)
        weeklyFablePercentage = Double(weeklyFableUsage) / Double(weeklyFableLimit)
    }
}

// MARK: - Pace

// Fixed window lengths per limit type. Flat seconds, not calendar units:
// resets_at is an absolute server timestamp, so subtracting 7*24h stays correct
// across a DST boundary where a calendar "7 days" would land an hour off.
enum PaceWindow {
    static let session: TimeInterval = 5 * 3600
    static let weekly: TimeInterval = 7 * 24 * 3600
}

struct Pace {
    let expected: Double      // 0...1 — where the fill "should" be by now
    let elapsed: TimeInterval

    // The API reports only resets_at, never the window start — but since the
    // window length is fixed by limit type, the start is derived exactly rather
    // than estimated.
    //
    // Fails whenever there's nothing honest to draw: no data yet, the reset is
    // already due (stale fetch — a marker pinned at 100% would assert something
    // false), or the clock sits before the window even opened.
    init?(resetsAt: Date?, window: TimeInterval, now: Date = Date()) {
        guard let resetsAt = resetsAt, window > 0, now < resetsAt else { return nil }
        let elapsed = now.timeIntervalSince(resetsAt.addingTimeInterval(-window))
        guard elapsed >= 0 else { return nil }
        self.expected = min(1, max(0, elapsed / window))
        self.elapsed = elapsed
    }
}

// MARK: - Anthropic Service Status

struct StatusIncident: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String           // investigating | identified | monitoring | resolved
    let latestUpdate: String
    let updatedAt: Date?
    let componentIds: [String]
}

struct AffectedComponent: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String           // degraded_performance | partial_outage | major_outage
}

struct StatusComponent: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String           // operational | degraded_performance | ...
}

private let defaultTrackedComponents: [StatusComponent] = [
    StatusComponent(id: "c-claude-ai",      name: "claude.ai",                          status: "operational"),
    StatusComponent(id: "c-claude-console", name: "Claude Console (platform.claude.com)", status: "operational"),
    StatusComponent(id: "c-claude-api",     name: "Claude API (api.anthropic.com)",     status: "operational"),
    StatusComponent(id: "c-claude-code",    name: "Claude Code",                         status: "operational"),
    StatusComponent(id: "c-claude-cowork",  name: "Claude Cowork",                       status: "operational"),
    StatusComponent(id: "c-claude-gov",     name: "Claude for Government",              status: "operational"),
]

private let defaultTrackedComponentIdSet: Set<String> = Set(
    defaultTrackedComponents.map { $0.id }.filter { $0 != "c-claude-gov" }
)

class StatusManager: ObservableObject {
    @Published var indicator: String = "none"        // none | minor | major | critical (raw, global)
    @Published var statusDescription: String = "All systems operational"
    @Published var incidents: [StatusIncident] = []
    @Published var affectedComponents: [AffectedComponent] = []
    @Published var allComponents: [StatusComponent] = defaultTrackedComponents
    @Published var selectedComponentIds: Set<String> = defaultTrackedComponentIdSet
    @Published var lastUpdated: Date?
    @Published var hasFetched: Bool = false

    // Canonical URL (status.anthropic.com 302-redirects here)
    private let endpoint = URL(string: "https://status.claude.com/api/v2/summary.json")!

    init() {
        if let saved = UserDefaults.standard.array(forKey: "tracked_component_ids") as? [String] {
            selectedComponentIds = Set(saved)
        }
        // Clean up legacy debug pref if present
        UserDefaults.standard.removeObject(forKey: "status_preview_mode")
    }

    func toggleComponent(_ id: String) {
        if selectedComponentIds.contains(id) {
            selectedComponentIds.remove(id)
        } else {
            selectedComponentIds.insert(id)
        }
        UserDefaults.standard.set(Array(selectedComponentIds), forKey: "tracked_component_ids")
    }

    func isTracked(_ id: String) -> Bool {
        selectedComponentIds.contains(id)
    }

    // MARK: - Filtered/effective views (respect tracked components)

    var filteredAffectedComponents: [AffectedComponent] {
        affectedComponents.filter { selectedComponentIds.contains($0.id) }
    }

    var filteredIncidents: [StatusIncident] {
        incidents.filter { incident in
            guard !incident.componentIds.isEmpty else { return true }
            return incident.componentIds.contains(where: { selectedComponentIds.contains($0) })
        }
    }

    var effectiveIndicator: String {
        let trackedComponents = allComponents.filter { selectedComponentIds.contains($0.id) }
        let max = trackedComponents.map { severity(for: $0.status) }.max() ?? 0
        switch max {
        case 0:  return "none"
        case 1:  return "minor"
        case 2:  return "major"
        default: return "critical"
        }
    }

    private func severity(for componentStatus: String) -> Int {
        switch componentStatus {
        case "operational":          return 0
        case "under_maintenance":    return 1
        case "degraded_performance": return 1
        case "partial_outage":       return 2
        case "major_outage":         return 3
        default:                     return 0
        }
    }

    func fetch() {
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self = self, let data = data else { return }
            self.parse(data)
        }.resume()
    }

    private func parse(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = json["status"] as? [String: Any],
              let indicator = status["indicator"] as? String,
              let desc = status["description"] as? String else {
            return
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter()
        isoNoFrac.formatOptions = [.withInternetDateTime]

        var parsedIncidents: [StatusIncident] = []
        if let raw = json["incidents"] as? [[String: Any]] {
            for inc in raw {
                guard let id = inc["id"] as? String,
                      let name = inc["name"] as? String,
                      let st = inc["status"] as? String else { continue }
                if st == "resolved" || st == "postmortem" { continue }
                let updates = inc["incident_updates"] as? [[String: Any]] ?? []
                let latest = (updates.first?["body"] as? String) ?? ""
                let dateStr = (updates.first?["created_at"] as? String) ?? (inc["updated_at"] as? String)
                let updatedAt = dateStr.flatMap { iso.date(from: $0) ?? isoNoFrac.date(from: $0) }
                let compIds = (inc["components"] as? [[String: Any]] ?? [])
                    .compactMap { $0["id"] as? String }
                parsedIncidents.append(StatusIncident(
                    id: id, name: name, status: st, latestUpdate: latest,
                    updatedAt: updatedAt,
                    componentIds: compIds
                ))
            }
        }

        var parsedAffected: [AffectedComponent] = []
        var parsedAll: [StatusComponent] = []
        if let raw = json["components"] as? [[String: Any]] {
            for c in raw {
                guard let id = c["id"] as? String,
                      let name = c["name"] as? String,
                      let st = c["status"] as? String else { continue }
                parsedAll.append(StatusComponent(id: id, name: name, status: st))
                if st != "operational" {
                    parsedAffected.append(AffectedComponent(id: id, name: name, status: st))
                }
            }
        }

        DispatchQueue.main.async {
            let isFirstFetch = !self.hasFetched

            self.indicator = indicator
            self.statusDescription = desc
            self.incidents = parsedIncidents
            self.affectedComponents = parsedAffected
            if !parsedAll.isEmpty {
                self.allComponents = parsedAll
                // First time we see real components: track all except Claude for Government by default
                if UserDefaults.standard.array(forKey: "tracked_component_ids") == nil {
                    let defaultIds = parsedAll
                        .filter { !$0.name.localizedCaseInsensitiveContains("Government") }
                        .map { $0.id }
                    self.selectedComponentIds = Set(defaultIds)
                    UserDefaults.standard.set(Array(self.selectedComponentIds),
                                              forKey: "tracked_component_ids")
                }
            }
            self.lastUpdated = Date()
            self.hasFetched = true

            // Notify on transitions of EFFECTIVE (filtered) indicator
            let effective = self.effectiveIndicator
            let previous = UserDefaults.standard.string(forKey: "last_effective_indicator")
            if !isFirstFetch, let previous = previous, previous != effective {
                self.notifyStatusChange(to: effective, description: desc)
            }
            UserDefaults.standard.set(effective, forKey: "last_effective_indicator")
        }
    }

    private func notifyStatusChange(to indicator: String, description: String) {
        guard UserDefaults.standard.bool(forKey: "status_notifications_enabled") else { return }

        let notification = NSUserNotification()
        if indicator == "none" {
            notification.title = "Claude is back online"
            notification.informativeText = "All systems operational"
        } else {
            notification.title = "Claude status: \(description)"
            notification.informativeText = "Visit status.anthropic.com for details"
        }
        notification.soundName = NSUserNotificationDefaultSoundName
        NSUserNotificationCenter.default.deliver(notification)
        NSLog("📬 Sent status-change notification: \(indicator)")
    }
}

// MARK: - App Updates

struct BannerButton: Equatable {
    let label: String
    let url: URL?         // optional — opens this URL (validated)
    let action: String?   // "dismiss" closes the banner; nil = no extra side effect
    let style: String?    // "primary" | "secondary" | nil
}

struct AvailableUpdate: Equatable {
    let version: String
    let title: String
    let body: String
    let buttons: [BannerButton]
}

// Free-form message channel, decoupled from the app version. Driven by the
// `message` object in latest.json and keyed on `id` (not version), so any
// message can be sent at any time without shipping a new build. Every field is
// author-controlled — including the notification title, which is NOT possible
// on the legacy version-based channel.
struct Announcement: Equatable {
    let id: String
    let heading: String?          // optional small top line on the card (nil = none)
    let title: String
    let body: String
    let buttons: [BannerButton]
    let notify: Bool              // false = show the in-app card only, no OS notification
    let notifTitle: String        // fully custom notification title
    let notifBody: String         // fully custom notification body
}

class UpdateManager: ObservableObject {
    @Published var available: AvailableUpdate?
    @Published var announcement: Announcement?

    // Served directly from the repo via GitHub — free, unlimited, no Vercel meter.
    // Same file as website/latest.json so existing v1.1 users on Vercel see the same JSON.
    private let endpoint = URL(string: "https://raw.githubusercontent.com/Artzainnn/ClaudeUsageBar/main/website/latest.json")!

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    private static let allowedHostSuffixes = [
        "github.com",
        "claudeusagebar.com"
    ]

    static func isSafeURL(_ url: URL) -> Bool {
        guard url.scheme == "https" else { return false }
        guard let host = url.host?.lowercased() else { return false }
        return allowedHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) })
    }

    private static func parseButtons(from json: [String: Any]) -> [BannerButton] {
        // Explicit `buttons` array (new schema, supports any combination)
        if let raw = json["buttons"] as? [[String: Any]] {
            return raw.compactMap { dict -> BannerButton? in
                guard let label = dict["label"] as? String, !label.isEmpty else { return nil }
                let urlStr = dict["url"] as? String
                let url = urlStr.flatMap { URL(string: $0) }
                if let url = url, !isSafeURL(url) { return nil }   // reject unsafe URLs
                return BannerButton(
                    label: label,
                    url: url,
                    action: dict["action"] as? String,
                    style: dict["style"] as? String
                )
            }
        }
        // Back-compat: legacy `download_url` builds the default 2-button layout
        if let urlStr = json["download_url"] as? String,
           let url = URL(string: urlStr),
           isSafeURL(url) {
            return [
                BannerButton(label: "Download", url: url, action: nil, style: "primary"),
                BannerButton(label: "Later",    url: nil, action: "dismiss", style: nil)
            ]
        }
        return []
    }

    func fetch() {
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self = self,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                NSLog("⚠️ Update fetch failed or invalid payload")
                return
            }

            // ---- Legacy version-update channel (for real releases; also what
            //      pre-1.3.1 apps rely on). Optional — absent fields = no update.
            let updatePayload: AvailableUpdate? = {
                guard let version = json["version"] as? String,
                      let title = json["title"] as? String,
                      let body = json["description"] as? String else { return nil }
                return AvailableUpdate(version: version, title: title, body: body,
                                       buttons: Self.parseButtons(from: json))
            }()

            // ---- Free-form message channel (`message` object, keyed on `id`).
            //      Every field author-controlled, including the notification title.
            let announcementPayload: Announcement? = {
                guard let msg = json["message"] as? [String: Any],
                      let id = msg["id"] as? String, !id.isEmpty else { return nil }
                let title = msg["title"] as? String ?? ""
                let body  = msg["body"]  as? String ?? ""
                let notif = msg["notification"] as? [String: Any]
                return Announcement(
                    id: id,
                    heading: msg["heading"] as? String,
                    title: title,
                    body: body,
                    buttons: Self.parseButtons(from: msg),
                    notify: (msg["notify"] as? Bool) ?? true,
                    notifTitle: (notif?["title"] as? String) ?? (title.isEmpty ? "ClaudeUsageBar" : title),
                    notifBody:  (notif?["body"]  as? String) ?? body
                )
            }()

            DispatchQueue.main.async {
                // First-seen times decide which banner wins when both are live.
                let d = UserDefaults.standard
                let now = Date().timeIntervalSince1970
                if let update = updatePayload, self.isNewer(remote: update.version, than: self.currentVersion),
                   d.string(forKey: "update_seen_version") != update.version {
                    d.set(update.version, forKey: "update_seen_version")
                    d.set(now, forKey: "update_seen_at")
                }
                if let ann = announcementPayload, d.string(forKey: "message_seen_id") != ann.id {
                    d.set(ann.id, forKey: "message_seen_id")
                    d.set(now, forKey: "message_seen_at")
                }

                // Version-update channel
                if let update = updatePayload, self.isNewer(remote: update.version, than: self.currentVersion) {
                    if self.available != update {
                        self.available = update
                        NSLog("⬆️ Update available: \(update.version)")
                    }
                    let lastNotified = UserDefaults.standard.string(forKey: "last_notified_update_version")
                    if lastNotified != update.version {
                        let n = NSUserNotification()
                        n.title = "ClaudeUsageBar \(update.version) is available"
                        n.informativeText = update.title
                        n.soundName = NSUserNotificationDefaultSoundName
                        NSUserNotificationCenter.default.deliver(n)
                        UserDefaults.standard.set(update.version, forKey: "last_notified_update_version")
                        NSLog("📬 Sent update notification for \(update.version)")
                    }
                } else {
                    self.available = nil
                }

                // Message channel — notify once per `id`. On the very first run
                // that supports messages, seed the current id WITHOUT notifying so
                // updating from an older version doesn't re-ping the live message.
                if let ann = announcementPayload {
                    let dismissed = UserDefaults.standard.string(forKey: "dismissed_message_id")
                    self.announcement = (dismissed == ann.id) ? nil : ann

                    let lastShown = UserDefaults.standard.string(forKey: "last_shown_message_id")
                    if lastShown == nil {
                        UserDefaults.standard.set(ann.id, forKey: "last_shown_message_id")   // seed, no notif
                    } else if lastShown != ann.id {
                        if ann.notify {
                            let n = NSUserNotification()
                            n.title = ann.notifTitle
                            n.informativeText = ann.notifBody
                            n.soundName = NSUserNotificationDefaultSoundName
                            NSUserNotificationCenter.default.deliver(n)
                            NSLog("📬 Sent message notification for id \(ann.id)")
                        }
                        UserDefaults.standard.set(ann.id, forKey: "last_shown_message_id")
                    }
                } else {
                    self.announcement = nil
                }
            }
        }.resume()
    }

    enum Banner { case none, message, update }

    /// When a message card and an update banner are both live, the popover shows the
    /// one published last (first seen most recently), so a newer update or message
    /// replaces an older card even if it was never closed. Ties go to the update.
    static func pickBanner(hasMessage: Bool, hasUpdate: Bool,
                           messageSeenAt: Double, updateSeenAt: Double) -> Banner {
        switch (hasMessage, hasUpdate) {
        case (false, false): return .none
        case (true, false): return .message
        case (false, true): return .update
        case (true, true): return updateSeenAt >= messageSeenAt ? .update : .message
        }
    }

    var visibleBanner: Banner {
        let d = UserDefaults.standard
        return Self.pickBanner(hasMessage: announcement != nil,
                               hasUpdate: available != nil && !isCurrentDismissed,
                               messageSeenAt: d.double(forKey: "message_seen_at"),
                               updateSeenAt: d.double(forKey: "update_seen_at"))
    }

    func dismissCurrent() {
        // Dismiss the banner on screen; the other one, if any, shows next.
        if visibleBanner == .message, let id = announcement?.id {
            UserDefaults.standard.set(id, forKey: "dismissed_message_id")
            announcement = nil
            return
        }
        if let v = available?.version {
            UserDefaults.standard.set(v, forKey: "dismissed_update_version")
        }
        available = nil
    }

    var isCurrentDismissed: Bool {
        guard let v = available?.version else { return false }
        return UserDefaults.standard.string(forKey: "dismissed_update_version") == v
    }

    private func isNewer(remote: String, than current: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let c = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(r.count, c.count) {
            let a = i < r.count ? r[i] : 0
            let b = i < c.count ? c[i] : 0
            if a != b { return a > b }
        }
        return false
    }
}

// Custom NSTextField that properly handles paste
class CustomTextField: NSTextField {
    var onTextChange: ((String) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            if (event.modifierFlags.contains(.command)) {
                switch event.charactersIgnoringModifiers {
                case "v":
                    if let string = NSPasteboard.general.string(forType: .string) {
                        self.stringValue = string
                        onTextChange?(string)
                        NSLog("ClaudeUsage: Pasted text length: \(string.count)")
                        return true
                    }
                case "a":
                    self.currentEditor()?.selectAll(nil)
                    return true
                case "c":
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(self.stringValue, forType: .string)
                    return true
                case "x":
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(self.stringValue, forType: .string)
                    self.stringValue = ""
                    onTextChange?("")
                    return true
                default:
                    break
                }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onTextChange?(self.stringValue)
    }
}

// Custom TextView that ensures keyboard commands work
class PasteableNSTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "v": // Paste
                paste(nil)
                return true
            case "c": // Copy
                copy(nil)
                return true
            case "x": // Cut
                cut(nil)
                return true
            case "a": // Select All
                selectAll(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// Multi-line text field with proper paste support
struct PasteableTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let textView = PasteableNSTextView()

        textView.isEditable = true
        textView.isSelectable = true
        textView.font = NSFont.systemFont(ofSize: 11)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.drawsBackground = true
        textView.isRichText = false
        textView.delegate = context.coordinator
        textView.textContainerInset = NSSize(width: 4, height: 4)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.usesFindBar = false
        textView.isGrammarCheckingEnabled = false
        textView.allowsUndo = true

        // Enable wrapping
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? PasteableNSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PasteableTextField

        init(_ parent: PasteableTextField) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct UsageView: View {
    // Slot 0 (Session and Weekly bars, global settings) and slot 1 (Weekly bar only).
    @ObservedObject var primary: UsageManager
    @ObservedObject var secondary: UsageManager
    @ObservedObject var statusManager: StatusManager
    @ObservedObject var updateManager: UpdateManager
    // Slot the cookie section acts on: "0" or "1".
    @State private var cookieSlot: String = "0"
    @State private var sessionCookieInput: String = ""
    @State private var showingCookieInput: Bool = false
    @State private var showingSettings: Bool = false
    @State private var showingStatusDetails: Bool = false
    @State private var measuredHeight: CGFloat = 250
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appearance_mode") private var appearanceMode: String = "system"
    @AppStorage("reset_time_style") private var resetTimeStyle: String = "countdown"
    @State private var now = Date()
    private let minuteTicker = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private let maxPopupHeight: CGFloat = 600
    // Called with the popover height the content needs (clamped to 100...600).
    var onHeightChange: ((CGFloat) -> Void)? = nil

    // Slot 0 owns the Session/Weekly bars and the global settings.
    private var usageManager: UsageManager { primary }
    // Account Claude Code is logged in to, matched by organization; nil when unknown.
    private var activeClaudeCodeLabel: String? {
        guard let org = claudeCodeOrganizationId() else { return nil }
        return [primary, secondary].first { $0.isConfigured && $0.orgId == org }?.label
    }
    // The account the cookie section currently acts on.
    private var cookieManager: UsageManager { cookieSlot == "1" ? secondary : primary }

    /// Fills the paste field with the masked stored cookie of the chosen slot (empty when none).
    private func loadCookieInput() {
        let saved = cookieManager.storedCookie
        sessionCookieInput = saved.isEmpty ? "" : String(saved.prefix(20)) + "..."
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .padding()
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                        }
                    )
            }
            .frame(width: 360, height: min(max(measuredHeight, 100), maxPopupHeight))
            // Dark: light scrim over the native material — between fully native
            // (too transparent) and the v1.3.2 0.62 scrim (read as "too dark").
            // TEST VALUE on ClaudeUsageBar only; CodexUsageBar stays fully native.
            // Light: near-opaque backing, or a dark desktop bleeds through as
            // murky blue-gray when forced.
            .background(
                colorScheme == .dark
                    ? Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.3)
                    : Color.white.opacity(0.85)
            )
            .onPreferenceChange(ContentHeightKey.self) { value in
                guard value > 0 else { return }
                measuredHeight = value
                onHeightChange?(min(max(value, 100), maxPopupHeight))
            }
            .onReceive(minuteTicker) { now = $0 }
            .onAppear {
                now = Date()
                if primary.storedCookie.isEmpty {
                    // Nothing pasted for the first account yet: open the cookie section.
                    showingCookieInput = true
                }
                loadCookieInput()
                primary.updatePercentages()
                secondary.updatePercentages()
            }
            .onChange(of: cookieSlot) { _ in
                loadCookieInput()
            }
            .onChange(of: showingSettings) { isOpen in
                if isOpen {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo("settings-anchor", anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude Usage")
                    .font(.headline)
                if let active = activeClaudeCodeLabel {
                    Text("Claude Code: ● \(active)")
                        .font(.caption)
                        .foregroundColor(Color.secondaryText)
                }
            }
            .padding(.bottom, 4)

            // Free-form message banner (author-controlled). Takes priority over
            // the version-update banner when both are present.
            if updateManager.visibleBanner == .message, let ann = updateManager.announcement {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let heading = ann.heading, !heading.isEmpty {
                            Text(heading)
                                .font(.caption)
                                .fontWeight(.semibold)
                        }
                        Spacer()
                        Button(action: { updateManager.dismissCurrent() }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(Color.secondaryText)
                        }
                        .buttonStyle(.borderless)
                    }
                    if !ann.title.isEmpty {
                        Text(ann.title)
                            .font(.caption)
                    }
                    if !ann.body.isEmpty {
                        Text(ann.body)
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !ann.buttons.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(ann.buttons.indices, id: \.self) { i in
                                bannerButton(ann.buttons[i])
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.12))
                .cornerRadius(6)
            }

            // App update banner (version-based). Shares the slot with the message
            // card; the more recently published of the two is shown.
            if updateManager.visibleBanner == .update, let update = updateManager.available {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("⬆️")
                        Text("Version \(update.version) available")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Button(action: { updateManager.dismissCurrent() }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(Color.secondaryText)
                        }
                        .buttonStyle(.borderless)
                    }
                    Text(update.title)
                        .font(.caption)
                    Text(update.body)
                        .font(.caption2)
                        .foregroundColor(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if !update.buttons.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(update.buttons.indices, id: \.self) { i in
                                bannerButton(update.buttons[i])
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.12))
                .cornerRadius(6)
            }

            if let error = usageManager.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(.bottom, 8)
            }

            // Only show usage if data has been fetched
            if !usageManager.hasFetchedData {
                Text("👋 Welcome! Set your session cookie below to get started.")
                    .font(.subheadline)
                    .foregroundColor(Color.secondaryText)
                    .padding(.vertical, 8)
            }

            // Session Usage: Work (slot 0) always shows its 5-hour bar, also at 0% and when the API omits it
            if usageManager.hasFetchedData {
            if usageManager.slot == 0 || usageManager.hasSession {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Session (5 hour)")
                        .font(.subheadline)
                    Spacer()
                    if let resetTime = usageManager.sessionResetsAt {
                        Text(resetText(resetTime, includeDate: false)).help(resetHelp(resetTime, includeDate: false))
                            .lineLimit(1)
                            .font(.caption)
                            .foregroundColor(Color.secondaryText)
                    }
                }

                UsageBar(value: usageManager.sessionPercentage,
                         color: colorForPercentage(usageManager.sessionPercentage),
                         pace: paceMarker(used: usageManager.sessionPercentage, resetsAt: usageManager.sessionResetsAt, window: PaceWindow.session))

                Text("\(Int(usageManager.sessionPercentage * 100))% used")
                    .font(.caption)
                    .foregroundColor(Color.secondaryText)
            }
            }

            // Weekly Usage
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Weekly (7 day)")
                        .font(.subheadline)
                    Spacer()
                    if let resetTime = usageManager.weeklyResetsAt {
                        Text(resetText(resetTime)).help(resetHelp(resetTime))
                            .lineLimit(1)
                            .font(.caption)
                            .foregroundColor(Color.secondaryText)
                    }
                }

                UsageBar(value: usageManager.weeklyPercentage,
                         color: colorForPercentage(usageManager.weeklyPercentage),
                         pace: paceMarker(used: usageManager.weeklyPercentage, resetsAt: usageManager.weeklyResetsAt, window: PaceWindow.weekly))

                Text("\(Int(usageManager.weeklyPercentage * 100))% used")
                    .font(.caption)
                    .foregroundColor(Color.secondaryText)
            }

            }

            // Second account: weekly bar only. Hidden without a cookie or a Claude Code login; an expired
            // account shows the expired text (cookie expired, or the Claude Code sign-in step) in place of the bar.
            if secondary.isConfigured {
                if secondary.authExpired {
                    Text(secondary.expiredMessage)
                        .font(.caption)
                        .foregroundColor(.orange)
                } else if secondary.hasFetchedData {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(secondary.label) · Weekly (7 day)")
                                .font(.subheadline)
                            Spacer()
                            if let resetTime = secondary.weeklyResetsAt {
                                Text(resetText(resetTime)).help(resetHelp(resetTime))
                                    .lineLimit(1)
                                    .font(.caption)
                                    .foregroundColor(Color.secondaryText)
                            }
                        }

                        UsageBar(value: secondary.weeklyPercentage,
                                 color: colorForPercentage(secondary.weeklyPercentage),
                                 pace: paceMarker(used: secondary.weeklyPercentage, resetsAt: secondary.weeklyResetsAt, window: PaceWindow.weekly))

                        Text("\(Int(secondary.weeklyPercentage * 100))% used")
                            .font(.caption)
                            .foregroundColor(Color.secondaryText)

                        // The last read failed, so the bar above shows an older value.
                        if let error = secondary.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                } else if let error = secondary.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            // Banked limit resets per account, right above "Last updated".
            let resetLines: [String] = [primary, secondary].compactMap { m in
                guard m.isConfigured, m.limitResetsLeft > 0 else { return nil }
                let summary = resetSummary(m.limitResetGrants.map { (count: $0.count, expiresAt: $0.expiresAt) })
                return "\(m.label)  \(summary)"
            }
            if !resetLines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Limit resets")
                        .font(.caption)
                        .fontWeight(.semibold)
                    ForEach(resetLines, id: \.self) { line in
                        Text(line)
                            .font(.caption)
                            .foregroundColor(Color.secondaryText)
                    }
                }
            }

            if usageManager.hasFetchedData {
            Divider()

            HStack {
                Text("Last updated: \(formatTime(usageManager.lastUpdated))")
                    .font(.caption)
                    .foregroundColor(Color.secondaryText)
                Spacer()
                Button("Refresh") {
                    primary.fetchUsage()
                    secondary.fetchUsage()
                    statusManager.fetch()
                    updateManager.fetch()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            }

            Button(showingCookieInput ? "Hide Cookie" : "Set Session Cookie") {
                showingCookieInput.toggle()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            if showingCookieInput {
                VStack(alignment: .leading, spacing: 8) {
                    // The paste field, Save, Clear and the account name below act on this slot.
                    ChoicePills(selection: $cookieSlot,
                                options: [(primary.label, "0"), (secondary.label, "1")])

                    HStack {
                        Text("How to get your session cookie:")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Spacer()
                        Button(action: {
                            NSWorkspace.shared.open(URL(string: "https://github.com/Artzainnn/ClaudeUsageBar/blob/main/setup-guide.png")!)
                        }) {
                            Text("View tutorial →")
                                .font(.caption2)
                                .foregroundColor(.blue)
                        }
                        .buttonStyle(.borderless)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. Go to Settings > Usage on claude.ai")
                        Text("2. Press F12 (or Cmd+Option+I)")
                        Text("3. Go to Network tab")
                        Text("4. Refresh page, click 'usage' request")
                        Text("5. Find 'Cookie' in Request Headers")
                        Text("6. Copy full cookie value\n   (starts with anthropic-device-id=...)")
                    }
                    .font(.caption2)
                    .foregroundColor(Color.secondaryText)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Account name:")
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                        TextField("Account name", text: Binding(
                            get: { cookieManager.label },
                            set: { cookieManager.label = $0 }
                        ))
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Paste full cookie string:")
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                        VStack(spacing: 4) {
                            PasteableTextField(text: $sessionCookieInput, placeholder: "Paste cookie here...")
                                .frame(height: 60)
                                .cornerRadius(4)

                            HStack(spacing: 8) {
                                Button("Save Cookie & Fetch") {
                                    NSLog("ClaudeUsage: Save clicked, slot \(cookieManager.slot), input length: \(sessionCookieInput.count)")
                                    cookieManager.saveLabel()
                                    if sessionCookieInput.isEmpty {
                                        cookieManager.errorMessage = "Cookie field is empty!"
                                    } else if sessionCookieInput == String(cookieManager.storedCookie.prefix(20)) + "..." {
                                        // The field still shows the masked stored cookie: keep the
                                        // stored value (only the name may have changed) and refetch.
                                        cookieManager.fetchUsage()
                                    } else {
                                        cookieManager.saveSessionCookie(sessionCookieInput)
                                        cookieManager.fetchUsage()
                                        cookieManager.errorMessage = "Cookie saved, fetching..."
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                if cookieManager.hasFetchedData {
                                    Button("Clear Cookie") {
                                        sessionCookieInput = ""
                                        cookieManager.clearSessionCookie()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }

                            // A slot without a cookie shows no row above, so show its feedback here.
                            if !cookieManager.hasCookie, let error = cookieManager.errorMessage {
                                Text(error)
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(6)
            }

            // Settings Section
            Button(showingSettings ? "Hide Settings" : "Settings") {
                showingSettings.toggle()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            if showingSettings {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { usageManager.openAtLogin },
                        set: { newValue in
                            usageManager.openAtLogin = newValue
                            usageManager.applyLoginItem(newValue)
                            usageManager.saveSettings()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open at Login")
                                .font(.caption)
                            Text("Launch app automatically when you log in")
                                .font(.caption2)
                                .foregroundColor(Color.secondaryText)
                        }
                    }
                    .toggleStyle(.checkbox)

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: Binding(
                            get: { usageManager.usageNotificationsEnabled },
                            set: { newValue in
                                usageManager.usageNotificationsEnabled = newValue
                                usageManager.saveSettings()
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Enable Usage Notifications")
                                    .font(.caption)
                                Text("Get alerts at 25%, 50%, 75%,\nand 90% of your usage limit")
                                    .font(.caption2)
                                    .foregroundColor(Color.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)

                        Toggle(isOn: Binding(
                            get: { usageManager.statusNotificationsEnabled },
                            set: { newValue in
                                usageManager.statusNotificationsEnabled = newValue
                                usageManager.saveSettings()
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Enable Status Notifications")
                                    .font(.caption)
                                Text("Get alerts when tracked Claude services have an outage")
                                    .font(.caption2)
                                    .foregroundColor(Color.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)

                        Button("Test Notification") {
                            usageManager.sendTestNotification()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reset times")
                            .font(.caption)
                        ChoicePills(selection: $resetTimeStyle,
                                    options: [("Time left", "countdown"), ("Date", "date")])
                        Text("Show reset times as time left or as a date")
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: Binding(
                            get: { usageManager.shortcutEnabled },
                            set: { newValue in
                                usageManager.shortcutEnabled = newValue
                                usageManager.saveSettings()
                                if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
                                    appDelegate.setShortcutEnabled(newValue)
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Keyboard Shortcut (⌘U)")
                                    .font(.caption)
                                Text("Toggle popup from anywhere.\nDisable if it conflicts with other apps.")
                                    .font(.caption2)
                                    .foregroundColor(Color.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.switch)

                        if usageManager.shortcutEnabled && !usageManager.isAccessibilityEnabled {
                            Button("Grant Accessibility Permission") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Text("Accessibility permission may be needed\nfor the shortcut to work in all apps")
                                .font(.caption2)
                                .foregroundColor(Color.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Status alerts: services to track")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Text("Only tick the Claude services you use. Status issues with unticked services won't be shown or trigger alerts.")
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(statusManager.allComponents) { component in
                            Toggle(isOn: Binding(
                                get: { statusManager.isTracked(component.id) },
                                set: { _ in statusManager.toggleComponent(component.id) }
                            )) {
                                Text(component.name)
                                    .font(.caption2)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }

                    Divider()

                    Toggle(isOn: Binding(
                        get: { usageManager.paceMarkerEnabled },
                        set: { newValue in
                            usageManager.paceMarkerEnabled = newValue
                            usageManager.saveSettings()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show Pace Marker")
                                .font(.caption)
                            Text("Mark where usage should be by now, based on how far into the reset window you are")
                                .font(.caption2)
                                .foregroundColor(Color.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)

                    Divider()

                    // Appearance sits last on purpose: opening Settings auto-scrolls
                    // to the anchor below, so this lands in view.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Appearance")
                            .font(.caption)
                        ChoicePills(selection: $appearanceMode,
                                    options: [("System", "system"), ("Dark", "dark"), ("Light", "light")])
                        .onChange(of: appearanceMode) { _ in
                            (NSApplication.shared.delegate as? AppDelegate)?.applyAppearancePreference()
                        }
                        Text("Match macOS, or keep the classic dark look")
                            .font(.caption2)
                            .foregroundColor(Color.secondaryText)
                    }

                }
                .padding(8)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(6)

                // Anchor for scroll-to-bottom when Settings opens
                Color.clear
                    .frame(height: 1)
                    .id("settings-anchor")
            }
        }
    }

    func formatNumber(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: number)) ?? "\(number)"
    }

    func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "5d 23h", "3h 12m" or "12m"; minutes round up so it never reads "0m" early.
    static func countdown(to date: Date, from now: Date) -> String {
        let mins = Int((date.timeIntervalSince(now) / 60).rounded(.up))
        let d = mins / 1440, h = (mins % 1440) / 60, m = mins % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    private func timeLeft(_ date: Date) -> String {
        date <= now ? "now" : "in \(Self.countdown(to: date, from: now))"
    }

    /// Reset label, as time left or as a date per Settings > Reset times.
    /// `includeDate: false` (5-hour session) shows just the clock time in date mode.
    /// Time left also names the weekday and hour: "Resets in 4d 5h (Fri 5AM)".
    func resetText(_ date: Date, includeDate: Bool = true) -> String {
        let date = roundedToMinute(date)
        if resetTimeStyle == "date" { return "Resets \(formatResetTime(date, includeDate: includeDate))" }
        return date <= now ? "Resets now" : "Resets \(timeLeft(date)) (\(resetMoment(date)))"
    }

    /// The other format, on hover.
    func resetHelp(_ date: Date, includeDate: Bool = true) -> String {
        let date = roundedToMinute(date)
        return resetTimeStyle == "date" ? "Resets \(timeLeft(date))" : "Resets \(formatResetTime(date, includeDate: includeDate))"
    }

    /// Right side of the reset chip: "Expires in 6d 4h" or "Until Oct 22". With several
    /// resets expiring on different days, the soonest one is what matters ("Next ...").
    func resetsExpiryText(_ grants: [ResetGrant]) -> String? {
        let ends = grants.compactMap { $0.expiresAt }
        guard let first = ends.min() else { return nil }
        let next = Set(ends).count > 1 ? "Next " : ""
        if resetTimeStyle == "date" {
            // Last usable instant: an end at local midnight would read as the next day.
            let f = DateFormatter(); f.dateFormat = "MMM d"
            let day = f.string(from: first.addingTimeInterval(-1))
            return next.isEmpty ? "Until \(day)" : "Next until \(day)"
        }
        return next.isEmpty ? "Expires \(timeLeft(first))" : "Next expires \(timeLeft(first))"
    }

    func resetRow(_ grants: [ResetGrant]) -> some View {
        let n = grants.reduce(0) { $0 + $1.count }
        return ResetRow(title: "\(n) limit reset\(n == 1 ? "" : "s") available",
                         detail: resetsExpiryText(grants),
                         help: resetsHelp(grants))
    }

    func resetsHelp(_ grants: [ResetGrant]) -> String {
        let f = DateFormatter(); f.dateFormat = "MMM d, h:mm a"
        return grants.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }.map { g in
            let count = g.count > 1 ? " (x\(g.count))" : ""
            let when = g.expiresAt.map { "expires \(f.string(from: $0))" } ?? "no expiry"
            return "\(g.title)\(count): \(when)"
        }.joined(separator: "\n")
    }

    func formatResetTime(_ date: Date, includeDate: Bool = false) -> String {
        let formatter = DateFormatter()

        if includeDate {
            // Format: "on 31 Jan 2026 at 7:59 AM"
            formatter.dateFormat = "d MMM yyyy 'at' h:mm a"
            return "on \(formatter.string(from: date))"
        } else {
            formatter.timeStyle = .short
            formatter.dateStyle = .none
            return "at \(formatter.string(from: date))"
        }
    }

    // nil whenever no honest marker can be drawn: the setting is off, or the
    // window data can't support one (see Pace.init).
    //
    // The row label already names the window ("Weekly (7 day)"), so the tooltip
    // doesn't repeat it — a longer string overflows the 360pt popup.
    func paceMarker(used: Double, resetsAt: Date?, window: TimeInterval) -> PaceMarker? {
        guard usageManager.paceMarkerEnabled,
              let pace = Pace(resetsAt: resetsAt, window: window) else { return nil }
        let usedPct = Int((used * 100).rounded())
        let expectedPct = Int((pace.expected * 100).rounded())
        // Within 2 points counts as on pace; otherwise say which side of it you are.
        let status = abs(usedPct - expectedPct) <= 2 ? "On pace"
            : usedPct > expectedPct ? "Over pace" : "Under pace"
        return PaceMarker(
            expected: pace.expected,
            tooltip: "\(status): \(usedPct)% used, \(expectedPct)% expected by now"
        )
    }


    func colorForPercentage(_ percentage: Double) -> Color {
        if percentage < 0.7 {
            return .green
        } else if percentage < 0.9 {
            return .orange
        } else {
            return .red
        }
    }

    func statusColor(for indicator: String) -> Color {
        switch indicator {
        case "none":     return .green
        case "minor":    return .yellow
        case "major":    return .orange
        case "critical": return .red
        default:         return .gray
        }
    }

    func statusLabel(for indicator: String, description: String) -> String {
        if indicator == "none" {
            return "Claude: all systems operational"
        }
        return "Claude: \(description)"
    }

    func relativeTime(_ date: Date) -> String {
        let elapsed = Int(Date().timeIntervalSince(date))
        if elapsed < 60 { return "just now" }
        if elapsed < 3600 {
            let m = elapsed / 60
            return "\(m) min\(m == 1 ? "" : "s") ago"
        }
        if elapsed < 86_400 {
            let h = elapsed / 3600
            return "\(h) hour\(h == 1 ? "" : "s") ago"
        }
        let d = elapsed / 86_400
        return "\(d) day\(d == 1 ? "" : "s") ago"
    }

    func statusContextLine(for sm: StatusManager) -> String {
        let tracked = sm.allComponents.filter { sm.selectedComponentIds.contains($0.id) }
        let trackedNames = tracked.prefix(4).map { shortName($0.name) }.joined(separator: ", ")
        let extra = tracked.count > 4 ? " +\(tracked.count - 4)" : ""
        let trackedSummary = tracked.isEmpty ? "No services tracked" : "Tracks \(trackedNames)\(extra)"

        if sm.effectiveIndicator == "none" {
            if let lastCheck = sm.lastUpdated {
                return "\(trackedSummary) · checked \(relativeTime(lastCheck))"
            }
            return trackedSummary
        }
        let affected = sm.filteredAffectedComponents
        if !affected.isEmpty {
            let names = affected.prefix(3).map { shortName($0.name) }.joined(separator: ", ")
            let more = affected.count > 3 ? " +\(affected.count - 3)" : ""
            return "Affects: \(names)\(more)"
        }
        if let lastCheck = sm.lastUpdated {
            return "Checked \(relativeTime(lastCheck))"
        }
        return ""
    }

    func shortName(_ raw: String) -> String {
        if let paren = raw.range(of: " (") {
            return String(raw[..<paren.lowerBound])
        }
        return raw
    }

    @ViewBuilder
    func bannerButton(_ btn: BannerButton) -> some View {
        let tap = {
            if let url = btn.url {
                NSWorkspace.shared.open(url)
            }
            if btn.action == "dismiss" {
                updateManager.dismissCurrent()
            }
        }
        if btn.style == "primary" {
            Button(btn.label, action: tap)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        } else {
            Button(btn.label, action: tap)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    func badgeColor(for status: String) -> Color {
        switch status {
        case "investigating": return Color.red.opacity(0.8)
        case "identified":    return Color.orange
        case "monitoring":    return Color.blue
        case "resolved":      return Color.green
        default:              return Color.gray
        }
    }

    func componentLabel(_ status: String) -> String {
        switch status {
        case "degraded_performance": return "degraded"
        case "partial_outage":       return "partial outage"
        case "major_outage":         return "major outage"
        case "under_maintenance":    return "maintenance"
        default:                     return status
        }
    }

}

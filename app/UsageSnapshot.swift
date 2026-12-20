import Foundation

/// A banked limit reset, as plain values.
struct SnapshotLimitReset {
    let title: String
    let count: Int
    let expiresAt: Date?
}

/// Everything the snapshot needs from one account, as plain values. Deliberately has no
/// cookie or header field, so the snapshot cannot contain one.
struct SnapshotAccountInput {
    let slot: Int
    let label: String
    let orgId: String?
    let fetchedAt: Date?            // last successful /usage answer, nil if none yet
    let authExpired: Bool
    let error: String?
    let hasSession: Bool            // false when the plan has no 5-hour limit
    let sessionPercent: Int
    let sessionResetsAt: Date?
    let weeklyPercent: Int
    let weeklyResetsAt: Date?
    let hasWeeklySonnet: Bool
    let sonnetPercent: Int
    let sonnetResetsAt: Date?
    let hasWeeklyFable: Bool
    let fablePercent: Int
    let fableResetsAt: Date?
    let extraSpentMinor: Int
    let extraLimitMinor: Int
    let currency: String
    let limitResets: [SnapshotLimitReset]
}

/// Serialises the usage snapshot (contract version 1, read by KEL Pulse): sorted keys,
/// ISO8601 UTC strings, JSON null for absent values.
func usageSnapshotJSON(_ accounts: [SnapshotAccountInput], writtenAt: Date) throws -> Data {
    let iso = ISO8601DateFormatter()
    iso.timeZone = TimeZone(identifier: "UTC")
    func date(_ d: Date?) -> Any { d.map { iso.string(from: $0) } ?? NSNull() }
    func window(_ percent: Int, _ resetsAt: Date?) -> [String: Any] {
        ["percent": percent, "resets_at": date(resetsAt)]
    }

    let entries: [[String: Any]] = accounts.map { a in
        var models: [[String: Any]] = []
        if a.hasWeeklySonnet {
            models.append(["label": "Sonnet", "percent": a.sonnetPercent, "resets_at": date(a.sonnetResetsAt)])
        }
        if a.hasWeeklyFable {
            models.append(["label": "Fable", "percent": a.fablePercent, "resets_at": date(a.fableResetsAt)])
        }
        let extra: Any = (a.extraLimitMinor == 0 && a.extraSpentMinor == 0)
            ? NSNull()
            : ["spent_minor": a.extraSpentMinor, "limit_minor": a.extraLimitMinor, "currency": a.currency] as [String: Any]
        return [
            "slot": a.slot,
            "label": a.label,
            "org_id": a.orgId ?? NSNull(),
            "fetched_at": date(a.fetchedAt),
            "auth_expired": a.authExpired,
            "error": a.error ?? NSNull(),
            "session": a.hasSession ? window(a.sessionPercent, a.sessionResetsAt) as Any : NSNull(),
            "weekly": window(a.weeklyPercent, a.weeklyResetsAt),
            "weekly_models": models,
            "extra_usage": extra,
            "limit_resets": a.limitResets.map { r -> [String: Any] in
                ["title": r.title, "count": r.count, "expires_at": date(r.expiresAt)]
            }
        ]
    }
    let root: [String: Any] = ["version": 1, "written_at": date(writtenAt), "accounts": entries]
    return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
}

/// Parses an API timestamp. The server sends `2026-12-21T00:00:00+00:00` (no fraction) for on-the-hour
/// resets and may send fractional seconds elsewhere, so both forms are accepted.
func parseAPIDate(_ string: String) -> Date? {
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return withFraction.date(from: string) ?? plain.date(from: string)
}

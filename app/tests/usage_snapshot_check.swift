// Run with:
//   swiftc app/UsageSnapshot.swift app/tests/usage_snapshot_check.swift -o "$TMPDIR/usc" && "$TMPDIR/usc"
import Foundation

@main
struct UsageSnapshotCheck {
    static func account(slot: Int, label: String, hasSession: Bool) -> SnapshotAccountInput {
        SnapshotAccountInput(
            slot: slot, label: label, orgId: "11111111-2222-3333-4444-555555555555",
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000), authExpired: false, error: nil,
            hasSession: hasSession, sessionPercent: 20, sessionResetsAt: Date(timeIntervalSince1970: 1_800_003_600),
            weeklyPercent: 76, weeklyResetsAt: Date(timeIntervalSince1970: 1_800_600_000),
            hasWeeklySonnet: true, sonnetPercent: 10, sonnetResetsAt: nil,
            hasWeeklyFable: false, fablePercent: 0, fableResetsAt: nil,
            extraSpentMinor: 0, extraLimitMinor: 5000, currency: "USD",
            limitResets: [SnapshotLimitReset(title: "Usage-limit reset", count: 1,
                                             expiresAt: Date(timeIntervalSince1970: 1_801_000_000))])
    }

    static func main() throws {
        let written = Date(timeIntervalSince1970: 1_800_000_100)
        let data = try usageSnapshotJSON([account(slot: 0, label: "Work", hasSession: true),
                                          account(slot: 1, label: "Personal", hasSession: false)],
                                         writtenAt: written)
        let text = String(data: data, encoding: .utf8) ?? ""
        let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition((root["version"] as? Int) == 1, "version")
        precondition((root["written_at"] as? String) == "2027-01-15T08:01:40Z", "written_at ISO UTC: \(root["written_at"] ?? "nil")")
        let accounts = root["accounts"] as! [[String: Any]]
        precondition(accounts.count == 2, "one entry per account")

        let keys: Set<String> = ["slot", "label", "org_id", "fetched_at", "auth_expired", "error", "session",
                                 "weekly", "weekly_models", "extra_usage", "limit_resets"]
        for a in accounts { precondition(Set(a.keys) == keys, "contract keys: \(Set(a.keys).symmetricDifference(keys))") }

        let work = accounts[0], personal = accounts[1]
        let session = work["session"] as! [String: Any]
        precondition((session["percent"] as? Int) == 20 && session["resets_at"] is String, "session object")
        precondition(personal["session"] is NSNull, "no-session (Ultra) account has session null")
        precondition((work["weekly"] as! [String: Any])["percent"] as? Int == 76, "weekly percent")
        let models = work["weekly_models"] as! [[String: Any]]
        precondition(models.count == 1 && models[0]["label"] as? String == "Sonnet" && models[0]["resets_at"] is NSNull, "weekly_models")
        let extra = work["extra_usage"] as! [String: Any]
        precondition(extra["limit_minor"] as? Int == 5000 && extra["spent_minor"] as? Int == 0, "extra_usage with limit and zero spend")
        let resets = work["limit_resets"] as! [[String: Any]]
        precondition(resets.count == 1 && resets[0]["count"] as? Int == 1 && resets[0]["expires_at"] is String, "limit_resets")
        precondition(work["error"] is NSNull && work["auth_expired"] as? Bool == false, "error null, not expired")

        // extra_usage is null when limit and spend are both 0.
        let noExtra = SnapshotAccountInput(
            slot: 0, label: "Work", orgId: nil, fetchedAt: nil, authExpired: true, error: "Work: cookie expired — paste a new one",
            hasSession: true, sessionPercent: 0, sessionResetsAt: nil, weeklyPercent: 0, weeklyResetsAt: nil,
            hasWeeklySonnet: false, sonnetPercent: 0, sonnetResetsAt: nil, hasWeeklyFable: false, fablePercent: 0, fableResetsAt: nil,
            extraSpentMinor: 0, extraLimitMinor: 0, currency: "USD", limitResets: [])
        let nullData = try usageSnapshotJSON([noExtra], writtenAt: written)
        let nullAccount = ((try JSONSerialization.jsonObject(with: nullData) as! [String: Any])["accounts"] as! [[String: Any]])[0]
        precondition(nullAccount["extra_usage"] is NSNull && nullAccount["org_id"] is NSNull && nullAccount["fetched_at"] is NSNull, "nulls")
        precondition(nullAccount["auth_expired"] as? Bool == true, "auth_expired")

        for secret in ["sessionKey", "lastActiveOrg=", "anthropic-device-id"] {
            precondition(!text.contains(secret), "snapshot must not contain \(secret)")
        }
        // parseAPIDate accepts the server's no-fraction form (the reset times were dropped when only fractions parsed).
        let epoch = 1_797_811_200.0 // 2026-12-21T00:00:00Z
        precondition(parseAPIDate("2026-12-21T00:00:00+00:00")?.timeIntervalSince1970 == epoch, "no fraction, +00:00")
        precondition(parseAPIDate("2026-12-21T00:00:00Z")?.timeIntervalSince1970 == epoch, "no fraction, Z")
        precondition(parseAPIDate("2026-12-21T00:00:00.500000+00:00")?.timeIntervalSince1970 == epoch + 0.5, "fraction")
        precondition(parseAPIDate("2026-12-21T10:00:00+10:00")?.timeIntervalSince1970 == epoch, "offset")
        precondition(parseAPIDate("") == nil && parseAPIDate("not a date") == nil, "garbage")
        print("usage_snapshot_check: OK")
    }
}

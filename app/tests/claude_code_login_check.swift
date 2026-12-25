// Run with:
//   swiftc app/ClaudeCodeLogin.swift app/tests/claude_code_login_check.swift -o "$TMPDIR/cclc" && "$TMPDIR/cclc"
// No network and no Keychain access: every closure of OAuthAccount is a fake.
import Foundation

/// Thread-safe log shared by the fakes (they run on the OAuth queue, the completions on the result queue).
final class Log {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    func count(_ prefix: String) -> Int { all.filter { $0.hasPrefix(prefix) }.count }
}

final class Box<T> {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ new: T) { lock.lock(); value = new; lock.unlock() }
}

struct FakeFailure: Error {}

@main
struct ClaudeCodeLoginCheck {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let slotOrg = "org-personal"
    static let otherOrg = "org-work"

    static func pair(_ access: String, refresh: String = "r", minutesLeft: Double,
                     extra: [String: Any] = [:]) -> OAuthPair {
        var raw: [String: Any] = [
            "accessToken": access, "refreshToken": refresh,
            "expiresAt": NSNumber(value: Int64((now.timeIntervalSince1970 + minutesLeft * 60) * 1000)),
            "scopes": ["user:inference", "user:profile"],
        ]
        for (key, value) in extra { raw[key] = value }
        return OAuthPair(raw: raw)!
    }

    /// An account whose fakes record into `log`. `own` is fixed (it does not follow `store`), so a second
    /// refresh of the same stale copy would be visible.
    static func account(log: Log, own: OAuthPair?, live: OAuthPair?, liveOrg: String?,
                        profile: String?, storeThrows: Bool = false,
                        refreshFails: OAuthSyncError? = nil,
                        refreshGate: DispatchSemaphore? = nil) -> OAuthAccount {
        let refreshCounter = Box(0)
        return OAuthAccount(
            store: { stored in
                log.add("store:\(stored.accessToken)")
                if storeThrows { throw OAuthSyncError.storeFailed }
            },
            loadOwn: { own },
            loadLive: { log.add("loadLive:main=\(Thread.isMainThread)"); return live },
            liveOrg: { liveOrg },
            profileOrg: { token in log.add("profile:\(token)"); return profile },
            refresh: { old in
                log.add("refresh:main=\(Thread.isMainThread)")
                refreshGate?.wait()
                if let failure = refreshFails { throw failure }
                refreshCounter.set(refreshCounter.get() + 1)
                return old.refreshed(accessToken: "new\(refreshCounter.get())", refreshToken: "newr",
                                     expiresInSeconds: 3600, scope: nil, now: now)!
            },
            now: { now },
            queue: DispatchQueue(label: "check.oauth"),
            resultQueue: DispatchQueue(label: "check.results"))
    }

    static func syncFull(_ account: OAuthAccount, slotOrg: String? = slotOrg, force: Bool = false,
                         log: Log? = nil) -> OAuthSyncResult {
        let done = DispatchSemaphore(value: 0)
        var out = OAuthSyncResult(outcome: .noPair)
        account.sync(slotOrg: slotOrg, forceRefresh: force) { result in
            log?.add("complete")
            out = result
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 10) == .success, "sync completes")
        return out
    }

    static func syncAndWait(_ account: OAuthAccount, slotOrg: String? = slotOrg, force: Bool = false,
                            log: Log? = nil) -> OAuthSyncOutcome {
        syncFull(account, slotOrg: slotOrg, force: force, log: log).outcome
    }

    static func ready(_ result: OAuthSyncOutcome) -> (OAuthPair, OAuthSource)? {
        if case let .ready(pair, source) = result { return (pair, source) }
        return nil
    }

    static func main() throws {
        // 1. Same account as Claude Code: never refresh, even when the own copy is expired.
        let expired = pair("own-old", minutesLeft: -30)
        precondition(oauthAction(liveOrg: slotOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: expired, now: now) == .adoptLive,
                     "same org, live token changed -> adoptLive")
        precondition(oauthAction(liveOrg: slotOrg, slotOrg: slotOrg, liveAccessChanged: false, liveSharesGrant: false, own: expired, now: now) == .useOwn,
                     "same org, live token unchanged -> useOwn, never refreshOwn")
        precondition(oauthAction(liveOrg: slotOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: nil, now: now) == .adoptLive,
                     "same org without own copy adopts")

        // 2. Another account in Claude Code: refresh inside the 5 minute margin.
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: pair("a", minutesLeft: 4), now: now) == .refreshOwn,
                     "4 minutes left -> refreshOwn")
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: pair("a", minutesLeft: 10), now: now) == .useOwn,
                     "10 minutes left -> useOwn")
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: pair("a", minutesLeft: 5), now: now) == .useOwn,
                     "exactly 5 minutes left -> useOwn")
        precondition(oauthAction(liveOrg: nil, slotOrg: slotOrg, liveAccessChanged: false, liveSharesGrant: false, own: pair("a", minutesLeft: 1), now: now) == .useOwn,
                     "unknown live org: Claude Code may hold the grant, never refresh")
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: slotOrg, liveAccessChanged: false, liveSharesGrant: true, own: pair("a", minutesLeft: 1), now: now) == .useOwn,
                     "same refresh token as Claude Code, never refresh")
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: nil, liveAccessChanged: true, liveSharesGrant: false, own: pair("a", minutesLeft: 1), now: now) == .refreshOwn,
                     "unknown slot org counts as another account")
        precondition(oauthAction(liveOrg: otherOrg, slotOrg: slotOrg, liveAccessChanged: true, liveSharesGrant: false, own: nil, now: now) == .none,
                     "no own copy -> none")

        // 3. Refresh: the pair is stored before the completion sees it.
        do {
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 2, extra: ["subscriptionType": "max"]),
                               live: nil, liveOrg: otherOrg, profile: nil)
            let result = syncAndWait(acct, log: log)
            guard let (renewed, source) = ready(result) else { preconditionFailure("refresh result: \(result)") }
            precondition(source == .refreshed, "source refreshed")
            precondition(renewed.accessToken == "new1" && renewed.refreshToken == "newr", "new pair delivered")
            precondition((renewed.raw["subscriptionType"] as? String) == "max", "unknown keys survive a refresh")
            let events = log.all.filter { $0.hasPrefix("store") || $0 == "complete" || $0.hasPrefix("refresh") }
            precondition(events == ["refresh:main=false", "store:new1", "complete"], "order refresh, store, complete: \(events)")
        }
        // A failing store: error, and the new pair is not delivered.
        do {
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 2), live: nil, liveOrg: otherOrg,
                               profile: nil, storeThrows: true)
            let result = syncAndWait(acct, log: log)
            guard case let .failed(error) = result else { preconditionFailure("store failure must fail: \(result)") }
            precondition(error == .storeFailed, "store error surfaces")
            precondition(ready(result) == nil, "the unsaved pair is not used")
        }
        // A save that fails once: the renewed pair is saved by the next sync, without a second refresh.
        do {
            let log = Log()
            let attempts = Box(0)
            let saved = Box(pair("own", refresh: "spent", minutesLeft: 2))
            let acct = OAuthAccount(
                store: { stored in
                    attempts.set(attempts.get() + 1)
                    if attempts.get() <= 2 { throw OAuthSyncError.storeFailed }
                    saved.set(stored)
                },
                loadOwn: { saved.get() }, loadLive: { nil }, liveOrg: { otherOrg }, profileOrg: { _ in nil },
                refresh: { old in
                    log.add("refresh:\(old.refreshToken)")
                    return old.refreshed(accessToken: "new1", refreshToken: "newr", expiresInSeconds: 3600, scope: nil, now: now)!
                },
                now: { now }, queue: DispatchQueue(label: "check.unsaved"), resultQueue: DispatchQueue(label: "check.results"))
            guard case .failed(.storeFailed) = syncAndWait(acct) else { preconditionFailure("first save fails") }
            guard case .failed(.storeFailed) = syncAndWait(acct) else { preconditionFailure("an unsaved pair is not used") }
            guard let (used, _) = ready(syncAndWait(acct)) else { preconditionFailure("saved on the third attempt") }
            precondition(used.accessToken == "new1" && saved.get().accessToken == "new1", "the renewed pair survives a failed save")
            precondition(log.all == ["refresh:spent"], "the spent token is not sent again: \(log.all)")
        }
        // Claude Code may hold the grant: no refresh, also when a 401 asks for one.
        for (org, liveRefresh) in [(nil, "other"), (otherOrg, "shared")] as [(String?, String)] {
            let log = Log()
            let acct = account(log: log, own: pair("own", refresh: "shared", minutesLeft: 1),
                               live: pair("live", refresh: liveRefresh, minutesLeft: 400), liveOrg: org, profile: nil)
            for force in [false, true] {
                guard let (used, source) = ready(syncAndWait(acct, force: force)) else { preconditionFailure("own copy expected") }
                precondition(used.accessToken == "own" && source.claudeCodeHoldsGrant, "own copy, held by Claude Code")
            }
            precondition(log.count("refresh") == 0, "the grant of Claude Code is not spent")
        }
        // A different grant of another account in Claude Code: a forced refresh still runs.
        do {
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 60), live: pair("live", refresh: "work", minutesLeft: 400),
                               liveOrg: otherOrg, profile: nil)
            guard let (_, source) = ready(syncAndWait(acct, force: true)) else { preconditionFailure("refreshed pair expected") }
            precondition(source == .refreshed && log.count("refresh") == 1, "forced refresh of the app's own grant")
        }
        // A dead refresh token: lost once, and no second refresh until the own copy changes.
        do {
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 1), live: nil, liveOrg: otherOrg,
                               profile: nil, refreshFails: .lost)
            guard case .failed(.lost) = syncAndWait(acct) else { preconditionFailure("lost expected") }
            guard case .failed(.lost) = syncAndWait(acct) else { preconditionFailure("lost expected again") }
            precondition(log.count("refresh") == 1, "a dead refresh token is not retried: \(log.count("refresh"))")
            precondition(log.count("store") == 0, "nothing stored on failure")
        }

        // 4. Single flight: two syncs before the first refresh returns -> one refresh, same pair for both.
        do {
            let log = Log()
            let gate = DispatchSemaphore(value: 0)
            let acct = account(log: log, own: pair("own", minutesLeft: 1), live: nil, liveOrg: otherOrg,
                               profile: nil, refreshGate: gate)
            let done = DispatchSemaphore(value: 0)
            let results = Box<[String]>([])
            for _ in 0..<2 {
                acct.sync(slotOrg: slotOrg) { result in
                    if let (p, _) = ready(result.outcome) { results.set(results.get() + [p.accessToken]) }
                    done.signal()
                }
            }
            // Wait until the first refresh is running, then let it finish.
            let start = Date()
            while log.count("refresh") == 0 && Date().timeIntervalSince(start) < 10 { usleep(10_000) }
            gate.signal()
            precondition(done.wait(timeout: .now() + 10) == .success && done.wait(timeout: .now() + 10) == .success,
                         "both completions run")
            precondition(log.count("refresh") == 1, "exactly one refresh call: \(log.count("refresh"))")
            precondition(results.get() == ["new1", "new1"], "both completions get the same pair: \(results.get())")
        }

        // 5. Off the main thread: the fakes record Thread.isMainThread while sync is called from main.
        do {
            precondition(Thread.isMainThread, "the check itself runs on the main thread")
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 1), live: pair("live-x", refresh: "live-r", minutesLeft: 400),
                               liveOrg: otherOrg, profile: nil)
            _ = syncAndWait(acct)
            precondition(log.count("loadLive:main=false") == 1 && log.count("loadLive:main=true") == 0, "loadLive off main")
            precondition(log.count("refresh:main=false") == 1 && log.count("refresh:main=true") == 0, "refresh off main")
        }

        // 6. Adoption needs the profile org to match.
        do {
            let log = Log()
            let live = pair("live-new", refresh: "live-r", minutesLeft: 400, extra: ["rateLimitTier": "x"])
            let acct = account(log: log, own: pair("own-valid", minutesLeft: 60), live: live,
                               liveOrg: slotOrg, profile: otherOrg)
            guard let (used, source) = ready(syncAndWait(acct)) else { preconditionFailure("own copy expected") }
            precondition(log.count("store") == 0, "profile of another org -> nothing stored")
            precondition(used.accessToken == "own-valid" && source == .own, "own copy used, not the live pair")
            precondition(log.count("profile") == 1, "profile asked once")
            _ = syncAndWait(acct)
            precondition(log.count("profile") == 1, "a rejected live token is not asked again")
        }
        do {
            let log = Log()
            let live = pair("live-new", refresh: "live-r", minutesLeft: 400)
            let acct = account(log: log, own: pair("own-old", minutesLeft: -30), live: live,
                               liveOrg: slotOrg, profile: slotOrg)
            guard let (used, source) = ready(syncAndWait(acct)) else { preconditionFailure("adopted pair expected") }
            precondition(source == .adopted && used.accessToken == "live-new", "live pair adopted")
            precondition(log.all.contains("store:live-new"), "adopted pair stored")
            precondition(log.count("refresh") == 0, "no refresh while Claude Code holds the grant")
            precondition(source.claudeCodeHoldsGrant, "adopted pair is held by Claude Code")
        }
        do {
            // Profile unreachable: neither adopt nor refresh on a guess.
            let log = Log()
            let acct = account(log: log, own: pair("own-old", minutesLeft: -30), live: pair("live-new", minutesLeft: 400),
                               liveOrg: slotOrg, profile: nil)
            guard let (used, source) = ready(syncAndWait(acct)) else { preconditionFailure("own copy expected") }
            precondition(used.accessToken == "own-old" && source == .ownHeldByClaudeCode, "own copy used, Claude Code still holds the grant")
            precondition(log.count("store") == 0 && log.count("refresh") == 0, "no store, no refresh")
        }

        // 6b. Unknown slot org: learn it from the own pair's profile before the ownership rule decides.
        do {
            // Claude Code is logged in to this slot's account and the own copy is about to expire: no refresh.
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 1), live: pair("live-new", minutesLeft: 400),
                               liveOrg: slotOrg, profile: slotOrg)
            let result = syncFull(acct, slotOrg: nil)
            precondition(result.learnedOrg == slotOrg, "slot org learned from the profile")
            guard let (used, source) = ready(result.outcome) else { preconditionFailure("pair expected: \(result.outcome)") }
            precondition(log.count("refresh") == 0, "no refresh once the org is learned and Claude Code holds the grant")
            precondition(source == .adopted && used.accessToken == "live-new", "live pair adopted after learning the org")
        }
        do {
            // Org cannot be learned and a refresh would be needed: refuse instead of guessing.
            let log = Log()
            let acct = account(log: log, own: pair("own", minutesLeft: 1), live: nil, liveOrg: slotOrg, profile: nil)
            let result = syncFull(acct, slotOrg: nil)
            guard case .failed(.accountUnknown) = result.outcome else { preconditionFailure("must not refresh blindly: \(result.outcome)") }
            precondition(log.count("refresh") == 0, "unknown org: no refresh")
        }

        // 7. Pair decode: JSON, hex, raw dictionary kept.
        let liveJSON = """
        {"claudeAiOauth":{"accessToken":"a1","refreshToken":"r1","expiresAt":1800000600000,"scopes":["user:inference"],"subscriptionType":"max","rateLimitTier":"tier_x"},"mcpOAuth":{}}
        """
        let fromJSON = OAuthPair(liveOutput: liveJSON + "\n")
        precondition(fromJSON?.accessToken == "a1" && fromJSON?.refreshToken == "r1" && fromJSON?.expiresAt == 1_800_000_600_000
                     && fromJSON?.scopes == ["user:inference"], "decode JSON")
        let fromHex = OAuthPair(liveOutput: hexString(Data(liveJSON.utf8)) + "\n")
        precondition(fromHex == fromJSON, "decode hex")
        precondition(OAuthPair(liveOutput: "not a credential") == nil, "garbage is no pair")
        precondition(OAuthPair(liveOutput: "{\"claudeAiOauth\":{\"accessToken\":\"a\"}}") == nil, "incomplete pair")
        let stored = try fromJSON!.jsonData()
        let storedObject = try JSONSerialization.jsonObject(with: stored) as! [String: Any]
        precondition((storedObject["subscriptionType"] as? String) == "max" && (storedObject["rateLimitTier"] as? String) == "tier_x",
                     "unknown keys kept on encode")
        precondition(storedObject["claudeAiOauth"] == nil, "stored object is the claudeAiOauth object itself")
        precondition(OAuthPair(storedOutput: String(data: stored, encoding: .utf8)!) == fromJSON, "stored round trip")
        let command = securityAddCommand(account: "slot-1", service: "ClaudeUsageBar.oauth", json: stored)
        precondition(command.hasPrefix("add-generic-password -U -a \"slot-1\" -s \"ClaudeUsageBar.oauth\" -X ")
                     && command.hasSuffix("\n") && !command.contains("a1"), "store command carries hex only")
        precondition(dataFromHex(command.split(separator: " ").last.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "") == stored,
                     "store command hex decodes back to the JSON")

        // 8. Request builders.
        let usage = oauthUsageRequest(accessToken: "tok")
        precondition(usage.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1", "usage URL")
        precondition(usage.value(forHTTPHeaderField: "Authorization") == "Bearer tok", "Bearer header")
        precondition(usage.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20", "beta header")
        precondition(usage.value(forHTTPHeaderField: "Accept") == "application/json", "accept header")
        precondition(usage.value(forHTTPHeaderField: "User-Agent") == claudeCodeUserAgent
                     && claudeCodeUserAgent.hasPrefix("claude-cli/"), "non-default User-Agent")
        let profile = oauthProfileRequest(accessToken: "tok")
        precondition(profile.url?.absoluteString == "https://api.anthropic.com/api/oauth/profile"
                     && profile.value(forHTTPHeaderField: "Authorization") == "Bearer tok"
                     && profile.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20", "profile request")
        let refresh = oauthRefreshRequest(pair: fromJSON!)
        precondition(refresh.url?.absoluteString == "https://platform.claude.com/v1/oauth/token" && refresh.httpMethod == "POST", "refresh URL")
        precondition(refresh.value(forHTTPHeaderField: "Content-Type") == "application/json"
                     && refresh.value(forHTTPHeaderField: "User-Agent") == claudeCodeUserAgent, "refresh headers")
        let body = try JSONSerialization.jsonObject(with: refresh.httpBody ?? Data()) as! [String: Any]
        precondition((body["grant_type"] as? String) == "refresh_token" && (body["refresh_token"] as? String) == "r1"
                     && (body["client_id"] as? String) == "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
                     && (body["scope"] as? String) == "user:inference" && body.count == 4, "refresh body keys")

        // Refresh response parsing.
        let ok = Data(#"{"access_token":"na","expires_in":3600,"scope":"user:inference user:profile"}"#.utf8)
        guard case let .success(renewed) = parseRefreshResponse(status: 200, data: ok, old: fromJSON!, now: now) else {
            preconditionFailure("200 parses")
        }
        precondition(renewed.accessToken == "na" && renewed.refreshToken == "r1", "missing refresh_token keeps the old one")
        precondition(renewed.expiresAt == Int64((now.timeIntervalSince1970 + 3600) * 1000), "expires_in becomes expiresAt")
        precondition(renewed.scopes == ["user:inference", "user:profile"], "scope split")
        precondition((renewed.raw["subscriptionType"] as? String) == "max", "refresh keeps unknown keys")
        guard case .failure(.lost) = parseRefreshResponse(status: 400, data: Data(#"{"error":"invalid_grant"}"#.utf8), old: fromJSON!, now: now) else {
            preconditionFailure("invalid_grant is lost")
        }
        guard case .failure(.http(500)) = parseRefreshResponse(status: 500, data: Data(), old: fromJSON!, now: now) else {
            preconditionFailure("500 is an http failure")
        }
        precondition(parseProfileOrganization(Data(#"{"organization":{"uuid":"o-1"}}"#.utf8)) == "o-1", "profile org")
        precondition(parseProfileOrganization(Data("{}".utf8)) == nil, "profile without org")

        print("claude_code_login_check: all checks passed")
    }
}

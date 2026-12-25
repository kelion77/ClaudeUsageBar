import Foundation

// Claude Code OAuth login for the Personal slot.
//
// The app keeps its own copy of a Claude Code OAuth pair in its own Keychain item (service
// `ClaudeUsageBar.oauth`, account `slot-1`). Ownership rule, so that two holders never refresh one grant:
//  - While Claude Code is logged in to the slot's account, the app never refreshes; it only adopts Claude
//    Code's latest pair into its own item.
//  - Only while Claude Code is logged in to another account does the app refresh its own copy, and it saves
//    the new pair before using it.
// Every Keychain, profile and refresh step runs on one private serial queue (`security` and the token calls
// block), never on the main thread. No function in this file logs a token or a response body.

/// User-Agent for api.anthropic.com and platform.claude.com. A default URLSession agent gets Cloudflare 403
/// "error code: 1010".
let claudeCodeUserAgent = "claude-cli/2.1.336 (external, cli)"
let claudeCodeOAuthClientId = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
let claudeCodeKeychainService = "Claude Code-credentials"
let claudeUsageBarOAuthService = "ClaudeUsageBar.oauth"
let claudeUsageBarOAuthAccount = "slot-1"
/// A refresh happens when the access token has less than this many seconds left.
let oauthRefreshMargin: TimeInterval = 5 * 60

// MARK: - Pair

/// The `claudeAiOauth` object of Claude Code's credential. The whole dictionary is kept, so keys this app does
/// not read (subscriptionType, rateLimitTier, ...) survive when the pair is stored.
struct OAuthPair: Equatable {
    private(set) var raw: [String: Any]

    /// nil unless the dictionary has a non-empty accessToken and refreshToken and a numeric expiresAt.
    init?(raw: [String: Any]) {
        guard let access = raw["accessToken"] as? String, !access.isEmpty,
              let refresh = raw["refreshToken"] as? String, !refresh.isEmpty,
              raw["expiresAt"] is NSNumber else { return nil }
        self.raw = raw
    }

    var accessToken: String { raw["accessToken"] as? String ?? "" }
    var refreshToken: String { raw["refreshToken"] as? String ?? "" }
    /// Expiry of the access token, milliseconds since the epoch.
    var expiresAt: Int64 { (raw["expiresAt"] as? NSNumber)?.int64Value ?? 0 }
    var scopes: [String] { raw["scopes"] as? [String] ?? [] }

    static func == (lhs: OAuthPair, rhs: OAuthPair) -> Bool {
        lhs.accessToken == rhs.accessToken && lhs.refreshToken == rhs.refreshToken
            && lhs.expiresAt == rhs.expiresAt
    }

    func secondsLeft(now: Date) -> TimeInterval {
        TimeInterval(expiresAt) / 1000 - now.timeIntervalSince1970
    }

    /// The same pair after a refresh: the old refresh token and scopes stay when the response has none.
    func refreshed(accessToken: String, refreshToken: String?, expiresInSeconds: Double,
                   scope: String?, now: Date) -> OAuthPair? {
        var copy = raw
        copy["accessToken"] = accessToken
        if let refreshToken = refreshToken, !refreshToken.isEmpty { copy["refreshToken"] = refreshToken }
        copy["expiresAt"] = NSNumber(value: Int64((now.timeIntervalSince1970 + expiresInSeconds) * 1000))
        if let scope = scope {
            let parts = scope.split(separator: " ").map(String.init)
            if !parts.isEmpty { copy["scopes"] = parts }
        }
        return OAuthPair(raw: copy)
    }

    /// Compact JSON of the whole dictionary, the value stored in the app's Keychain item.
    func jsonData() throws -> Data {
        try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])
    }

    /// A pair stored by this app: the `claudeAiOauth`-shaped object itself.
    init?(storedOutput output: String) {
        guard let object = decodeCredentialObject(output) else { return nil }
        self.init(raw: object)
    }

    /// Claude Code's live credential: `{"claudeAiOauth": {...}}`.
    init?(liveOutput output: String) {
        guard let root = decodeCredentialObject(output),
              let inner = root["claudeAiOauth"] as? [String: Any] else { return nil }
        self.init(raw: inner)
    }
}

/// Keychain output is JSON, or the hex of that JSON.
func decodeCredentialObject(_ output: String) -> [String: Any]? {
    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if let data = text.data(using: .utf8),
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        return object
    }
    guard let bytes = dataFromHex(text),
          let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return nil }
    return object
}

func dataFromHex(_ hex: String) -> Data? {
    let chars = Array(hex.utf8)
    guard !chars.isEmpty, chars.count % 2 == 0 else { return nil }
    func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }
    var out = Data(capacity: chars.count / 2)
    var index = 0
    while index < chars.count {
        guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
        out.append(high << 4 | low)
        index += 2
    }
    return out
}

func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

// MARK: - Decision

enum OAuthAction: Equatable { case adoptLive, useOwn, refreshOwn, none }

/// What to do with the OAuth pair of one slot.
///  - Claude Code is logged in to the slot's account (live org == slot org): never refresh. Adopt the live pair
///    when its access token differs from the own copy, else use the own copy.
///  - Claude Code may hold this grant (its org cannot be read, or its pair has the same refresh token): use the own
///    copy and never refresh, because a refresh spends the token Claude Code still needs and signs it out.
///  - Claude Code is logged in to another account and an own copy exists: refresh it when it has less than
///    5 minutes left, else use it.
///  - No own copy: nothing to use.
func oauthAction(liveOrg: String?, slotOrg: String?, liveAccessChanged: Bool, liveSharesGrant: Bool,
                 own: OAuthPair?, now: Date) -> OAuthAction {
    if let liveOrg = liveOrg, let slotOrg = slotOrg, liveOrg == slotOrg {
        if liveAccessChanged { return .adoptLive }
        return own == nil ? .none : .useOwn
    }
    guard let own = own else { return .none }
    if liveOrg == nil || liveSharesGrant { return .useOwn }
    return own.secondsLeft(now: now) < oauthRefreshMargin ? .refreshOwn : .useOwn
}

// MARK: - Request builders

func oauthUsageRequest(accessToken: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!)
    applyOAuthHeaders(&request, accessToken: accessToken)
    return request
}

func oauthProfileRequest(accessToken: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/profile")!)
    applyOAuthHeaders(&request, accessToken: accessToken)
    return request
}

private func applyOAuthHeaders(_ request: inout URLRequest, accessToken: String) {
    request.httpMethod = "GET"
    request.timeoutInterval = 20
    request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(claudeCodeUserAgent, forHTTPHeaderField: "User-Agent")
}

func oauthRefreshRequest(pair: OAuthPair) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://platform.claude.com/v1/oauth/token")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 20
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(claudeCodeUserAgent, forHTTPHeaderField: "User-Agent")
    let body: [String: Any] = [
        "grant_type": "refresh_token",
        "refresh_token": pair.refreshToken,
        "client_id": claudeCodeOAuthClientId,
        "scope": pair.scopes.joined(separator: " "),
    ]
    request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    return request
}

// MARK: - Responses

enum OAuthSyncError: Error, Equatable {
    /// The refresh token is dead (HTTP 400 `invalid_grant`): Claude Code has to log in again.
    case lost
    /// The refreshed pair could not be saved, so it is not used.
    case storeFailed
    /// The slot's org is unknown and a refresh is due: only a pasted cookie can supply the org.
    case accountUnknown
    case transport(String)
    case http(Int)
}

/// The pair after a refresh response. `old` supplies a refresh token and scopes the response leaves out.
func parseRefreshResponse(status: Int, data: Data, old: OAuthPair, now: Date) -> Result<OAuthPair, OAuthSyncError> {
    let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    if status == 400, let error = json?["error"] {
        let kind = (error as? String) ?? ((error as? [String: Any])?["type"] as? String)
        if kind == "invalid_grant" { return .failure(.lost) }
    }
    guard status == 200 else { return .failure(.http(status)) }
    guard let json = json, let access = json["access_token"] as? String, !access.isEmpty,
          let expires = (json["expires_in"] as? NSNumber)?.doubleValue else {
        return .failure(.transport("unexpected refresh response"))
    }
    guard let pair = old.refreshed(accessToken: access, refreshToken: json["refresh_token"] as? String,
                                   expiresInSeconds: expires, scope: json["scope"] as? String, now: now) else {
        return .failure(.transport("unexpected refresh response"))
    }
    return .success(pair)
}

/// `organization.uuid` of a /api/oauth/profile response.
func parseProfileOrganization(_ data: Data) -> String? {
    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let org = json["organization"] as? [String: Any],
          let uuid = org["uuid"] as? String, !uuid.isEmpty else { return nil }
    return uuid
}

// MARK: - Account

enum OAuthSource: Equatable {
    case adopted             // Claude Code's latest pair, now saved in the app item
    case ownHeldByClaudeCode // the own copy while Claude Code is logged in to this account
    case own                 // the own copy while Claude Code is logged in to another account
    case refreshed           // refreshed and saved just now

    /// Claude Code holds the grant: the app must wait for Claude Code to refresh and never refresh itself.
    var claudeCodeHoldsGrant: Bool { self == .adopted || self == .ownHeldByClaudeCode }
}

enum OAuthSyncOutcome {
    case ready(OAuthPair, OAuthSource)
    case noPair
    case failed(OAuthSyncError)
}

/// `learnedOrg` is the account of the own pair when the caller did not know the slot's org (read from the
/// profile once); the caller keeps it so the ownership rule has an org to compare with.
struct OAuthSyncResult {
    let outcome: OAuthSyncOutcome
    var learnedOrg: String? = nil
}

/// All OAuth state of one slot. Every read, adopt, refresh and store runs on one private serial queue, and a
/// `sync` made while another is in flight joins it, so the 300 s timer, the Refresh button and the adoption
/// timer can never send two refreshes with one refresh token. Results are delivered on `resultQueue` (main).
/// The closures are injected so the checks run with fakes.
final class OAuthAccount {
    private let store: (OAuthPair) throws -> Void
    private let loadOwn: () -> OAuthPair?
    private let loadLive: () -> OAuthPair?
    private let liveOrg: () -> String?
    private let profileOrg: (String) throws -> String?
    private let refresh: (OAuthPair) throws -> OAuthPair
    private let now: () -> Date
    private let queue: DispatchQueue
    private let resultQueue: DispatchQueue

    private let lock = NSLock()
    private var inFlight = false
    private var waiters: [(OAuthSyncResult) -> Void] = []
    // Confined to `queue`.
    private var lostRefreshToken: String?
    private var rejectedLiveToken: String?
    /// A refreshed pair the Keychain did not take. The stored one is spent, so this is the only valid copy.
    private var unsavedPair: OAuthPair?

    init(store: @escaping (OAuthPair) throws -> Void,
         loadOwn: @escaping () -> OAuthPair?,
         loadLive: @escaping () -> OAuthPair?,
         liveOrg: @escaping () -> String?,
         profileOrg: @escaping (String) throws -> String?,
         refresh: @escaping (OAuthPair) throws -> OAuthPair,
         now: @escaping () -> Date = Date.init,
         queue: DispatchQueue = DispatchQueue(label: "ClaudeUsageBar.oauth"),
         resultQueue: DispatchQueue = .main) {
        self.store = store
        self.loadOwn = loadOwn
        self.loadLive = loadLive
        self.liveOrg = liveOrg
        self.profileOrg = profileOrg
        self.refresh = refresh
        self.now = now
        self.queue = queue
        self.resultQueue = resultQueue
    }

    /// Reads, adopts or refreshes as `oauthAction` decides. `slotOrg` is the account this slot belongs to
    /// (nil when unknown). `forceRefresh` refreshes the own copy even when it is not about to expire; it is
    /// ignored while Claude Code holds the grant.
    func sync(slotOrg: String?, forceRefresh: Bool = false, completion: @escaping (OAuthSyncResult) -> Void) {
        lock.lock()
        if inFlight {
            waiters.append(completion)
            lock.unlock()
            return
        }
        inFlight = true
        waiters = [completion]
        lock.unlock()

        queue.async {
            let result = self.run(slotOrg: slotOrg, forceRefresh: forceRefresh)
            self.lock.lock()
            let done = self.waiters
            self.waiters = []
            self.inFlight = false
            self.lock.unlock()
            self.resultQueue.async { done.forEach { $0(result) } }
        }
    }

    /// Whether the app's own Keychain item holds a usable pair.
    func hasOwnPair(completion: @escaping (Bool) -> Void) {
        queue.async {
            let has = self.loadOwn() != nil
            self.resultQueue.async { completion(has) }
        }
    }

    private func run(slotOrg knownOrg: String?, forceRefresh: Bool) -> OAuthSyncResult {
        var slotOrg = knownOrg
        if let unsaved = unsavedPair, (try? store(unsaved)) != nil { unsavedPair = nil }
        let own = unsavedPair ?? loadOwn()
        var learnedOrg: String?
        // The ownership rule compares Claude Code's org with the slot's org, so learn the slot's org from the own
        // pair first when it is unknown.
        if slotOrg == nil, let own = own, own.secondsLeft(now: now()) > 0,
           let org = (try? profileOrg(own.accessToken)) ?? nil {
            slotOrg = org
            learnedOrg = org
        }
        return OAuthSyncResult(outcome: decide(slotOrg: slotOrg, own: own, forceRefresh: forceRefresh),
                               learnedOrg: learnedOrg)
    }

    private func decide(slotOrg: String?, own: OAuthPair?, forceRefresh: Bool) -> OAuthSyncOutcome {
        let live = loadLive()
        let liveOrgValue = liveOrg()
        let changed = live != nil && live?.accessToken != own?.accessToken
        let sharesGrant = live != nil && live?.refreshToken == own?.refreshToken
        var holdsGrant = liveOrgValue == nil || liveOrgValue == slotOrg || sharesGrant
        var action = oauthAction(liveOrg: liveOrgValue, slotOrg: slotOrg, liveAccessChanged: changed,
                                 liveSharesGrant: sharesGrant, own: own, now: now())

        if action == .adoptLive {
            if let live = live, live.accessToken != rejectedLiveToken {
                switch try? profileOrg(live.accessToken) {
                case let org? where org == slotOrg:
                    // Claude Code's pair belongs to this account. A failed save is retried on the next sync,
                    // the live pair is usable meanwhile.
                    try? store(live)
                    unsavedPair = nil
                    lostRefreshToken = nil
                    return .ready(live, .adopted)
                case .some:
                    // Another account (the Keychain and ~/.claude.json can disagree during /login).
                    rejectedLiveToken = live.accessToken
                    holdsGrant = false
                    action = own == nil ? .none : ownAction(own!)
                case .none:
                    // The profile could not be read: neither adopt nor refresh on a guess.
                    action = own == nil ? .none : .useOwn
                }
            } else if live != nil {
                holdsGrant = false
                action = own == nil ? .none : ownAction(own!)
            } else {
                action = own == nil ? .none : .useOwn
            }
        }

        if forceRefresh, !holdsGrant, own != nil, action == .useOwn { action = .refreshOwn }

        switch action {
        case .none:
            return .noPair
        case .adoptLive:
            return .noPair  // unreachable: handled above
        case .useOwn:
            if unsavedPair != nil { return .failed(.storeFailed) }
            return .ready(own!, holdsGrant ? .ownHeldByClaudeCode : .own)
        case .refreshOwn:
            let old = own!
            // Never refresh on a guess: with the slot's org unknown, Claude Code may hold this very grant.
            if slotOrg == nil { return .failed(.accountUnknown) }
            if old.refreshToken == lostRefreshToken { return .failed(.lost) }
            let renewed: OAuthPair
            do {
                renewed = try refresh(old)
            } catch let error as OAuthSyncError {
                if error == .lost { lostRefreshToken = old.refreshToken }
                return .failed(error)
            } catch {
                return .failed(.transport("refresh failed"))
            }
            // Save before use: the old refresh token is spent once the server answered.
            do { try store(renewed) } catch {
                unsavedPair = renewed
                return .failed(.storeFailed)
            }
            unsavedPair = nil
            return .ready(renewed, .refreshed)
        }
    }

    private func ownAction(_ own: OAuthPair) -> OAuthAction {
        own.secondsLeft(now: now()) < oauthRefreshMargin ? .refreshOwn : .useOwn
    }
}

// MARK: - System wiring (Keychain through /usr/bin/security, network through URLSession)

private let oauthSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 20
    return URLSession(configuration: config)
}()

/// Blocking request for the OAuth queue; never call it from the main thread.
private func blockingHTTP(_ request: URLRequest) throws -> (status: Int, data: Data) {
    let semaphore = DispatchSemaphore(value: 0)
    var outcome: (Int, Data)?
    var failure: Error?
    oauthSession.dataTask(with: request) { data, response, error in
        if let http = response as? HTTPURLResponse { outcome = (http.statusCode, data ?? Data()) }
        failure = error
        semaphore.signal()
    }.resume()
    semaphore.wait()
    guard let result = outcome else {
        throw OAuthSyncError.transport(failure?.localizedDescription ?? "no response")
    }
    return (result.0, result.1)
}

struct SecurityOutput {
    let status: Int32
    let stdout: String
    let stderr: String
}

/// Runs /usr/bin/security. `stdin` carries a command for `security -i`, so no secret is ever an argument.
func runSecurity(_ arguments: [String], stdin: String? = nil) -> SecurityOutput? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = arguments
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let input = Pipe()
    if stdin != nil { process.standardInput = input } else { process.standardInput = FileHandle.nullDevice }
    do { try process.run() } catch { return nil }
    if let stdin = stdin {
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
    }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return SecurityOutput(status: process.terminationStatus,
                          stdout: String(data: outData, encoding: .utf8) ?? "",
                          stderr: String(data: errData, encoding: .utf8) ?? "")
}

/// The `security -i` command that stores `json` as the item's password (hex, so no quoting issue).
func securityAddCommand(account: String, service: String, json: Data) -> String {
    "add-generic-password -U -a \"\(account)\" -s \"\(service)\" -X \(hexString(json))\n"
}

enum ClaudeCodeKeychain {
    static func read(service: String, account: String? = nil) -> String? {
        var arguments = ["find-generic-password", "-s", service]
        if let account = account { arguments += ["-a", account] }
        arguments.append("-w")
        guard let result = runSecurity(arguments), result.status == 0 else { return nil }
        return result.stdout
    }

    static func readLive() -> OAuthPair? {
        read(service: claudeCodeKeychainService).flatMap { OAuthPair(liveOutput: $0) }
    }

    static func readOwn() -> OAuthPair? {
        read(service: claudeUsageBarOAuthService, account: claudeUsageBarOAuthAccount)
            .flatMap { OAuthPair(storedOutput: $0) }
    }

    static func writeOwn(_ pair: OAuthPair) throws {
        let command = securityAddCommand(account: claudeUsageBarOAuthAccount, service: claudeUsageBarOAuthService,
                                         json: try pair.jsonData())
        guard let result = runSecurity(["-i"], stdin: command),
              result.status == 0, !result.stderr.lowercased().contains("error") else {
            throw OAuthSyncError.storeFailed
        }
    }
}

extension OAuthAccount {
    /// The account wired to the real Keychain items and endpoints. `liveOrg` reads the organization Claude Code
    /// is logged in to (`claudeCodeOrganizationId`).
    static func system(liveOrg: @escaping () -> String?) -> OAuthAccount {
        OAuthAccount(
            store: { try ClaudeCodeKeychain.writeOwn($0) },
            loadOwn: { ClaudeCodeKeychain.readOwn() },
            loadLive: { ClaudeCodeKeychain.readLive() },
            liveOrg: liveOrg,
            profileOrg: { token in
                let (status, data) = try blockingHTTP(oauthProfileRequest(accessToken: token))
                guard status == 200 else { throw OAuthSyncError.http(status) }
                return parseProfileOrganization(data)
            },
            refresh: { old in
                let (status, data) = try blockingHTTP(oauthRefreshRequest(pair: old))
                return try parseRefreshResponse(status: status, data: data, old: old, now: Date()).get()
            })
    }
}

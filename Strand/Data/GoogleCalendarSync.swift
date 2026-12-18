import Foundation
import Combine
import CryptoKit
import Security
import AuthenticationServices
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Google Calendar live sync (12.2.6)
//
// One switch in the Coach's calendar ("Sync with Google Calendar"). Turning it on signs the wearer in to
// their own Google account (OAuth 2.0 + PKCE in the system sign-in sheet, no client secret), makes a
// "NOOP Training" calendar in that account, and from then on every change to the workout plan (a session
// added from a Coach PLAN: line, edited, ticked done, deleted) is written to that calendar a moment later.
// The phone talks to Google directly: there is still no NOOP server. Turning the switch off signs out
// and revokes NOOP's access; the events already in Google stay there.
//
// Scopes are the two narrow, non-sensitive Calendar scopes:
//   calendar.app.created — make the NOOP Training calendar and manage events on it, nothing else;
//   calendar.freebusy    — busy TIMES of the primary calendar, never titles, only if "Let Coach see when
//                          I'm busy" is on.
// plus `openid email` to show which account is linked.
//
// Tokens live in the Keychain (this device only, never in a backup). Event ids are derived from the
// session's UUID, so a resend is an update, never a duplicate.

enum GoogleCalendarAPI {
    static let scopes = [
        "openid", "email",
        "https://www.googleapis.com/auth/calendar.app.created",
        "https://www.googleapis.com/auth/calendar.freebusy",
    ]
    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
    static let calendarBase = "https://www.googleapis.com/calendar/v3"
    static let calendarName = "NOOP Training"

    /// The OAuth client id: a value pasted in the app wins, else the build's `NOOPGoogleClientID`
    /// Info.plist entry. Empty means "not set up yet".
    static func clientID(defaults: UserDefaults = .standard, bundle: Bundle = .main) -> String {
        let pasted = (defaults.string(forKey: GoogleCalendarSync.clientIdKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !pasted.isEmpty { return pasted }
        return ((bundle.object(forInfoDictionaryKey: "NOOPGoogleClientID") as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a string looks like a Google iOS/desktop OAuth client id.
    static func isValidClientID(_ id: String) -> Bool {
        let s = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasSuffix(".apps.googleusercontent.com") && s.count > ".apps.googleusercontent.com".count
    }

    /// `123-abc.apps.googleusercontent.com` → `com.googleusercontent.apps.123-abc`, the URL scheme
    /// Google redirects an iOS client back to.
    static func redirectScheme(clientID: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard isValidClientID(clientID) else { return nil }
        let prefix = String(clientID.trimmingCharacters(in: .whitespacesAndNewlines).dropLast(suffix.count))
        return "com.googleusercontent.apps." + prefix
    }

    static func redirectURI(clientID: String) -> String? {
        redirectScheme(clientID: clientID).map { $0 + ":/oauth2redirect" }
    }

    // MARK: PKCE

    static func makeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func authorizeURL(clientID: String, redirectURI: String, state: String, challenge: String) -> URL? {
        var c = URLComponents(string: authEndpoint)
        c?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return c?.url
    }

    static func formBody(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&").utf8)
    }

    // MARK: Events

    /// A Google event id for a session: `noop` + the UUID's 32 hex digits. Hex digits are inside Google's
    /// base32hex alphabet (a–v, 0–9), so the id is accepted as given and stays stable across edits.
    static func eventID(for id: UUID) -> String {
        "noop" + id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// What was last written for a session; a session is resent only when this changes.
    static func fingerprint(_ s: PlannedWorkout) -> String {
        [s.day, String(s.startMinute), String(s.minutes), s.title, s.detail, s.done ? "1" : "0"]
            .joined(separator: "\u{1F}")
    }

    /// `2026-12-18` + 390 → `2026-12-18T06:30:00`, a wall-clock time read in `timeZone` by Google.
    static func localDateTime(day: String, minute: Int) -> String {
        String(format: "%@T%02d:%02d:00", day, minute / 60, minute % 60)
    }

    /// The end of a session as day + minutes, rolling past midnight when it has to.
    static func endDayAndMinute(day: String, startMinute: Int, minutes: Int) -> (String, Int) {
        let total = startMinute + minutes
        guard total >= 24 * 60 else { return (day, total) }
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day) else { return (day, 24 * 60 - 1) }
        let days = total / (24 * 60)
        let next = d.addingTimeInterval(Double(days) * 86_400)
        return (f.string(from: next), total % (24 * 60))
    }

    static func eventBody(_ s: PlannedWorkout, timeZone: String) -> [String: Any] {
        let (endDay, endMinute) = endDayAndMinute(day: s.day, startMinute: s.startMinute, minutes: s.minutes)
        var notes: [String] = []
        if !s.detail.isEmpty { notes.append(s.detail) }
        notes.append(s.fromCoach ? "Planned with NOOP Coach" : "Planned in NOOP")
        return [
            "id": eventID(for: s.id),
            "summary": s.done ? "✓ \(s.title)" : s.title,
            "description": notes.joined(separator: "\n\n"),
            "start": ["dateTime": localDateTime(day: s.day, minute: s.startMinute), "timeZone": timeZone],
            "end": ["dateTime": localDateTime(day: endDay, minute: endMinute), "timeZone": timeZone],
            "status": "confirmed",
            "extendedProperties": ["private": ["noopSession": s.id.uuidString]],
        ]
    }

    /// The email in an OpenID id_token (the middle, base64url JSON part). Display only, not verified.
    static func emailFromIDToken(_ token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["email"] as? String
    }

    /// The readable part of a Google error reply (Calendar's `error.message`, sign-in's
    /// `error_description`), or the start of the raw reply.
    static func errorMessage(_ body: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] {
            if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return String(m.prefix(200)) }
            if let m = (obj["error_description"] ?? obj["error"]) as? String { return String(m.prefix(200)) }
        }
        return String(body.prefix(160))
    }

    /// Whether the reply to "is my calendar still there?" means it is not: deleted, or out of reach of
    /// this sign-in. A 403 that is about limits or setup is a real error, not a missing calendar.
    static func calendarIsGone(code: Int, body: String) -> Bool {
        if code == 404 || code == 410 { return true }
        guard code == 403 else { return false }
        return !["limit", "quota", "accessnotconfigured", "insufficient"].contains { body.lowercased().contains($0) }
    }

    /// A freeBusy reply → `[day: ["09:00–10:30", …]]` in `timeZone`, blocks that cross midnight split.
    static func busyByDay(_ data: Data, calendarId: String = "primary", timeZone: TimeZone) -> [String: [String]] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cals = obj["calendars"] as? [String: Any],
              let cal = (cals[calendarId] ?? cals.values.first) as? [String: Any],
              let busy = cal["busy"] as? [[String: String]] else { return [:] }
        let iso = ISO8601DateFormatter()
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let dayF = DateFormatter()
        dayF.calendar = c
        dayF.locale = Locale(identifier: "en_US_POSIX")
        dayF.timeZone = timeZone
        dayF.dateFormat = "yyyy-MM-dd"
        let hm = DateFormatter()
        hm.locale = Locale(identifier: "en_US_POSIX")
        hm.timeZone = timeZone
        hm.dateFormat = "HH:mm"
        var out: [String: [String]] = [:]
        for b in busy {
            guard let s = b["start"].flatMap({ iso.date(from: $0) ?? isoFrac.date(from: $0) }),
                  let e = b["end"].flatMap({ iso.date(from: $0) ?? isoFrac.date(from: $0) }), e > s else { continue }
            var cursor = s
            while cursor < e {
                let dayEnd = c.date(byAdding: .day, value: 1, to: c.startOfDay(for: cursor)) ?? e
                let blockEnd = min(e, dayEnd)
                let endLabel = blockEnd == dayEnd ? "24:00" : hm.string(from: blockEnd)
                out[dayF.string(from: cursor), default: []].append("\(hm.string(from: cursor))–\(endLabel)")
                cursor = blockEnd
            }
        }
        return out
    }
}

/// The Google tokens, JSON in one Keychain item (this device only). `expiresAt` is absolute.
struct GoogleTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
    var email: String?

    var isExpired: Bool { Date() >= expiresAt.addingTimeInterval(-60) }

    static func parse(_ data: Data, now: Date = Date(), keepingRefresh old: String? = nil) -> GoogleTokens? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String else { return nil }
        let expires = (obj["expires_in"] as? Double) ?? Double((obj["expires_in"] as? Int) ?? 3600)
        return GoogleTokens(accessToken: access,
                            refreshToken: (obj["refresh_token"] as? String) ?? old,
                            expiresAt: now.addingTimeInterval(expires),
                            email: (obj["id_token"] as? String).flatMap(GoogleCalendarAPI.emailFromIDToken))
    }
}

enum GoogleTokenStore {
    private static let service = "com.noop.google"
    private static let account = "oauth-tokens"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ tokens: GoogleTokens) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var attrs = baseQuery
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> GoogleTokens? {
        var q = baseQuery
        q[kSecReturnData as String] = kCFBooleanTrue
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(GoogleTokens.self, from: data)
    }

    static func clear() { SecItemDelete(baseQuery as CFDictionary) }
}

enum GoogleSyncError: LocalizedError {
    case notSetUp, cancelled, signIn(String), http(Int, String), notSignedIn

    var errorDescription: String? {
        switch self {
        case .notSetUp: return "Google sign-in isn't set up in this build yet. Paste the Google client ID below."
        case .cancelled: return "Sign-in cancelled."
        case .signIn(let m): return "Google sign-in failed: \(m)"
        case .http(let code, let body): return "Google said \(code): \(GoogleCalendarAPI.errorMessage(body))"
        case .notSignedIn: return "Not signed in to Google."
        }
    }
}

@MainActor
final class GoogleCalendarSync: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleCalendarSync()

    /// The switch. Device-local (not in a backup: the tokens it needs are device-only too).
    static let enabledKey = "google.calendarSync"
    /// A client id pasted in the app (overrides the build's NOOPGoogleClientID).
    static let clientIdKey = "google.clientId"
    /// The NOOP Training calendar's Google id.
    static let calendarIdKey = "google.calendarId"
    /// JSON `[eventId: fingerprint]` of what is in Google right now.
    static let pushedKey = "google.pushed"
    /// The account `calendarIdKey` and `pushedKey` belong to.
    static let accountKey = "google.account"
    /// Shared with the iOS NOOP calendar card: may the Coach see busy TIMES (never titles)?
    static let shareBusyKey = "coach.shareBusyTimes"

    @Published private(set) var enabled: Bool
    @Published private(set) var email: String?
    @Published private(set) var busy = false
    @Published var lastMessage: String?
    @Published private(set) var lastSynced: Date?

    private let d: UserDefaults
    private let http: URLSession
    private var planWatch: AnyCancellable?
    private var pendingSync: Task<Void, Never>?
    /// The plan changed while a sync was running: go round once more when it ends.
    private var syncAgain = false
    private var webSession: ASWebAuthenticationSession?

    init(defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.d = defaults
        self.http = session
        let tokens = GoogleTokenStore.load()
        self.enabled = defaults.bool(forKey: Self.enabledKey) && tokens != nil
        self.email = tokens?.email
        super.init()
    }

    var hasClientID: Bool { GoogleCalendarAPI.isValidClientID(GoogleCalendarAPI.clientID(defaults: d)) }

    /// Start following the plan: every change is sent to Google 1.5 s after the last edit.
    func startWatching(_ plan: WorkoutPlanStore = .shared) {
        guard planWatch == nil else { return }
        planWatch = plan.$state
            .dropFirst()
            .debounce(for: .seconds(1.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.enabled else { return }
                self.scheduleSync(plan)
            }
        if enabled { scheduleSync(plan) }
    }

    /// App on screen: follow the plan from now on, and catch up on anything an earlier sync could not send
    /// (no signal, or the app was closed first).
    func appBecameActive() {
        guard enabled else { return }
        if planWatch == nil { startWatching(); return }
        if let t = lastSynced, Date().timeIntervalSince(t) < 15 * 60 { return }
        scheduleSync()
    }

    /// Never cancels a running sync: `syncNow` notes the request and goes round again.
    func scheduleSync(_ plan: WorkoutPlanStore = .shared) {
        pendingSync = Task { [weak self] in await self?.syncNow(plan) }
    }

    // MARK: Switch

    /// The switch was turned on: sign in, make the calendar, send the whole plan.
    func turnOn(plan: WorkoutPlanStore = .shared) async {
        guard !busy else {
            lastMessage = "Still finishing the last sync. Try again in a moment."
            return
        }
        busy = true
        defer { busy = false }
        lastMessage = nil
        do {
            if GoogleTokenStore.load() == nil { try await signIn() }
            do {
                _ = try await ensureCalendar()
            } catch GoogleSyncError.notSignedIn {
                // A saved sign-in that Google no longer accepts: ask again rather than fail.
                try await signIn()
                _ = try await ensureCalendar()
            }
            enabled = true
            d.set(true, forKey: Self.enabledKey)
            busy = false
            startWatching(plan)
            await syncNow(plan)
        } catch GoogleSyncError.cancelled {
            lastMessage = GoogleSyncError.cancelled.errorDescription
            setOff()
        } catch {
            // Calendar access refused (for one, its box left unticked on Google's page): forget this
            // sign-in so the next try shows that page again.
            if case GoogleSyncError.http(let code, _) = error, code == 401 || code == 403 { GoogleTokenStore.clear() }
            lastMessage = error.localizedDescription
            setOff()
        }
    }

    /// The switch was turned off: stop syncing, revoke access, forget the tokens. Events stay in Google.
    /// Which calendar it was and what is in it is kept, so turning sync back on carries on in the same
    /// calendar instead of making a second one.
    func turnOff() async {
        let token = GoogleTokenStore.load()
        setOff()
        GoogleTokenStore.clear()
        email = nil
        if let t = token?.refreshToken ?? token?.accessToken,
           var req = URL(string: GoogleCalendarAPI.revokeEndpoint).map({ URLRequest(url: $0) }) {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = GoogleCalendarAPI.formBody([("token", t)])
            _ = try? await http.data(for: req)
        }
        lastMessage = "Google Calendar sync is off. Sessions already sent stay in your NOOP Training calendar."
    }

    private func setOff() {
        enabled = false
        d.set(false, forKey: Self.enabledKey)
        pendingSync?.cancel()
    }

    // MARK: Sign-in

    private func signIn() async throws {
        let clientID = GoogleCalendarAPI.clientID(defaults: d)
        guard GoogleCalendarAPI.isValidClientID(clientID),
              let scheme = GoogleCalendarAPI.redirectScheme(clientID: clientID),
              let redirect = GoogleCalendarAPI.redirectURI(clientID: clientID) else { throw GoogleSyncError.notSetUp }
        let verifier = GoogleCalendarAPI.makeVerifier()
        let state = UUID().uuidString
        guard let url = GoogleCalendarAPI.authorizeURL(clientID: clientID, redirectURI: redirect, state: state,
                                                       challenge: GoogleCalendarAPI.challenge(for: verifier)) else {
            throw GoogleSyncError.notSetUp
        }
        let callback: URL = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, err in
                if let url { cont.resume(returning: url); return }
                if let e = err as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                    cont.resume(throwing: GoogleSyncError.cancelled)
                } else {
                    cont.resume(throwing: GoogleSyncError.signIn(err?.localizedDescription ?? "no reply"))
                }
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = false
            webSession = s
            if !s.start() { cont.resume(throwing: GoogleSyncError.signIn("couldn't open the sign-in sheet")) }
        }
        webSession = nil
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let q = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard q["state"] == state else { throw GoogleSyncError.signIn("state mismatch") }
        guard let code = q["code"], !code.isEmpty else { throw GoogleSyncError.signIn(q["error"] ?? "no code") }

        let data = try await tokenRequest([
            ("client_id", clientID), ("code", code), ("code_verifier", verifier),
            ("grant_type", "authorization_code"), ("redirect_uri", redirect),
        ])
        guard let tokens = GoogleTokens.parse(data), GoogleTokenStore.save(tokens) else {
            throw GoogleSyncError.signIn("couldn't store the sign-in")
        }
        email = tokens.email
        if d.string(forKey: Self.accountKey) != tokens.email {
            // Another account: its calendar is another calendar.
            d.removeObject(forKey: Self.calendarIdKey)
            d.removeObject(forKey: Self.pushedKey)
            d.set(tokens.email, forKey: Self.accountKey)
        }
    }

    private func tokenRequest(_ fields: [(String, String)]) async throws -> Data {
        var req = URLRequest(url: URL(string: GoogleCalendarAPI.tokenEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = GoogleCalendarAPI.formBody(fields)
        let (data, resp) = try await http.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw GoogleSyncError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard var tokens = GoogleTokenStore.load() else { throw GoogleSyncError.notSignedIn }
        if !tokens.isExpired && !forceRefresh { return tokens.accessToken }
        guard let refresh = tokens.refreshToken else {
            GoogleTokenStore.clear()
            throw GoogleSyncError.notSignedIn
        }
        let data: Data
        do {
            data = try await tokenRequest([
                ("client_id", GoogleCalendarAPI.clientID(defaults: d)),
                ("refresh_token", refresh), ("grant_type", "refresh_token"),
            ])
        } catch GoogleSyncError.http(let code, let body) where body.contains("invalid_grant") || code == 401 {
            // Expired or revoked. Kept, it would make the switch skip sign-in and fail every time.
            GoogleTokenStore.clear()
            throw GoogleSyncError.notSignedIn
        }
        // Switched off while waiting: don't write the sign-in back.
        guard GoogleTokenStore.load() != nil else { throw GoogleSyncError.notSignedIn }
        guard let fresh = GoogleTokens.parse(data, keepingRefresh: refresh) else { throw GoogleSyncError.notSignedIn }
        tokens = GoogleTokens(accessToken: fresh.accessToken, refreshToken: fresh.refreshToken,
                              expiresAt: fresh.expiresAt, email: fresh.email ?? tokens.email)
        GoogleTokenStore.save(tokens)
        return tokens.accessToken
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if canImport(UIKit)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
            #else
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }

    // MARK: Calendar API

    private func api(_ method: String, _ path: String, json: [String: Any]? = nil,
                     okCodes: Set<Int> = [], timeout: TimeInterval = 30,
                     retried: Bool = false) async throws -> (Int, Data) {
        let token = try await accessToken(forceRefresh: retried)
        var req = URLRequest(url: URL(string: GoogleCalendarAPI.calendarBase + path)!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, resp) = try await http.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && !retried {
            return try await api(method, path, json: json, okCodes: okCodes, timeout: timeout, retried: true)
        }
        guard (200..<300).contains(code) || okCodes.contains(code) else {
            throw GoogleSyncError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return (code, data)
    }

    /// The NOOP Training calendar's id, made in the signed-in account if it isn't there yet.
    private func ensureCalendar() async throws -> String {
        if let id = d.string(forKey: Self.calendarIdKey), !id.isEmpty {
            let (code, data) = try await api("GET", "/calendars/\(Self.pathEscape(id))", okCodes: [403, 404, 410])
            if code < 300 { return id }
            let body = String(data: data, encoding: .utf8) ?? ""
            guard GoogleCalendarAPI.calendarIsGone(code: code, body: body) else { throw GoogleSyncError.http(code, body) }
            d.removeObject(forKey: Self.pushedKey)
        }
        let (_, data) = try await api("POST", "/calendars", json: [
            "summary": GoogleCalendarAPI.calendarName,
            "description": "Workouts planned with NOOP Coach. Kept in sync by the NOOP app.",
            "timeZone": TimeZone.current.identifier,
        ])
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String else { throw GoogleSyncError.http(0, "no calendar id") }
        d.set(id, forKey: Self.calendarIdKey)
        d.removeObject(forKey: Self.pushedKey)
        return id
    }

    private var pushed: [String: String] {
        get {
            let raw = d.string(forKey: Self.pushedKey) ?? ""
            return (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:]
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { d.set(String(data: data, encoding: .utf8), forKey: Self.pushedKey) }
        }
    }

    /// Whether this session is in Google Calendar as it stands now (written and unchanged since).
    func isInGoogle(_ s: PlannedWorkout) -> Bool {
        enabled && pushed[GoogleCalendarAPI.eventID(for: s.id)] == GoogleCalendarAPI.fingerprint(s)
    }

    /// Bring the NOOP Training calendar in line with the plan: sessions from 14 days ago onward are
    /// written when new or changed, and events whose session was deleted are removed.
    func syncNow(_ plan: WorkoutPlanStore = .shared) async {
        guard enabled else { return }
        if busy { syncAgain = true; return }
        busy = true
        defer { busy = false }
        repeat {
            syncAgain = false
            await syncOnce(plan)
        } while syncAgain && enabled
    }

    private func syncOnce(_ plan: WorkoutPlanStore) async {
        do {
            let calId = Self.pathEscape(try await ensureCalendar())
            let today = Repository.dayString(Date())
            let tz = TimeZone.current.identifier
            var sent = pushed
            let wanted = plan.sessions.filter {
                $0.day >= today || WorkoutPlanStore.daysBetween($0.day, today) <= 14
            }
            let wantedIds = Set(wanted.map { GoogleCalendarAPI.eventID(for: $0.id) })
            var written = 0, removed = 0
            for s in wanted {
                guard enabled else { return }
                let eid = GoogleCalendarAPI.eventID(for: s.id)
                let fp = GoogleCalendarAPI.fingerprint(s)
                if sent[eid] == fp { continue }
                let body = GoogleCalendarAPI.eventBody(s, timeZone: tz)
                let (code, _) = try await api("PUT", "/calendars/\(calId)/events/\(eid)", json: body, okCodes: [404])
                if code == 404 {
                    _ = try await api("POST", "/calendars/\(calId)/events", json: body)
                }
                // Noted one by one: if a later one fails, this one is still known to be in Google, so
                // deleting it from the plan removes it there too.
                sent[eid] = fp
                pushed = sent
                written += 1
            }
            // Only sessions this phone wrote and that are now gone from the plan entirely are deleted;
            // an old session that merely aged out of the 14-day window stays in Google.
            let planIds = Set(plan.sessions.map { GoogleCalendarAPI.eventID(for: $0.id) })
            for eid in Array(sent.keys) where !wantedIds.contains(eid) {
                if planIds.contains(eid) { continue }
                guard enabled else { return }
                _ = try await api("DELETE", "/calendars/\(calId)/events/\(eid)", okCodes: [404, 410])
                sent.removeValue(forKey: eid)
                pushed = sent
                removed += 1
            }
            lastSynced = Date()
            if written + removed > 0 {
                var parts: [String] = []
                if written > 0 { parts.append("sent \(written) session\(written == 1 ? "" : "s")") }
                if removed > 0 { parts.append("removed \(removed)") }
                lastMessage = "Google Calendar: " + parts.joined(separator: ", ") + "."
            }
        } catch GoogleSyncError.notSignedIn {
            guard enabled else { return }
            lastMessage = "Google sign-in expired. Turn the switch on again to sign back in."
            setOff()
        } catch {
            guard enabled else { return }
            lastMessage = error.localizedDescription
        }
    }

    /// The Coach's view of the next 14 days' busy times in the primary Google calendar (times only).
    func busyContext(today: String) async -> String {
        guard enabled, let start = NoopDayParse.date(today) else { return "" }
        let end = start.addingTimeInterval(14 * 86_400)
        let iso = ISO8601DateFormatter()
        do {
            let (_, data) = try await api("POST", "/freeBusy", json: [
                "timeMin": iso.string(from: start), "timeMax": iso.string(from: end),
                "timeZone": TimeZone.current.identifier, "items": [["id": "primary"]],
            ], timeout: 8)
            let byDay = GoogleCalendarAPI.busyByDay(data, timeZone: .current)
            guard !byDay.isEmpty else { return "CALENDAR (Google): no busy times in the next 14 days." }
            let lines = byDay.keys.sorted().map { "  \($0): busy \(byDay[$0]!.joined(separator: ", "))" }
            return (["CALENDAR (Google), busy times only (next 14 days):"] + lines).joined(separator: "\n")
        } catch {
            return ""
        }
    }

    static func pathEscape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

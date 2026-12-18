import XCTest
@testable import Strand

/// 12.2.6: the pure parts of Google Calendar live sync (no network, no sign-in).
final class GoogleCalendarSyncTests: XCTestCase {

    func testRedirectSchemeFromClientID() {
        let id = "1234-abcd.apps.googleusercontent.com"
        XCTAssertTrue(GoogleCalendarAPI.isValidClientID(id))
        XCTAssertEqual(GoogleCalendarAPI.redirectScheme(clientID: id), "com.googleusercontent.apps.1234-abcd")
        XCTAssertEqual(GoogleCalendarAPI.redirectURI(clientID: id), "com.googleusercontent.apps.1234-abcd:/oauth2redirect")
        XCTAssertNil(GoogleCalendarAPI.redirectScheme(clientID: ""))
        XCTAssertNil(GoogleCalendarAPI.redirectScheme(clientID: ".apps.googleusercontent.com"))
    }

    func testPKCEChallengeMatchesRFC7636Example() {
        // RFC 7636 appendix B.
        XCTAssertEqual(GoogleCalendarAPI.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = GoogleCalendarAPI.makeVerifier()
        XCTAssertGreaterThanOrEqual(v.count, 43)
        XCTAssertFalse(v.contains("=") || v.contains("+") || v.contains("/"))
    }

    func testAuthorizeURLCarriesScopesAndPKCE() throws {
        let url = try XCTUnwrap(GoogleCalendarAPI.authorizeURL(clientID: "c.apps.googleusercontent.com",
                                                                redirectURI: "com.googleusercontent.apps.c:/oauth2redirect",
                                                                state: "s1", challenge: "ch"))
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(q["code_challenge"], "ch")
        XCTAssertEqual(q["state"], "s1")
        XCTAssertTrue(q["scope"]?.contains("calendar.app.created") == true)
        XCTAssertTrue(q["scope"]?.contains("calendar.freebusy") == true)
        XCTAssertFalse(q["scope"]?.contains("auth/calendar ") == true, "never the full calendar scope")
    }

    func testEventIDIsStableAndInGoogleAlphabet() {
        let id = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
        let eid = GoogleCalendarAPI.eventID(for: id)
        XCTAssertEqual(eid, "noope621e1f8c36c495a93fc0c247a3e6e5f")
        XCTAssertEqual(eid, GoogleCalendarAPI.eventID(for: id))
        let allowed = Set("abcdefghijklmnopqrstuv0123456789")
        XCTAssertTrue(eid.allSatisfy { allowed.contains($0) })
    }

    func testEventBodyTimesAndMidnightRollover() {
        let s = PlannedWorkout(day: "2026-12-31", title: "Late run", minutes: 90, detail: "easy",
                               startMinute: 23 * 60, fromCoach: true)
        let body = GoogleCalendarAPI.eventBody(s, timeZone: "America/Edmonton")
        XCTAssertEqual((body["start"] as? [String: String])?["dateTime"], "2026-12-31T23:00:00")
        XCTAssertEqual((body["end"] as? [String: String])?["dateTime"], "2027-01-01T00:30:00")
        XCTAssertEqual((body["end"] as? [String: String])?["timeZone"], "America/Edmonton")
        XCTAssertEqual(body["summary"] as? String, "Late run")
        XCTAssertEqual(body["description"] as? String, "easy\n\nPlanned with NOOP Coach")
        var done = s
        done.done = true
        XCTAssertEqual(GoogleCalendarAPI.eventBody(done, timeZone: "UTC")["summary"] as? String, "✓ Late run")
        XCTAssertNotEqual(GoogleCalendarAPI.fingerprint(s), GoogleCalendarAPI.fingerprint(done))
    }

    func testErrorMessageIsReadable() {
        XCTAssertEqual(GoogleCalendarAPI.errorMessage(#"{"error":{"code":403,"message":"Calendar API is off"}}"#), "Calendar API is off")
        XCTAssertEqual(GoogleCalendarAPI.errorMessage(#"{"error":"invalid_grant","error_description":"Token expired"}"#), "Token expired")
        XCTAssertEqual(GoogleCalendarAPI.errorMessage("oops"), "oops")
    }

    func testOnlyAMissingCalendarIsReplaced() {
        XCTAssertTrue(GoogleCalendarAPI.calendarIsGone(code: 404, body: ""))
        XCTAssertTrue(GoogleCalendarAPI.calendarIsGone(code: 403, body: #"{"reason":"forbidden"}"#))
        XCTAssertFalse(GoogleCalendarAPI.calendarIsGone(code: 403, body: #"{"reason":"rateLimitExceeded"}"#))
        XCTAssertFalse(GoogleCalendarAPI.calendarIsGone(code: 403, body: #"{"reason":"accessNotConfigured"}"#))
        XCTAssertFalse(GoogleCalendarAPI.calendarIsGone(code: 500, body: ""))
    }

    func testEmailFromIDToken() {
        let payload = GoogleCalendarAPI.base64URL(Data(#"{"email":"a@b.com","sub":"1"}"#.utf8))
        XCTAssertEqual(GoogleCalendarAPI.emailFromIDToken("h.\(payload).sig"), "a@b.com")
        XCTAssertNil(GoogleCalendarAPI.emailFromIDToken("garbage"))
    }

    func testTokenParseKeepsOldRefreshToken() {
        let t = GoogleTokens.parse(Data(#"{"access_token":"A","expires_in":3599}"#.utf8),
                                   now: Date(timeIntervalSince1970: 0), keepingRefresh: "R")
        XCTAssertEqual(t?.accessToken, "A")
        XCTAssertEqual(t?.refreshToken, "R")
        XCTAssertEqual(t?.expiresAt, Date(timeIntervalSince1970: 3599))
    }

    func testFreeBusyGroupsByLocalDayAndSplitsMidnight() {
        // A fixed offset, not a named zone: the runner's time-zone rules change under a named one.
        let tz = TimeZone(secondsFromGMT: -7 * 3600)!
        let json = #"""
        {"calendars":{"primary":{"busy":[
          {"start":"2026-12-18T16:00:00Z","end":"2026-12-18T17:30:00Z"},
          {"start":"2026-12-19T06:00:00Z","end":"2026-12-19T08:00:00Z"}
        ]}}}
        """#
        let out = GoogleCalendarAPI.busyByDay(Data(json.utf8), timeZone: tz)
        XCTAssertEqual(out["2026-12-18"], ["09:00–10:30", "23:00–24:00"])
        XCTAssertEqual(out["2026-12-19"], ["00:00–01:00"])
    }

    @MainActor
    func testAppleHealthBlockSummarisesAndSkipsEmptyMetrics() {
        let block = AICoachEngine.appleHealthBlock([
            "steps": [("2026-12-17", 9000), ("2026-12-16", 7000)],
            "weight": [],
        ])
        XCTAssertTrue(block.contains("Steps: average 8000 over 2 days, latest 9000 (2026-12-17)"), block)
        XCTAssertFalse(block.contains("Weight"))
        XCTAssertEqual(AICoachEngine.appleHealthBlock([:]), "")
    }
}

import XCTest
@testable import Strand

/// The What's New sheet appears only when `AppChangelog.currentVersion` moves. 12.2.3 to 12.2.5 shipped
/// without moving it, so nobody saw a sheet for them. These fail the build if that happens again.
final class AppChangelogTests: XCTestCase {
    func testChangelogMatchesTheShippedVersion() {
        let bundle = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        XCTAssertEqual(AppChangelog.currentVersion, bundle, "Add a What's New entry for this version.")
    }

    func testReleaseNotesShowBoldNotAsterisks() {
        for item in AppChangelog.releases.prefix(5).flatMap(\.items) {
            XCTAssertFalse(String(WhatsNewView.styled(item).characters).contains("**"), item)
        }
    }

    func testNewestReleaseIsTheCurrentVersion() {
        XCTAssertEqual(AppChangelog.releases.first?.version, AppChangelog.currentVersion)
        XCTAssertEqual(AppChangelog.releases.first?.items.isEmpty, false)
    }
}

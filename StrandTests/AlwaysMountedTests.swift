#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Strand

/// The Today cards that load themselves start out empty. Their `.task` has to run anyway.
@MainActor
final class AlwaysMountedTests: XCTestCase {

    func testTaskRunsWhileTheContentIsEmpty() async throws {
        let ran = expectation(description: "task ran")
        let host = NSHostingView(rootView: VStack {
            AlwaysMounted { if false { Text(verbatim: "card") } }
                .task { ran.fulfill() }
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await fulfillment(of: [ran], timeout: 5)
    }

    /// Records what a bare `Group` does, for the audit. Not an assertion: it is the system's behaviour.
    func testReportEmptyGroupBehaviour() async throws {
        var groupRan = false
        let host = NSHostingView(rootView: VStack {
            Group { if false { Text(verbatim: "card") } }
                .task { groupRan = true }
        })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        print("AUDIT empty Group .task ran = \(groupRan)")
    }
}
#endif

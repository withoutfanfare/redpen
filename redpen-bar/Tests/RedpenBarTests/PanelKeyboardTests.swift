import Testing
import SwiftUI
import AppKit
@testable import RedpenBar
import RedpenBarCore

@MainActor
struct PanelKeyboardTests {
    /// Exercise the production key handler and inspect the labels AppKit exposes to assistive technology.
    @Test func navigatingReports() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let a = try fixture.writeReview("a.md", worktree: "/wt", body: "High [routine] — File:1 — Ordinary finding")
        var delivered: [HandoffBatch] = []
        let store = ReviewStore(home: fixture.home, configPath: fixture.config,
            validateCheckout: { _ in nil },
            deliver: { batches, _, _ in delivered += batches; return batches.map { _ in .copied } })
        await store.refresh()

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: MenuContentView().environmentObject(store))
        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await Task.sleep(nanoseconds: 300_000_000)

        func key(_ chars: String, _ code: UInt16) async throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, characters: chars,
                                             charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
                window.sendEvent(event)
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        try await key("\u{F701}", 125)
        try await key("\r", 36)
        #expect(delivered.count == 1)
        #expect(store.waitingCount == 1)

        // Same path, now held for inspection and with a Low finding above the dropped list.
        let body = """
        ---
        repo: /repo
        worktree: /wt
        branch: feat
        verification: completed
        waiting_reason: disputed_high
        ---
        Low [routine] — File:1 — Ordinary finding

        ## Dropped by verification
        - The guard already covers this case.
        """
        try body.write(to: a, atomically: true, encoding: .utf8)
        await store.refresh()
        try await key("\r", 36)
        #expect(delivered.count == 1)
        let values = nativeText(in: window.contentView!)
        #expect(values.contains("Dropped by verification"))
        #expect(values.contains("The guard already covers this case."))
        let review = try #require(store.reviews.first)
        let row = ReviewRow(review: review, expanded: false, previewing: false, showingDecision: false, keyboardTarget: false,
                            onReviewDecision: {}, onTapRow: {}, onTogglePreview: {})
        #expect(row.accessibilitySummary.contains("Check a disputed high-severity finding"))
    }

    @Test func idlePanelShowsRecoveryOrHealthyCopy() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        for status in ["setup_incomplete", "ready_idle"] {
            let healthy = status == "ready_idle"
            let json = healthy ? #"{"status":"ready_idle","summary":"Ready","details":[]}"#
                : #"{"status":"setup_incomplete","summary":"Setup incomplete","details":["Automatic review watcher is not loaded; run redpen install."]}"#
            let store = ReviewStore(home: fixture.home, configPath: fixture.config,
                runCommand: { _ in RedpenCommandResult(succeeded: true, detail: "", output: json) })
            await store.refreshHealth()
            #expect(store.idleStatusLine == (healthy ? "All caught up" : "Review watcher isn’t running"))
            #expect((store.healthAttention?.lines.contains { $0.contains("run redpen install") } ?? false) == !healthy)
        }
    }

    private func nativeText(in view: NSView) -> [String] {
        [view.accessibilityValue() as? String].compactMap { $0 } + view.subviews.flatMap(nativeText(in:))
    }
}

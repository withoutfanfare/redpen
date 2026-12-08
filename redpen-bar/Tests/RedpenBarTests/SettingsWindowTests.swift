import Testing
import AppKit
import RedpenBarCore
@testable import RedpenBar

@MainActor
struct SettingsWindowTests {
    @Test func settingsWindowOpensWithARealSize() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        _ = NSApplication.shared
        let store = ReviewStore(home: fixture.home, configPath: fixture.config, runCommand: { _ in
            RedpenCommandResult(succeeded: true, detail: "", output: "")
        })
        SettingsWindowController.shared.show(reviewStore: store)
        let size = SettingsWindowController.shared.window?.contentLayoutRect.size ?? .zero
        SettingsWindowController.shared.window?.close()
        #expect(size.width >= 400)
        #expect(size.height >= 300)
    }
}

import Testing
import Foundation
import RedpenBarCore
@testable import RedpenBar

/// Trigger changes go through the CLI's transaction; the store must show what
/// config.sh says afterwards, never the optimistic value, and must surface a
/// failure. Serialised because SettingsStore guards trigger changes with a
/// process-wide in-flight flag.
@Suite(.serialized)
@MainActor
struct SettingsStoreTests {
    @Test func simultaneousReviewLimitPersistsAndInvalidValuesUseTheDefault() throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: fixture.config)
        #expect(store.settings.maxWorkers == 1)
        store.setMaxWorkers(4)
        #expect(ReviewSettings.read(configPath: fixture.config, home: fixture.home).maxWorkers == 4)
        store.setMaxWorkers(5)
        #expect(store.settings.maxWorkers == 4)
        for invalid in ["0", "5", "04", "many"] {
            try "REVIEW_MAX_WORKERS=\(invalid)".write(to: fixture.config, atomically: true, encoding: .utf8)
            #expect(ReviewSettings.read(configPath: fixture.config, home: fixture.home).maxWorkers == 1)
        }
    }

    @Test func failedTriggerChangeRestoresSettingAndPublishesError() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let gate = RunnerGate()
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: fixture.config,
                                  runCommand: { await gate.wait($0) })
        #expect(store.settings.trigger == "stop")

        store.setTrigger("session-end")
        // Returned immediately: the change is in flight, the picker is disabled.
        #expect(store.isUpdatingTrigger)
        #expect(await waitUntil { gate.isWaiting })
        #expect(gate.calls == [["trigger", "session-end"]])
        let original = fixture.configText()
        store.setUseCodex(true)
        #expect(fixture.configText() == original)
        #expect(!store.settings.useCodex)

        gate.resume(RedpenCommandResult(succeeded: false, detail: "redpen exited with status 1",
                                        output: "redpen: trigger not changed — failed while registering the SessionEnd hook; hook configuration restored\n"))
        #expect(await waitUntil { !store.isUpdatingTrigger })
        // The CLI rolled back, so config.sh still says stop and the UI follows it.
        #expect(store.settings.trigger == "stop")
        #expect(store.triggerError?.contains("Couldn't change the trigger") == true)
        #expect(store.triggerError?.contains("trigger not changed") == true)
    }

    @Test func successfulTriggerChangeReloadsPersistedValueAndClearsError() async throws {
        let fixture = try StoreFixture()
        defer { fixture.remove() }
        let config = fixture.config
        // Stand-in for the CLI: it persists the new trigger, as redpen trigger does.
        let store = SettingsStore(reviewStore: nil, home: fixture.home, configPath: config,
                                  runCommand: { arguments in
            if arguments == ["trigger", "session-end"] {
                let text = (try? String(contentsOf: config, encoding: .utf8)) ?? ""
                try? text.replacingOccurrences(of: "REVIEW_TRIGGER=\"stop\"", with: "REVIEW_TRIGGER=\"session-end\"")
                    .write(to: config, atomically: true, encoding: .utf8)
                return RedpenCommandResult(succeeded: true, detail: "redpen exited with status 0",
                                           output: "redpen: trigger set to session-end (hook registered under SessionEnd)\n")
            }
            return RedpenCommandResult(succeeded: false, detail: "unexpected", output: "")
        })
        store.setTrigger("session-end")
        #expect(await waitUntil { !store.isUpdatingTrigger })
        #expect(store.settings.trigger == "session-end")
        #expect(store.triggerError == nil)
        #expect(fixture.configText().contains("REVIEW_TRIGGER=\"session-end\""))
    }
}

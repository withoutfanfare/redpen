import Testing
import Foundation
@testable import RedpenBarCore

struct CaptureDiagnosticsTests {
    @Test func groupsRepeatsNewestFirstAndNamesTheProject() {
        let log = """
        [2026-09-27 11:38:31] [/Users/d/code/example-app] review diff exceeds the cap; reduce the change
        [2026-09-27 11:40:02] cannot find merge-base for develop
        [2026-09-27 11:44:35] [/Users/d/code/example-app] review diff exceeds the cap; reduce the change

        """
        let entries = CaptureDiagnostics.parse(log)
        #expect(entries.count == 2)
        #expect(entries[0].project == "example-app")
        #expect(entries[0].count == 2)
        #expect(entries[0].title == "Review diff exceeds the cap")
        #expect(entries[0].advice == "Reduce the change")
        #expect(entries[1].project == nil)
        #expect(entries[1].title == "Cannot find merge-base for develop")
        #expect(entries[1].advice == nil)
        let components = Calendar.current.dateComponents([.hour, .minute], from: entries[0].date!)
        #expect(components.hour == 11 && components.minute == 44)
    }

    @Test func keepsUnrecognisedLinesReadable() {
        let entries = CaptureDiagnostics.parse("something odd\n")
        #expect(entries.count == 1)
        #expect(entries[0].title == "Something odd")
        #expect(entries[0].date == nil)
    }
}

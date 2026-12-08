import Foundation
import ServiceManagement

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if on && SMAppService.mainApp.status == .requiresApproval {
                return "Allow RedPen in System Settings → General → Login Items."
            }
            return isEnabled == on ? nil : "Launch at login did not change. Check Login Items in System Settings."
        } catch {
            return "Couldn’t change launch at login: \(error.localizedDescription)"
        }
    }
}

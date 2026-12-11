import AppKit
@preconcurrency import UserNotifications

/// 系統通知。點通知會打開 App 並切換到那個角色。
/// `swift run` 沒有 bundle id（UNUserNotificationCenter 會當掉），改用 osascript，點了不會跳轉。
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private var canUseUserNotifications: Bool { Bundle.main.bundleIdentifier != nil }

    func setUp() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func post(title: String, body: String, roleID: UUID) {
        guard canUseUserNotifications else {
            Self.osascript(title: title, body: body)
            return
        }
        let center = UNUserNotificationCenter.current()
        let identifier = Self.identifier(for: roleID)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["roleID": roleID.uuidString]
            // 同一個角色只留最新的一則
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    func remove(roleID: UUID) {
        guard canUseUserNotifications else { return }
        let id = Self.identifier(for: roleID)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    private static func identifier(for roleID: UUID) -> String { "role-\(roleID.uuidString)" }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let roleString = response.notification.request.content.userInfo["roleID"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let roleString, let id = UUID(uuidString: roleString),
                   RoleStore.shared.role(id) != nil {
                    RoleStore.shared.selectedID = id
                }
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // 只有不在看那個角色時才會發通知，所以 App 在前景時也照樣顯示
        completionHandler([.banner, .sound])
    }

    private static func osascript(title: String, body: String) {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "display notification \"\(escape(body))\" with title \"\(escape(title))\""]
        try? process.run()
    }
}

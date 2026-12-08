import AppKit
import UserNotifications

/// Posts notifications for work Echo finishes in the background: an agent's answer, or a
/// prompt it improved. Clicking one opens the Agents window.
@MainActor
final class AssistantNotifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = AssistantNotifier()

  private let center = UNUserNotificationCenter.current()
  private nonisolated static let agentTaskKey = "agentTaskID"

  /// Makes Echo the one to show its notifications while it is running, and to hear about
  /// clicks on them. Call once at launch.
  func start() {
    center.delegate = self
  }

  /// Asks for permission to notify. macOS only shows its prompt the first time.
  func requestPermission() {
    center.requestAuthorization(options: [.alert, .sound]) { _, error in
      if let error {
        log("Notification permission: \(error)", category: "AssistantNotifier", level: .warning)
      }
    }
  }

  /// Posts a notification if the user allows them; does nothing otherwise.
  func post(title: String, body: String, identifier: String, agentTaskID: UUID? = nil) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = String(body.prefix(400))
    content.sound = .default
    if let agentTaskID {
      content.userInfo = [Self.agentTaskKey: agentTaskID.uuidString]
    }
    center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
  }

  // MARK: - UNUserNotificationCenterDelegate

  // A menu bar app counts as in the foreground, where notifications stay silent by default.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .sound, .list]
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let taskID = (response.notification.request.content.userInfo[Self.agentTaskKey] as? String)
      .flatMap(UUID.init(uuidString:))
    await MainActor.run {
      AgentsWindowController.shared.show(selecting: taskID)
    }
  }
}

import Foundation
import UserNotifications

/// Tells the user when a task needs a decision or has ended, also while the
/// window is closed.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    /// A bare binary has no notifications (and asking for them crashes).
    private let center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()

    override init() {
        super.init()
        center?.delegate = self
    }

    func ask() { center?.requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    func tell(from old: [String: TaskRecord], to new: [TaskRecord]) {
        for task in new {
            guard let before = old[task.id], let text = Self.line(before.state, task.state) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(task.spec.barrackName): \(text)"
            content.body = task.state.open.first?.title ?? task.spec.title
            content.sound = task.state.phase == .done ? nil : .default
            content.userInfo = ["task": task.id]
            center?.add(UNNotificationRequest(identifier: task.id, content: content, trigger: nil))
        }
    }

    /// nil when nothing happened that is worth an interruption.
    nonisolated static func line(_ old: TaskState, _ new: TaskState) -> String? {
        if new.phase == .waiting, Set(new.open.map(\.id)).subtracting(old.open.map(\.id)).isEmpty == false { return "결정이 필요합니다" }
        guard old.phase != new.phase else { return nil }
        switch new.phase {
        case .done: return "일감이 끝났습니다"
        case .paused: return "일감이 멈췄습니다"
        default: return nil
        }
    }

    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = response.notification.request.content.userInfo["task"] as? String else { return }
        await MainActor.run { onOpen?(id) }
    }

    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}

// Native macOS Notification Center alerts for available and completed updates.
import Foundation
@preconcurrency import UserNotifications

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
	static let shared = Notifier()
	private var onOpenAbout: (() -> Void)?

	private var isBundledApp: Bool {
		Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
	}

	func configure(onOpenAbout: @escaping () -> Void) {
		self.onOpenAbout = onOpenAbout
		guard isBundledApp else { return }
		let center = UNUserNotificationCenter.current()
		center.delegate = self
		center.requestAuthorization(options: [.alert]) { _, _ in }
	}

	func notifyUpdateAvailable(version: String) {
		post(
			id: "serve-mode.update-available.\(version)",
			title: "Serve Mode v\(version) available",
			body: "Click to review and install without stopping running LLM servers."
		)
	}

	func notifyUpdated(from previous: String, to current: String) {
		post(
			id: "serve-mode.updated.\(current)",
			title: "Serve Mode updated to v\(current)",
			body: "Updated from v\(previous). Running LLM servers were not interrupted."
		)
	}

	private func post(id: String, title: String, body: String) {
		guard isBundledApp else { return }
		let center = UNUserNotificationCenter.current()
		center.getNotificationSettings { settings in
			let deliver: @Sendable () -> Void = {
				let content = UNMutableNotificationContent()
				content.title = title
				content.body = body
				let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
				UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
			}
			switch settings.authorizationStatus {
			case .authorized, .provisional:
				deliver()
			case .notDetermined:
				UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
					if granted { deliver() }
				}
			default:
				break
			}
		}
	}

	nonisolated func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		willPresent notification: UNNotification,
		withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
	) {
		completionHandler([.banner, .list])
	}

	nonisolated func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		didReceive response: UNNotificationResponse,
		withCompletionHandler completionHandler: @escaping () -> Void
	) {
		Task { @MainActor in
			Notifier.shared.onOpenAbout?()
		}
		completionHandler()
	}
}

// ServeMode: menu-bar front end for the serve-mode script (~/.local/bin/serve-mode).
// The script does all the work; this app shows `serve-mode status --json` and runs its commands.
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
	let controller = Controller()
	var view: StatusPanel?
	var timer: Timer?
	var updateTimer: Timer?

	func applicationDidFinishLaunching(_ notification: Notification) {
		view = StatusPanel(controller: controller)
		Notifier.shared.configure { [weak self] in self?.controller.openAbout() }
		controller.notifyIfJustUpdated()
		controller.refresh()
		controller.restoreOnBoot()
		// Visibility-aware background poll: light RAM/port poll when hidden, full catalog when a window is open.
		let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.controller.pollTick() }
		}
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer

		// Quietly check GitHub Releases shortly after launch and every 6 hours.
		DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
			self?.controller.checkForUpdates(force: false, allowAutoInstall: true)
			self?.controller.checkEngineUpdates(force: false)
		}
		let uTimer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.controller.checkForUpdates(force: false, allowAutoInstall: true)
				self?.controller.checkEngineUpdates(force: false)
			}
		}
		RunLoop.main.add(uTimer, forMode: .common)
		self.updateTimer = uTimer
	}
}

MainActor.assumeIsolated {
	let app = NSApplication.shared
	let delegate = AppDelegate()
	app.delegate = delegate
	app.setActivationPolicy(.accessory)
	app.run()
}

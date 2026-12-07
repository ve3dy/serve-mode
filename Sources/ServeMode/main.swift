// ServeMode: menu-bar front end for the serve-mode script (~/.local/bin/serve-mode).
// The script does all the work; this app shows `serve-mode status --json` and runs its commands.
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
	let controller = Controller()
	var view: StatusPanel?
	var timer: Timer?

	func applicationDidFinishLaunching(_ notification: Notification) {
		view = StatusPanel(controller: controller)
		controller.refresh()
		controller.restoreOnBoot()
		// Keeps the icon current; opening the panel refreshes too.
		let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.controller.refresh() }
		}
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}
}

MainActor.assumeIsolated {
	let app = NSApplication.shared
	let delegate = AppDelegate()
	app.delegate = delegate
	app.setActivationPolicy(.accessory)
	app.run()
}

// App state and actions, shared by the popover and the Memory & Processes window.
import AppKit

@MainActor
final class Controller {
	private(set) var status: Status?
	private(set) var statusError: String?
	private(set) var busy: String?        // "Cleaning RAM…" while a command runs
	private(set) var lastClean: String?   // "freed 12.3 GiB at 10:36"
	private var refreshing = false
	/// Called on the main thread whenever any state above changes.
	var onChange: () -> Void = {}
	/// Called with "freed N GiB" after a successful Clean RAM / Quit Apps.
	var onCleaned: (String) -> Void = { _ in }

	var mode: ServeModeKind { status?.kind ?? .off }

	func refresh() {
		guard !refreshing else { return }
		refreshing = true
		ServeModeScript.status { status, error in
			self.refreshing = false
			if let status { self.status = status }
			self.statusError = error
			self.onChange()
		}
	}

	/// Restores the previously selected serve mode once per boot in background/tray mode.
	func restoreOnBoot() {
		ServeModeScript.run(["restore"]) { [weak self] _ in
			self?.refresh()
		}
	}

	private func setBusy(_ label: String?) {
		busy = label
		onChange()
	}

	/// Re-checks the jobs (the cached list can be 10 s old), confirms, then starts the mode.
	func serve(_ mode: ServeModeKind, keepAppsShortcut: Bool = false) {
		setBusy("Checking jobs…")
		ServeModeScript.status { fresh, _ in
			if let fresh { self.status = fresh }
			self.setBusy(nil)
			guard let args = Alerts.confirmServe(mode, jobs: (fresh ?? self.status)?.heavy_jobs ?? [], keepAppsShortcut: keepAppsShortcut) else { return }
			self.runCommand(args, busy: "Starting \(mode.shortName)…", failure: "serve-mode \(mode.rawValue) failed")
		}
	}

	func turnOff() {
		runCommand(["off"], busy: "Turning serve mode off…", failure: "serve-mode off failed")
	}

	func stopServers() {
		runCommand(["stop"], busy: "Stopping servers…", failure: "serve-mode stop failed")
	}

	func stopEngine(_ engine: String, done: (() -> Void)? = nil) {
		setBusy("Stopping \(engine)…")
		ServeModeScript.run(["stop-engine", engine]) { result in
			self.setBusy(nil)
			if result.status != 0 { Alerts.showFailure("Stop \(engine) failed", result) }
			self.refresh()
			done?()
		}
	}

	func cleanRAM(done: ((String?) -> Void)? = nil) {
		setBusy("Cleaning RAM…")
		ServeModeScript.clean { result, freed in
			self.busy = nil
			if let freed {
				let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
				self.lastClean = "\(freed) at \(time)"
				self.onCleaned(freed)
			} else {
				Alerts.showFailure("Clean RAM failed", result)
			}
			self.onChange()
			self.refresh()
			done?(freed)
		}
	}

	func quitNonEssentialApps(done: ((String?) -> Void)? = nil) {
		guard Alerts.confirmQuitAllApps() else { done?(nil); return }
		setBusy("Quitting apps…")
		ServeModeScript.quitApps { result, freed in
			self.busy = nil
			if let freed {
				self.onCleaned(freed)
			} else {
				Alerts.showFailure("Quit Apps failed", result)
			}
			self.onChange()
			self.refresh()
			done?(freed)
		}
	}

	func quitApp(_ bundleID: String, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["quit-app", bundleID]
		if force { args.append("--force") }
		ServeModeScript.run(args) { result in
			if result.status != 0 { Alerts.showFailure("Quit app failed", result) }
			self.refresh()
			done?(result.status == 0)
		}
	}

	func killPID(_ pid: Int, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["kill-pid", String(pid)]
		if force { args.append("--force") }
		ServeModeScript.run(args) { result in
			if result.status != 0 { Alerts.showFailure("Stop process failed", result) }
			self.refresh()
			done?(result.status == 0)
		}
	}

	/// Sets `iogpu.wired_limit_mb` (nil = reset to macOS Auto / 0).
	func setMetalLimit(gib: Int?, done: ((Bool) -> Void)? = nil) {
		let arg = gib.map(String.init) ?? "auto"
		ServeModeScript.run(["metal-limit", arg]) { result in
			if result.status != 0 {
				Alerts.showFailure("Set Metal memory limit failed", result)
			}
			self.refresh()
			done?(result.status == 0)
		}
	}

	func openProcessManager() {
		ProcessManagerWindow.shared.show(controller: self)
	}

	func openLog() {
		LogWindow.shared.show()
	}

	private func runCommand(_ args: [String], busy label: String, failure: String) {
		setBusy(label)
		ServeModeScript.run(args) { result in
			self.setBusy(nil)
			if result.status != 0 { Alerts.showFailure(failure, result) }
			self.refresh()
		}
	}
}

// App state and actions, shared by whatever view shows them (currently MenuView).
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
	/// Called with "freed N GiB" after a successful Clean RAM.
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
	func serve(_ mode: ServeModeKind) {
		setBusy("Checking jobs…")
		ServeModeScript.status { fresh, _ in
			if let fresh { self.status = fresh }
			self.setBusy(nil)
			guard let args = Alerts.confirmServe(mode, jobs: (fresh ?? self.status)?.heavy_jobs ?? []) else { return }
			self.runCommand(args, busy: "Starting serve-mode \(mode.rawValue)…", failure: "serve-mode \(mode.rawValue) failed")
		}
	}

	func turnOff() {
		runCommand(["off"], busy: "Turning serve mode off…", failure: "serve-mode off failed")
	}

	func stopServers() {
		runCommand(["stop"], busy: "Stopping servers…", failure: "serve-mode stop failed")
	}

	func cleanRAM() {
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
		}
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

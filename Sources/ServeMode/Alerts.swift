// The confirmation and error dialogs. Independent of the menu so another view layer can reuse them.
import AppKit

@MainActor
enum Alerts {
	static let skipQuitWarningKey = "SkipQuitAppsWarning"

	/// Asks to stop `jobs` (when any) and to quit all other apps (unless suppressed).
	/// Returns the serve-mode arguments to run, or nil when the user cancelled.
	static func confirmServe(_ mode: ServeModeKind, jobs: [HeavyJob]) -> [String]? {
		NSApp.activate(ignoringOtherApps: true)
		var args = [mode.rawValue]
		if !jobs.isEmpty {
			let alert = NSAlert()
			alert.alertStyle = .warning
			alert.messageText = "Jobs are using RAM the server needs"
			alert.informativeText = "A server next to jobs like these ran this Mac out of memory. Stopping them ends them; their commands are saved in ~/.local/state/serve-mode for resuming.\n\n"
				+ jobs.map { "pid \($0.pid) · \(formatGiB($0.gib)) · \($0.command)" }.joined(separator: "\n")
			alert.addButton(withTitle: "Stop jobs and serve")
			alert.addButton(withTitle: "Cancel")
			guard alert.runModal() == .alertFirstButtonReturn else { return nil }
			args.append("--stop-jobs")
		}
		if !UserDefaults.standard.bool(forKey: skipQuitWarningKey) {
			let alert = NSAlert()
			alert.alertStyle = .warning
			alert.messageText = "Serve \(mode.displayName): quit all other apps?"
			alert.informativeText = "Every app except Finder, BetterDisplay, Cua Driver, Orca, Ghostty and Serve Mode is asked to quit. Apps still open after 30 seconds are force-quit, and unsaved work in them is lost.\n\nReopen Apps in Serve Mode brings them back."
			alert.addButton(withTitle: "Serve \(mode.displayName)")
			alert.addButton(withTitle: "Cancel")
			alert.showsSuppressionButton = true
			alert.suppressionButton?.title = "Don't ask again"
			guard alert.runModal() == .alertFirstButtonReturn else { return nil }
			if alert.suppressionButton?.state == .on {
				UserDefaults.standard.set(true, forKey: skipQuitWarningKey)
			}
		}
		return args
	}

	static func showFailure(_ title: String, _ result: ServeModeScript.Result) {
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = title
		alert.informativeText = result.failureText
		NSApp.activate(ignoringOtherApps: true)
		alert.runModal()
	}
}

// Confirmation and error dialogs shared across ServeMode views.
import AppKit

@MainActor
enum Alerts {
	/// Asks whether to stop competing heavy jobs (>= 4 GiB) before launching servers.
	static func confirmHeavyJobs(_ jobs: [HeavyJob], targetLabel: String) -> Bool {
		NSApp.activate(ignoringOtherApps: true)
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = "Heavy jobs are using RAM \(targetLabel) needs"
		alert.informativeText = "Running LLM servers next to large jobs can run this Mac out of memory. Stopping them saves their commands in ~/.local/state/serve-mode for resuming.\n\n"
			+ jobs.map { "pid \($0.pid) · \(formatGiB($0.gib)) · \($0.command)" }.joined(separator: "\n")
		alert.addButton(withTitle: "Stop Jobs & Continue")
		alert.addButton(withTitle: "Cancel")
		return alert.runModal() == .alertFirstButtonReturn
	}

	static func confirmQuitAllApps() -> Bool {
		NSApp.activate(ignoringOtherApps: true)
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = "Quit all non-essential apps?"
		alert.informativeText = "Quits open GUI apps (keeping Finder, BetterDisplay, Cua Driver, Orca, Ghostty, OpenBot, Tinycast, Vorssaint, TailRemote, Serve Mode and running LLM servers) and purges file cache. Apps still open after 30 s are force-quit.\n\nReopen Apps brings them back."
		alert.addButton(withTitle: "Quit Apps")
		alert.addButton(withTitle: "Cancel")
		return alert.runModal() == .alertFirstButtonReturn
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

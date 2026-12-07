// The confirmation and error dialogs. Independent of the menu so another view layer can reuse them.
import AppKit

@MainActor
enum Alerts {
	static let skipQuitWarningKey = "SkipQuitAppsWarning"
	static let lightModeDefaultActionKey = "LightModeDefaultAction" // "keep" | "quit"

	/// Asks to stop `jobs` (when any) and whether to keep or quit desktop apps.
	/// Returns the serve-mode arguments to run, or nil when the user cancelled.
	static func confirmServe(_ mode: ServeModeKind, jobs: [HeavyJob], keepAppsShortcut: Bool = false) -> [String]? {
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
		if keepAppsShortcut {
			args.append("--keep-apps")
			return args
		}
		if mode.fitsWithDesktopApps {
			if let saved = UserDefaults.standard.string(forKey: lightModeDefaultActionKey) {
				if saved == "keep" { args.append("--keep-apps") }
				return args
			}
			let alert = NSAlert()
			alert.alertStyle = .informational
			alert.messageText = "Start \(mode.displayName)"
			alert.informativeText = "\(mode.displayName) fits comfortably alongside desktop apps on 256 GB (purges file cache only), or you can quit other apps for maximum RAM headroom.\n\nTip: ⌥-click any engine to always start while keeping apps open."
			alert.addButton(withTitle: "Keep Apps & Serve")
			alert.addButton(withTitle: "Quit Apps & Serve")
			alert.addButton(withTitle: "Cancel")
			alert.showsSuppressionButton = true
			alert.suppressionButton?.title = "Remember my choice for light modes"
			let response = alert.runModal()
			switch response {
			case .alertFirstButtonReturn:
				args.append("--keep-apps")
				if alert.suppressionButton?.state == .on {
					UserDefaults.standard.set("keep", forKey: lightModeDefaultActionKey)
				}
				return args
			case .alertSecondButtonReturn:
				if alert.suppressionButton?.state == .on {
					UserDefaults.standard.set("quit", forKey: lightModeDefaultActionKey)
				}
				return args
			default:
				return nil
			}
		}
		if !UserDefaults.standard.bool(forKey: skipQuitWarningKey) {
			let alert = NSAlert()
			alert.alertStyle = .warning
			alert.messageText = "Serve \(mode.displayName): quit all other apps?"
			alert.informativeText = "\(mode.displayName) uses ~200 GB of unified memory. Every app except Finder, BetterDisplay, Cua Driver, Orca, Ghostty and Serve Mode is asked to quit (force-quit after 30 s).\n\nReopen Apps in Serve Mode brings them back."
			alert.addButton(withTitle: "Quit Apps & Serve")
			alert.addButton(withTitle: "Keep Apps Anyway")
			alert.addButton(withTitle: "Cancel")
			alert.showsSuppressionButton = true
			alert.suppressionButton?.title = "Don't ask again"
			let response = alert.runModal()
			switch response {
			case .alertFirstButtonReturn:
				if alert.suppressionButton?.state == .on {
					UserDefaults.standard.set(true, forKey: skipQuitWarningKey)
				}
				return args
			case .alertSecondButtonReturn:
				args.append("--keep-apps")
				return args
			default:
				return nil
			}
		}
		return args
	}

	static func confirmQuitAllApps() -> Bool {
		NSApp.activate(ignoringOtherApps: true)
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = "Quit all non-essential apps?"
		alert.informativeText = "Quits open GUI apps (keeping Finder, BetterDisplay, Cua Driver, Orca, Ghostty, Serve Mode and running LLM servers) and purges file cache. Apps still open after 30 s are force-quit.\n\nReopen Apps brings them back."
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

// The view layer: an NSStatusItem with an NSMenu built from Controller's state.
import AppKit

@MainActor
final class MenuView: NSObject, NSMenuDelegate {
	let controller: Controller
	let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
	let menu = NSMenu()

	init(controller: Controller) {
		self.controller = controller
		super.init()
		menu.delegate = self
		menu.autoenablesItems = false
		statusItem.menu = menu
		controller.onChange = { [weak self] in self?.update() }
		controller.onCleaned = { [weak self] freed in self?.flash(freed.replacingOccurrences(of: "freed ", with: "+")) }
		update()
	}

	func menuWillOpen(_ menu: NSMenu) { controller.refresh() }

	func update() {
		updateIcon()
		rebuildMenu()
	}

	/// Shows `text` next to the icon for a few seconds (the menu is closed by the time a command ends).
	func flash(_ text: String) {
		statusItem.button?.title = " " + text
		DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.statusItem.button?.title = "" }
	}

	func updateIcon() {
		guard let button = statusItem.button else { return }
		let mode = controller.mode
		var image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServeMode: \(mode.rawValue)")
		if mode != .off {
			// Coloured (non-template) while a serve mode is on, so it stands out from the menu bar.
			image = image?.withSymbolConfiguration(.init(paletteColors: [.systemGreen]))
			image?.isTemplate = false
		} else {
			image?.isTemplate = true
		}
		button.image = image
		button.toolTip = "ServeMode: \(mode.displayName)"
	}

	private func info(_ title: String, toolTip: String? = nil) -> NSMenuItem {
		let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
		item.isEnabled = false
		item.toolTip = toolTip
		return item
	}

	private func action(_ title: String, _ selector: Selector, enabled: Bool = true) -> NSMenuItem {
		let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
		item.target = self
		item.isEnabled = enabled && controller.busy == nil
		return item
	}

	func rebuildMenu() {
		menu.removeAllItems()
		if let s = controller.status {
			menu.addItem(info("Mode: \(s.kind.displayName)"))
			let models = s.darkbloom_loaded_models.count
			menu.addItem(info(s.darkbloom_running
				? "Darkbloom: running, \(models) model\(models == 1 ? "" : "s") loaded"
				: "Darkbloom: stopped",
				toolTip: s.darkbloom_loaded_models.joined(separator: "\n")))
			menu.addItem(info("MLX-Serve: \(s.mlx_answering ? "answering" : "not answering")"))
			menu.addItem(info("RAM: \(gib(s.mem_used_gib)) used, \(gib(s.mem_free_gib)) free"))
			if !s.heavy_jobs.isEmpty {
				menu.addItem(.separator())
				menu.addItem(info("Jobs using RAM (≥ \(Int(s.heavy_gib)) GiB):"))
				for job in s.heavy_jobs {
					menu.addItem(info("  pid \(job.pid) · \(gib(job.gib)) · \(job.shortCommand)", toolTip: job.command))
				}
			}
		} else {
			menu.addItem(info(controller.statusError == nil ? "Checking status…" : "Status unavailable"))
		}
		if let error = controller.statusError {
			menu.addItem(info("Error: \(error.split(separator: "\n").first ?? "")", toolTip: error))
		}
		if let busy = controller.busy { menu.addItem(info(busy)) }

		menu.addItem(.separator())
		let mode = controller.mode, known = controller.status != nil
		let darkbloom = action("Serve Darkbloom", #selector(serveDarkbloom), enabled: known)
		darkbloom.state = mode == .darkbloom ? .on : .off
		menu.addItem(darkbloom)
		let mlx = action("Serve MLX", #selector(serveMLX), enabled: known)
		mlx.state = mode == .mlx ? .on : .off
		menu.addItem(mlx)
		menu.addItem(action("Serve Mode Off (reopen apps)", #selector(serveOff), enabled: known && mode != .off))

		menu.addItem(.separator())
		menu.addItem(action(controller.lastClean.map { "Clean RAM (last: \($0))" } ?? "Clean RAM", #selector(cleanRAM)))
		menu.addItem(action("Open Log", #selector(openLog)))
		menu.addItem(.separator())
		menu.addItem(NSMenuItem(title: "Quit ServeMode", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
	}

	@objc func serveDarkbloom() { controller.serve(.darkbloom) }
	@objc func serveMLX() { controller.serve(.mlx) }
	@objc func serveOff() { controller.turnOff() }
	@objc func cleanRAM() { controller.cleanRAM() }
	@objc func openLog() { controller.openLog() }
}

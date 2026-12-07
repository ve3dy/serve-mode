// The view layer: a plain template status item that opens a small popover hanging from it, in the
// style of Control Center and menu-bar utilities: server toggles (including Darkbloom + oMLX dual
// co-serve), a segmented memory gauge, and quick actions including the Memory & Processes manager.
import AppKit
import SwiftUI

// MARK: Status item + popover

@MainActor
final class StatusPanel: NSObject, NSPopoverDelegate {
	let controller: Controller
	private let model: PanelModel
	private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
	/// An NSPopover anchored to the status item, not a free-floating panel: with "Automatically hide and
	/// show the menu bar" on, macOS keeps the bar shown only for a popover hanging from its status item
	/// (as for its own menus); a separate panel let the bar hide as soon as the pointer moved into it.
	private let popover = NSPopover()
	private var showSignal: DispatchSourceSignal?

	init(controller: Controller) {
		self.controller = controller
		model = PanelModel(controller: controller)
		super.init()
		let hosting = NSHostingController(rootView: PanelView(model: model, perform: { [weak self] action in self?.perform(action) }))
		hosting.sizingOptions = .preferredContentSize   // the popover follows rows appearing/disappearing
		popover.contentViewController = hosting
		popover.behavior = .transient                   // outside click or Escape closes it
		popover.animates = true
		popover.delegate = self
		// No arrow, so it reads as a menu dropping from the icon. Private key: skipped if it ever goes away.
		if popover.responds(to: NSSelectorFromString("setShouldHideAnchor:")) {
			popover.setValue(true, forKey: "shouldHideAnchor")
		}

		statusItem.autosaveName = "ServeModeStatusItem"
		if let button = statusItem.button {
			button.target = self
			button.action = #selector(toggle)
			button.sendAction(on: [.leftMouseDown, .rightMouseDown])
			button.imagePosition = .imageLeading
		}
		controller.onChange = { [weak self] in
			self?.model.changed()
			self?.updateIcon()
		}
		controller.onCleaned = { [weak self] freed in self?.flash("\(freedAmount(freed)) freed") }

		// `pkill -USR1 ServeMode` opens the popover (keyboard launchers, scripts, screenshots).
		signal(SIGUSR1, SIG_IGN)
		let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
		source.setEventHandler { [weak self] in self?.show() }
		source.resume()
		showSignal = source
		updateIcon()
	}

	/// Always a template image, so the menu bar draws it plain (white on a dark bar).
	private func updateIcon() {
		guard let button = statusItem.button else { return }
		let mode = controller.mode
		let serving = mode != .off || (controller.status?.anyServerRunning == true)
		button.image = markIcon(serving: serving)
		if let s = controller.status {
			button.toolTip = "Serve Mode: \(mode.displayName) · \(formatGiB(s.mem_used_gib)) used (\(formatGiB(s.mem_free_gib)) free)"
		}
		button.image?.accessibilityDescription = "Serve Mode: \(mode == .off ? "not optimized" : "optimized for \(mode.displayName)")"
	}

	/// Shows `text` next to the icon for a few seconds (the popover is closed by the time a command ends).
	private func flash(_ text: String) {
		statusItem.button?.title = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.statusItem.button?.title = "" }
	}

	@objc private func toggle() {
		if popover.isShown && popover.contentViewController?.view.window?.isVisible == true {
			popover.performClose(nil)
		} else {
			if popover.isShown { popover.performClose(nil) }
			show()
		}
	}

	private func show() {
		guard let button = statusItem.button else { return }
		controller.refresh()
		// Show before activating so .transient doesn't race with another UIElement app (e.g. MLX-Serve)
		// yielding focus, then lift the popover window to popUpMenu level and make it key.
		popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
		NSRunningApplication.current.activate()
		if let win = popover.contentViewController?.view.window {
			win.level = .popUpMenu
			win.makeKeyAndOrderFront(nil)
		}
		button.highlight(true)
	}

	func popoverDidClose(_ notification: Notification) {
		statusItem.button?.highlight(false)
	}

	private func perform(_ action: PanelAction) {
		popover.performClose(nil)
		let optionHeld = NSEvent.modifierFlags.contains(.option)
		switch action {
		case .serve(let mode): controller.serve(mode, keepAppsShortcut: optionHeld)
		case .stopServers: controller.stopServers()
		case .reopenApps: controller.turnOff()
		case .cleanRAM: controller.cleanRAM()
		case .openProcessManager: controller.openProcessManager()
		case .openLog: controller.openLog()
		case .quit: NSApp.terminate(nil)
		}
	}
}

// MARK: SwiftUI content

enum PanelAction {
	case serve(ServeModeKind), stopServers, reopenApps, cleanRAM, openProcessManager, openLog, quit
}

@MainActor
final class PanelModel: ObservableObject {
	let controller: Controller
	@Published private(set) var revision = 0
	init(controller: Controller) { self.controller = controller }
	func changed() { revision &+= 1 }
}

struct PanelView: View {
	@ObservedObject var model: PanelModel
	let perform: (PanelAction) -> Void

	private var controller: Controller { model.controller }

	var body: some View {
		let status = controller.status
		let mode = controller.mode
		let idle = controller.busy == nil
		VStack(alignment: .leading, spacing: 0) {
			header(mode: mode)
			if let error = controller.statusError {
				Label(error.split(separator: "\n").first.map(String.init) ?? error, systemImage: "exclamationmark.triangle")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.lineLimit(2)
					.padding(.horizontal, 10)
					.padding(.bottom, 6)
					.help(error)
			}

			ServerToggle(title: "Darkbloom + oMLX", icon: AnyView(DualIcon()),
			             detail: dualDetail(status),
			             active: mode == .dual || (status?.isDualActive == true),
			             running: status?.isDualActive == true,
			             enabled: idle && status != nil) { perform(.serve(.dual)) }
				.help("Co-serve Darkbloom (earning) alongside oMLX (local Qwen4) on 256 GB with safe memory guard. ⌥-click to keep apps open.")

			PanelDivider()

			ServerToggle(title: "Darkbloom", icon: AnyView(DarkbloomIcon()),
			             detail: darkbloomDetail(status),
			             active: mode == .darkbloom,
			             running: status?.darkbloom_running == true,
			             enabled: idle && status != nil) { perform(.serve(.darkbloom)) }
				.help(status?.darkbloom_running == true ? status!.darkbloom_loaded_models.joined(separator: "\n") : "Serve Darkbloom solo. ⌥-click to keep apps open.")
			ServerToggle(title: "oMLX", icon: AnyView(AppIcon(bundleID: "app.omlx", fallbackSymbol: "cpu")),
			             detail: omlxDetail(status),
			             active: mode == .omlx,
			             running: status?.omlx_answering == true,
			             enabled: idle && status != nil) { perform(.serve(.omlx)) }
				.help(status?.omlx_answering == true ? (status?.models(for: "omlx") ?? []).joined(separator: "\n") : "Serve oMLX solo (32 GB hot cache). ⌥-click to keep apps open.")
			ServerToggle(title: "Sushi", icon: AnyView(SushiIcon()),
			             detail: genericEngineDetail(answering: status?.sushi_answering, running: status?.sushi_running, status: status, key: "sushi"),
			             active: mode == .sushi,
			             running: status?.sushi_answering == true,
			             enabled: idle && status != nil) { perform(.serve(.sushi)) }
				.help(status?.sushi_answering == true ? (status?.models(for: "sushi") ?? []).joined(separator: "\n") : "Serve DeepSeek-V4.1 Sushi (~200 GB).")
			ServerToggle(title: "TensorFold", icon: AnyView(AppIcon(bundleID: "dev.tensorfold.studio", fallbackSymbol: "cube.transparent")),
			             detail: genericEngineDetail(answering: status?.tensorfold_serving, running: status?.tensorfold_running, status: status, key: "tensorfold", readyLabel: "Ready"),
			             active: mode == .tensorfold,
			             running: status?.tensorfold_serving == true,
			             enabled: idle && status != nil) { perform(.serve(.tensorfold)) }
			ServerToggle(title: "MLX-Serve", icon: AnyView(AppIcon(bundleID: "com.dalcu.mlx-core", fallbackSymbol: "server.rack")),
			             detail: mlxDetail(status),
			             active: mode == .mlx,
			             running: status?.mlx_answering == true,
			             enabled: idle && status != nil) { perform(.serve(.mlx)) }

			PanelDivider()
			if let status {
				RouterStatusRow(status: status)
				MemoryGauge(status: status, onSetMetalLimit: { gib in
					controller.setMetalLimit(gib: gib)
				})
			}
			PanelDivider()

			ActionRow(title: "Memory & Processes…", symbol: "list.bullet.rectangle.portrait",
			          detail: status.map { $0.heavy_jobs.isEmpty ? nil : "\(plural($0.heavy_jobs.count, "heavy"))" } ?? nil,
			          enabled: true) { perform(.openProcessManager) }
				.help("Inspect RAM usage by app, job and server, and selectively quit apps or stop processes.")
			ActionRow(title: "Clean RAM", glyph: AnyView(BroomGlyph()),
			          detail: controller.lastClean.map(cleanedDetail), enabled: idle) { perform(.cleanRAM) }
			if status?.anyServerRunning == true {
				ActionRow(title: "Stop Servers (Free GPU)", symbol: "stop.circle", enabled: idle) { perform(.stopServers) }
					.help("Stops all local LLM servers and purges file cache so ComfyUI or other GPU jobs get full RAM. Auto-swap router will restart them on demand.")
			}
			if (status?.closedAppsCount ?? 0) > 0 {
				let n = status?.closedAppsCount ?? 0
				ActionRow(title: "Reopen Apps (\(n))", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Ends serve mode and reopens the \(plural(n, "app")) it closed. Running servers keep serving.")
			} else if mode != .off {
				ActionRow(title: "Exit Serve Mode", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Clears the active serve mode state. Running servers keep serving.")
			}
			ActionRow(title: "View Log", symbol: "doc.text", enabled: true) { perform(.openLog) }
			PanelDivider()
			ActionRow(title: "Quit Serve Mode", symbol: "power", enabled: true) { perform(.quit) }
		}
		.padding(6)
		.frame(width: 312)
		.fixedSize(horizontal: false, vertical: true)
	}

	private func dualDetail(_ status: Status?) -> String {
		guard let s = status else { return "–" }
		let combinedMem = s.memGiB(for: "darkbloom") + s.memGiB(for: "omlx")
		let memSuffix = combinedMem >= 1 ? " · \(formatGiB(combinedMem))" : ""
		if s.isDualActive {
			return "Both active\(memSuffix)"
		}
		if s.darkbloom_running && s.omlx_running {
			return "Starting oMLX…"
		}
		if s.darkbloom_running {
			return "Darkbloom up · click to add oMLX"
		}
		if s.omlx_answering {
			return "oMLX up · click to add Darkbloom"
		}
		return "Co-serve · Earning + Local Qwen4"
	}

	private func darkbloomDetail(_ status: Status?) -> String {
		guard let s = status else { return "–" }
		guard s.darkbloom_running else { return "Stopped" }
		let mem = s.memGiB(for: "darkbloom")
		let base = plural(s.darkbloom_loaded_models.count, "model") + " loaded"
		return mem >= 1 ? "\(base) · \(formatGiB(mem))" : base
	}

	private func omlxDetail(_ status: Status?) -> String {
		guard let s = status else { return "–" }
		if s.omlx_answering {
			let base = engineDetail("Answering", models: s.models(for: "omlx"))
			let mem = s.memGiB(for: "omlx")
			return mem >= 1 ? "\(base) · \(formatGiB(mem))" : base
		}
		return s.omlx_running ? "Starting" : "Stopped"
	}

	private func mlxDetail(_ status: Status?) -> String {
		guard let s = status else { return "–" }
		guard s.mlx_answering else { return "Stopped" }
		let base = engineDetail("Answering", models: s.models(for: "mlx"))
		let mem = s.memGiB(for: "mlx")
		return mem >= 1 ? "\(base) · \(formatGiB(mem))" : base
	}

	private func genericEngineDetail(answering: Bool?, running: Bool?, status: Status?, key: String, readyLabel: String = "Starting") -> String {
		guard let s = status else { return "–" }
		if answering == true {
			let base = engineDetail("Answering", models: s.models(for: key))
			let mem = s.memGiB(for: key)
			return mem >= 1 ? "\(base) · \(formatGiB(mem))" : base
		}
		return running == true ? readyLabel : "Stopped"
	}

	private func header(mode: ServeModeKind) -> some View {
		HStack(spacing: 8) {
			Text("Serve Mode")
				.font(.system(size: 13, weight: .semibold))
			Spacer(minLength: 8)
			if let busy = controller.busy {
				ProgressView().controlSize(.mini)
				Text(busy)
			} else {
				Text(headerState(mode: mode))
			}
		}
		.font(.system(size: 11))
		.foregroundStyle(.secondary)
		.padding(.horizontal, 10)
		.padding(.top, 6)
		.padding(.bottom, 8)
	}

	/// "Optimized · Dual" only when the mode's server(s) are actually up; a stale mode says so.
	private func headerState(mode: ServeModeKind) -> String {
		guard mode != .off else { return "Not optimized" }
		if mode == .dual {
			guard let s = controller.status else { return "Optimized · Dual" }
			if s.isDualActive { return "Optimized · Dual" }
			if s.darkbloom_running || s.omlx_running || s.omlx_answering { return "Optimized · Dual (partial)" }
			return "Optimized · Dual stopped"
		}
		let up: Bool?
		switch mode {
		case .mlx: up = controller.status?.mlx_answering
		case .darkbloom: up = controller.status?.darkbloom_running
		case .tensorfold: up = controller.status.map { $0.tensorfold_serving || $0.tensorfold_running }
		case .sushi: up = controller.status.map { $0.sushi_answering || $0.sushi_running }
		case .omlx: up = controller.status.map { $0.omlx_answering || $0.omlx_running }
		case .dual, .off: up = nil
		}
		return up == false ? "Optimized · \(mode.shortName) stopped" : "Optimized · \(mode.shortName)"
	}
}

/// A server row: its own app icon, name and state; the active serve mode gets a tinted row and a check.
private struct ServerToggle: View {
	let title: String
	let icon: AnyView
	let detail: String
	let active: Bool
	var running: Bool = false
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			icon.frame(width: 30, height: 30)
			VStack(alignment: .leading, spacing: 1) {
				Text(title).font(.system(size: 13, weight: .medium))
				Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
			}
			Spacer(minLength: 4)
			if active {
				Image(systemName: "checkmark.circle.fill")
					.font(.system(size: 15))
					.foregroundStyle(running ? Color.accentColor : Color.primary)
			} else if running {
				Circle()
					.fill(Color.green)
					.frame(width: 7, height: 7)
					.padding(.trailing, 4)
			}
		}
		.padding(.leading, 5)
		.padding(.trailing, 10)
		.padding(.vertical, 4)
		.background(
			RoundedRectangle(cornerRadius: 8, style: .continuous)
				.fill(Color.primary.opacity(active ? 0.07 : 0))
		)
		.modifier(RowChrome(hovered: $hovered, enabled: enabled, action: action))
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
		.accessibilityHint(active ? "Serving. Click to make sure it is up." : "Starts \(title)")
	}
}

/// Combined badge for Darkbloom + oMLX dual co-serve mode.
private struct DualIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.8
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(
						LinearGradient(
							colors: [Color(red: 0x14 / 255, green: 0x56 / 255, blue: 1), Color(red: 0.25, green: 0.72, blue: 0.62)],
							startPoint: .topLeading,
							endPoint: .bottomTrailing
						)
					)
					.shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
				Image(systemName: "square.stack.3d.up.fill")
					.font(.system(size: side * 0.48, weight: .semibold))
					.foregroundStyle(.white)
			}
			.frame(width: side, height: side)
			.position(x: geo.size.width / 2, y: geo.size.height / 2)
		}
	}
}

/// The icon Finder shows for an installed app, looked up by bundle id so it follows app updates.
private struct AppIcon: View {
	let bundleID: String
	let fallbackSymbol: String
	var body: some View {
		if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
			Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else {
			Image(systemName: fallbackSymbol).font(.system(size: 15))
		}
	}
}

/// Sushi ships as a CLI binary (`sushi` / `sushibar`), so draw a clean macOS squircle tile matching DarkbloomIcon.
private struct SushiIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.8
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(Color(red: 0.11, green: 0.12, blue: 0.15))
					.shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
				// Stylized maki roll: nori ring, rice, salmon core
				Circle()
					.fill(Color.white)
					.frame(width: side * 0.60, height: side * 0.60)
				Circle()
					.fill(Color(red: 0.96, green: 0.42, blue: 0.34))
					.frame(width: side * 0.30, height: side * 0.30)
			}
			.frame(width: side, height: side)
			.position(x: geo.size.width / 2, y: geo.size.height / 2)
		}
	}
}

/// Darkbloom ships no app icon, so this draws its mark (darkbloom.dev/favicon.svg, brand blue #1456FF)
/// on a white tile sized like a macOS app icon's visible squircle.
private struct DarkbloomIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.8
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(Color.white)
					.shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
				DarkbloomMark()
					.fill(Color(red: 0x14 / 255, green: 0x56 / 255, blue: 1))
					.frame(width: side * 0.5, height: side * 0.5 * 252.91 / 221.31)
			}
			.frame(width: side, height: side)
			.position(x: geo.size.width / 2, y: geo.size.height / 2)
		}
	}
}

/// The three paths of the Darkbloom favicon (viewBox 221×253), scaled to the frame.
private struct DarkbloomMark: Shape {
	private static let polygons: [[(CGFloat, CGFloat)]] = [
		[(126.46, 126.46), (94.85, 126.46), (94.85, 189.67), (63.22, 189.67), (63.22, 0), (0, 0),
		 (0, 252.91), (63.22, 252.91), (63.22, 252.89), (94.85, 252.89), (94.85, 252.91), (126.46, 252.91),
		 (126.46, 252.89), (189.69, 252.89), (189.69, 189.67), (126.46, 189.67)],
		[(221.31, 0), (189.7, 0), (189.7, 63.22), (221.31, 63.22)],
		[(158.08, 0), (126.46, 0), (126.46, 0.01), (96.13, 0.01), (96.13, 31.62), (126.46, 31.62),
		 (126.46, 126.44), (158.08, 126.44), (158.08, 126.43), (189.69, 126.43), (189.69, 63.2), (158.08, 63.2)],
	]

	func path(in rect: CGRect) -> Path {
		let scale = min(rect.width / 221.31, rect.height / 252.91)
		var path = Path()
		for points in Self.polygons {
			path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
			path.closeSubpath()
		}
		return path
	}
}

private struct ActionRow: View {
	let title: String
	var symbol: String = ""
	/// Drawn icon for actions SF Symbols has no glyph for; replaces `symbol`.
	var glyph: AnyView? = nil
	var detail: String? = nil
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			Group {
				if let glyph { glyph.frame(width: 16, height: 16) } else { Image(systemName: symbol).font(.system(size: 13)) }
			}
			.frame(width: 18)
			Text(title).font(.system(size: 13))
			Spacer(minLength: 8)
			if let detail {
				Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 5)
		.modifier(RowChrome(hovered: $hovered, enabled: enabled, action: action))
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isButton)
	}
}

/// A broom mid-sweep with two motion lines, drawn to match SF Symbols' regular weight at 13 pt.
private struct BroomGlyph: View {
	var body: some View {
		Canvas { context, size in
			let unit = size.width / 18
			func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
			// Upright broom, then tilted so the bristles sweep down-left.
			var broom = Path()
			broom.move(to: point(9, 0.8)); broom.addLine(to: point(9, 8.6))                  // handle
			broom.addRoundedRect(in: CGRect(origin: point(6.6, 8.6), size: CGSize(width: 4.8 * unit, height: 1.8 * unit)),
			                     cornerSize: CGSize(width: 0.6 * unit, height: 0.6 * unit))   // binding
			broom.move(to: point(6.8, 10.4)); broom.addLine(to: point(4.6, 15.6))            // bristle outline
			broom.addLine(to: point(13.4, 15.6)); broom.addLine(to: point(11.2, 10.4))
			broom.move(to: point(8.3, 11.2)); broom.addLine(to: point(7.6, 15.6))            // bristle strands
			broom.move(to: point(9.7, 11.2)); broom.addLine(to: point(10.4, 15.6))
			let tilt = CGAffineTransform(translationX: 10.4 * unit, y: 8.4 * unit)
				.rotated(by: .pi / 5)
				.scaledBy(x: 0.9, y: 0.9)
				.translatedBy(x: -9.6 * unit, y: -9.6 * unit)
			var motion = Path()                                                                // swept dust, ahead of the bristles
			motion.move(to: point(1.0, 13.4)); motion.addLine(to: point(3.6, 13.4))
			motion.move(to: point(2.4, 16.2)); motion.addLine(to: point(7.4, 16.2))
			let stroke = StrokeStyle(lineWidth: 1.35 * unit, lineCap: .round, lineJoin: .round)
			context.stroke(broom.applying(tilt), with: .foreground, style: stroke)
			context.stroke(motion, with: .foreground, style: stroke)
		}
		.accessibilityHidden(true)
	}
}

/// Hover fill, the disabled look and a real button underneath (so VoiceOver and AX can press the row),
/// shared by every clickable row.
private struct RowChrome: ViewModifier {
	@Binding var hovered: Bool
	let enabled: Bool
	let action: () -> Void

	func body(content: Content) -> some View {
		Button(action: action) {
			content
				.contentShape(Rectangle())
				.background(
					RoundedRectangle(cornerRadius: 8, style: .continuous)
						.fill(Color.primary.opacity(hovered && enabled ? 0.09 : 0))
				)
		}
		.buttonStyle(.plain)
		.disabled(!enabled)
		.opacity(enabled ? 1 : 0.45)
		.onHover { hovered = $0 }
	}
}

private struct RouterStatusRow: View {
	let status: Status

	private var label: String {
		if let target = status.router_swapping_to, !target.isEmpty {
			return "Swapping to \(target)…"
		}
		guard status.router_running == true else { return "Stopped" }
		let inFlight = status.router_in_flight ?? 0
		if inFlight > 0 { return "\(plural(inFlight, "request")) active" }
		if status.isDualActive { return "Dual ready · no swap" }
		return status.router_auto_swap == true ? "Auto-swap ready" : "Manual"
	}

	private var dotColor: Color {
		if let target = status.router_swapping_to, !target.isEmpty { return .orange }
		guard status.router_running == true else { return .secondary }
		return (status.router_in_flight ?? 0) > 0 ? .blue : .green
	}

	var body: some View {
		HStack(spacing: 6) {
			Circle().fill(dotColor).frame(width: 6, height: 6)
			Text("Router :11230").font(.system(size: 11, weight: .medium))
			Spacer(minLength: 8)
			Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
		}
		.padding(.horizontal, 10)
		.padding(.top, 2)
		.padding(.bottom, 4)
		.help("Unified OpenAI router at http://127.0.0.1:11230/v1 (co-serves Darkbloom + oMLX or auto-swaps heavy models)")
	}
}

private struct MemoryGauge: View {
	let status: Status
	let onSetMetalLimit: (Int?) -> Void
	private let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824

	private var pressureColor: Color {
		switch status.mem_pressure {
		case "critical": return .red
		case "warn": return .orange
		default: return .secondary
		}
	}

	var body: some View {
		let wired = status.mem_wired_gib ?? 0
		let apps = status.mem_apps_gib ?? max(0, status.mem_used_gib - wired)
		let comp = status.mem_compressed_gib ?? 0
		let cached = status.mem_cached_gib ?? 0
		let denom = max(total, 1)
		let effectiveMetal = MetalLimit.effectiveGiB(wiredLimitMB: status.metal_wired_limit_mb)

		VStack(alignment: .leading, spacing: 5) {
			HStack(alignment: .firstTextBaseline) {
				Text("Memory").font(.system(size: 13, weight: .medium))
				if let p = status.mem_pressure, p != "normal" {
					Text(p.capitalized)
						.font(.system(size: 10, weight: .semibold))
						.foregroundStyle(pressureColor)
						.padding(.horizontal, 5)
						.padding(.vertical, 1)
						.background(Capsule().fill(pressureColor.opacity(0.15)))
				}
				Spacer()
				Text("\(formatGiB(status.mem_used_gib)) of \(formatGiB(total))")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}
			GeometryReader { geo in
				let w = geo.size.width
				let wiredW = w * min(1, wired / denom)
				let appsW = w * min(max(0, 1 - wired / denom), apps / denom)
				let compW = w * min(max(0, 1 - (wired + apps) / denom), comp / denom)
				let cacheW = w * min(max(0, 1 - (wired + apps + comp) / denom), cached / denom)
				let limitX = max(2, min(w - 2, w * min(1, effectiveMetal / denom)))
				ZStack(alignment: .leading) {
					Capsule().fill(.quaternary)
					HStack(spacing: 0) {
						Rectangle().fill(Color.accentColor.opacity(0.85)).frame(width: wiredW)
						Rectangle().fill(Color.orange.opacity(0.8)).frame(width: appsW)
						Rectangle().fill(Color.purple.opacity(0.8)).frame(width: compW)
						Rectangle().fill(Color.secondary.opacity(0.28)).frame(width: cacheW)
					}
					.clipShape(Capsule())
					Rectangle()
						.fill(effectiveMetal > Double(MetalLimit.cautionGiB) ? Color.orange : Color.primary.opacity(0.65))
						.frame(width: 1.5, height: 9)
						.offset(x: limitX - 0.75)
				}
			}
			.frame(height: 9)
			.accessibilityHidden(true)

			HStack(spacing: 5) {
				Text("Wired \(formatGiB(wired))")
				Text("·")
				Text("Apps \(formatGiB(apps))")
				if cached >= 1 {
					Text("·")
					Text("Cache \(formatGiB(cached))")
				}
				Spacer(minLength: 0)
			}
			.font(.system(size: 10))
			.foregroundStyle(.secondary)
			.monospacedDigit()
			.lineLimit(1)
			.minimumScaleFactor(0.9)

			MetalLimitSliderRow(
				wiredLimitMB: status.metal_wired_limit_mb ?? 0,
				onApply: onSetMetalLimit
			)

			ForEach(status.heavy_jobs, id: \.pid) { job in
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.font(.system(size: 10))
						.foregroundStyle(.orange)
					Text(job.shortCommand).lineLimit(1)
					Spacer(minLength: 8)
					Text(formatGiB(job.gib)).monospacedDigit()
				}
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.help("pid \(String(job.pid)): \(job.command)\nOpen Memory & Processes to stop individually, or start serving to stop all heavy jobs.")
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 6)
		.accessibilityElement(children: .contain)
	}
}

private struct MetalLimitSliderRow: View {
	let wiredLimitMB: Int
	let onApply: (Int?) -> Void

	@State private var draftGiB: Double = Double(MetalLimit.cautionGiB)
	@State private var dragging = false
	@State private var initialized = false

	private var isAuto: Bool { wiredLimitMB <= 0 && !dragging }
	private var effectiveGiB: Double { MetalLimit.effectiveGiB(wiredLimitMB: wiredLimitMB) }
	private var shownGiB: Int {
		let v = dragging ? draftGiB : effectiveGiB
		return Int(v.rounded())
	}
	private var osReserveGiB: Int { max(0, MetalLimit.totalGiB - shownGiB) }
	private var isCaution: Bool { shownGiB > MetalLimit.cautionGiB }

	var body: some View {
		VStack(alignment: .leading, spacing: 3) {
			HStack(spacing: 6) {
				Text("Metal Limit")
					.font(.system(size: 11, weight: .medium))
					.foregroundStyle(.secondary)
				Spacer(minLength: 4)
				Text(isAuto ? "\(shownGiB) GB · Auto" : "\(shownGiB) GB (\(osReserveGiB) GB OS)")
					.font(.system(size: 10.5, weight: isCaution ? .semibold : .regular))
					.foregroundStyle(isCaution ? .orange : .secondary)
					.monospacedDigit()
				if wiredLimitMB > 0 {
					Button("Auto") {
						onApply(nil)
					}
					.buttonStyle(.borderless)
					.font(.system(size: 10, weight: .medium))
					.foregroundStyle(Color.accentColor)
					.help("Reset iogpu.wired_limit_mb to 0 (macOS automatic default)")
				}
			}
			Slider(
				value: $draftGiB,
				in: Double(MetalLimit.minGiB)...Double(MetalLimit.maxGiB),
				step: 4,
				onEditingChanged: { editing in
					dragging = editing
					if !editing {
						let target = Int(draftGiB.rounded())
						if target * 1024 != wiredLimitMB {
							onApply(target)
						}
					}
				}
			)
			.controlSize(.mini)
		}
		.padding(.top, 3)
		.onAppear {
			syncFromSystem()
			initialized = true
		}
		.onChange(of: wiredLimitMB) {
			if !dragging { syncFromSystem() }
		}
		.help("Controls sysctl iogpu.wired_limit_mb (Metal GPU working set limit). Persists across reboots via ServeMode; new/restarted Metal processes pick up changes immediately.")
	}

	private func syncFromSystem() {
		let clamped = min(Double(MetalLimit.maxGiB), max(Double(MetalLimit.minGiB), (effectiveGiB / 4.0).rounded() * 4.0))
		if !initialized || !dragging {
			draftGiB = clamped
		}
	}
}

private struct PanelDivider: View {
	var body: some View {
		Rectangle()
			.fill(.separator)
			.frame(height: 1)
			.padding(.horizontal, 10)
			.padding(.vertical, 5)
	}
}

// MARK: Formatting

private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

private func shortModelName(_ id: String) -> String {
	let base = id.split(separator: "/").last.map(String.init) ?? id
	if base.contains("DeepSeek-V4.1") && base.contains("Abliterated") { return "DeepSeek-V4.1 Unc." }
	if base.contains("DeepSeek-V4.1") { return "DeepSeek-V4.1" }
	if base.contains("Qwen4-35B") { return "Qwen4-35B oQ8" }
	if base.contains("inkling-2-small") { return "Inkling-2-Small" }
	if base.contains("gemma-4-26b") { return "Gemma-4-26B" }
	if base.contains("gpt-oss-20b") { return "GPT-OSS-20B" }
	return base.count > 22 ? String(base.prefix(21)) + "…" : base
}

private func engineDetail(_ base: String, models: [String]?) -> String {
	guard let models, !models.isEmpty else { return base }
	if models.count == 1 { return shortModelName(models[0]) }
	return "\(base) · \(plural(models.count, "model"))"
}

/// "freed 8.0 GiB" -> "8 GB".
private func freedAmount(_ freed: String) -> String {
	formatGiB(freed.split(separator: " ").compactMap { Double($0) }.first ?? 0)
}

/// "freed 8.0 GiB at 10:36" -> "8 GB at 10:36".
private func cleanedDetail(_ last: String) -> String {
	"\(freedAmount(last)) at \(last.components(separatedBy: " at ").last ?? "")"
}

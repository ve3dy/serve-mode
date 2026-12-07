// The view layer: a plain template status item that opens a small popover hanging from it, in the
// style of Control Center and menu-bar utilities (Vorssaint, MLX-Serve): two server toggles, a memory
// gauge, and a short action list. All state and actions live in Controller.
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
		button.image = markIcon(serving: mode != .off)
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
		switch action {
		case .serve(let mode): controller.serve(mode)
		case .stopServers: controller.stopServers()
		case .reopenApps: controller.turnOff()
		case .cleanRAM: controller.cleanRAM()
		case .openLog: controller.openLog()
		case .quit: NSApp.terminate(nil)
		}
	}
}

// MARK: SwiftUI content

enum PanelAction {
	case serve(ServeModeKind), stopServers, reopenApps, cleanRAM, openLog, quit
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

			ServerToggle(title: "Darkbloom", icon: AnyView(DarkbloomIcon()),
			             detail: status.map { $0.darkbloom_running ? plural($0.darkbloom_loaded_models.count, "model") + " loaded" : "Stopped" } ?? "–",
			             active: mode == .darkbloom, enabled: idle && status != nil) { perform(.serve(.darkbloom)) }
				.help(status?.darkbloom_running == true ? status!.darkbloom_loaded_models.joined(separator: "\n") : "")
			ServerToggle(title: "MLX-Serve", icon: AnyView(AppIcon(bundleID: "com.dalcu.mlx-core", fallbackSymbol: "server.rack")),
			             detail: status.map { $0.mlx_answering ? "Answering" : "Stopped" } ?? "–",
			             active: mode == .mlx, enabled: idle && status != nil) { perform(.serve(.mlx)) }
			ServerToggle(title: "TensorFold", icon: AnyView(AppIcon(bundleID: "dev.tensorfold.studio", fallbackSymbol: "cube.transparent")),
			             detail: status.map { $0.tensorfold_serving ? engineDetail("Answering", models: $0.active_models) : ($0.tensorfold_running ? "Ready" : "Stopped") } ?? "–",
			             active: mode == .tensorfold, enabled: idle && status != nil) { perform(.serve(.tensorfold)) }
			ServerToggle(title: "Sushi", icon: AnyView(SushiIcon()),
			             detail: status.map { $0.sushi_answering ? engineDetail("Answering", models: $0.active_models) : ($0.sushi_running ? "Starting" : "Stopped") } ?? "–",
			             active: mode == .sushi, enabled: idle && status != nil) { perform(.serve(.sushi)) }
				.help(status?.sushi_answering == true ? (status?.active_models ?? []).joined(separator: "\n") : "")
			ServerToggle(title: "oMLX", icon: AnyView(AppIcon(bundleID: "app.omlx", fallbackSymbol: "cpu")),
			             detail: status.map { $0.omlx_answering ? engineDetail("Answering", models: $0.active_models) : ($0.omlx_running ? "Starting" : "Stopped") } ?? "–",
			             active: mode == .omlx, enabled: idle && status != nil) { perform(.serve(.omlx)) }
				.help(status?.omlx_answering == true ? (status?.active_models ?? []).joined(separator: "\n") : "")

			PanelDivider()
			if let status {
				RouterStatusRow(status: status)
				MemoryGauge(status: status)
			}
			PanelDivider()

			ActionRow(title: "Clean RAM", glyph: AnyView(BroomGlyph()),
			          detail: controller.lastClean.map(cleanedDetail), enabled: idle) { perform(.cleanRAM) }
			if status?.anyServerRunning == true {
				ActionRow(title: "Stop Servers (Free GPU)", symbol: "stop.circle", enabled: idle) { perform(.stopServers) }
					.help("Stops all local LLM servers and purges file cache so ComfyUI or other GPU jobs get full RAM. Auto-swap router will restart them on demand.")
			}
			if mode != .off {
				// `serve-mode off` ends serve mode only: the server keeps serving.
				ActionRow(title: "Reopen Apps", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Ends serve mode and reopens the apps it closed. \(mode == .mlx ? "MLX-Serve" : mode.displayName) keeps serving.")
			}
			ActionRow(title: "View Log", symbol: "doc.text", enabled: true) { perform(.openLog) }
			PanelDivider()
			ActionRow(title: "Quit Serve Mode", symbol: "power", enabled: true) { perform(.quit) }
		}
		.padding(6)
		.frame(width: 288)
		.fixedSize(horizontal: false, vertical: true)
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

	/// "Optimized · MLX" only when the mode's server is actually up; a stale mode says so.
	private func headerState(mode: ServeModeKind) -> String {
		guard mode != .off else { return "Not optimized" }
		let up: Bool?
		switch mode {
		case .mlx: up = controller.status?.mlx_answering
		case .darkbloom: up = controller.status?.darkbloom_running
		case .tensorfold: up = controller.status.map { $0.tensorfold_serving || $0.tensorfold_running }
		case .sushi: up = controller.status.map { $0.sushi_answering || $0.sushi_running }
		case .omlx: up = controller.status.map { $0.omlx_answering || $0.omlx_running }
		case .off: up = nil
		}
		return up == false ? "Optimized · \(mode.displayName) stopped" : "Optimized · \(mode.displayName)"
	}
}

/// A server row: its own app icon, name and state; the active serve mode gets a tinted row and a check.
private struct ServerToggle: View {
	let title: String
	let icon: AnyView
	let detail: String
	let active: Bool
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			icon.frame(width: 30, height: 30)
			VStack(alignment: .leading, spacing: 1) {
				Text(title).font(.system(size: 13, weight: .medium))
				Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
			}
			Spacer(minLength: 0)
			if active {
				Image(systemName: "checkmark.circle.fill")
					.font(.system(size: 15))
					.foregroundStyle(.primary)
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
		.accessibilityHint(active ? "Serving. Click to make sure it is up." : "Quits other apps and serves with \(title)")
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
		.help("Unified OpenAI router at http://127.0.0.1:11230/v1 (Tailscale served to ridge and Hermes)")
	}
}

private struct MemoryGauge: View {
	let status: Status
	private let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(alignment: .firstTextBaseline) {
				Text("Memory").font(.system(size: 13, weight: .medium))
				Spacer()
				Text("\(formatGiB(status.mem_used_gib)) of \(formatGiB(total))")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}
			GeometryReader { geo in
				ZStack(alignment: .leading) {
					Capsule().fill(.quaternary)
					Capsule().fill(.secondary)
						.frame(width: max(4, geo.size.width * min(1, status.mem_used_gib / max(total, 1))))
				}
			}
			.frame(height: 4)
			.accessibilityHidden(true)
			ForEach(status.heavy_jobs, id: \.pid) { job in
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.font(.system(size: 10))
					Text(job.shortCommand).lineLimit(1)
					Spacer(minLength: 8)
					Text(formatGiB(job.gib)).monospacedDigit()
				}
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.help("pid \(String(job.pid)): \(job.command)\nStopped (after asking) when you start serving.")
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 6)
		.accessibilityElement(children: .combine)
		.accessibilityLabel("Memory: \(formatGiB(status.mem_used_gib)) used of \(formatGiB(total)), \(formatGiB(status.mem_free_gib)) free")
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
	return base.count > 22 ? String(base.prefix(21)) + "…" : base
}

private func engineDetail(_ base: String, models: [String]?) -> String {
	guard let models, !models.isEmpty else { return base }
	if models.count == 1 { return "\(base) · \(shortModelName(models[0]))" }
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

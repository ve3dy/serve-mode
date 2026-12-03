// The view layer: a plain template status item that opens a small panel under the menu bar, in the
// style of Control Center and menu-bar utilities (Vorssaint, MLX-Serve): material background, two server
// toggles, a memory gauge, and a short action list. All state and actions live in Controller.
import AppKit
import SwiftUI

// MARK: Status item + panel window

@MainActor
final class StatusPanel: NSObject, NSWindowDelegate {
	let controller: Controller
	private let model: PanelModel
	private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
	private let panel = FloatingPanel()
	private let hosting: NSHostingView<PanelView>
	private var outsideClickMonitor: Any?
	private var showSignal: DispatchSourceSignal?

	init(controller: Controller) {
		self.controller = controller
		model = PanelModel(controller: controller)
		hosting = NSHostingView(rootView: PanelView(model: model, perform: { _ in }))
		super.init()
		hosting.rootView = PanelView(model: model, perform: { [weak self] action in self?.perform(action) })

		let background = NSVisualEffectView()
		background.material = .menu
		background.blendingMode = .behindWindow
		background.state = .active
		background.wantsLayer = true
		background.layer?.cornerRadius = 14
		background.layer?.cornerCurve = .continuous
		background.layer?.masksToBounds = true
		hosting.translatesAutoresizingMaskIntoConstraints = false
		background.addSubview(hosting)
		NSLayoutConstraint.activate([
			hosting.leadingAnchor.constraint(equalTo: background.leadingAnchor),
			hosting.trailingAnchor.constraint(equalTo: background.trailingAnchor),
			hosting.topAnchor.constraint(equalTo: background.topAnchor),
			hosting.bottomAnchor.constraint(equalTo: background.bottomAnchor),
		])
		panel.contentView = background
		panel.delegate = self
		panel.onCancel = { [weak self] in self?.hide() }

		if let button = statusItem.button {
			button.target = self
			button.action = #selector(toggle)
			button.sendAction(on: [.leftMouseUp, .rightMouseUp])
			button.imagePosition = .imageLeading
		}
		controller.onChange = { [weak self] in
			self?.model.changed()
			self?.updateIcon()
			self?.fitToContent()
		}
		controller.onCleaned = { [weak self] freed in self?.flash("\(freedAmount(freed)) freed") }

		// `pkill -USR1 ServeMode` opens the panel (keyboard launchers, scripts, screenshots).
		signal(SIGUSR1, SIG_IGN)
		let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
		source.setEventHandler { [weak self] in self?.show() }
		source.resume()
		showSignal = source
		updateIcon()
	}

	/// Always a template image, so the menu bar draws it plain (white on a dark bar). Serving fills the chip.
	private func updateIcon() {
		guard let button = statusItem.button else { return }
		let mode = controller.mode
		let image = NSImage(systemSymbolName: mode == .off ? "cpu" : "cpu.fill",
		                    accessibilityDescription: "ServeMode: \(mode == .off ? "not serving" : "serving \(mode.displayName)")")?
			.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
		image?.isTemplate = true
		button.image = image
	}

	/// Shows `text` next to the icon for a few seconds (the panel is closed by the time a command ends).
	private func flash(_ text: String) {
		statusItem.button?.title = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.statusItem.button?.title = "" }
	}

	@objc private func toggle() {
		panel.isVisible ? hide() : show()
	}

	private func show() {
		guard let button = statusItem.button, let buttonWindow = button.window else { return }
		controller.refresh()
		let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens[0]
		let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
		panel.setContentSize(hosting.fittingSize)
		let size = panel.frame.size
		// Left edge under the icon like a menu, kept on screen; top just under the menu bar, which may be
		// auto-hidden (then the icon's frame sits above the screen).
		let x = min(max(anchor.minX - 8, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
		let top = min(anchor.minY, screen.frame.maxY - NSStatusBar.system.thickness) - 6
		panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
		panel.makeKeyAndOrderFront(nil)
		statusItem.button?.highlight(true)
		outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
			MainActor.assumeIsolated { self?.hide() }
		}
	}

	private func hide() {
		panel.orderOut(nil)
		statusItem.button?.highlight(false)
		if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
		outsideClickMonitor = nil
	}

	/// Keeps the top edge fixed while rows appear or disappear.
	private func fitToContent() {
		guard panel.isVisible else { return }
		let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
		panel.setContentSize(hosting.fittingSize)
		panel.setFrameTopLeftPoint(topLeft)
	}

	func windowDidResignKey(_ notification: Notification) { hide() }

	private func perform(_ action: PanelAction) {
		hide()
		switch action {
		case .serve(let mode): controller.serve(mode)
		case .reopenApps: controller.turnOff()
		case .cleanRAM: controller.cleanRAM()
		case .openLog: controller.openLog()
		case .quit: NSApp.terminate(nil)
		}
	}
}

/// Borderless panel that can take key status (Escape closes it) without activating the app.
final class FloatingPanel: NSPanel {
	var onCancel: () -> Void = {}

	init() {
		super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
		           styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
		           backing: .buffered, defer: true)
		isFloatingPanel = true
		level = .popUpMenu
		backgroundColor = .clear
		isOpaque = false
		hasShadow = true
		hidesOnDeactivate = false
		collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
	}

	override var canBecomeKey: Bool { true }
	override func cancelOperation(_ sender: Any?) { onCancel() }
}

// MARK: SwiftUI content

enum PanelAction {
	case serve(ServeModeKind), reopenApps, cleanRAM, openLog, quit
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

			ServerToggle(title: "Darkbloom", symbol: "camera.macro",
			             detail: status.map { $0.darkbloom_running ? plural($0.darkbloom_loaded_models.count, "model") + " loaded" : "Stopped" } ?? "–",
			             active: mode == .darkbloom, enabled: idle && status != nil) { perform(.serve(.darkbloom)) }
				.help(status?.darkbloom_running == true ? status!.darkbloom_loaded_models.joined(separator: "\n") : "")
			ServerToggle(title: "MLX-Serve", symbol: "server.rack",
			             detail: status.map { $0.mlx_answering ? "Answering" : "Stopped" } ?? "–",
			             active: mode == .mlx, enabled: idle && status != nil) { perform(.serve(.mlx)) }

			PanelDivider()
			if let status { MemoryGauge(status: status) }
			PanelDivider()

			ActionRow(title: "Clean RAM", symbol: "sparkles",
			          detail: controller.lastClean.map(cleanedDetail), enabled: idle) { perform(.cleanRAM) }
			if mode != .off {
				// `serve-mode off` ends serve mode only: the server keeps serving.
				ActionRow(title: "Reopen Apps", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Ends serve mode and reopens the apps it closed. \(mode == .mlx ? "MLX-Serve" : "Darkbloom") keeps serving.")
			}
			ActionRow(title: "Open Log", symbol: "doc.text", enabled: true) { perform(.openLog) }
			PanelDivider()
			ActionRow(title: "Quit ServeMode", symbol: "power", enabled: true) { perform(.quit) }
		}
		.padding(6)
		.frame(width: 288)
		.fixedSize(horizontal: false, vertical: true)
	}

	private func header(mode: ServeModeKind) -> some View {
		HStack(spacing: 8) {
			Text("ServeMode")
				.font(.system(size: 13, weight: .semibold))
			Spacer(minLength: 8)
			if let busy = controller.busy {
				ProgressView().controlSize(.mini)
				Text(busy)
			} else {
				Text(mode == .off ? "Not serving" : "Serving \(mode.displayName)")
			}
		}
		.font(.system(size: 11))
		.foregroundStyle(.secondary)
		.padding(.horizontal, 10)
		.padding(.top, 6)
		.padding(.bottom, 8)
	}
}

/// A server as a Control Center style toggle: filled circle when it is the active serve mode.
private struct ServerToggle: View {
	let title: String
	let symbol: String
	let detail: String
	let active: Bool
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			ZStack {
				Circle().fill(active ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.quaternary))
				Image(systemName: symbol)
					.font(.system(size: 12, weight: .medium))
					.foregroundStyle(active ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.primary))
			}
			.frame(width: 28, height: 28)
			VStack(alignment: .leading, spacing: 1) {
				Text(title).font(.system(size: 13, weight: .medium))
				Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
			}
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 6)
		.padding(.vertical, 5)
		.modifier(RowChrome(hovered: $hovered, enabled: enabled, action: action))
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
		.accessibilityHint(active ? "Serving. Click to make sure it is up." : "Quits other apps and serves with \(title)")
	}
}

private struct ActionRow: View {
	let title: String
	let symbol: String
	var detail: String? = nil
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			Image(systemName: symbol)
				.font(.system(size: 13))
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

/// Hover fill, click handling and the disabled look, shared by every clickable row.
private struct RowChrome: ViewModifier {
	@Binding var hovered: Bool
	let enabled: Bool
	let action: () -> Void

	func body(content: Content) -> some View {
		content
			.contentShape(Rectangle())
			.background(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.fill(Color.primary.opacity(hovered && enabled ? 0.09 : 0))
			)
			.opacity(enabled ? 1 : 0.45)
			.onHover { hovered = $0 }
			.onTapGesture { if enabled { action() } }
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
				.help("pid \(job.pid): \(job.command)\nStopped (after asking) when you start serving.")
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

/// "freed 8.0 GiB" -> "8 GB".
private func freedAmount(_ freed: String) -> String {
	formatGiB(freed.split(separator: " ").compactMap { Double($0) }.first ?? 0)
}

/// "freed 8.0 GiB at 10:36" -> "8 GB at 10:36".
private func cleanedDetail(_ last: String) -> String {
	"\(freedAmount(last)) at \(last.components(separatedBy: " at ").last ?? "")"
}

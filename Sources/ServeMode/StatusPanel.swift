// Menu-bar popover: multi-select LLM runners with inline model selection, segmented memory bar,
// lag-free Metal Working Set Limit slider with Apply/Auto buttons, and quick RAM/process actions.
import AppKit
import SwiftUI

// MARK: Status item + popover

@MainActor
final class StatusPanel: NSObject, NSPopoverDelegate {
	let controller: Controller
	private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
	private let popover = NSPopover()
	private var showSignal: DispatchSourceSignal?

	init(controller: Controller) {
		self.controller = controller
		super.init()
		let hosting = NSHostingController(rootView: PanelView(controller: controller, perform: { [weak self] action in self?.perform(action) }))
		hosting.sizingOptions = .preferredContentSize
		popover.contentViewController = hosting
		popover.behavior = .transient
		popover.animates = true
		popover.delegate = self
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
			self?.updateIcon()
		}
		controller.onFlash = { [weak self] text in self?.flash(text) }

		signal(SIGUSR1, SIG_IGN)
		let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
		source.setEventHandler { [weak self] in self?.show() }
		source.resume()
		showSignal = source
		updateIcon()
	}

	private func updateIcon() {
		guard let button = statusItem.button else { return }
		let running = controller.status?.runningEngines ?? []
		let serving = !running.isEmpty
		button.image = markIcon(serving: serving)
		if let s = controller.status {
			let label = running.isEmpty ? "Idle" : EngineID.allCases.filter { running.contains($0) }.map(\.displayName).joined(separator: " + ")
			button.toolTip = "Serve Mode: \(label) · \(formatGiB(s.mem_used_gib)) used (\(formatGiB(s.mem_free_gib)) free)"
		}
		button.image?.accessibilityDescription = serving ? "Serve Mode: serving" : "Serve Mode: idle"
	}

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
		switch action {
		case .applySelection:
			popover.performClose(nil)
			controller.applySelection()
		case .stopServers:
			popover.performClose(nil)
			controller.stopServers()
		case .reopenApps:
			popover.performClose(nil)
			controller.turnOff()
		case .cleanRAM:
			popover.performClose(nil)
			controller.cleanRAM(deep: false)
		case .openProcessManager:
			popover.performClose(nil)
			controller.openProcessManager()
		case .openLog:
			popover.performClose(nil)
			controller.openLog()
		case .quit:
			popover.performClose(nil)
			NSApp.terminate(nil)
		}
	}
}

// MARK: SwiftUI content

enum PanelAction {
	case applySelection, stopServers, reopenApps, cleanRAM, openProcessManager, openLog, quit
}

struct PanelView: View {
	@ObservedObject var controller: Controller
	let perform: (PanelAction) -> Void
	@State private var expandedEngine: EngineID?

	var body: some View {
		let status = controller.status
		let idle = controller.busy == nil
		VStack(alignment: .leading, spacing: 0) {
			header(status: status)
			if let error = controller.statusError {
				Label(error.split(separator: "\n").first.map(String.init) ?? error, systemImage: "exclamationmark.triangle")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.lineLimit(2)
					.padding(.horizontal, 10)
					.padding(.bottom, 6)
					.help(error)
			}

			ForEach(EngineID.allCases) { engine in
				RunnerRow(
					engine: engine,
					status: status,
					selected: controller.selectedEngines.contains(engine),
					selectedModels: controller.selectedModels[engine] ?? status?.selectedModels(for: engine) ?? [],
					expanded: expandedEngine == engine,
					enabled: idle && status != nil,
					onToggleEngine: { controller.toggleEngine(engine) },
					onToggleExpand: {
						withAnimation(.easeInOut(duration: 0.14)) {
							expandedEngine = (expandedEngine == engine) ? nil : engine
						}
					},
					onToggleModel: { modelID in controller.toggleModel(modelID, for: engine) }
				)
			}

			if controller.hasPendingRunnerChanges {
				ApplySelectionBar(
					controller: controller,
					enabled: idle,
					onApply: { perform(.applySelection) },
					onReset: { controller.resetSelection() }
				)
				.padding(.top, 4)
			}

			PanelDivider()
			if let status {
				RouterStatusRow(status: status)
				MemoryGauge(status: status, controller: controller)
			}
			PanelDivider()

			ActionRow(title: "Memory & Processes…", symbol: "list.bullet.rectangle.portrait",
			          detail: status.map { $0.heavy_jobs.isEmpty ? nil : "\(plural($0.heavy_jobs.count, "heavy"))" } ?? nil,
			          enabled: true) { perform(.openProcessManager) }
				.help("Inspect RAM usage by app, job and server, selectively quit/stop items, or run Deep Clean.")
			ActionRow(title: "Clean RAM", glyph: AnyView(BroomGlyph()),
			          detail: controller.lastClean?.shortSummary, enabled: idle) { perform(.cleanRAM) }
				.help("Stops idle Apple daemons, trims volatile app caches (when safe), and purges file cache. Reports active RAM freed and file cache purged separately.")
			if status?.anyServerRunning == true {
				ActionRow(title: "Stop Servers (Free GPU)", symbol: "stop.circle", enabled: idle) { perform(.stopServers) }
					.help("Stops all local LLM servers and purges file cache so ComfyUI or other GPU jobs get full RAM.")
			}
			if (status?.closedAppsCount ?? 0) > 0 {
				let n = status?.closedAppsCount ?? 0
				ActionRow(title: "Reopen Apps (\(n))", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Ends serve mode and reopens the \(plural(n, "app")) it closed. Running servers keep serving.")
			} else if let s = status, s.mode != "off" {
				ActionRow(title: "Exit Serve Mode", symbol: "arrow.uturn.backward", enabled: idle) { perform(.reopenApps) }
					.help("Clears the saved serve mode state. Running servers keep serving.")
			}
			ActionRow(title: "View Log", symbol: "doc.text", enabled: true) { perform(.openLog) }
			PanelDivider()
			ActionRow(title: "Quit Serve Mode", symbol: "power", enabled: true) { perform(.quit) }
		}
		.padding(6)
		.frame(width: 318)
		.fixedSize(horizontal: false, vertical: true)
	}

	private func header(status: Status?) -> some View {
		HStack(spacing: 8) {
			Text("Serve Mode")
				.font(.system(size: 13, weight: .semibold))
			Spacer(minLength: 8)
			if let busy = controller.busy {
				ProgressView().controlSize(.mini)
				Text(busy)
			} else {
				Text(headerState(status: status))
			}
		}
		.font(.system(size: 11))
		.foregroundStyle(.secondary)
		.padding(.horizontal, 10)
		.padding(.top, 6)
		.padding(.bottom, 8)
	}

	private func headerState(status: Status?) -> String {
		guard let s = status else { return "Checking…" }
		let running = EngineID.allCases.filter { s.isRunning($0) }
		if running.isEmpty {
			return s.mode == "off" ? "Idle" : "Saved · stopped"
		}
		if running.count == 1 { return "Serving · \(running[0].displayName)" }
		return "Co-serving · \(running.count) engines"
	}
}

/// A multi-selectable LLM runner row with live status, RAM footprint, and an inline model picker.
private struct RunnerRow: View {
	let engine: EngineID
	let status: Status?
	let selected: Bool
	let selectedModels: [String]
	let expanded: Bool
	let enabled: Bool
	let onToggleEngine: () -> Void
	let onToggleExpand: () -> Void
	let onToggleModel: (String) -> Void
	@State private var hovered = false

	private var running: Bool { status?.isRunning(engine) == true }
	private var answering: Bool { status?.isAnswering(engine) == true }
	private var avail: [ModelInfo] { status?.availableModels(for: engine) ?? [] }

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(spacing: 8) {
				Button(action: onToggleEngine) {
					HStack(spacing: 9) {
						engineIcon(engine).frame(width: 28, height: 28)
						VStack(alignment: .leading, spacing: 1) {
							HStack(spacing: 5) {
								Text(engine.displayName).font(.system(size: 13, weight: .medium))
								if running {
									Circle()
										.fill(answering ? Color.green : Color.orange)
										.frame(width: 6, height: 6)
								}
							}
							Text(subtitleText)
								.font(.system(size: 11))
								.foregroundStyle(.secondary)
								.lineLimit(1)
						}
						Spacer(minLength: 4)
					}
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.disabled(!enabled)

				if !avail.isEmpty {
					Button(action: onToggleExpand) {
						Image(systemName: expanded ? "chevron.up" : "chevron.down")
							.font(.system(size: 10, weight: .semibold))
							.foregroundStyle(.secondary)
							.frame(width: 22, height: 22)
							.background(
								RoundedRectangle(cornerRadius: 5)
									.fill(Color.primary.opacity(expanded ? 0.1 : 0.04))
							)
					}
					.buttonStyle(.plain)
					.help("Choose model\(engine.supportsMultiModel ? "s" : "") for \(engine.displayName)")
				}

				Button(action: onToggleEngine) {
					Image(systemName: selected ? "checkmark.square.fill" : "square")
						.font(.system(size: 15))
						.foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.65))
				}
				.buttonStyle(.plain)
				.disabled(!enabled)
				.help(selected ? "Uncheck to exclude \(engine.displayName)" : "Check to include \(engine.displayName) (multi-select supported)")
			}
			.padding(.leading, 5)
			.padding(.trailing, 8)
			.padding(.vertical, 4)
			.background(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.fill(Color.primary.opacity(selected ? 0.07 : (hovered && enabled ? 0.05 : 0)))
			)
			.opacity(enabled ? 1 : 0.45)
			.onHover { hovered = $0 }

			if expanded && !avail.isEmpty {
				VStack(alignment: .leading, spacing: 2) {
					ForEach(avail) { item in
						let isPicked = selectedModels.contains(item.id)
						Button { onToggleModel(item.id) } label: {
							HStack(spacing: 6) {
								Image(systemName: engine.supportsMultiModel
									? (isPicked ? "checkmark.circle.fill" : "circle")
									: (isPicked ? "largecircle.fill.circle" : "circle"))
									.font(.system(size: 11))
									.foregroundStyle(isPicked ? Color.accentColor : Color.secondary)
								Text(item.name)
									.font(.system(size: 11))
									.foregroundStyle(isPicked ? .primary : .secondary)
									.lineLimit(1)
								Spacer(minLength: 4)
								if item.size_gib > 0 {
									Text("\(Int(item.size_gib.rounded())) GB")
										.font(.system(size: 10))
										.foregroundStyle(.tertiary)
										.monospacedDigit()
								}
							}
							.padding(.horizontal, 8)
							.padding(.vertical, 3)
							.contentShape(Rectangle())
							.background(
								RoundedRectangle(cornerRadius: 5)
									.fill(isPicked ? Color.accentColor.opacity(0.10) : Color.clear)
							)
						}
						.buttonStyle(.plain)
						.help(item.id)
					}
				}
				.padding(.leading, 36)
				.padding(.trailing, 8)
				.padding(.top, 2)
				.padding(.bottom, 4)
			}
		}
	}

	private var subtitleText: String {
		guard let s = status else { return "–" }
		let mem = s.memGiB(for: engine)
		let memStr = mem >= 1 ? " · \(formatGiB(mem))" : ""
		if answering {
			let live = s.models(for: engine)
			if live.count == 1 { return "\(shortModelName(live[0]))\(memStr)" }
			if live.count > 1 { return "\(plural(live.count, "model"))\(memStr)" }
			return "Answering\(memStr)"
		}
		if running { return "Starting…" }
		if !selectedModels.isEmpty {
			if selectedModels.count == 1 { return "Stopped · \(shortModelName(selectedModels[0]))" }
			return "Stopped · \(plural(selectedModels.count, "model"))"
		}
		return "Stopped"
	}

	@ViewBuilder
	private func engineIcon(_ eng: EngineID) -> some View {
		switch eng {
		case .darkbloom: DarkbloomIcon()
		case .omlx: AppIcon(bundleID: "app.omlx", fallbackSymbol: "cpu")
		case .sushi: SushiIcon()
		case .tensorfold: AppIcon(bundleID: "dev.tensorfold.studio", fallbackSymbol: "cube.transparent")
		case .mlx: AppIcon(bundleID: "com.dalcu.mlx-core", fallbackSymbol: "server.rack")
		}
	}
}

/// Appears when selected engines or models differ from live state: shows estimated RAM + Keep Apps + Apply.
private struct ApplySelectionBar: View {
	@ObservedObject var controller: Controller
	let enabled: Bool
	let onApply: () -> Void
	let onReset: () -> Void

	var body: some View {
		let count = controller.selectedEngines.count
		let est = controller.estimatedSelectedGiB
		let limit = controller.effectiveMetalGiB
		let overBudget = count > 0 && est > limit
		let actionTitle: String = {
			if count == 0 { return "Stop All" }
			if count == 1, let only = controller.selectedEngines.first { return "Apply · \(only.displayName)" }
			return "Co-serve (\(count))"
		}()

		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 6) {
				if count > 0 {
					Image(systemName: overBudget ? "exclamationmark.triangle.fill" : "memorychip")
						.font(.system(size: 10))
						.foregroundStyle(overBudget ? .orange : .secondary)
					Text("Est. ~\(Int(est.rounded())) GB / \(Int(limit.rounded())) GB Metal")
						.font(.system(size: 10.5, weight: overBudget ? .semibold : .regular))
						.foregroundStyle(overBudget ? .orange : .secondary)
						.monospacedDigit()
				} else {
					Text("Will stop all running engines")
						.font(.system(size: 10.5))
						.foregroundStyle(.secondary)
				}
				Spacer(minLength: 4)
			}

			HStack(spacing: 8) {
				if count > 0 {
					Toggle("Keep apps", isOn: Binding(
						get: { controller.keepAppsOnApply },
						set: { controller.setKeepApps($0) }
					))
					.toggleStyle(.checkbox)
					.controlSize(.small)
					.font(.system(size: 11))
					.help("Keep desktop apps open (purges file cache only) instead of quitting them.")
				}
				Spacer(minLength: 4)
				Button("Cancel", action: onReset)
					.controlSize(.small)
					.buttonStyle(.bordered)
				Button(actionTitle, action: onApply)
					.controlSize(.small)
					.buttonStyle(.borderedProminent)
					.disabled(!enabled)
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 8)
		.background(
			RoundedRectangle(cornerRadius: 8, style: .continuous)
				.fill(Color.accentColor.opacity(overBudget ? 0.08 : 0.10))
				.overlay(
					RoundedRectangle(cornerRadius: 8, style: .continuous)
						.stroke(overBudget ? Color.orange.opacity(0.45) : Color.accentColor.opacity(0.25), lineWidth: 1)
				)
		)
		.padding(.horizontal, 4)
	}
}

/// Cached app icons looked up once by bundle ID so LaunchServices is never queried on slider drags.
private enum AppIconCache {
	private static var icons: [String: NSImage] = [:]
	private static var misses: Set<String> = []

	static func icon(for bundleID: String) -> NSImage? {
		if let hit = icons[bundleID] { return hit }
		if misses.contains(bundleID) { return nil }
		if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
			let img = NSWorkspace.shared.icon(forFile: url.path)
			icons[bundleID] = img
			return img
		}
		misses.insert(bundleID)
		return nil
	}
}

private struct AppIcon: View {
	let bundleID: String
	let fallbackSymbol: String
	var body: some View {
		if let img = AppIconCache.icon(for: bundleID) {
			Image(nsImage: img)
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else {
			Image(systemName: fallbackSymbol).font(.system(size: 15))
		}
	}
}

private struct SushiIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.8
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(Color(red: 0.11, green: 0.12, blue: 0.15))
					.shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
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
			Spacer(minLength: 6)
			if let detail {
				Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 5)
		.modifier(RowChrome(hovered: $hovered, enabled: enabled, action: action))
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isButton)
	}
}

private struct BroomGlyph: View {
	var body: some View {
		Canvas { context, size in
			let unit = size.width / 18
			func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
			var broom = Path()
			broom.move(to: point(9, 0.8)); broom.addLine(to: point(9, 8.6))
			broom.addRoundedRect(in: CGRect(origin: point(6.6, 8.6), size: CGSize(width: 4.8 * unit, height: 1.8 * unit)),
			                     cornerSize: CGSize(width: 0.6 * unit, height: 0.6 * unit))
			broom.move(to: point(6.8, 10.4)); broom.addLine(to: point(4.6, 15.6))
			broom.addLine(to: point(13.4, 15.6)); broom.addLine(to: point(11.2, 10.4))
			broom.move(to: point(8.3, 11.2)); broom.addLine(to: point(7.6, 15.6))
			broom.move(to: point(9.7, 11.2)); broom.addLine(to: point(10.4, 15.6))
			let tilt = CGAffineTransform(translationX: 10.4 * unit, y: 8.4 * unit)
				.rotated(by: .pi / 5)
				.scaledBy(x: 0.9, y: 0.9)
				.translatedBy(x: -9.6 * unit, y: -9.6 * unit)
			var motion = Path()
			motion.move(to: point(1.0, 13.4)); motion.addLine(to: point(3.6, 13.4))
			motion.move(to: point(2.4, 16.2)); motion.addLine(to: point(7.4, 16.2))
			let stroke = StrokeStyle(lineWidth: 1.35 * unit, lineCap: .round, lineJoin: .round)
			context.stroke(broom.applying(tilt), with: .foreground, style: stroke)
			context.stroke(motion, with: .foreground, style: stroke)
		}
		.accessibilityHidden(true)
	}
}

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
		if status.runningEngines.count > 1 { return "Co-serving · \(status.runningEngines.count) active" }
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
		.help("Unified OpenAI router at http://127.0.0.1:11230/v1 (dynamic budget co-serve + auto-swap)")
	}
}

private struct MemoryGauge: View {
	let status: Status
	@ObservedObject var controller: Controller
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
		let previewMetal = controller.metalDraftDirty ? controller.metalDraftGiB : controller.effectiveMetalGiB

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
				let limitX = max(2, min(w - 2, w * min(1, previewMetal / denom)))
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
						.fill(previewMetal > Double(MetalLimit.cautionGiB) ? Color.orange : Color.primary.opacity(0.75))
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

			MetalLimitControl(controller: controller)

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
				.help("pid \(String(job.pid)): \(job.command)\nOpen Memory & Processes to stop individually.")
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 6)
	}
}

/// Native AppKit slider view (`acceptsFirstMouse = true`, direct `mouseDown`/`mouseDragged`)
/// wrapped for SwiftUI so dragging inside an `.accessory` NSPopover is 120Hz silky-smooth on the first click.
struct SmoothSlider: NSViewRepresentable {
	let value: Double
	let range: ClosedRange<Double>
	let step: Double
	var accentColor: Color = .accentColor
	let onChange: (Double) -> Void

	func makeNSView(context: Context) -> SmoothSliderNSView {
		let view = SmoothSliderNSView()
		view.minValue = range.lowerBound
		view.maxValue = range.upperBound
		view.step = step
		view.currentValue = value
		view.fillColor = NSColor(accentColor)
		view.onChange = onChange
		return view
	}

	func updateNSView(_ nsView: SmoothSliderNSView, context: Context) {
		nsView.minValue = range.lowerBound
		nsView.maxValue = range.upperBound
		nsView.step = step
		nsView.fillColor = NSColor(accentColor)
		nsView.onChange = onChange
		if !nsView.isDragging && nsView.currentValue != value {
			nsView.currentValue = value
			nsView.needsDisplay = true
		}
	}
}

final class SmoothSliderNSView: NSView {
	var minValue: Double = 64
	var maxValue: Double = 248
	var step: Double = 4
	var currentValue: Double = 240
	var fillColor: NSColor = .controlAccentColor
	var onChange: ((Double) -> Void)?
	private(set) var isDragging = false

	private let thumbSize: CGFloat = 14
	private let trackHeight: CGFloat = 4

	override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 18) }
	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func draw(_ dirtyRect: NSRect) {
		let b = bounds
		let usable = max(b.width - thumbSize, 1)
		let span = max(maxValue - minValue, 1)
		let clamped = min(maxValue, max(minValue, currentValue))
		let frac = CGFloat((clamped - minValue) / span)
		let thumbX = frac * usable
		let midY = b.midY

		// Background track
		let trackRect = NSRect(x: thumbSize / 2, y: midY - trackHeight / 2, width: usable, height: trackHeight)
		let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2)
		NSColor.labelColor.withAlphaComponent(0.18).setFill()
		trackPath.fill()

		// Active filled track
		let fillW = max(trackHeight, thumbX)
		let fillRect = NSRect(x: thumbSize / 2, y: midY - trackHeight / 2, width: min(usable, fillW), height: trackHeight)
		let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2)
		fillColor.setFill()
		fillPath.fill()

		// Circular white thumb with soft drop shadow
		NSGraphicsContext.saveGraphicsState()
		let shadow = NSShadow()
		shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
		shadow.shadowBlurRadius = 2.5
		shadow.shadowOffset = NSSize(width: 0, height: -0.5)
		shadow.set()
		let thumbRect = NSRect(x: thumbX, y: midY - thumbSize / 2, width: thumbSize, height: thumbSize)
		let thumbPath = NSBezierPath(ovalIn: thumbRect)
		NSColor.white.setFill()
		thumbPath.fill()
		NSGraphicsContext.restoreGraphicsState()
	}

	override func mouseDown(with event: NSEvent) {
		isDragging = true
		updateFromEvent(event)
	}

	override func mouseDragged(with event: NSEvent) {
		updateFromEvent(event)
	}

	override func mouseUp(with event: NSEvent) {
		updateFromEvent(event)
		isDragging = false
	}

	private func updateFromEvent(_ event: NSEvent) {
		let pt = convert(event.locationInWindow, from: nil)
		let usable = max(bounds.width - thumbSize, 1)
		let span = max(maxValue - minValue, 1)
		let frac = min(1.0, max(0.0, Double((pt.x - thumbSize / 2) / usable)))
		let raw = minValue + frac * span
		let snapped = (raw / step).rounded() * step
		let clamped = min(maxValue, max(minValue, snapped))
		if clamped != currentValue {
			currentValue = clamped
			needsDisplay = true
			onChange?(clamped)
		}
	}
}

/// Zero-lag Metal Working Set Limit slider with explicit Apply and always-available Auto buttons.
private struct MetalLimitControl: View {
	@ObservedObject var controller: Controller

	var body: some View {
		let isCustomActive = controller.effectiveMetalMB > 0
		let isDirty = controller.metalHasUnsavedChange
		let shownGiB = Int(controller.metalDraftGiB.rounded())
		let osReserveGiB = max(0, MetalLimit.totalGiB - shownGiB)
		let isCaution = shownGiB > MetalLimit.cautionGiB

		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 6) {
				Text("Metal Limit")
					.font(.system(size: 11, weight: .medium))
					.foregroundStyle(.secondary)
				Spacer(minLength: 4)
				Text(!isCustomActive && !isDirty
					? "\(shownGiB) GB · Auto"
					: "\(shownGiB) GB (\(osReserveGiB) GB OS)")
					.font(.system(size: 10.5, weight: (isCaution || isDirty) ? .semibold : .regular))
					.foregroundStyle(isCaution ? .orange : (isDirty ? Color.accentColor : .secondary))
					.monospacedDigit()
			}

			SmoothSlider(
				value: controller.metalDraftGiB,
				range: Double(MetalLimit.minGiB)...Double(MetalLimit.maxGiB),
				step: 4,
				accentColor: isCaution ? .orange : .accentColor,
				onChange: { controller.updateMetalDraft($0) }
			)

			HStack(spacing: 6) {
				if controller.applyingMetal {
					ProgressView().controlSize(.mini)
					Text("Applying…").font(.system(size: 10)).foregroundStyle(.secondary)
				} else if isDirty {
					Text("Unsaved")
						.font(.system(size: 10))
						.foregroundStyle(Color.accentColor)
				}
				Spacer(minLength: 4)
				if isDirty {
					Button("Reset") { controller.cancelMetalDraft() }
						.controlSize(.mini)
						.buttonStyle(.bordered)
						.help("Cancel unsaved slider change")
				}
				Button("Auto") { controller.resetMetalLimitToAuto() }
					.controlSize(.mini)
					.buttonStyle(.bordered)
					.disabled(!isCustomActive && !isDirty || controller.applyingMetal)
					.help("Reset iogpu.wired_limit_mb to 0 (macOS automatic default)")
				Button("Apply") { controller.applyMetalDraft() }
					.controlSize(.mini)
					.buttonStyle(.borderedProminent)
					.disabled(!isDirty || controller.applyingMetal)
					.help("Apply \(shownGiB) GB Metal working set limit via sysctl iogpu.wired_limit_mb")
			}
		}
		.padding(.top, 3)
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
	if base.contains("inkling-2-small") || base.contains("Inkling-2-Small") { return "Inkling-2-Small" }
	if base.contains("gemma-4-26b") { return "Gemma 4 26B" }
	if base.contains("gpt-oss-20b") { return "GPT-OSS 20B" }
	return base.count > 22 ? String(base.prefix(21)) + "…" : base
}

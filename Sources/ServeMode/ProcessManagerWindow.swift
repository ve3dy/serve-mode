// Native "Memory & Processes" task-manager window for inspecting RAM consumers
// (grouped GUI apps, LLM engines, heavy jobs and user processes) and selectively stopping them.
import AppKit
import SwiftUI

@MainActor
final class ProcessManagerWindow: NSObject, NSWindowDelegate {
	static let shared = ProcessManagerWindow()
	private var window: NSWindow?
	private var model: ProcessManagerModel?

	func show(controller: Controller) {
		if window == nil {
			let model = ProcessManagerModel(controller: controller)
			self.model = model
			let win = NSWindow(
				contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
				styleMask: [.titled, .closable, .miniaturizable, .resizable],
				backing: .buffered,
				defer: false
			)
			win.title = "Memory & Processes"
			win.isReleasedWhenClosed = false
			win.contentView = NSHostingView(rootView: ProcessManagerView(model: model))
			win.center()
			win.setFrameAutosaveName("ServeModeProcessManager")
			win.delegate = self
			self.window = win
		}
		model?.start()
		NSApp.activate(ignoringOtherApps: true)
		window?.makeKeyAndOrderFront(nil)
	}

	func windowWillClose(_ notification: Notification) {
		model?.stop()
	}
}

enum ProcessFilterTab: String, CaseIterable, Identifiable {
	case all = "All"
	case apps = "Apps"
	case jobs = "Jobs"
	case engines = "Servers"

	var id: String { rawValue }
}

@MainActor
final class ProcessManagerModel: ObservableObject {
	let controller: Controller
	@Published private(set) var snapshot: ProcSnapshot?
	@Published private(set) var errorText: String?
	@Published private(set) var loading = false
	@Published private(set) var busyIDs: Set<String> = []
	@Published private(set) var banner: String?
	@Published var filterTab: ProcessFilterTab = .all
	@Published var searchText = ""

	private var timer: Timer?

	init(controller: Controller) {
		self.controller = controller
	}

	func start() {
		refresh(force: true)
		timer?.invalidate()
		timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.refresh(force: false) }
		}
	}

	func stop() {
		timer?.invalidate()
		timer = nil
	}

	func refresh(force: Bool = false) {
		if loading && !force { return }
		loading = true
		ServeModeScript.procs { [weak self] snap, err in
			guard let self else { return }
			self.loading = false
			if let snap { self.snapshot = snap }
			self.errorText = err
		}
	}

	var filteredItems: [ProcItem] {
		let items = snapshot?.items ?? []
		let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		return items.filter { item in
			switch filterTab {
			case .all: break
			case .apps: if item.kind != "app" { return false }
			case .jobs: if item.kind != "job" && item.kind != "process" { return false }
			case .engines: if item.kind != "engine" { return false }
			}
			if q.isEmpty { return true }
			return item.name.lowercased().contains(q)
				|| item.detail.lowercased().contains(q)
				|| item.command.lowercased().contains(q)
				|| (item.bundle_id?.lowercased().contains(q) == true)
		}
	}

	var reclaimableAppsGiB: Double {
		(snapshot?.items ?? [])
			.filter { $0.kind == "app" && !$0.protected }
			.reduce(0) { $0 + $1.rss_gib }
	}

	func showBanner(_ text: String) {
		banner = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
			if self?.banner == text { self?.banner = nil }
		}
	}

	func cleanRAM() {
		controller.cleanRAM { [weak self] freed in
			if let freed { self?.showBanner("Clean RAM: \(freed)") }
			self?.refresh(force: true)
		}
	}

	func quitNonEssentialApps() {
		controller.quitNonEssentialApps { [weak self] freed in
			if let freed { self?.showBanner("Quit apps: \(freed)") }
			self?.refresh(force: true)
		}
	}

	func setMetalLimit(gib: Int?) {
		controller.setMetalLimit(gib: gib) { [weak self] ok in
			guard let self else { return }
			if ok {
				if let gib {
					self.showBanner("Metal limit: \(gib) GB")
				} else {
					self.showBanner("Metal limit: Auto")
				}
			}
			self.refresh(force: true)
		}
	}

	func stopItem(_ item: ProcItem, force: Bool = false) {
		guard !busyIDs.contains(item.id) else { return }
		if force {
			let alert = NSAlert()
			alert.alertStyle = .warning
			alert.messageText = "Force stop \(item.name)?"
			alert.informativeText = "Immediately terminates \(item.name) (\(formatGiB(item.rss_gib))). Unsaved work may be lost."
			alert.addButton(withTitle: "Force Stop")
			alert.addButton(withTitle: "Cancel")
			guard alert.runModal() == .alertFirstButtonReturn else { return }
		}
		busyIDs.insert(item.id)
		let finish: (Bool) -> Void = { [weak self] ok in
			guard let self else { return }
			self.busyIDs.remove(item.id)
			if ok {
				self.showBanner("Stopped \(item.name) (\(formatGiB(item.rss_gib)))")
			}
			self.refresh(force: true)
		}

		if item.kind == "engine", let engine = item.engine {
			controller.stopEngine(engine) { finish(true) }
		} else if item.kind == "app", let bid = item.bundle_id {
			controller.quitApp(bid, force: force, done: finish)
		} else {
			controller.killPID(item.pid, force: force, done: finish)
		}
	}
}

struct ProcessManagerView: View {
	@ObservedObject var model: ProcessManagerModel

	var body: some View {
		VStack(spacing: 0) {
			memoryHeader
			Divider()
			toolbarRow
			Divider()
			if let err = model.errorText {
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
					Text(err).font(.system(size: 11)).lineLimit(2)
					Spacer()
				}
				.padding(.horizontal, 14)
				.padding(.vertical, 6)
				.background(Color.orange.opacity(0.08))
			}
			processList
			Divider()
			footerBar
		}
		.frame(minWidth: 600, minHeight: 400)
	}

	private var memoryHeader: some View {
		let mem = model.snapshot?.memory
		let total = max(mem?.total_gib ?? (Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824), 1)
		let wired = mem?.wired_gib ?? 0
		let apps = mem?.apps_gib ?? 0
		let comp = mem?.compressed_gib ?? 0
		let cached = mem?.cached_gib ?? 0
		let used = mem?.used_gib ?? 0
		let free = mem?.free_gib ?? 0
		let pressure = mem?.pressure ?? "normal"
		let wiredLimitMB = mem?.metal_wired_limit_mb ?? 0
		let effectiveMetal = MetalLimit.effectiveGiB(wiredLimitMB: wiredLimitMB)

		return VStack(alignment: .leading, spacing: 8) {
			HStack(alignment: .firstTextBaseline, spacing: 10) {
				Text("Unified Memory")
					.font(.system(size: 14, weight: .semibold))
				PressurePill(pressure: pressure)
				if let banner = model.banner {
					Text(banner)
						.font(.system(size: 11, weight: .medium))
						.foregroundStyle(.green)
						.padding(.horizontal, 7)
						.padding(.vertical, 2)
						.background(Capsule().fill(Color.green.opacity(0.12)))
				}
				Spacer()
				Text("\(formatGiB(used)) used · \(formatGiB(free)) free of \(formatGiB(total))")
					.font(.system(size: 12))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}

			GeometryReader { geo in
				let w = geo.size.width
				let wiredW = w * min(1, wired / total)
				let appsW = w * min(max(0, 1 - wired / total), apps / total)
				let compW = w * min(max(0, 1 - (wired + apps) / total), comp / total)
				let cacheW = w * min(max(0, 1 - (wired + apps + comp) / total), cached / total)
				let limitX = max(2, min(w - 2, w * min(1, effectiveMetal / total)))
				ZStack(alignment: .leading) {
					Capsule().fill(.quaternary)
					HStack(spacing: 0) {
						Rectangle().fill(Color.accentColor.opacity(0.85)).frame(width: wiredW)
						Rectangle().fill(Color.orange.opacity(0.85)).frame(width: appsW)
						Rectangle().fill(Color.purple.opacity(0.85)).frame(width: compW)
						Rectangle().fill(Color.secondary.opacity(0.30)).frame(width: cacheW)
					}
					.clipShape(Capsule())
					Rectangle()
						.fill(effectiveMetal > Double(MetalLimit.cautionGiB) ? Color.orange : Color.primary.opacity(0.7))
						.frame(width: 2, height: 12)
						.offset(x: limitX - 1)
				}
			}
			.frame(height: 12)

			HStack(spacing: 14) {
				LegendDot(color: Color.accentColor.opacity(0.85), label: "Wired (GPU/Kernel)", value: formatGiB(wired))
				LegendDot(color: Color.orange.opacity(0.85), label: "Apps", value: formatGiB(apps))
				LegendDot(color: Color.purple.opacity(0.85), label: "Compressed", value: formatGiB(comp))
				LegendDot(color: Color.secondary.opacity(0.35), label: "File Cache", value: formatGiB(cached))
				Spacer()
			}

			ProcessMetalLimitBar(
				wiredLimitMB: wiredLimitMB,
				onApply: { gib in model.setMetalLimit(gib: gib) }
			)
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 12)
	}

	private var toolbarRow: some View {
		HStack(spacing: 10) {
			Picker("", selection: $model.filterTab) {
				ForEach(ProcessFilterTab.allCases) { tab in
					Text(tab.rawValue).tag(tab)
				}
			}
			.pickerStyle(.segmented)
			.controlSize(.small)
			.labelsHidden()
			.fixedSize()

			HStack(spacing: 5) {
				Image(systemName: "magnifyingglass")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
				TextField("Filter…", text: $model.searchText)
					.textFieldStyle(.plain)
					.font(.system(size: 12))
				if !model.searchText.isEmpty {
					Button { model.searchText = "" } label: {
						Image(systemName: "xmark.circle.fill")
							.font(.system(size: 11))
							.foregroundStyle(.secondary)
					}
					.buttonStyle(.plain)
				}
			}
			.padding(.horizontal, 8)
			.padding(.vertical, 4)
			.frame(minWidth: 130, maxWidth: .infinity)
			.background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))

			Button("Clean RAM") { model.cleanRAM() }
				.controlSize(.small)
				.fixedSize()
				.help("Kills idle Apple media/Siri daemons and purges file cache without quitting apps or servers.")

			Button("Quit Other Apps") { model.quitNonEssentialApps() }
				.controlSize(.small)
				.fixedSize()
				.disabled(model.reclaimableAppsGiB < 0.05)
				.help("Quits all non-protected desktop apps (keeps Finder, Orca, Ghostty, BetterDisplay, Serve Mode and running LLM servers).")

			Button { model.refresh(force: true) } label: {
				Image(systemName: "arrow.clockwise")
					.font(.system(size: 11))
			}
			.controlSize(.small)
			.help("Refresh process list")
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
	}

	private var processList: some View {
		let items = model.filteredItems
		let maxGiB = max(items.first?.rss_gib ?? 1, 1)
		return Group {
			if items.isEmpty {
				VStack(spacing: 6) {
					Spacer()
					Text(model.loading ? "Inspecting memory…" : "No matching processes")
						.font(.system(size: 12))
						.foregroundStyle(.secondary)
					Spacer()
				}
				.frame(maxWidth: .infinity)
			} else {
				ScrollView {
					LazyVStack(spacing: 0) {
						ForEach(items) { item in
							ProcessRowView(
								item: item,
								maxGiB: maxGiB,
								busy: model.busyIDs.contains(item.id),
								onStop: { model.stopItem(item, force: false) },
								onForce: { model.stopItem(item, force: true) }
							)
							Divider().padding(.leading, 48)
						}
					}
				}
			}
		}
	}

	private var footerBar: some View {
		let cached = model.snapshot?.memory.cached_gib ?? 0
		let appsGiB = model.reclaimableAppsGiB
		return HStack(spacing: 10) {
			Text("\(model.filteredItems.count) items · Reclaimable: ~\(formatGiB(appsGiB)) apps + \(formatGiB(cached)) file cache")
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.monospacedDigit()
			Spacer()
			Text("Quit apps can be restored via Reopen Apps")
				.font(.system(size: 11))
				.foregroundStyle(.tertiary)
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
	}
}

private struct ProcessRowView: View {
	let item: ProcItem
	let maxGiB: Double
	let busy: Bool
	let onStop: () -> Void
	let onForce: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(spacing: 10) {
			rowIcon.frame(width: 24, height: 24)

			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					Text(item.name)
						.font(.system(size: 12, weight: .medium))
						.lineLimit(1)
					if item.kind == "engine" {
						TagBadge(text: "LLM", color: .blue)
					} else if item.is_heavy {
						TagBadge(text: "Heavy", color: .orange)
					} else if item.protected {
						TagBadge(text: "Protected", color: .secondary)
					}
				}
				Text(item.detail)
					.font(.system(size: 10.5))
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}

			Spacer(minLength: 8)

			if item.cpu_pct >= 1.0 {
				Text(String(format: "%.0f%% CPU", item.cpu_pct))
					.font(.system(size: 10.5))
					.foregroundStyle(.secondary)
					.monospacedDigit()
					.frame(width: 58, alignment: .trailing)
			}

			VStack(alignment: .trailing, spacing: 3) {
				Text(formatGiB(item.rss_gib))
					.font(.system(size: 12, weight: .semibold))
					.foregroundStyle(item.is_heavy ? .orange : .primary)
					.monospacedDigit()
				GeometryReader { geo in
					ZStack(alignment: .leading) {
						Capsule().fill(Color.primary.opacity(0.08))
						Capsule()
							.fill(barColor)
							.frame(width: max(3, geo.size.width * min(1, item.rss_gib / max(maxGiB, 0.1))))
					}
				}
				.frame(width: 72, height: 4)
			}
			.frame(width: 78, alignment: .trailing)

			actionButtons
				.frame(width: 96, alignment: .trailing)
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 7)
		.background(hovered ? Color.primary.opacity(0.04) : Color.clear)
		.onHover { hovered = $0 }
		.help(item.command)
	}

	private var barColor: Color {
		if item.kind == "engine" { return .accentColor }
		if item.is_heavy { return .orange }
		return .secondary.opacity(0.75)
	}

	@ViewBuilder
	private var rowIcon: some View {
		if let path = item.bundle_path, FileManager.default.fileExists(atPath: path) {
			Image(nsImage: NSWorkspace.shared.icon(forFile: path))
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else if item.kind == "engine" {
			Image(systemName: "cpu.fill")
				.font(.system(size: 14))
				.foregroundStyle(Color.accentColor)
		} else if item.is_heavy {
			Image(systemName: "exclamationmark.triangle.fill")
				.font(.system(size: 14))
				.foregroundStyle(.orange)
		} else {
			Image(systemName: "terminal")
				.font(.system(size: 13))
				.foregroundStyle(.secondary)
		}
	}

	@ViewBuilder
	private var actionButtons: some View {
		if busy {
			ProgressView().controlSize(.small)
		} else if item.protected {
			Text("Kept")
				.font(.system(size: 11))
				.foregroundStyle(.tertiary)
		} else if item.kind == "engine" {
			Button("Stop", action: onStop)
				.controlSize(.small)
				.help("Stop \(item.name) cleanly without affecting other running engines")
		} else {
			HStack(spacing: 4) {
				Button(item.kind == "app" ? "Quit" : "Stop", action: onStop)
					.controlSize(.small)
					.help(item.kind == "app" ? "Quit \(item.name) gracefully (can be restored via Reopen Apps)" : "Send SIGTERM to pid \(item.pid)")
				Button(action: onForce) {
					Image(systemName: "xmark.octagon")
						.font(.system(size: 11))
				}
				.buttonStyle(.borderless)
				.foregroundStyle(.secondary)
				.help("Force stop \(item.name) immediately (SIGKILL)")
			}
		}
	}
}

private struct PressurePill: View {
	let pressure: String

	private var color: Color {
		switch pressure {
		case "critical": return .red
		case "warn": return .orange
		default: return .green
		}
	}

	var body: some View {
		HStack(spacing: 4) {
			Circle().fill(color).frame(width: 6, height: 6)
			Text("Pressure: \(pressure.capitalized)")
				.font(.system(size: 10.5, weight: .medium))
		}
		.foregroundStyle(color == .green ? .secondary : color)
		.padding(.horizontal, 7)
		.padding(.vertical, 2)
		.background(Capsule().fill(color.opacity(0.12)))
	}
}

private struct LegendDot: View {
	let color: Color
	let label: String
	let value: String

	var body: some View {
		HStack(spacing: 5) {
			Circle().fill(color).frame(width: 7, height: 7)
			Text("\(label) \(value)")
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.monospacedDigit()
		}
	}
}

private struct TagBadge: View {
	let text: String
	let color: Color

	var body: some View {
		Text(text)
			.font(.system(size: 9.5, weight: .semibold))
			.foregroundStyle(color)
			.padding(.horizontal, 5)
			.padding(.vertical, 1)
			.background(Capsule().fill(color.opacity(0.14)))
	}
}

private struct ProcessMetalLimitBar: View {
	let wiredLimitMB: Int
	let onApply: (Int?) -> Void

	@State private var draftGiB: Double = Double(MetalLimit.cautionGiB)
	@State private var dragging = false
	@State private var initialized = false

	private var effectiveGiB: Double { MetalLimit.effectiveGiB(wiredLimitMB: wiredLimitMB) }
	private var isAuto: Bool { wiredLimitMB <= 0 && !dragging }
	private var shownGiB: Int { Int((dragging ? draftGiB : effectiveGiB).rounded()) }
	private var osReserveGiB: Int { max(0, MetalLimit.totalGiB - shownGiB) }
	private var isCaution: Bool { shownGiB > MetalLimit.cautionGiB }

	var body: some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 1) {
				Text("Metal Working Set Limit")
					.font(.system(size: 11, weight: .medium))
				Text(isAuto
					? "Auto (\(shownGiB) GB · \(osReserveGiB) GB OS)"
					: "\(shownGiB) GB · \(osReserveGiB) GB OS reserve")
					.font(.system(size: 10.5))
					.foregroundStyle(isCaution ? .orange : .secondary)
					.monospacedDigit()
			}
			.frame(width: 175, alignment: .leading)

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
			.controlSize(.small)

			HStack(spacing: 4) {
				ForEach(MetalLimit.presetsGiB, id: \.self) { gb in
					let selected = wiredLimitMB == gb * 1024
					Button("\(gb)G") { onApply(gb) }
						.controlSize(.mini)
						.buttonStyle(.bordered)
						.tint(selected ? .accentColor : nil)
				}
				Button("Auto") { onApply(nil) }
					.controlSize(.mini)
					.buttonStyle(.bordered)
					.tint(wiredLimitMB <= 0 ? .accentColor : nil)
			}
		}
		.padding(.top, 4)
		.onAppear {
			syncFromSystem()
			initialized = true
		}
		.onChange(of: wiredLimitMB) {
			if !dragging { syncFromSystem() }
		}
		.help("Adjusts sysctl iogpu.wired_limit_mb (persisted across reboots by ServeMode). New or restarted Metal/MLX processes pick up the updated working set size immediately.")
	}

	private func syncFromSystem() {
		let clamped = min(Double(MetalLimit.maxGiB), max(Double(MetalLimit.minGiB), (effectiveGiB / 4.0).rounded() * 4.0))
		if !initialized || !dragging {
			draftGiB = clamped
		}
	}
}

// Native "Memory & Processes" task-manager window sharing ServeMode's Operate-mode tokens:
// grouped GUI apps, LLM engines with real icons, Deep Clean, and Metal Working Set Limit controls.
import AppKit
import Combine
import SwiftUI

@MainActor
final class ProcessManagerWindow {
	static let shared = ProcessManagerWindow()
	private var managed: ManagedWindow<ProcessManagerView>?
	private var model: ProcessManagerModel?

	func show(controller: Controller) {
		if managed == nil {
			let model = ProcessManagerModel(controller: controller)
			self.model = model
			managed = ManagedWindow(
				title: "Memory & Processes",
				size: NSSize(width: 760, height: 540),
				autosaveName: "ServeModeProcessManager",
				onShow: { model.start() },
				onClose: {
					model.stop()
					model.cancelMetalDraft()
				},
				onVisibilityChange: { controller.setSurfaceVisible("procs", visible: $0) }
			) {
				ProcessManagerView(model: model)
			}
		}
		managed?.show()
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
	@Published var filterTab: ProcessFilterTab = .all { didSet { recomputeDerived() } }
	@Published var searchText = "" { didSet { recomputeDerived() } }
	@Published private(set) var filteredItems: [ProcItem] = []
	@Published private(set) var reclaimableAppsGiB: Double = 0

	private var controllerCancellable: AnyCancellable?
	private var timer: Timer?
	private var refreshSeq = 0

	init(controller: Controller) {
		self.controller = controller
		self.controllerCancellable = controller.objectWillChange.sink { [weak self] _ in
			self?.objectWillChange.send()
		}
	}

	var metalDraftGiB: Double { controller.metal.draftGiB }
	var metalDraftDirty: Bool { controller.metal.draftDirty }
	var applyingMetal: Bool { controller.metal.applying }
	var effectiveMetalMB: Int { controller.metal.effectiveMB }
	var effectiveMetalGiB: Double { controller.metal.effectiveGiB }
	var metalHasUnsavedChange: Bool { controller.metal.hasUnsavedChange }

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
		refreshSeq += 1
		let seq = refreshSeq
		controller.client.procs { [weak self] snap, err in
			guard let self, seq == self.refreshSeq else { return }
			self.loading = false
			if let snap {
				if self.snapshot != snap {
					self.snapshot = snap
					self.recomputeDerived()
				}
				self.controller.metal.sync(wiredLimitMB: snap.memory.metal_wired_limit_mb)
			}
			if self.errorText != err {
				self.errorText = err
			}
		}
	}

	private func recomputeDerived() {
		let items = snapshot?.items ?? []
		let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		let filtered = items.filter { item in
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
		if filteredItems != filtered {
			filteredItems = filtered
		}
		let reclaim = items
			.filter { $0.kind == "app" && !$0.protected }
			.reduce(0) { $0 + $1.rss_gib }
		if reclaimableAppsGiB != reclaim {
			reclaimableAppsGiB = reclaim
		}
	}

	func showBanner(_ text: String) {
		banner = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
			if self?.banner == text { self?.banner = nil }
		}
	}

	func cleanRAM(deep: Bool = false) {
		controller.cleanRAM(deep: deep) { [weak self] cleaned in
			if let cleaned { self?.showBanner("\(deep ? "Deep Clean" : "Clean RAM"): \(cleaned.shortSummary)") }
			self?.refresh(force: true)
		}
	}

	func quitNonEssentialApps() {
		controller.quitNonEssentialApps { [weak self] freed in
			if let freed { self?.showBanner("Quit apps: \(freed)") }
			self?.refresh(force: true)
		}
	}

	func updateMetalDraft(_ gib: Double) {
		controller.metal.updateDraft(gib)
	}

	func cancelMetalDraft() {
		controller.metal.cancelDraft()
	}

	func applyMetalLimit(gib: Int?) {
		controller.applyMetalLimit(gib: gib) { [weak self] ok in
			guard let self else { return }
			if ok {
				self.showBanner(gib.map { "Metal limit: \($0) GB" } ?? "Metal limit: Auto")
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
			controller.stopEngine(engine) { ok in finish(ok) }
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
					Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(UI.warn)
					Text(err).font(.system(size: 11)).lineLimit(2)
					Spacer()
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 6)
				.background(UI.warn.opacity(0.08))
			}
			tableColumnHeader
			Divider()
			processList
			Divider()
			footerBar
		}
		.frame(minWidth: 660, minHeight: 440)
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
		let previewMetal = model.metalDraftDirty ? model.metalDraftGiB : model.effectiveMetalGiB

		return VStack(alignment: .leading, spacing: 9) {
			HStack(alignment: .firstTextBaseline, spacing: 10) {
				Text("Unified Memory")
					.font(.system(size: 14, weight: .semibold))
				PressurePill(pressure: pressure)
				if let banner = model.banner {
					Text(banner)
						.font(.system(size: 11, weight: .medium))
						.foregroundStyle(UI.ok)
						.padding(.horizontal, 7)
						.padding(.vertical, 2)
						.background(Capsule().fill(UI.ok.opacity(0.14)))
				}
				Spacer()
				HStack(spacing: 4) {
					Text(formatGiB(used))
						.font(.system(size: 12.5, weight: .semibold))
						.foregroundStyle(.primary)
					Text("used · \(formatGiB(free)) free of \(formatGiB(total))")
						.font(.system(size: 11.5))
						.foregroundStyle(.secondary)
				}
				.monospacedDigit()
			}

			SegmentedMemoryBar(
				wired: wired,
				apps: apps,
				compressed: comp,
				cached: cached,
				total: total,
				metalLimitGiB: previewMetal,
				height: 8
			)

			HStack(spacing: 14) {
				LegendDot(color: UI.memWired, label: "Wired (GPU/Kernel)", value: formatGiB(wired))
				LegendDot(color: UI.memApps, label: "Apps", value: formatGiB(apps))
				LegendDot(color: UI.memCompressed, label: "Compressed", value: formatGiB(comp))
				LegendDot(color: UI.memCache, label: "File Cache", value: formatGiB(cached))
				Spacer()
			}

			ProcessMetalLimitBar(model: model)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 13)
	}

	private var toolbarRow: some View {
		HStack(spacing: 8) {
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
				TextField("Filter processes…", text: $model.searchText)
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
			.frame(minWidth: 110, maxWidth: .infinity)
			.background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))

			Button("Clean RAM") { model.cleanRAM(deep: false) }
				.controlSize(.small)
				.fixedSize()
				.disabled(model.controller.busy != nil)
				.help("Stops idle Apple daemons, trims volatile app caches (when safe), and purges file cache.")

			Button("Deep Clean") { model.cleanRAM(deep: true) }
				.controlSize(.small)
				.fixedSize()
				.disabled(model.controller.busy != nil)
				.help("Forces a 2-second non-allocating memory pressure trim across all apps + Apple daemons + purge.")

			Button("Quit Apps") { model.quitNonEssentialApps() }
				.controlSize(.small)
				.fixedSize()
				.disabled(model.reclaimableAppsGiB < 0.05 || model.controller.busy != nil)
				.help("Quits all non-protected desktop apps while keeping protected terminals and running LLM servers.")

			Button { model.refresh(force: true) } label: {
				Image(systemName: "arrow.clockwise")
					.font(.system(size: 11))
			}
			.controlSize(.small)
			.help("Refresh process list")
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
	}

	private var tableColumnHeader: some View {
		HStack(spacing: 10) {
			Text("PROCESS")
				.padding(.leading, 34)
			Spacer()
			Text("CPU")
				.frame(width: 58, alignment: .trailing)
				.help("Percent of total system CPU across \(ProcessInfo.processInfo.activeProcessorCount) logical cores (100% = all cores busy).")
			Text("MEMORY")
				.frame(width: 82, alignment: .trailing)
				.help("Physical memory footprint (RAM + Metal/GPU buffers + compressed), matching Activity Monitor.")
			Text("ACTION")
				.frame(width: 92, alignment: .trailing)
		}
		.font(.system(size: 10, weight: .semibold))
		.foregroundStyle(.tertiary)
		.padding(.horizontal, 16)
		.padding(.vertical, 5)
		.background(Color.primary.opacity(0.02))
	}

	private var processList: some View {
		let items = model.filteredItems
		let maxGiB = max(items.first?.rss_gib ?? 1, 1)
		return Group {
			if items.isEmpty {
				VStack(spacing: 6) {
					Spacer()
					Text(model.loading ? "Inspecting memory…" : "No matching processes")
						.font(.system(size: 12.5, weight: .medium))
						.foregroundStyle(.secondary)
					if !model.loading && (!model.searchText.isEmpty || model.filterTab != .all) {
						Text("Clear the filter or switch tabs to see all memory consumers.")
							.font(.system(size: 11))
							.foregroundStyle(.tertiary)
					}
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
							Divider().padding(.leading, 50)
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
			Text("\(model.filteredItems.count) items · Reclaimable: ~\(formatGiB(appsGiB)) apps + \(formatGiB(cached)) cache")
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.monospacedDigit()
			Spacer()
			Text("Protected terminals & LLM servers stay safe")
				.font(.system(size: 11))
				.foregroundStyle(.tertiary)
		}
		.padding(.horizontal, 16)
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
						.font(.system(size: 12.5, weight: .medium))
						.lineLimit(1)
					if item.kind == "engine" {
						TagBadge(text: "LLM", color: UI.memWired)
					} else if item.is_heavy {
						TagBadge(text: "Heavy", color: UI.warn)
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

			Text(cpuText)
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
				.monospacedDigit()
				.frame(width: 58, alignment: .trailing)
				.help(cpuHelp)

			VStack(alignment: .trailing, spacing: 3) {
				Text(formatGiB(item.rss_gib))
					.font(.system(size: 12, weight: .semibold))
					.foregroundStyle(item.is_heavy ? UI.warn : .primary)
					.monospacedDigit()
				GeometryReader { geo in
					ZStack(alignment: .leading) {
						Capsule().fill(Color.primary.opacity(0.08))
						Capsule()
							.fill(barColor)
							.frame(width: max(3, geo.size.width * min(1, item.rss_gib / max(maxGiB, 0.1))))
					}
				}
				.frame(width: 74, height: 3.5)
			}
			.frame(width: 82, alignment: .trailing)
			.help(memoryHelp)

			actionButtons
				.frame(width: 92, alignment: .trailing)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 7)
		.background(hovered ? Color.primary.opacity(0.04) : Color.clear)
		.onHover { hovered = $0 }
		.help("\(memoryHelp)\n\(item.command)")
	}

	private var memoryHelp: String {
		var parts = ["Footprint: \(formatGiB(item.rss_gib))"]
		if let res = item.resident_gib {
			parts.append("Resident RAM: \(formatGiB(res))")
		}
		if let wired = item.wired_gib, wired >= 0.05 {
			parts.append("Wired GPU/Kernel: \(formatGiB(wired))")
		}
		if let peak = item.peak_gib, peak > item.rss_gib + 0.25 {
			parts.append("Peak: \(formatGiB(peak))")
		}
		return parts.joined(separator: " · ")
	}

	private var cpuCores: Double {
		Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
	}

	/// `ps` reports %CPU per core; display the share of total system CPU clamped to 100% like Activity Monitor.
	private var cpuTotalPct: Double {
		min(100.0, item.cpu_pct / cpuCores)
	}

	private var cpuText: String {
		guard item.cpu_pct >= 0.5 else { return "–" }
		if cpuTotalPct >= 10 { return String(format: "%.0f%%", cpuTotalPct) }
		if cpuTotalPct >= 0.1 { return String(format: "%.1f%%", cpuTotalPct) }
		return "<0.1%"
	}

	private var cpuHelp: String {
		guard item.cpu_pct >= 0.5 else { return "CPU: idle (<0.5% of one core)" }
		return String(format: "%.2f cores of %.0f (%.0f%% of one core, %.1f%% of total CPU)",
			item.cpu_pct / 100, cpuCores, item.cpu_pct, cpuTotalPct)
	}

	private var barColor: Color {
		if item.kind == "engine" { return UI.memWired }
		if item.is_heavy { return UI.warn }
		return .secondary.opacity(0.65)
	}

	@ViewBuilder
	private var rowIcon: some View {
		if item.kind == "engine", let engKey = item.engine, let eng = EngineID(rawValue: engKey) {
			EngineBadgeIcon(engine: eng)
		} else if let path = item.bundle_path, let img = AppIconCache.icon(forPath: path) {
			Image(nsImage: img)
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else if item.is_heavy {
			Image(systemName: "exclamationmark.triangle.fill")
				.font(.system(size: 14))
				.foregroundStyle(UI.warn)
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
					.help(item.kind == "app" ? "Quit \(item.name) gracefully (restores via Reopen Apps)" : "Send SIGTERM to pid \(item.pid)")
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
		case "critical": return UI.danger
		case "warn": return UI.warn
		default: return UI.ok
		}
	}

	var body: some View {
		HStack(spacing: 4) {
			Circle().fill(color).frame(width: 6, height: 6)
			Text("Pressure: \(pressure.capitalized)")
				.font(.system(size: 10.5, weight: .medium))
		}
		.foregroundStyle(color == UI.ok ? .secondary : color)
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
			Circle().fill(color).frame(width: 6.5, height: 6.5)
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
			.padding(.horizontal, 5.5)
			.padding(.vertical, 1.5)
			.background(Capsule().fill(color.opacity(0.14)))
	}
}

private struct ProcessMetalLimitBar: View {
	@ObservedObject var model: ProcessManagerModel

	var body: some View {
		let isCustom = model.effectiveMetalMB > 0
		let isDirty = model.metalHasUnsavedChange
		let shownGiB = Int((isDirty ? model.metalDraftGiB : model.effectiveMetalGiB).rounded())
		let osReserveGiB = max(0, MetalLimit.totalGiB - shownGiB)
		let isCaution = shownGiB > MetalLimit.cautionGiB
		let milestoneTicks: [Double] = [64, 128, 192, Double(MetalLimit.cautionGiB)]
			.filter { $0 >= Double(MetalLimit.minGiB) && $0 <= Double(MetalLimit.maxGiB) }

		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 1.5) {
				Text("Metal Working Set Limit")
					.font(.system(size: 11, weight: .medium))
				Text(!isCustom && !isDirty
					? "Auto · \(shownGiB) GB (\(osReserveGiB) GB OS)"
					: "\(shownGiB) GB · \(osReserveGiB) GB OS")
					.font(.system(size: 10.5, weight: (isCaution || isDirty) ? .semibold : .regular))
					.foregroundStyle(isCaution ? UI.warn : (isDirty ? Color.accentColor : .secondary))
					.monospacedDigit()
			}
			.frame(width: 175, alignment: .leading)

			SmoothSlider(
				value: model.metalDraftGiB,
				range: Double(MetalLimit.minGiB)...Double(MetalLimit.maxGiB),
				step: 4,
				accentColor: isCaution ? UI.warn : .accentColor,
				ticks: milestoneTicks,
				onChange: { model.updateMetalDraft($0) }
			)
			.frame(height: 20)

			HStack(spacing: 4) {
				ForEach(MetalLimit.presetsGiB, id: \.self) { gb in
					let selected = !isDirty && model.effectiveMetalMB == gb * 1024
					Button("\(gb)G") { model.updateMetalDraft(Double(gb)) }
						.controlSize(.mini)
						.buttonStyle(.bordered)
						.tint(selected ? .accentColor : nil)
				}
				Button("Auto") { model.applyMetalLimit(gib: nil) }
					.controlSize(.mini)
					.buttonStyle(.bordered)
					.tint(!isCustom && !isDirty ? .accentColor : nil)
					.disabled((!isCustom && !isDirty) || model.applyingMetal)
				if isDirty {
					Button("Apply") { model.applyMetalLimit(gib: shownGiB) }
						.controlSize(.mini)
						.buttonStyle(.borderedProminent)
						.disabled(model.applyingMetal)
				} else {
					Button("Apply") {}
						.controlSize(.mini)
						.buttonStyle(.bordered)
						.disabled(true)
				}
			}
		}
		.padding(.top, 3)
		.help("Drag slider or pick a preset, then click Apply to set sysctl iogpu.wired_limit_mb (persisted across reboots). Closing the window discards unsaved edits.")
	}
}

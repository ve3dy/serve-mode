// Native "Models" window for searching, filtering, sorting, and selecting local LLM models
// across all installed engines (virtualized LazyVStack built to handle hundreds of models).
import AppKit
import SwiftUI

@MainActor
final class ModelsWindowState: ObservableObject {
	@Published var engineFilter: EngineID? = nil // nil = All
	@Published var searchText = ""
	@Published var sortOrder: ModelSortOrder = .selectedFirst
	@Published var focusSearchNonce = 0

	// Memoized derived catalog snapshot (recomputed only when inputs change).
	private(set) var cachedAllEntries: [ModelCatalogEntry] = []
	private(set) var cachedFilteredEntries: [ModelCatalogEntry] = []
	private(set) var cachedTotalDiskGiB: Double = 0
	private(set) var cachedShownDiskGiB: Double = 0
	private(set) var cachedSelectedCount: Int = 0
	private var lastStatus: Status?
	private var lastSelected: [EngineID: [String]] = [:]
	private var lastFilter: EngineID?
	private var lastSearch = ""
	private var lastSort: ModelSortOrder = .selectedFirst
	private var hasSnapshot = false

	func refreshDerived(from controller: Controller) {
		let st = controller.status
		let sel = controller.selectedModels
		if hasSnapshot,
		   lastStatus == st,
		   lastSelected == sel,
		   lastFilter == engineFilter,
		   lastSearch == searchText,
		   lastSort == sortOrder {
			return
		}
		hasSnapshot = true
		lastStatus = st
		lastSelected = sel
		lastFilter = engineFilter
		lastSearch = searchText
		lastSort = sortOrder

		guard let status = st else {
			cachedAllEntries = []
			cachedFilteredEntries = []
			cachedTotalDiskGiB = 0
			cachedShownDiskGiB = 0
			cachedSelectedCount = 0
			return
		}

		let visible = status.visibleEngines
		var all: [ModelCatalogEntry] = []
		for eng in visible {
			let chosen = Set(sel[eng] ?? controller.baselineModels(for: eng, in: status))
			let live = Set(status.isAnswering(eng) ? status.models(for: eng) : [])
			for m in status.availableModels(for: eng) {
				all.append(ModelCatalogEntry(
					engine: eng,
					model: m,
					isSelected: chosen.contains(m.id),
					isLive: live.contains(m.id)
				))
			}
		}

		let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		let tokens = q.split(separator: " ").map(String.init)
		var list = all.filter { entry in
			if let ef = engineFilter, entry.engine != ef { return false }
			guard !tokens.isEmpty else { return true }
			let haystack = "\(entry.model.name) \(entry.model.id) \(entry.engine.displayName) \(entry.engine.rawValue)".lowercased()
			return tokens.allSatisfy { haystack.contains($0) }
		}

		switch sortOrder {
		case .selectedFirst:
			list.sort { a, b in
				if a.isLive != b.isLive { return a.isLive }
				if a.isSelected != b.isSelected { return a.isSelected }
				let cmp = a.model.name.localizedCaseInsensitiveCompare(b.model.name)
				if cmp != .orderedSame { return cmp == .orderedAscending }
				return a.engine.rawValue < b.engine.rawValue
			}
		case .nameAsc:
			list.sort { a, b in
				let cmp = a.model.name.localizedCaseInsensitiveCompare(b.model.name)
				if cmp != .orderedSame { return cmp == .orderedAscending }
				return a.engine.rawValue < b.engine.rawValue
			}
		case .sizeDesc:
			list.sort { a, b in
				if a.model.size_gib != b.model.size_gib { return a.model.size_gib > b.model.size_gib }
				return a.model.name.localizedCaseInsensitiveCompare(b.model.name) == .orderedAscending
			}
		case .sizeAsc:
			list.sort { a, b in
				if a.model.size_gib != b.model.size_gib { return a.model.size_gib < b.model.size_gib }
				return a.model.name.localizedCaseInsensitiveCompare(b.model.name) == .orderedAscending
			}
		}

		cachedAllEntries = all
		cachedFilteredEntries = list
		cachedTotalDiskGiB = Self.diskFootprintGiB(for: all)
		cachedShownDiskGiB = Self.diskFootprintGiB(for: list)
		cachedSelectedCount = all.filter(\.isSelected).count
	}

	private static func diskFootprintGiB(for entries: [ModelCatalogEntry]) -> Double {
		var seenPaths = Set<String>()
		var total = 0.0
		for e in entries {
			if !e.model.path.isEmpty {
				if seenPaths.contains(e.model.path) { continue }
				seenPaths.insert(e.model.path)
			}
			total += e.model.size_gib
		}
		return total
	}
}

enum ModelSortOrder: String, CaseIterable, Identifiable {
	case selectedFirst = "Selected first"
	case nameAsc = "Name (A–Z)"
	case sizeDesc = "Largest first"
	case sizeAsc = "Smallest first"

	var id: String { rawValue }
}

@MainActor
final class ModelsWindow {
	static let shared = ModelsWindow()
	private var managed: ManagedWindow<ModelsView>?
	private let state = ModelsWindowState()

	func show(controller: Controller, engine: EngineID? = nil, focusSearch: Bool = false) {
		state.engineFilter = engine
		if focusSearch {
			state.focusSearchNonce += 1
		}
		if managed == nil {
			managed = ManagedWindow(
				title: "Models",
				size: NSSize(width: 760, height: 560),
				autosaveName: "ServeModeModels",
				onShow: { controller.refresh(light: false) },
				onClose: { controller.discardUnsavedDrafts() },
				onVisibilityChange: { controller.setSurfaceVisible("models", visible: $0) }
			) { [state] in
				ModelsView(controller: controller, state: state)
			}
		}
		managed?.show()
	}
}

struct ModelCatalogEntry: Identifiable, Equatable {
	let engine: EngineID
	let model: ModelInfo
	let isSelected: Bool
	let isLive: Bool

	var id: String { "\(engine.rawValue)::\(model.id)" }
}

struct ModelsView: View {
	@ObservedObject var controller: Controller
	@ObservedObject var state: ModelsWindowState
	@FocusState private var searchFocused: Bool
	@State private var banner: String?

	private var visibleEngines: [EngineID] {
		controller.status?.visibleEngines ?? EngineID.allCases
	}

	private var engineCounts: [(engine: EngineID, count: Int)] {
		guard let status = controller.status else { return [] }
		return visibleEngines.compactMap { eng in
			let c = status.availableModels(for: eng).count
			return c > 0 ? (eng, c) : nil
		}
	}

	/// Engine currently in scope (explicit filter chip, or the sole installed engine with models).
	private var scopedEngine: EngineID? {
		if let ef = state.engineFilter { return ef }
		return engineCounts.count == 1 ? engineCounts[0].engine : nil
	}

	/// Installed engines with models that support concurrent multi-model serving.
	private var multiCapableEngines: [EngineID] {
		engineCounts.map(\.engine).filter(\.supportsMultiModel)
	}

	private var showFilterBar: Bool {
		engineCounts.count > 1 || (scopedEngine?.supportsMultiModel == true)
	}

	var body: some View {
		let _ = state.refreshDerived(from: controller)
		let entries = state.cachedAllEntries
		let shown = state.cachedFilteredEntries
		let totalDisk = state.cachedTotalDiskGiB
		let shownDisk = state.cachedShownDiskGiB
		let selectedTotal = state.cachedSelectedCount

		VStack(spacing: 0) {
			headerBar(totalCount: entries.count, totalDiskGiB: totalDisk, selectedCount: selectedTotal)
			Divider()
			searchToolbar
			if showFilterBar {
				engineFilterStrip(totalCount: entries.count)
			}
			Divider()
			columnHeader
			Divider()
			modelList(allCount: entries.count, shown: shown)
			Divider()
			footerBar(allCount: entries.count, shownCount: shown.count, shownDiskGiB: shownDisk)
		}
		.frame(minWidth: 660, minHeight: 440)
		.onChange(of: state.focusSearchNonce) { _, _ in
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
				searchFocused = true
			}
		}
		.onAppear {
			if state.focusSearchNonce > 0 {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
					searchFocused = true
				}
			}
		}
		.background(
			Button("") { searchFocused = true }
				.keyboardShortcut("f", modifiers: .command)
				.opacity(0)
				.frame(width: 0, height: 0)
		)
	}

	private func headerBar(totalCount: Int, totalDiskGiB: Double, selectedCount: Int) -> some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 8) {
					Text("Local Models")
						.font(.system(size: 14, weight: .semibold))
					if let banner {
						Text(banner)
							.font(.system(size: 11, weight: .medium))
							.foregroundStyle(UI.ok)
							.padding(.horizontal, 7)
							.padding(.vertical, 2)
							.background(Capsule().fill(UI.ok.opacity(0.14)))
					}
				}
				Text(totalCount == 0
					? "No local model directories discovered yet"
					: "\(totalCount) model\(totalCount == 1 ? "" : "s") · \(formatStorageGiB(totalDiskGiB)) on disk · \(selectedCount) selected")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}

			Spacer(minLength: 10)

			if controller.hasPendingRunnerChanges {
				let plan = controller.pendingChangePlan
				let est = controller.estimatedSelectedGiB
				let limit = controller.effectiveMetalGiB
				let overBudget = !plan.isStopOnly && !plan.target.isEmpty && est > limit

				if overBudget {
					Text("Est. ~\(Int(est.rounded())) / \(Int(limit.rounded())) GB")
						.font(.system(size: 11, weight: .semibold))
						.foregroundStyle(UI.danger)
						.monospacedDigit()
				}

				if !plan.isStopOnly && !plan.target.isEmpty {
					Toggle("Keep apps", isOn: Binding(
						get: { controller.keepAppsOnApply },
						set: { controller.setKeepApps($0) }
					))
					.toggleStyle(.checkbox)
					.controlSize(.small)
					.font(.system(size: 11))
					.disabled(overBudget || controller.busy != nil)
					.help("Keep desktop apps open (purges file cache only) instead of quitting them.")
				}

				Button("Reset") { controller.resetSelection() }
					.controlSize(.small)
					.buttonStyle(.bordered)
					.disabled(controller.busy != nil)

				Button(plan.actionTitle) { controller.applySelection() }
					.controlSize(.small)
					.buttonStyle(.borderedProminent)
					.tint(plan.isStopOnly ? UI.danger : nil)
					.disabled(controller.busy != nil || overBudget)
					.help(overBudget
						? "Estimated ~\(Int(est.rounded())) GB exceeds the \(Int(limit.rounded())) GB Metal limit. Unselect a model or engine."
						: (plan.isStopOnly ? plan.stopSummary : "Apply runner and model changes"))
			} else if let busy = controller.busy {
				HStack(spacing: 5) {
					ProgressView().controlSize(.mini)
					Text(busy).font(.system(size: 11)).foregroundStyle(.secondary)
				}
			}

			Button { controller.refresh() } label: {
				Image(systemName: "arrow.clockwise")
					.font(.system(size: 11))
			}
			.controlSize(.small)
			.help("Rescan local model directories")
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
	}

	private var searchToolbar: some View {
		HStack(spacing: 8) {
			HStack(spacing: 6) {
				Image(systemName: "magnifyingglass")
					.font(.system(size: 11.5))
					.foregroundStyle(.secondary)
				TextField("Search models, repo IDs, or quantization… (⌘F)", text: $state.searchText)
					.textFieldStyle(.plain)
					.font(.system(size: 12))
					.focused($searchFocused)
				if !state.searchText.isEmpty {
					Button { state.searchText = "" } label: {
						Image(systemName: "xmark.circle.fill")
							.font(.system(size: 11.5))
							.foregroundStyle(.secondary)
					}
					.buttonStyle(.plain)
					.help("Clear search")
				}
			}
			.padding(.horizontal, 9)
			.padding(.vertical, 5.5)
			.frame(maxWidth: .infinity)
			.background(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.fill(Color.primary.opacity(0.06))
			)

			Picker("Sort", selection: $state.sortOrder) {
				ForEach(ModelSortOrder.allCases) { order in
					Text(order.rawValue).tag(order)
				}
			}
			.pickerStyle(.menu)
			.controlSize(.small)
			.labelsHidden()
			.fixedSize()
			.help("Sort model list")
		}
		.padding(.horizontal, 16)
		.padding(.top, 9)
		.padding(.bottom, showFilterBar ? 6 : 9)
	}

	private func engineFilterStrip(totalCount: Int) -> some View {
		HStack(spacing: 10) {
			if engineCounts.count > 1 {
				ScrollView(.horizontal, showsIndicators: false) {
					HStack(spacing: 5) {
						FilterChip(
							label: "All",
							count: totalCount,
							selected: state.engineFilter == nil
						) { state.engineFilter = nil }

						ForEach(engineCounts, id: \.engine) { item in
							FilterChip(
								label: item.engine.displayName,
								count: item.count,
								selected: state.engineFilter == item.engine
							) { state.engineFilter = item.engine }
						}
					}
				}
			} else {
				Spacer(minLength: 0)
			}

			if let eng = scopedEngine, eng.supportsMultiModel {
				multiModelToggle(for: eng)
			} else if state.engineFilter == nil, !multiCapableEngines.isEmpty {
				multiModelMenu
			}
		}
		.padding(.horizontal, 16)
		.padding(.bottom, 8)
	}

	private func multiModelToggle(for engine: EngineID) -> some View {
		let active = controller.isMultiModelActive(for: engine)
		return HStack(spacing: 6) {
			Text("Multi-model")
				.font(.system(size: 11, weight: .medium))
				.foregroundStyle(.secondary)
			Toggle("", isOn: Binding(
				get: { controller.isMultiModelActive(for: engine) },
				set: { controller.setMultiModel($0, for: engine) }
			))
			.labelsHidden()
			.toggleStyle(.switch)
			.controlSize(.mini)
			.disabled(controller.busy != nil || controller.isTransitioning)
		}
		.fixedSize()
		.help(active
			? "Serving multiple \(engine.displayName) models at once. Turn off for single-click switching."
			: "Turn on to serve multiple \(engine.displayName) models concurrently (within the \(Int(controller.effectiveMetalGiB.rounded())) GB Metal limit).")
	}

	private var multiModelMenu: some View {
		let activeEngines = multiCapableEngines.filter { controller.isMultiModelActive(for: $0) }
		let labelText = activeEngines.isEmpty
			? "Multi-model"
			: "Multi-model · \(activeEngines.count)"
		return Menu {
			ForEach(multiCapableEngines) { eng in
				let isOn = controller.isMultiModelActive(for: eng)
				Button {
					controller.setMultiModel(!isOn, for: eng)
				} label: {
					if isOn {
						Label(eng.displayName, systemImage: "checkmark")
					} else {
						Text(eng.displayName)
					}
				}
			}
		} label: {
			Text(labelText)
				.font(.system(size: 11, weight: activeEngines.isEmpty ? .regular : .semibold))
				.foregroundStyle(activeEngines.isEmpty ? Color.primary.opacity(0.85) : Color.accentColor)
		}
		.menuStyle(.borderlessButton)
		.fixedSize()
		.disabled(controller.busy != nil || controller.isTransitioning)
		.padding(.horizontal, 9)
		.padding(.vertical, 3.5)
		.background(
			Capsule().fill(activeEngines.isEmpty ? Color.primary.opacity(0.05) : Color.accentColor.opacity(0.15))
		)
		.help("Toggle serving multiple models concurrently per engine (\(multiCapableEngines.map(\.displayName).joined(separator: ", ")))")
	}

	private var columnHeader: some View {
		HStack(spacing: 10) {
			Text("MODEL")
				.padding(.leading, 24)
			Spacer()
			Text("ENGINE")
				.frame(width: 106, alignment: .leading)
			Text("SIZE")
				.frame(width: 74, alignment: .trailing)
			Text("ACTIONS")
				.frame(width: 58, alignment: .trailing)
		}
		.font(.system(size: 10, weight: .semibold))
		.foregroundStyle(.tertiary)
		.padding(.horizontal, 16)
		.padding(.vertical, 5)
		.background(Color.primary.opacity(0.02))
	}

	private func modelList(allCount: Int, shown: [ModelCatalogEntry]) -> some View {
		Group {
			if allCount == 0 {
				VStack(spacing: 6) {
					Spacer()
					Text("No local models found")
						.font(.system(size: 13, weight: .medium))
						.foregroundStyle(.secondary)
					Text("Models downloaded into Darkbloom, oMLX, Splash, Sushi, TensorFold, or MLX-Serve appear here automatically.")
						.font(.system(size: 11.5))
						.foregroundStyle(.tertiary)
						.multilineTextAlignment(.center)
						.frame(maxWidth: 420)
					Button("Open Engines") { controller.openEngines() }
						.controlSize(.small)
						.buttonStyle(.bordered)
						.padding(.top, 4)
					Spacer()
				}
				.frame(maxWidth: .infinity)
			} else if shown.isEmpty {
				VStack(spacing: 6) {
					Spacer()
					Text("No matching models")
						.font(.system(size: 12.5, weight: .medium))
						.foregroundStyle(.secondary)
					Text("Try a different name, repo ID, or quantization tag, or clear the active filter.")
						.font(.system(size: 11))
						.foregroundStyle(.tertiary)
					Button("Clear Filters") {
						state.searchText = ""
						state.engineFilter = nil
					}
					.controlSize(.small)
					.buttonStyle(.bordered)
					.padding(.top, 2)
					Spacer()
				}
				.frame(maxWidth: .infinity)
			} else {
				ScrollView {
					LazyVStack(spacing: 0) {
						ForEach(shown) { entry in
							let multiActive = controller.isMultiModelActive(for: entry.engine)
							let allowed = entry.isSelected || controller.canAddModel(entry.model.id, to: entry.engine)
							let proj = allowed ? nil : controller.projectedBudgetIfAdding(entry.model.id, to: entry.engine)
							ModelTableRow(
								entry: entry,
								multiModelActive: multiActive,
								overBudget: !allowed,
								projectedGiB: proj,
								metalLimitGiB: controller.effectiveMetalGiB,
								onToggle: { controller.toggleModel(entry.model.id, for: entry.engine) },
								onCopyID: { copyModelID(entry.model) },
								onReveal: { revealInFinder(entry.model.path) }
							)
							.disabled(controller.busy != nil || controller.isTransitioning)
							Divider().padding(.leading, 40)
						}
					}
				}
			}
		}
	}

	private func footerBar(allCount: Int, shownCount: Int, shownDiskGiB: Double) -> some View {
		HStack(spacing: 10) {
			if shownCount == allCount {
				Text("\(allCount) model\(allCount == 1 ? "" : "s") · \(formatStorageGiB(shownDiskGiB)) on disk")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			} else {
				Text("Showing \(shownCount) of \(allCount) models · \(formatStorageGiB(shownDiskGiB)) shown")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}
			Spacer()
			Text("Click a row to select · ⌘F to search")
				.font(.system(size: 11))
				.foregroundStyle(.tertiary)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
	}

	private func copyModelID(_ model: ModelInfo) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(model.id, forType: .string)
		showBanner("Copied ID")
	}

	private func revealInFinder(_ path: String) {
		guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
		NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
	}

	private func showBanner(_ text: String) {
		banner = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
			if banner == text { banner = nil }
		}
	}
}

private struct FilterChip: View {
	let label: String
	let count: Int
	let selected: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 4) {
				Text(label)
					.font(.system(size: 11, weight: selected ? .semibold : .regular))
				Text("\(count)")
					.font(.system(size: 10, weight: .medium))
					.foregroundStyle(selected ? Color.accentColor.opacity(0.9) : Color.secondary.opacity(0.8))
					.monospacedDigit()
			}
			.foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
			.padding(.horizontal, 9)
			.padding(.vertical, 3.5)
			.background(
				Capsule().fill(
					selected
						? Color.accentColor.opacity(0.15)
						: Color.primary.opacity(hovered ? 0.08 : 0.045)
				)
			)
		}
		.buttonStyle(.plain)
		.onHover { hovered = $0 }
	}
}

private struct ModelTableRow: View {
	let entry: ModelCatalogEntry
	let multiModelActive: Bool
	let overBudget: Bool
	let projectedGiB: Double?
	let metalLimitGiB: Double
	let onToggle: () -> Void
	let onCopyID: () -> Void
	let onReveal: () -> Void
	@State private var hovered = false

	private var hasPathOnDisk: Bool {
		!entry.model.path.isEmpty
	}

	private var sizeText: String {
		let s = entry.model.size_gib
		if s <= 0 { return "–" }
		return String(format: "%.1f GB", s)
	}

	private var rowHelp: String {
		if overBudget, let proj = projectedGiB {
			return "Adding \(entry.model.name) needs ~\(Int(proj.rounded())) GB, exceeding the \(Int(metalLimitGiB.rounded())) GB Metal limit. Unselect another model or turn off Multi-model."
		}
		if multiModelActive {
			return entry.isSelected ? "Unselect \(entry.model.name)" : "Add \(entry.model.name) to \(entry.engine.displayName)"
		}
		if entry.engine.supportsMultiModel {
			return "Switch \(entry.engine.displayName) to \(entry.model.name) (enable Multi-model to serve multiple at once)"
		}
		return "Serve \(entry.model.name) (\(entry.engine.displayName) serves one model at a time)"
	}

	var body: some View {
		HStack(spacing: 10) {
			Button {
				if !overBudget { onToggle() }
			} label: {
				HStack(spacing: 10) {
					Image(systemName: multiModelActive
						? (entry.isSelected ? "checkmark.circle.fill" : "circle")
						: (entry.isSelected ? "largecircle.fill.circle" : "circle"))
						.font(.system(size: 13))
						.foregroundStyle(entry.isSelected ? Color.accentColor : Color.secondary.opacity(overBudget ? 0.36 : 0.5))
						.frame(width: 14)

					VStack(alignment: .leading, spacing: 2) {
						HStack(spacing: 6) {
							Text(entry.model.name)
								.font(.system(size: 12.5, weight: entry.isSelected ? .semibold : .medium))
								.foregroundStyle(overBudget ? Color.primary.opacity(0.56) : Color.primary)
								.lineLimit(1)
								.truncationMode(.middle)

							if entry.isLive {
								ModelTagBadge(text: "Active", color: UI.ok)
							} else if entry.isSelected {
								ModelTagBadge(text: "Selected", color: .accentColor)
							} else if overBudget {
								ModelTagBadge(text: "Exceeds RAM", color: UI.warn)
							}
						}

						if entry.model.id != entry.model.name {
							Text(entry.model.id)
								.font(.system(size: 10.5))
								.foregroundStyle(overBudget ? Color.secondary.opacity(0.72) : Color.secondary)
								.lineLimit(1)
								.truncationMode(.middle)
						}
					}

					Spacer(minLength: 8)
				}
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.help(rowHelp)

			HStack(spacing: 6) {
				EngineBadgeIcon(engine: entry.engine)
					.frame(width: 18, height: 18)
					.opacity(overBudget ? 0.65 : 1)
				Text(entry.engine.displayName)
					.font(.system(size: 11.5))
					.foregroundStyle(overBudget ? Color.secondary.opacity(0.72) : Color.secondary)
					.lineLimit(1)
			}
			.frame(width: 106, alignment: .leading)

			Text(sizeText)
				.font(.system(size: 11.5, weight: .medium))
				.foregroundStyle(overBudget ? Color.secondary.opacity(0.8) : Color.secondary)
				.monospacedDigit()
				.frame(width: 74, alignment: .trailing)

			HStack(spacing: 8) {
				Button(action: onCopyID) {
					Image(systemName: "doc.on.doc")
						.font(.system(size: 11.5))
				}
				.buttonStyle(.borderless)
				.foregroundStyle(.secondary)
				.help("Copy model ID (\(entry.model.id))")

				Button(action: onReveal) {
					Image(systemName: "folder")
						.font(.system(size: 11.5))
				}
				.buttonStyle(.borderless)
				.foregroundStyle(hasPathOnDisk ? .secondary : .quaternary)
				.disabled(!hasPathOnDisk)
				.help(hasPathOnDisk ? "Reveal in Finder (\(entry.model.path))" : "Model path not on disk")
			}
			.frame(width: 58, alignment: .trailing)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 7.5)
		.background(entry.isSelected ? Color.accentColor.opacity(hovered ? 0.10 : 0.06) : (hovered && !overBudget ? Color.primary.opacity(0.035) : Color.clear))
		.onHover { hovered = $0 }
	}
}

private struct ModelTagBadge: View {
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

private func formatStorageGiB(_ gib: Double) -> String {
	if gib >= 1024.0 {
		return String(format: "%.2f TB", gib / 1024.0)
	}
	if gib >= 10.0 {
		return "\(Int(gib.rounded())) GB"
	}
	return String(format: "%.1f GB", max(0, gib))
}

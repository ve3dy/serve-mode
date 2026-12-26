// App state and actions, shared by the popover and the Memory & Processes window.
import AppKit
import Combine
struct RunnerChangePlan: Equatable {
	let target: [EngineID]
	let toStart: [EngineID]
	let toStop: [EngineID]
	let toReload: [EngineID]

	var isEmpty: Bool { toStart.isEmpty && toStop.isEmpty && toReload.isEmpty }
	var isStopOnly: Bool { toStart.isEmpty && toReload.isEmpty && !toStop.isEmpty }
	var isStoppingAll: Bool { isStopOnly && target.isEmpty }

	var actionTitle: String {
		if isStoppingAll {
			return toStop.count == 1 ? "Stop \(toStop[0].displayName)" : "Stop All"
		}
		if isStopOnly {
			return toStop.count == 1 ? "Stop \(toStop[0].displayName)" : "Stop \(toStop.count) Engines"
		}
		if toStop.isEmpty && toReload.isEmpty {
			if toStart.count == 1 { return "Start \(toStart[0].displayName)" }
			return target.count == toStart.count ? "Co-serve \(toStart.count)" : "Start \(toStart.count) Engines"
		}
		if toStart.isEmpty && toStop.isEmpty {
			if toReload.count == 1 { return "Reload \(toReload[0].displayName)" }
			return "Reload \(toReload.count) Engines"
		}
		if !toStart.isEmpty && !toStop.isEmpty && toReload.isEmpty && toStart.count == 1 && target.count == 1 {
			return "Switch to \(toStart[0].displayName)"
		}
		return "Apply Changes"
	}

	var stopSummary: String {
		if isStoppingAll {
			return toStop.count == 1 ? "Stops \(toStop[0].displayName)" : "Stops all running engines"
		}
		let names = toStop.map(\.displayName).joined(separator: ", ")
		if target.count == 1 {
			return "Stops \(names) · \(target[0].displayName) stays running"
		}
		return "Stops \(names) · \(target.count) stay running"
	}
}

@MainActor
final class Controller: ObservableObject {
	@Published private(set) var status: Status?
	@Published private(set) var statusError: String?
	@Published private(set) var busy: String?
	@Published private(set) var lastClean: CleanResult?
	@Published private(set) var updateInfo: UpdateInfo?
	@Published private(set) var checkingUpdate = false
	@Published private(set) var installingUpdate = false
	@Published private(set) var updateError: String?
	@Published private(set) var updateErrorKind: String? // "check" | "install"
	@Published var autoUpdateEnabled = true
	/// Engines currently transitioning so rows & header show live spinners until ready/stopped.
	@Published private(set) var startingEngines: Set<EngineID> = []
	@Published private(set) var reloadingEngines: Set<EngineID> = []
	@Published private(set) var stoppingEngines: Set<EngineID> = []
	@Published private(set) var engineCatalog: EngineCatalog?
	@Published private(set) var loadingCatalog = false
	@Published private(set) var checkingEngineUpdates = false
	@Published private(set) var catalogError: String?
	@Published private(set) var activeInstallEngine: String?
	@Published private(set) var activeInstallMode: String? // "install" | "uninstall"
	@Published private(set) var installStepText: String?
	@Published private(set) var installLogLines: [String] = []
	@Published private(set) var installErrors: [String: String] = [:]
	@Published private(set) var engineBanner: String?
	private var installProcess: Process?
	private var installCancelled = false
	private var catalogRequestSeq = 0
	private var lastCatalogFetchAt: Date?
	private var refreshing = false
	private var pendingRefresh = false
	private var pendingRefreshFull = false
	private var lastNotifiedUpdateVersion: String?
	private var transitionTimer: Timer?
	private var transitionDeadline: Date?
	private var reloadingTargetModels: [EngineID: Set<String>] = [:]
	private var reloadingAwaitingBounce: [EngineID: Date] = [:]
	// Multi-select engine & model draft state (never clobbered by 10 s background polls while dirty).
	@Published private(set) var selectedEngines: Set<EngineID> = []
	@Published private(set) var selectionDirty = false
	@Published private(set) var selectedModels: [EngineID: [String]] = [:]
	/// Running engines with active in-memory model edits not yet written to disk or applied.
	private var draftModelEngines: Set<EngineID> = []
	/// Pre-trim multi-model drafts so toggling Multi-model OFF then back ON restores the previous selection.
	private var preSingleModelDraft: [EngineID: [String]] = [:]
	/// Supported engines with multi-model serving toggled on (OFF by default; persisted per engine).
	@Published private(set) var multiModelEngines: Set<EngineID> = {
		let raw = UserDefaults.standard.stringArray(forKey: "ServeModeMultiModelEngines") ?? []
		return Set(raw.compactMap(EngineID.init(rawValue:)).filter(\.supportsMultiModel))
	}()
	@Published var keepAppsOnApply = true
	/// Per-engine generation + timestamp protecting model clicks from in-flight stale `status` polls.
	private var modelSaveGeneration: [EngineID: Int] = [:]
	private var modelSaveInFlight: Set<EngineID> = []
	private var modelSaveQueued: [EngineID: [String]] = [:]
	private var lastModelMutationAt: [EngineID: Date] = [:]
	let client: ServeModeClient
	let prompts: UserPrompting
	let metal: MetalLimitStore
	private var metalCancellable: AnyCancellable?
	private var activeSurfaces: Set<String> = []

	var onChange: () -> Void = {}
	/// Lighter callback for live draft UI edits (slider drag) that don't need menu-bar icon redraws.
	var onDraftChange: () -> Void = {}
	var onFlash: (String) -> Void = { _ in }

	init(
		client: ServeModeClient? = nil,
		prompts: UserPrompting? = nil
	) {
		let resolvedClient = client ?? CLIServeModeClient.shared
		let resolvedPrompts = prompts ?? AppKitPrompting.shared
		self.client = resolvedClient
		self.prompts = resolvedPrompts
		self.metal = MetalLimitStore(client: resolvedClient, prompts: resolvedPrompts)
		self.metal.onDraftChange = { [weak self] in self?.onDraftChange() }
		self.metal.onCommitted = { [weak self] gib in
			guard let self else { return }
			self.onFlash(gib.map { "Metal \($0) GB" } ?? "Metal Auto")
			self.onChange()
			self.refresh(light: true)
		}
		self.metalCancellable = self.metal.objectWillChange.sink { [weak self] _ in
			self?.objectWillChange.send()
		}
	}

	var metalDraftGiB: Double { metal.draftGiB }
	var metalDraftDirty: Bool { metal.draftDirty }
	var applyingMetal: Bool { metal.applying }
	var effectiveMetalMB: Int { metal.effectiveMB }
	var effectiveMetalGiB: Double { metal.effectiveGiB }
	var metalHasUnsavedChange: Bool { metal.hasUnsavedChange }

	/// Visibility-aware telemetry tracking: hidden tray ticks run `--light` (no model catalog walk).
	var hasVisibleSurface: Bool { !activeSurfaces.isEmpty }

	func setSurfaceVisible(_ name: String, visible: Bool) {
		let wasVisible = hasVisibleSurface
		if visible {
			activeSurfaces.insert(name)
			if !wasVisible || status?.available_models == nil {
				refresh(light: false)
			}
		} else {
			activeSurfaces.remove(name)
		}
	}

	/// Adaptive background poll tick invoked by AppDelegate's 10 s timer.
	func pollTick() {
		if isTransitioning { return }
		let needFull = hasVisibleSurface || status?.available_models == nil
		refresh(light: !needFull)
	}

	var isTransitioning: Bool {
		!startingEngines.isEmpty || !reloadingEngines.isEmpty || !stoppingEngines.isEmpty
	}

	/// Canonical live/committed models for `engine` (Darkbloom uses live loaded models when running).
	func baselineModels(for engine: EngineID, in status: Status) -> [String] {
		if engine == .darkbloom, status.darkbloom_running, !status.darkbloom_loaded_models.isEmpty {
			return status.darkbloom_loaded_models
		}
		return status.selectedModels(for: engine)
	}

	/// True only when a running engine's draft model set actually differs from what it is serving.
	func hasPendingModelChange(for engine: EngineID) -> Bool {
		guard let status, status.isRunning(engine) else { return false }
		guard let draft = selectedModels[engine] else { return false }
		let baseline = baselineModels(for: engine, in: status)
		return Set(draft) != Set(baseline)
	}

	var pendingChangePlan: RunnerChangePlan {
		guard let status else {
			return RunnerChangePlan(target: [], toStart: [], toStop: [], toReload: [])
		}
		let running = status.runningEngines
		let target = EngineID.allCases.filter { selectedEngines.contains($0) }
		let toStart = target.filter { !running.contains($0) }
		let toStop = EngineID.allCases.filter { running.contains($0) && !selectedEngines.contains($0) }
		let toReload = target.filter { running.contains($0) && hasPendingModelChange(for: $0) }
		return RunnerChangePlan(target: target, toStart: toStart, toStop: toStop, toReload: toReload)
	}

	var hasPendingRunnerChanges: Bool {
		guard status != nil, !isTransitioning else { return false }
		return !pendingChangePlan.isEmpty
	}
	var estimatedSelectedGiB: Double {
		guard let status else { return 0 }
		return status.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
	}

	func refresh(light: Bool = false) {
		if refreshing {
			pendingRefresh = true
			if !light { pendingRefreshFull = true }
			return
		}
		refreshing = true
		let startedAt = Date()
		let effectiveLight = light && (status?.available_models != nil)
		client.status(light: effectiveLight) { [weak self] rawStatus, error in
			guard let self else { return }
			self.refreshing = false
			var changed = false
			if let rawStatus {
				let hasFreshCatalog = rawStatus.selected_models != nil
				let merged = rawStatus.mergingCatalog(from: self.status)
				if self.status != merged {
					self.status = merged
					changed = true
				}
				self.syncFromStatus(merged, fetchedAt: startedAt, hasFreshCatalog: hasFreshCatalog)
			}
			if self.statusError != error {
				self.statusError = error
				changed = true
			}
			if changed || self.isTransitioning {
				self.onChange()
			}
			if self.pendingRefresh {
				let runFull = self.pendingRefreshFull
				self.pendingRefresh = false
				self.pendingRefreshFull = false
				self.refresh(light: !runFull)
			}
		}
	}

	private func syncFromStatus(_ status: Status, fetchedAt: Date, hasFreshCatalog: Bool) {
		metal.sync(wiredLimitMB: status.metal_wired_limit_mb)
		if let au = status.auto_update, autoUpdateEnabled != au {
			autoUpdateEnabled = au
		}
		if !selectionDirty && !isTransitioning {
			let prevSelected = selectedEngines
			selectedEngines = status.runningEngines
			if selectedEngines != prevSelected {
				let est = status.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
				keepAppsOnApply = est < 185
			}
		}
		updateTransitionState(from: status)
		var map = selectedModels
		var multi = multiModelEngines
		for eng in EngineID.allCases {
			// Never clobber an engine with an active draft, in-flight write, or active start/reload transition.
			if draftModelEngines.contains(eng) { continue }
			if startingEngines.contains(eng) || reloadingEngines.contains(eng) { continue }
			if modelSaveInFlight.contains(eng) || modelSaveQueued[eng] != nil { continue }
			if let mutatedAt = lastModelMutationAt[eng], fetchedAt <= mutatedAt { continue }
			// `--light` omits disk `selected_models`; only sync live Darkbloom loaded models on light polls
			// so freshly saved/reloaded non-Darkbloom selections are never reverted to stale cached catalog state.
			if !hasFreshCatalog && !(eng == .darkbloom && status.darkbloom_running && !status.darkbloom_loaded_models.isEmpty) {
				if map[eng] != nil { continue }
			}
			let sel = baselineModels(for: eng, in: status)
			map[eng] = sel
			// Preserve existing multi-model setups automatically (e.g., Darkbloom serving 2+ models).
			if eng.supportsMultiModel && sel.count > 1 {
				multi.insert(eng)
			}
		}
		selectedModels = map
		if multi != multiModelEngines {
			multiModelEngines = multi
		}
	}

	private static func parseRestoringEngines(from output: String) -> Set<EngineID> {
		let prefix = "serve-mode restore "
		for rawLine in output.split(separator: "\n") {
			let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
			guard line.hasPrefix(prefix),
			      let colon = line.firstIndex(of: ":"),
			      line[colon...].contains("starting") else { continue }
			let mode = String(line[line.index(line.startIndex, offsetBy: prefix.count)..<colon])
			let normalized = mode == "dual" ? "darkbloom,omlx" : mode
			let ids = normalized.split(separator: ",").compactMap { EngineID(rawValue: String($0)) }
			if !ids.isEmpty { return Set(ids) }
		}
		return []
	}

	func restoreOnBoot() {
		client.run(["restore"]) { [weak self] result in
			guard let self else { return }
			if result.status == 0 {
				let restoring = Self.parseRestoringEngines(from: result.stdout)
				if !restoring.isEmpty && !self.isTransitioning {
					let pending = restoring.filter { self.status?.isAnswering($0) != true }
					if !pending.isEmpty {
						if !self.selectionDirty {
							self.selectedEngines.formUnion(restoring)
						}
						self.beginTransition(starting: pending, stopping: [], timeoutSecs: 180)
					}
				}
			}
			self.refresh()
		}
	}

	private func setBusy(_ label: String?) {
		busy = label
		onChange()
	}

	// MARK: Multi-select runners & models

	func toggleEngine(_ engine: EngineID) {
		if selectedEngines.contains(engine) {
			selectedEngines.remove(engine)
		} else {
			selectedEngines.insert(engine)
			// If the user previously unchecked all models on this engine, restore its live/default model(s).
			if (selectedModels[engine] ?? []).isEmpty, let s = status {
				let base = baselineModels(for: engine, in: s)
				let defaults = base.isEmpty
					? s.availableModels(for: engine).prefix(1).map(\.id)
					: base
				if !defaults.isEmpty {
					selectedModels[engine] = defaults
					lastModelMutationAt[engine] = Date()
					if s.isRunning(engine) {
						updateDraftModelTracking(for: engine, models: defaults)
					} else {
						enqueueModelSave(engine: engine, models: defaults)
					}
				}
			}
		}
		selectionDirty = (selectedEngines != (status?.runningEngines ?? []))
		// Default to keeping apps for lighter combos (< 185 GB), quitting apps for giant ~200 GB engines.
		if let s = status, !selectedEngines.isEmpty {
			let est = s.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
			keepAppsOnApply = est < 185
		}
		onChange()
	}

	/// True when `engine` supports concurrent multi-model serving and the user has toggled it on
	/// (or the engine currently has >1 selected models).
	func isMultiModelActive(for engine: EngineID) -> Bool {
		guard engine.supportsMultiModel else { return false }
		if multiModelEngines.contains(engine) { return true }
		let fallback = status.map { baselineModels(for: engine, in: $0) } ?? []
		let count = (selectedModels[engine] ?? fallback).count
		return count > 1
	}

	func setMultiModel(_ enabled: Bool, for engine: EngineID) {
		guard engine.supportsMultiModel, !isTransitioning, busy == nil else { return }
		let isRunning = status?.isRunning(engine) == true
		if enabled {
			multiModelEngines.insert(engine)
			// Restore the pre-trim multi-model selection if the user toggled OFF then right back ON.
			if let restored = preSingleModelDraft.removeValue(forKey: engine), restored.count > 1 {
				selectedModels[engine] = restored
				lastModelMutationAt[engine] = Date()
				if isRunning {
					updateDraftModelTracking(for: engine, models: restored)
				} else {
					enqueueModelSave(engine: engine, models: restored)
				}
			}
		} else {
			multiModelEngines.remove(engine)
			// Switching back to single-model mode trims any multi-selection down to its primary model.
			let fallback = status.map { baselineModels(for: engine, in: $0) } ?? []
			let current = selectedModels[engine] ?? fallback
			if current.count > 1, let first = current.first {
				preSingleModelDraft[engine] = current
				let trimmed = [first]
				selectedModels[engine] = trimmed
				lastModelMutationAt[engine] = Date()
				if isRunning {
					updateDraftModelTracking(for: engine, models: trimmed)
				} else {
					enqueueModelSave(engine: engine, models: trimmed)
				}
			}
		}
		// Persist toggle preference immediately unless a running engine now has an unapplied model trim.
		if !isRunning || !hasPendingModelChange(for: engine) {
			persistMultiModelEngines()
		}
		onDraftChange()
	}

	private func updateDraftModelTracking(for engine: EngineID, models: [String]) {
		guard let status, status.isRunning(engine) else {
			draftModelEngines.remove(engine)
			return
		}
		let baseline = baselineModels(for: engine, in: status)
		if Set(models) == Set(baseline) {
			draftModelEngines.remove(engine)
		} else {
			draftModelEngines.insert(engine)
		}
	}

	private func persistMultiModelEngines() {
		let ids = EngineID.allCases.filter { multiModelEngines.contains($0) }.map(\.rawValue)
		UserDefaults.standard.set(ids, forKey: "ServeModeMultiModelEngines")
	}

	private func restorePersistedMultiModelEngines(for status: Status) {
		let raw = UserDefaults.standard.stringArray(forKey: "ServeModeMultiModelEngines") ?? []
		var multi = Set(raw.compactMap(EngineID.init(rawValue:)).filter(\.supportsMultiModel))
		for eng in EngineID.allCases where eng.supportsMultiModel {
			if baselineModels(for: eng, in: status).count > 1 {
				multi.insert(eng)
			}
		}
		multiModelEngines = multi
	}

	/// Projects total RAM footprint if `modelID` were added to `engine` (respects active co-serve set).
	func projectedBudgetIfAdding(_ modelID: String, to engine: EngineID) -> Double {
		guard let status else { return 0 }
		var current = selectedModels[engine] ?? baselineModels(for: engine, in: status)
		if !current.contains(modelID) {
			current.append(modelID)
		}
		var hypothetical = selectedModels
		hypothetical[engine] = current
		let scope: Set<EngineID> = selectedEngines.contains(engine) ? selectedEngines : [engine]
		return status.estimatedBudgetGiB(for: scope, chosenModels: hypothetical)
	}

	/// Multi-select additions are allowed only while projected RAM fits within the Metal limit.
	/// Single-model radio swaps are never blocked here because they replace the previous model.
	func canAddModel(_ modelID: String, to engine: EngineID) -> Bool {
		guard isMultiModelActive(for: engine) else { return true }
		let fallback = status.map { baselineModels(for: engine, in: $0) } ?? []
		let current = selectedModels[engine] ?? fallback
		if current.contains(modelID) { return true }
		return projectedBudgetIfAdding(modelID, to: engine) <= effectiveMetalGiB
	}

	func toggleModel(_ modelID: String, for engine: EngineID) {
		guard !isTransitioning, busy == nil else { return }
		let fallback = status.map { baselineModels(for: engine, in: $0) } ?? []
		var current = selectedModels[engine] ?? fallback
		let wasEmpty = current.isEmpty
		let isRunning = status?.isRunning(engine) == true
		preSingleModelDraft.removeValue(forKey: engine)

		if isMultiModelActive(for: engine) {
			// Keep multi-model active even while unchecking down from 2 -> 1 to pick another model.
			if !multiModelEngines.contains(engine) {
				multiModelEngines.insert(engine)
				if !isRunning { persistMultiModelEngines() }
			}
			if let idx = current.firstIndex(of: modelID) {
				current.remove(at: idx)
			} else {
				guard canAddModel(modelID, to: engine) else { return }
				current.append(modelID)
			}
		} else {
			// Clicking the already-selected single model is a true no-op.
			if current == [modelID] {
				updateDraftModelTracking(for: engine, models: current)
				onDraftChange()
				return
			}
			current = [modelID]
		}
		selectedModels[engine] = current
		lastModelMutationAt[engine] = Date()

		// If all models were unchecked on a multi-model engine, unselect that engine too;
		// if the user re-checks a model on that running engine before applying, re-select it.
		if current.isEmpty && selectedEngines.contains(engine) {
			selectedEngines.remove(engine)
			selectionDirty = (selectedEngines != (status?.runningEngines ?? []))
		} else if wasEmpty && !current.isEmpty && isRunning && !selectedEngines.contains(engine) {
			selectedEngines.insert(engine)
			selectionDirty = (selectedEngines != (status?.runningEngines ?? []))
		}

		if isRunning {
			// Keep running-engine edits purely in draft until Apply so Cancel & re-selecting
			// the exact same models never leave stale disk writes or ghost Start buttons.
			updateDraftModelTracking(for: engine, models: current)
		} else if !current.isEmpty {
			// Stopped engine: persist default model preference immediately.
			enqueueModelSave(engine: engine, models: current)
		}
		onDraftChange()
	}
	private func enqueueModelSave(engine: EngineID, models: [String]) {
		let gen = (modelSaveGeneration[engine] ?? 0) + 1
		modelSaveGeneration[engine] = gen
		if modelSaveInFlight.contains(engine) {
			modelSaveQueued[engine] = models
			return
		}
		runModelSave(engine: engine, models: models, generation: gen)
	}

	private func runModelSave(engine: EngineID, models: [String], generation: Int) {
		modelSaveInFlight.insert(engine)
		client.setModels(engine: engine, models: models) { [weak self] result in
			guard let self else { return }
			if result.status == 0 {
				var sel = self.status?.selected_models ?? [:]
				sel[engine.rawValue] = models
				self.status?.selected_models = sel
			}
			if let queued = self.modelSaveQueued.removeValue(forKey: engine) {
				let nextGen = self.modelSaveGeneration[engine] ?? generation
				self.runModelSave(engine: engine, models: queued, generation: nextGen)
				return
			}
			self.lastModelMutationAt[engine] = Date()
			self.modelSaveInFlight.remove(engine)
		}
	}

	func setKeepApps(_ keep: Bool) {
		keepAppsOnApply = keep
		onChange()
	}

	func resetSelection() {
		selectionDirty = false
		draftModelEngines = []
		preSingleModelDraft = [:]
		if let s = status {
			selectedEngines = s.runningEngines
			restorePersistedMultiModelEngines(for: s)
			for eng in EngineID.allCases where s.isRunning(eng) {
				selectedModels[eng] = baselineModels(for: eng, in: s)
				lastModelMutationAt.removeValue(forKey: eng)
			}
			let est = s.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
			keepAppsOnApply = est < 185
		}
		onChange()
	}

	private func persistModelsSequentially(_ items: [(EngineID, [String])], done: @escaping @MainActor () -> Void) {
		guard let first = items.first else { done(); return }
		let rest = Array(items.dropFirst())
		let (eng, models) = first
		modelSaveQueued.removeValue(forKey: eng)
		modelSaveInFlight.insert(eng)
		client.setModels(engine: eng, models: models) { [weak self] result in
			guard let self else { return }
			if result.status == 0 {
				var sel = self.status?.selected_models ?? [:]
				sel[eng.rawValue] = models
				self.status?.selected_models = sel
			}
			self.lastModelMutationAt[eng] = Date()
			self.modelSaveInFlight.remove(eng)
			self.persistModelsSequentially(rest, done: done)
		}
	}

	func applySelection() {
		let plan = pendingChangePlan
		guard !plan.isEmpty else { return }

		if plan.target.isEmpty {
			selectionDirty = false
			draftModelEngines = []
			preSingleModelDraft = [:]
			stopServers()
			return
		}
		if plan.isStopOnly {
			selectionDirty = false
			draftModelEngines = []
			preSingleModelDraft = [:]
			stopEngines(plan.toStop)
			return
		}

		let targets = plan.target
		let targetSet = Set(targets)
		let reloadSet = Set(plan.toReload)
		let csv = targets.map(\.rawValue).joined(separator: ",")
		let reloadCSV = plan.toReload.map(\.rawValue).joined(separator: ",")
		let label = targets.map(\.displayName).joined(separator: " + ")
		let keepApps = keepAppsOnApply

		// Snapshot any pending running-engine OR still-saving stopped-engine model edits so `serve` never races stale disk state.
		let modelsToSave: [(EngineID, [String])] = targets.compactMap { eng in
			guard let chosen = selectedModels[eng], !chosen.isEmpty else { return nil }
			let diskModels = status?.selectedModels(for: eng) ?? []
			let needsWrite = reloadSet.contains(eng)
				|| draftModelEngines.contains(eng)
				|| modelSaveInFlight.contains(eng)
				|| modelSaveQueued[eng] != nil
				|| Set(chosen) != Set(diskModels)
			guard needsWrite else { return nil }
			return (eng, chosen)
		}

		setBusy("Checking jobs…")
		client.status(light: true) { [weak self] rawFresh, _ in
			guard let self else { return }
			let fresh = rawFresh?.mergingCatalog(from: self.status)
			if let fresh, self.status != fresh { self.status = fresh }
			self.setBusy(nil)
			let current = fresh ?? self.status
			let jobs = current?.heavy_jobs ?? []
			var args = ["serve", csv]
			if !jobs.isEmpty {
				guard self.prompts.confirmHeavyJobs(jobs, targetLabel: label) else { return }
				args.append("--stop-jobs")
			}
			if keepApps {
				args.append("--keep-apps")
			}
			if !reloadCSV.isEmpty {
				args.append(contentsOf: ["--reload", reloadCSV])
			}
			self.selectionDirty = false
			self.draftModelEngines = []
			self.preSingleModelDraft = [:]
			self.persistMultiModelEngines()

			let toStart = targetSet.filter { current?.isAnswering($0) != true && !reloadSet.contains($0) }
			let toReload = targetSet.intersection(reloadSet)
			let toStop = (current?.runningEngines ?? []).subtracting(targetSet)
			var reloadTargets: [EngineID: Set<String>] = [:]
			for (eng, models) in modelsToSave where toReload.contains(eng) {
				reloadTargets[eng] = Set(models)
			}
			self.beginTransition(
				starting: toStart,
				reloading: toReload,
				stopping: toStop,
				reloadTargetModels: reloadTargets
			)

			self.persistModelsSequentially(modelsToSave) {
				self.client.run(args) { result in
					if result.status != 0 {
						self.endTransition()
						self.prompts.showFailure("serve-mode \(csv) failed", result)
					}
					self.refresh(light: true)
				}
			}
		}
	}

	private func transitionBusyLabel() -> String? {
		if !startingEngines.isEmpty {
			return startingEngines.count == 1 ? "Starting \(startingEngines.first!.displayName)…" : "Starting \(startingEngines.count) engines…"
		}
		if !reloadingEngines.isEmpty {
			return reloadingEngines.count == 1 ? "Reloading \(reloadingEngines.first!.displayName)…" : "Reloading \(reloadingEngines.count) engines…"
		}
		if !stoppingEngines.isEmpty {
			return stoppingEngines.count == 1 ? "Stopping \(stoppingEngines.first!.displayName)…" : "Stopping \(stoppingEngines.count) engines…"
		}
		return nil
	}

	private func beginTransition(
		starting: Set<EngineID>,
		reloading: Set<EngineID> = [],
		stopping: Set<EngineID>,
		reloadTargetModels: [EngineID: Set<String>] = [:],
		timeoutSecs: TimeInterval = 150
	) {
		startingEngines = starting
		reloadingEngines = reloading
		stoppingEngines = stopping
		reloadingTargetModels = reloadTargetModels
		reloadingAwaitingBounce = [:]
		let graceUntil = Date().addingTimeInterval(15)
		for eng in reloading where eng != .darkbloom {
			reloadingAwaitingBounce[eng] = graceUntil
		}
		busy = transitionBusyLabel()
		transitionDeadline = Date().addingTimeInterval(timeoutSecs)
		transitionTimer?.invalidate()
		let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.refresh(light: true) }
		}
		RunLoop.main.add(t, forMode: .common)
		transitionTimer = t
		onChange()
	}

	private func updateTransitionState(from status: Status) {
		guard isTransitioning else { return }
		startingEngines = startingEngines.filter { !status.isAnswering($0) }
		let now = Date()
		reloadingEngines = reloadingEngines.filter { eng in
			if eng == .darkbloom, let want = reloadingTargetModels[.darkbloom], !want.isEmpty {
				return !(status.darkbloom_running && Set(status.darkbloom_loaded_models) == want)
			}
			// If the engine reports live served models matching our exact target, reload is done.
			if let want = reloadingTargetModels[eng], !want.isEmpty, status.isAnswering(eng) {
				let live = status.models(for: eng)
				if !live.isEmpty && Set(live) == want {
					reloadingAwaitingBounce.removeValue(forKey: eng)
					return false
				}
			}
			if let graceUntil = reloadingAwaitingBounce[eng] {
				if !status.isAnswering(eng) {
					reloadingAwaitingBounce.removeValue(forKey: eng)
					return true
				}
				if now < graceUntil {
					return true
				}
				reloadingAwaitingBounce.removeValue(forKey: eng)
			}
			return !status.isAnswering(eng)
		}
		stoppingEngines = stoppingEngines.filter { status.isRunning($0) }
		if startingEngines.isEmpty && reloadingEngines.isEmpty && stoppingEngines.isEmpty {
			endTransition()
			return
		}
		if let deadline = transitionDeadline, now >= deadline {
			endTransition()
			return
		}
		busy = transitionBusyLabel()
	}

	private func endTransition() {
		let hadTransition = isTransitioning
		startingEngines = []
		reloadingEngines = []
		stoppingEngines = []
		reloadingTargetModels = [:]
		reloadingAwaitingBounce = [:]
		transitionDeadline = nil
		transitionTimer?.invalidate()
		transitionTimer = nil
		busy = nil
		if let s = status, !selectionDirty {
			selectedEngines = s.runningEngines
		}
		onChange()
		if hadTransition {
			refresh(light: false)
		}
	}

	// MARK: Metal Working Set Limit (delegated to shared MetalLimitStore)

	func updateMetalDraft(_ gib: Double) {
		metal.updateDraft(gib)
	}

	func cancelMetalDraft() {
		metal.cancelDraft()
	}

	/// Resets unsaved drafts only when no other surface editing that draft remains open.
	func discardUnsavedDrafts() {
		var changed = false
		let metalSurfaceOpen = activeSurfaces.contains("popover") || activeSurfaces.contains("procs")
		if !metalSurfaceOpen && metal.draftDirty {
			metal.cancelDraft()
			changed = true
		}
		let runnerSurfaceOpen = activeSurfaces.contains("popover") || activeSurfaces.contains("models")
		if !runnerSurfaceOpen && (selectionDirty || !draftModelEngines.isEmpty || !preSingleModelDraft.isEmpty) && !isTransitioning {
			selectionDirty = false
			draftModelEngines = []
			preSingleModelDraft = [:]
			if let s = status {
				selectedEngines = s.runningEngines
				restorePersistedMultiModelEngines(for: s)
				for eng in EngineID.allCases where s.isRunning(eng) {
					selectedModels[eng] = baselineModels(for: eng, in: s)
					lastModelMutationAt.removeValue(forKey: eng)
				}
				let est = s.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
				keepAppsOnApply = est < 185
			}
			changed = true
		}
		if changed { onDraftChange() }
	}

	func applyMetalDraft(done: ((Bool) -> Void)? = nil) {
		let targetGiB = Int(metal.draftGiB.rounded())
		applyMetalLimit(gib: targetGiB, done: done)
	}

	func resetMetalLimitToAuto(done: ((Bool) -> Void)? = nil) {
		applyMetalLimit(gib: nil, done: done)
	}

	func applyMetalLimit(gib: Int?, done: ((Bool) -> Void)? = nil) {
		onChange()
		metal.apply(gib: gib, done: done)
	}

	// MARK: Standard actions

	func turnOff() {
		runCommand(["off"], busy: "Turning serve mode off…", failure: "serve-mode off failed")
	}

	func stopServers() {
		let currentlyRunning = status?.runningEngines ?? []
		selectionDirty = false
		selectedEngines = []
		draftModelEngines = []
		preSingleModelDraft = [:]
		if !currentlyRunning.isEmpty {
			beginTransition(starting: [], stopping: currentlyRunning, timeoutSecs: 45)
			client.run(["stop"]) { [weak self] result in
				guard let self else { return }
				if result.status != 0 {
					self.endTransition()
					self.prompts.showFailure("serve-mode stop failed", result)
				}
				self.refresh(light: true)
			}
		} else {
			runCommand(["stop"], busy: "Stopping servers…", failure: "serve-mode stop failed")
		}
	}

	func startRouter() {
		runCommand(["router", "start"], busy: "Starting router…", failure: "Start router failed")
	}

	func copyRouterURL() {
		let port = status?.router_port ?? 11230
		let url = "http://127.0.0.1:\(port)/v1"
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(url, forType: .string)
		onFlash("Copied :\(port)/v1")
	}

	func stopEngines(_ engines: [EngineID], done: ((Bool) -> Void)? = nil) {
		let list = EngineID.allCases.filter { engines.contains($0) }
		guard !list.isEmpty else { done?(true); return }
		let stopSet = Set(list)
		let csv = list.map(\.rawValue).joined(separator: ",")
		let label = list.count == 1 ? list[0].displayName : "\(list.count) engines"
		selectionDirty = false
		selectedEngines.subtract(stopSet)
		draftModelEngines.subtract(stopSet)
		for eng in list { preSingleModelDraft.removeValue(forKey: eng) }
		beginTransition(starting: [], stopping: stopSet, timeoutSecs: 45)
		client.run(["stop-engine", csv]) { [weak self] result in
			guard let self else { return }
			if result.status != 0 {
				self.endTransition()
				self.prompts.showFailure("Stop \(label) failed", result)
			}
			self.refresh(light: true)
			done?(result.status == 0)
		}
	}

	func stopEngine(_ engine: String, done: ((Bool) -> Void)? = nil) {
		if let id = EngineID(rawValue: engine) {
			stopEngines([id], done: done)
			return
		}
		setBusy("Stopping \(engine)…")
		client.run(["stop-engine", engine]) { [weak self] result in
			guard let self else { return }
			self.setBusy(self.transitionBusyLabel())
			if result.status != 0 { self.prompts.showFailure("Stop \(engine) failed", result) }
			self.refresh(light: true)
			done?(result.status == 0)
		}
	}

	func cleanRAM(deep: Bool = false, done: ((CleanResult?) -> Void)? = nil) {
		guard busy == nil else { done?(nil); return }
		setBusy(deep ? "Deep cleaning RAM…" : "Cleaning RAM…")
		client.clean(deep: deep) { [weak self] result, cleaned in
			guard let self else { return }
			self.busy = self.transitionBusyLabel()
			if let cleaned {
				self.lastClean = cleaned
				self.onFlash(cleaned.menuFlash)
			} else {
				self.prompts.showFailure("Clean RAM failed", result)
			}
			self.onChange()
			self.refresh(light: true)
			done?(cleaned)
		}
	}

	func quitNonEssentialApps(done: ((String?) -> Void)? = nil) {
		guard busy == nil else { done?(nil); return }
		guard prompts.confirmQuitAllApps() else { done?(nil); return }
		setBusy("Quitting apps…")
		client.quitApps { [weak self] result, freed in
			guard let self else { return }
			self.busy = self.transitionBusyLabel()
			if let freed {
				self.onFlash(freed)
			} else {
				self.prompts.showFailure("Quit Apps failed", result)
			}
			self.onChange()
			self.refresh(light: true)
			done?(freed)
		}
	}

	func quitApp(_ bundleID: String, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["quit-app", bundleID]
		if force { args.append("--force") }
		client.run(args) { [weak self] result in
			guard let self else { return }
			if result.status != 0 { self.prompts.showFailure("Quit app failed", result) }
			self.refresh(light: true)
			done?(result.status == 0)
		}
	}

	func killPID(_ pid: Int, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["kill-pid", String(pid)]
		if force { args.append("--force") }
		client.run(args) { [weak self] result in
			guard let self else { return }
			if result.status != 0 { self.prompts.showFailure("Stop process failed", result) }
			self.refresh(light: true)
			done?(result.status == 0)
		}
	}

	func openProcessManager() {
		ProcessManagerWindow.shared.show(controller: self)
	}

	func openModels(engine: EngineID? = nil, focusSearch: Bool = false) {
		ModelsWindow.shared.show(controller: self, engine: engine, focusSearch: focusSearch)
	}

	func openEngines() {
		EnginesWindow.shared.show(controller: self)
	}

	var totalLocalModelsCount: Int {
		guard let status else { return 0 }
		return status.visibleEngines.reduce(0) { $0 + status.availableModels(for: $1).count }
	}

	func openLog() {
		LogWindow.shared.show()
	}

	func openAbout() {
		AboutWindow.shared.show(controller: self)
	}

	// MARK: Engine catalog & one-click install/uninstall

	var engineUpdatesCount: Int {
		engineCatalog?.updatesCount ?? 0
	}

	func refreshEngineCatalog(force: Bool = false) {
		if !force, engineCatalog != nil, let last = lastCatalogFetchAt, Date().timeIntervalSince(last) < 60 {
			return
		}
		if (loadingCatalog || checkingEngineUpdates) && !force { return }
		loadingCatalog = true
		catalogRequestSeq += 1
		let seq = catalogRequestSeq
		client.engines(checkUpdates: false, force: false) { [weak self] cat, err in
			guard let self else { return }
			self.loadingCatalog = false
			guard seq == self.catalogRequestSeq else { return }
			var changed = false
			if let cat {
				if self.engineCatalog != cat {
					self.engineCatalog = cat
					changed = true
				}
				self.lastCatalogFetchAt = Date()
			}
			if self.catalogError != err {
				self.catalogError = err
				changed = true
			}
			if changed { self.onChange() }
		}
	}

	func checkEngineUpdates(force: Bool = false) {
		if checkingEngineUpdates { return }
		checkingEngineUpdates = true
		catalogError = nil
		catalogRequestSeq += 1
		let seq = catalogRequestSeq
		onChange()
		client.engines(checkUpdates: true, force: force) { [weak self] cat, err in
			guard let self else { return }
			self.checkingEngineUpdates = false
			guard seq == self.catalogRequestSeq else { return }
			if let cat {
				if self.engineCatalog != cat {
					self.engineCatalog = cat
				}
				self.lastCatalogFetchAt = Date()
				if force && err == nil {
					let n = cat.updatesCount
					self.showEngineBanner(n == 0 ? "All engines up to date" : "\(n) engine update\(n == 1 ? "" : "s") available")
				}
			}
			if self.catalogError != err {
				self.catalogError = err
			}
			self.onChange()
		}
	}

	func installEngine(_ id: String, displayName: String) {
		guard activeInstallEngine == nil else { return }
		activeInstallEngine = id
		activeInstallMode = "install"
		installCancelled = false
		installStepText = "Starting \(displayName) install…"
		installLogLines = []
		installErrors.removeValue(forKey: id)
		engineBanner = nil
		onChange()

		installProcess = client.stream(["install", id], onLine: { [weak self] line in
			guard let self else { return }
			if line.hasPrefix("STEP: ") {
				self.installStepText = String(line.dropFirst(6))
			} else {
				self.installLogLines.append(line)
				if self.installLogLines.count > 120 {
					self.installLogLines.removeFirst(self.installLogLines.count - 120)
				}
			}
		}, done: { [weak self] result in
			guard let self else { return }
			let wasCancelled = self.installCancelled
			self.installCancelled = false
			self.installProcess = nil
			self.activeInstallEngine = nil
			self.activeInstallMode = nil
			self.installStepText = nil
			if result.status == 0 {
				self.showEngineBanner("Installed \(displayName)")
				self.onFlash("Installed \(displayName)")
			} else if !wasCancelled {
				let msg = result.failureText.split(separator: "\n").last.map(String.init) ?? result.failureText
				self.installErrors[id] = msg
			}
			self.refresh(light: false)
			self.checkEngineUpdates(force: false)
		})
	}

	func uninstallEngine(_ id: String, displayName: String) {
		guard activeInstallEngine == nil else { return }
		activeInstallEngine = id
		activeInstallMode = "uninstall"
		installCancelled = false
		installStepText = "Removing \(displayName)…"
		installLogLines = []
		installErrors.removeValue(forKey: id)
		engineBanner = nil
		onChange()

		installProcess = client.stream(["uninstall", id], onLine: { [weak self] line in
			guard let self else { return }
			if line.hasPrefix("STEP: ") {
				self.installStepText = String(line.dropFirst(6))
			} else {
				self.installLogLines.append(line)
				if self.installLogLines.count > 120 {
					self.installLogLines.removeFirst(self.installLogLines.count - 120)
				}
			}
		}, done: { [weak self] result in
			guard let self else { return }
			let wasCancelled = self.installCancelled
			self.installCancelled = false
			self.installProcess = nil
			self.activeInstallEngine = nil
			self.activeInstallMode = nil
			self.installStepText = nil
			if result.status == 0 {
				self.showEngineBanner("Removed \(displayName)")
				self.onFlash("Removed \(displayName)")
			} else if !wasCancelled {
				let msg = result.failureText.split(separator: "\n").last.map(String.init) ?? result.failureText
				self.installErrors[id] = msg
			}
			self.refresh(light: false)
			self.checkEngineUpdates(force: false)
		})
	}

	func cancelEngineInstall() {
		guard let proc = installProcess else { return }
		installCancelled = true
		installProcess = nil
		ServeModeScript.cancel(proc)
		installStepText = "Cancelling…"
	}

	private func showEngineBanner(_ text: String) {
		engineBanner = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
			if self?.engineBanner == text { self?.engineBanner = nil }
		}
	}

	var currentVersion: String {
		if let v = status?.version, !v.isEmpty { return v }
		if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty { return v }
		return "0.4.2"
	}

	func notifyIfJustUpdated() {
		let key = "ServeModeLastSeenVersion"
		let cur = currentVersion
		let previous = UserDefaults.standard.string(forKey: key)
		UserDefaults.standard.set(cur, forKey: key)
		if let prev = previous, !prev.isEmpty, prev != cur {
			Notifier.shared.notifyUpdated(from: prev, to: cur)
			onFlash("Updated v\(cur)")
		}
	}

	func checkForUpdates(force: Bool = false, allowAutoInstall: Bool = false) {
		guard !checkingUpdate && !installingUpdate else { return }
		checkingUpdate = true
		updateError = nil
		updateErrorKind = nil
		client.checkUpdate(force: force) { [weak self] info, err in
			guard let self else { return }
			self.checkingUpdate = false
			if let info, self.updateInfo != info {
				self.updateInfo = info
			}
			if self.updateError != err {
				self.updateError = err
			}
			self.updateErrorKind = (err != nil) ? "check" : nil
			self.onChange()
			guard let info, info.update_available else { return }
			if allowAutoInstall,
			   self.autoUpdateEnabled,
			   self.busy == nil,
			   !self.isTransitioning {
				self.installUpdate(silent: true)
			} else if self.lastNotifiedUpdateVersion != info.latest {
				self.lastNotifiedUpdateVersion = info.latest
				Notifier.shared.notifyUpdateAvailable(version: info.latest)
				self.onFlash("v\(info.latest) ready")
			}
		}
	}

	func setAutoUpdate(_ enabled: Bool) {
		autoUpdateEnabled = enabled
		client.run(["auto-update", enabled ? "on" : "off"]) { [weak self] _ in
			self?.refresh(light: true)
		}
	}

	func installUpdate(silent: Bool = false) {
		guard !installingUpdate else { return }
		installingUpdate = true
		updateError = nil
		updateErrorKind = nil
		client.run(["update"]) { [weak self] result in
			guard let self else { return }
			if result.status != 0 {
				self.installingUpdate = false
				self.updateError = result.failureText
				self.updateErrorKind = "install"
				if !silent {
					self.prompts.showFailure("Update failed", result)
				}
			} else {
				// Detached swap script will kill and relaunch ServeMode; keep installingUpdate locked
				// to prevent concurrent double-installs, with a safety timeout if relaunch stalls.
				self.onFlash("Updating…")
				DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
					guard let self, self.installingUpdate else { return }
					self.installingUpdate = false
					self.refresh(light: true)
				}
			}
		}
	}

	private func runCommand(_ args: [String], busy label: String, failure: String) {
		setBusy(label)
		client.run(args) { [weak self] result in
			guard let self else { return }
			self.setBusy(nil)
			if result.status != 0 { self.prompts.showFailure(failure, result) }
			self.refresh(light: true)
		}
	}
}

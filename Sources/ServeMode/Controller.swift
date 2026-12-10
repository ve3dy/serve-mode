// App state and actions, shared by the popover and the Memory & Processes window.
import AppKit
import Combine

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
	@Published var autoUpdateEnabled = true
	/// Engines currently transitioning so rows & header show live spinners until ready/stopped.
	@Published private(set) var startingEngines: Set<EngineID> = []
	@Published private(set) var stoppingEngines: Set<EngineID> = []
	/// Engine catalog & live installer state (shared by the popover onboarding and Engines window).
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
	private var lastCatalogFetchAt: Date?
	private var refreshing = false
	private var lastNotifiedUpdateVersion: String?
	private var transitionTimer: Timer?
	private var transitionDeadline: Date?

	// Multi-select engine & model draft state (never clobbered by 10 s background polls while dirty).
	@Published private(set) var selectedEngines: Set<EngineID> = []
	@Published private(set) var selectionDirty = false
	@Published private(set) var selectedModels: [EngineID: [String]] = [:]
	@Published private(set) var modelsDirty = false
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

	// Metal limit draft state (explicit Apply / Auto; zero snap-back on poll).
	@Published private(set) var metalDraftGiB: Double = MetalLimit.snappedGiB(MetalLimit.recommendedWorkingSetGiB)
	@Published private(set) var metalDraftDirty = false
	@Published private(set) var applyingMetal = false
	/// Optimistic override while `sysctl` settles so the slider and bar never flicker back.
	@Published private var optimisticMetalMB: Int?

	var onChange: () -> Void = {}
	/// Lighter callback for live draft UI edits (slider drag) that don't need menu-bar icon redraws.
	var onDraftChange: () -> Void = {}
	var onFlash: (String) -> Void = { _ in }

	var effectiveMetalMB: Int {
		optimisticMetalMB ?? status?.metal_wired_limit_mb ?? 0
	}

	var effectiveMetalGiB: Double {
		MetalLimit.effectiveGiB(wiredLimitMB: effectiveMetalMB)
	}

	var metalHasUnsavedChange: Bool {
		let draftInt = Int(metalDraftGiB.rounded())
		let currentInt = Int(effectiveMetalGiB.rounded())
		return metalDraftDirty && draftInt != currentInt
	}

	var isTransitioning: Bool {
		!startingEngines.isEmpty || !stoppingEngines.isEmpty
	}

	var hasPendingRunnerChanges: Bool {
		guard let status, !isTransitioning else { return false }
		return selectedEngines != status.runningEngines || modelsDirty
	}

	var estimatedSelectedGiB: Double {
		guard let status else { return 0 }
		return status.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
	}

	func refresh() {
		guard !refreshing else { return }
		refreshing = true
		let startedAt = Date()
		ServeModeScript.status { status, error in
			self.refreshing = false
			if let status {
				self.status = status
				self.syncFromStatus(status, fetchedAt: startedAt)
			}
			self.statusError = error
			self.onChange()
		}
	}

	private func syncFromStatus(_ status: Status, fetchedAt: Date) {
		if let opt = optimisticMetalMB, status.metal_wired_limit_mb == opt {
			optimisticMetalMB = nil
		}
		if let au = status.auto_update {
			autoUpdateEnabled = au
		}
		if !metalDraftDirty {
			metalDraftGiB = MetalLimit.snappedGiB(effectiveMetalGiB)
		}
		if !selectionDirty && !isTransitioning {
			selectedEngines = status.runningEngines
			let est = status.estimatedBudgetGiB(for: selectedEngines, chosenModels: selectedModels)
			keepAppsOnApply = est < 185
		}
		updateTransitionState(from: status)
		if !modelsDirty {
			var map = selectedModels
			var multi = multiModelEngines
			for eng in EngineID.allCases {
				// Never clobber an engine whose model selection was mutated after this poll began
				// or still has a write in flight / queued.
				if modelSaveInFlight.contains(eng) || modelSaveQueued[eng] != nil { continue }
				if let mutatedAt = lastModelMutationAt[eng], fetchedAt <= mutatedAt { continue }
				let sel = status.selectedModels(for: eng)
				map[eng] = sel
				// Preserve existing multi-model setups automatically (e.g., Darkbloom serving 2 models).
				if eng.supportsMultiModel && sel.count > 1 {
					multi.insert(eng)
				}
			}
			selectedModels = map
			if multi != multiModelEngines {
				multiModelEngines = multi
			}
		}
	}

	func restoreOnBoot() {
		ServeModeScript.run(["restore"]) { [weak self] _ in
			self?.refresh()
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
			// If the user previously unchecked all models on this engine, re-enable its default model(s).
			if (selectedModels[engine] ?? []).isEmpty, let s = status {
				let defaults = s.selectedModels(for: engine).isEmpty
					? s.availableModels(for: engine).prefix(1).map(\.id)
					: s.selectedModels(for: engine)
				if !defaults.isEmpty {
					selectedModels[engine] = defaults
					lastModelMutationAt[engine] = Date()
					enqueueModelSave(engine: engine, models: defaults)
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
		let count = (selectedModels[engine] ?? status?.selectedModels(for: engine) ?? []).count
		return count > 1
	}

	func setMultiModel(_ enabled: Bool, for engine: EngineID) {
		guard engine.supportsMultiModel else { return }
		if enabled {
			multiModelEngines.insert(engine)
		} else {
			multiModelEngines.remove(engine)
			// Switching back to single-model mode trims any multi-selection down to its primary model.
			let current = selectedModels[engine] ?? status?.selectedModels(for: engine) ?? []
			if current.count > 1, let first = current.first {
				let trimmed = [first]
				selectedModels[engine] = trimmed
				lastModelMutationAt[engine] = Date()
				enqueueModelSave(engine: engine, models: trimmed)
				if status?.isRunning(engine) == true {
					modelsDirty = true
				}
			}
		}
		persistMultiModelEngines()
		onDraftChange()
	}

	private func persistMultiModelEngines() {
		let ids = EngineID.allCases.filter { multiModelEngines.contains($0) }.map(\.rawValue)
		UserDefaults.standard.set(ids, forKey: "ServeModeMultiModelEngines")
	}

	/// Projects total RAM footprint if `modelID` were added to `engine` (respects active co-serve set).
	func projectedBudgetIfAdding(_ modelID: String, to engine: EngineID) -> Double {
		guard let status else { return 0 }
		var current = selectedModels[engine] ?? status.selectedModels(for: engine)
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
		let current = selectedModels[engine] ?? status?.selectedModels(for: engine) ?? []
		if current.contains(modelID) { return true }
		return projectedBudgetIfAdding(modelID, to: engine) <= effectiveMetalGiB
	}

	func toggleModel(_ modelID: String, for engine: EngineID) {
		var current = selectedModels[engine] ?? status?.selectedModels(for: engine) ?? []
		if isMultiModelActive(for: engine) {
			// Keep multi-model active even while unchecking down from 2 -> 1 to pick another model.
			if !multiModelEngines.contains(engine) {
				multiModelEngines.insert(engine)
				persistMultiModelEngines()
			}
			if let idx = current.firstIndex(of: modelID) {
				current.remove(at: idx)
			} else {
				guard canAddModel(modelID, to: engine) else { return }
				current.append(modelID)
			}
		} else {
			current = [modelID]
		}
		selectedModels[engine] = current
		lastModelMutationAt[engine] = Date()

		// If all models were unchecked on a multi-model engine, unselect that engine too.
		if current.isEmpty && selectedEngines.contains(engine) {
			selectedEngines.remove(engine)
			selectionDirty = (selectedEngines != (status?.runningEngines ?? []))
		}

		// Serialize writes per engine so rapid multi-clicks never race on selected-models.json
		// and background `status` polls can never revert an in-flight checkbox click.
		if !current.isEmpty {
			enqueueModelSave(engine: engine, models: current)
		}

		if status?.isRunning(engine) == true {
			modelsDirty = true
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
		ServeModeScript.setModels(engine: engine, models: models) { [weak self] _ in
			guard let self else { return }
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
		modelsDirty = false
		if let s = status { syncFromStatus(s, fetchedAt: Date()) }
		onChange()
	}

	func applySelection() {
		let targets = EngineID.allCases.filter { selectedEngines.contains($0) }
		if targets.isEmpty {
			selectionDirty = false
			modelsDirty = false
			stopServers()
			return
		}
		let targetSet = Set(targets)
		let csv = targets.map(\.rawValue).joined(separator: ",")
		let label = targets.map(\.displayName).joined(separator: " + ")
		let keepApps = keepAppsOnApply

		setBusy("Checking jobs…")
		ServeModeScript.status { fresh, _ in
			if let fresh { self.status = fresh }
			self.setBusy(nil)
			let current = fresh ?? self.status
			let jobs = current?.heavy_jobs ?? []
			var args = ["serve", csv]
			if !jobs.isEmpty {
				guard Alerts.confirmHeavyJobs(jobs, targetLabel: label) else { return }
				args.append("--stop-jobs")
			}
			if keepApps {
				args.append("--keep-apps")
			}
			self.selectionDirty = false
			self.modelsDirty = false

			let toStart = targetSet.filter { current?.isAnswering($0) != true }
			let toStop = (current?.runningEngines ?? []).subtracting(targetSet)
			self.beginTransition(starting: toStart.isEmpty ? targetSet : toStart, stopping: toStop)

			ServeModeScript.run(args) { result in
				if result.status != 0 {
					self.endTransition()
					Alerts.showFailure("serve-mode \(csv) failed", result)
				}
				self.refresh()
			}
		}
	}

	private func beginTransition(starting: Set<EngineID>, stopping: Set<EngineID>, timeoutSecs: TimeInterval = 150) {
		startingEngines = starting
		stoppingEngines = stopping
		if !starting.isEmpty {
			busy = starting.count == 1 ? "Starting \(starting.first!.displayName)…" : "Starting \(starting.count) engines…"
		} else if !stopping.isEmpty {
			busy = "Stopping servers…"
		}
		transitionDeadline = Date().addingTimeInterval(timeoutSecs)
		transitionTimer?.invalidate()
		let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.refresh() }
		}
		RunLoop.main.add(t, forMode: .common)
		transitionTimer = t
		onChange()
	}

	private func updateTransitionState(from status: Status) {
		guard isTransitioning else { return }
		startingEngines = startingEngines.filter { !status.isAnswering($0) }
		stoppingEngines = stoppingEngines.filter { status.isRunning($0) }
		if startingEngines.isEmpty && stoppingEngines.isEmpty {
			endTransition()
			return
		}
		if let deadline = transitionDeadline, Date() >= deadline {
			endTransition()
			return
		}
		if !startingEngines.isEmpty {
			busy = startingEngines.count == 1 ? "Starting \(startingEngines.first!.displayName)…" : "Starting \(startingEngines.count) engines…"
		} else if !stoppingEngines.isEmpty {
			busy = "Stopping servers…"
		}
	}

	private func endTransition() {
		startingEngines = []
		stoppingEngines = []
		transitionDeadline = nil
		transitionTimer?.invalidate()
		transitionTimer = nil
		busy = nil
		if let s = status, !selectionDirty {
			selectedEngines = s.runningEngines
		}
		onChange()
	}

	// MARK: Metal Working Set Limit (explicit Apply + Auto)

	func updateMetalDraft(_ gib: Double) {
		let snapped = MetalLimit.snappedGiB(gib)
		guard snapped != metalDraftGiB || !metalDraftDirty else { return }
		metalDraftGiB = snapped
		metalDraftDirty = true
		onDraftChange()
	}

	func cancelMetalDraft() {
		metalDraftDirty = false
		metalDraftGiB = MetalLimit.snappedGiB(effectiveMetalGiB)
		onDraftChange()
	}

	/// Resets any unsaved slider drags and unapplied engine toggles when the tray popover closes.
	func discardUnsavedDrafts() {
		var changed = false
		if metalDraftDirty {
			metalDraftDirty = false
			metalDraftGiB = MetalLimit.snappedGiB(effectiveMetalGiB)
			changed = true
		}
		if selectionDirty && !isTransitioning {
			selectionDirty = false
			if let s = status { selectedEngines = s.runningEngines }
			changed = true
		}
		if changed { onDraftChange() }
	}

	func applyMetalDraft(done: ((Bool) -> Void)? = nil) {
		let targetGiB = Int(metalDraftGiB.rounded())
		applyMetalLimit(gib: targetGiB, done: done)
	}

	func resetMetalLimitToAuto(done: ((Bool) -> Void)? = nil) {
		applyMetalLimit(gib: nil, done: done)
	}

	func applyMetalLimit(gib: Int?, done: ((Bool) -> Void)? = nil) {
		let targetMB = gib.map { $0 * 1024 } ?? 0
		optimisticMetalMB = targetMB
		metalDraftDirty = false
		metalDraftGiB = MetalLimit.snappedGiB(MetalLimit.effectiveGiB(wiredLimitMB: targetMB))
		applyingMetal = true
		onChange()

		let arg = gib.map(String.init) ?? "auto"
		ServeModeScript.run(["metal-limit", arg]) { result in
			self.applyingMetal = false
			if result.status != 0 {
				self.optimisticMetalMB = nil
				Alerts.showFailure("Set Metal memory limit failed", result)
			} else {
				self.onFlash(gib.map { "Metal \($0) GB" } ?? "Metal Auto")
			}
			self.onChange()
			self.refresh()
			done?(result.status == 0)
		}
	}

	// MARK: Standard actions

	func turnOff() {
		runCommand(["off"], busy: "Turning serve mode off…", failure: "serve-mode off failed")
	}

	func stopServers() {
		let currentlyRunning = status?.runningEngines ?? []
		if !currentlyRunning.isEmpty {
			beginTransition(starting: [], stopping: currentlyRunning, timeoutSecs: 45)
			ServeModeScript.run(["stop"]) { result in
				if result.status != 0 {
					self.endTransition()
					Alerts.showFailure("serve-mode stop failed", result)
				}
				self.refresh()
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

	func stopEngine(_ engine: String, done: (() -> Void)? = nil) {
		setBusy("Stopping \(engine)…")
		ServeModeScript.run(["stop-engine", engine]) { result in
			self.setBusy(nil)
			if result.status != 0 { Alerts.showFailure("Stop \(engine) failed", result) }
			self.refresh()
			done?()
		}
	}

	func cleanRAM(deep: Bool = false, done: ((CleanResult?) -> Void)? = nil) {
		setBusy(deep ? "Deep cleaning RAM…" : "Cleaning RAM…")
		ServeModeScript.clean(deep: deep) { result, cleaned in
			self.busy = nil
			if let cleaned {
				self.lastClean = cleaned
				self.onFlash(cleaned.menuFlash)
			} else {
				Alerts.showFailure("Clean RAM failed", result)
			}
			self.onChange()
			self.refresh()
			done?(cleaned)
		}
	}

	func quitNonEssentialApps(done: ((String?) -> Void)? = nil) {
		guard Alerts.confirmQuitAllApps() else { done?(nil); return }
		setBusy("Quitting apps…")
		ServeModeScript.quitApps { result, freed in
			self.busy = nil
			if let freed {
				self.onFlash(freed)
			} else {
				Alerts.showFailure("Quit Apps failed", result)
			}
			self.onChange()
			self.refresh()
			done?(freed)
		}
	}

	func quitApp(_ bundleID: String, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["quit-app", bundleID]
		if force { args.append("--force") }
		ServeModeScript.run(args) { result in
			if result.status != 0 { Alerts.showFailure("Quit app failed", result) }
			self.refresh()
			done?(result.status == 0)
		}
	}

	func killPID(_ pid: Int, force: Bool = false, done: ((Bool) -> Void)? = nil) {
		var args = ["kill-pid", String(pid)]
		if force { args.append("--force") }
		ServeModeScript.run(args) { result in
			if result.status != 0 { Alerts.showFailure("Stop process failed", result) }
			self.refresh()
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
		if loadingCatalog && !force { return }
		loadingCatalog = true
		ServeModeScript.engines(checkUpdates: false, force: false) { [weak self] cat, err in
			guard let self else { return }
			self.loadingCatalog = false
			if let cat {
				self.engineCatalog = cat
				self.lastCatalogFetchAt = Date()
			}
			self.catalogError = err
			self.onChange()
		}
	}

	func checkEngineUpdates(force: Bool = false) {
		if checkingEngineUpdates { return }
		checkingEngineUpdates = true
		catalogError = nil
		onChange()
		ServeModeScript.engines(checkUpdates: true, force: force) { [weak self] cat, err in
			guard let self else { return }
			self.checkingEngineUpdates = false
			if let cat {
				self.engineCatalog = cat
				self.lastCatalogFetchAt = Date()
				if force && err == nil {
					let n = cat.updatesCount
					self.showEngineBanner(n == 0 ? "All engines up to date" : "\(n) engine update\(n == 1 ? "" : "s") available")
				}
			}
			self.catalogError = err
			self.onChange()
		}
	}

	func installEngine(_ id: String, displayName: String) {
		guard activeInstallEngine == nil else { return }
		activeInstallEngine = id
		activeInstallMode = "install"
		installStepText = "Starting \(displayName) install…"
		installLogLines = []
		installErrors.removeValue(forKey: id)
		engineBanner = nil
		onChange()

		installProcess = ServeModeScript.stream(["install", id], onLine: { [weak self] line in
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
			let wasCancelled = (self.installProcess == nil)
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
			self.refresh()
			self.refreshEngineCatalog(force: true)
		})
	}

	func uninstallEngine(_ id: String, displayName: String) {
		guard activeInstallEngine == nil else { return }
		activeInstallEngine = id
		activeInstallMode = "uninstall"
		installStepText = "Removing \(displayName)…"
		installLogLines = []
		installErrors.removeValue(forKey: id)
		engineBanner = nil
		onChange()

		installProcess = ServeModeScript.stream(["uninstall", id], onLine: { [weak self] line in
			guard let self else { return }
			if line.hasPrefix("STEP: ") {
				self.installStepText = String(line.dropFirst(6))
			} else {
				self.installLogLines.append(line)
			}
		}, done: { [weak self] result in
			guard let self else { return }
			self.installProcess = nil
			self.activeInstallEngine = nil
			self.activeInstallMode = nil
			self.installStepText = nil
			if result.status == 0 {
				self.showEngineBanner("Removed \(displayName)")
				self.onFlash("Removed \(displayName)")
			} else {
				let msg = result.failureText.split(separator: "\n").last.map(String.init) ?? result.failureText
				self.installErrors[id] = msg
			}
			self.refresh()
			self.refreshEngineCatalog(force: true)
		})
	}

	func cancelEngineInstall() {
		guard let proc = installProcess else { return }
		installProcess = nil
		proc.terminate()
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
		return "0.2.1"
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
		ServeModeScript.checkUpdate(force: force) { info, err in
			self.checkingUpdate = false
			if let info {
				self.updateInfo = info
			}
			self.updateError = err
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
		ServeModeScript.run(["auto-update", enabled ? "on" : "off"]) { _ in
			self.refresh()
		}
	}

	func installUpdate(silent: Bool = false) {
		guard !installingUpdate else { return }
		installingUpdate = true
		updateError = nil
		ServeModeScript.run(["update"]) { result in
			self.installingUpdate = false
			if result.status != 0 {
				self.updateError = result.failureText
				if !silent {
					Alerts.showFailure("Update failed", result)
				}
			} else {
				self.onFlash("Updating…")
			}
		}
	}

	private func runCommand(_ args: [String], busy label: String, failure: String) {
		setBusy(label)
		ServeModeScript.run(args) { result in
			self.setBusy(nil)
			if result.status != 0 { Alerts.showFailure(failure, result) }
			self.refresh()
		}
	}
}

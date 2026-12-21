// Pure Swift unit tests hitting the typed ServeModeClient & UserPrompting seams.
// Runs in-process with zero shell spawns and zero modal NSAlerts.
import Foundation

@MainActor
final class MockServeModeClient: ServeModeClient {
	var nextStatus: Status?
	var nextStatusError: String?
	var nextProcs: ProcSnapshot?
	var nextRunResult = ServeModeScript.Result(status: 0, stdout: "", stderr: "")
	var statusCalls: [Bool] = [] // light flag
	var runCalls: [[String]] = []
	var setModelCalls: [(EngineID, [String])] = []

	func status(light: Bool, done: @escaping @MainActor (Status?, String?) -> Void) {
		statusCalls.append(light)
		done(nextStatus, nextStatusError)
	}

	func procs(done: @escaping @MainActor (ProcSnapshot?, String?) -> Void) {
		done(nextProcs, nil)
	}

	func clean(deep: Bool, done: @escaping @MainActor (ServeModeScript.Result, CleanResult?) -> Void) {
		done(nextRunResult, CleanResult(ramFreedGiB: 4.2, cachePurgedGiB: 12.5, timeString: "12:00"))
	}

	func quitApps(done: @escaping @MainActor (ServeModeScript.Result, String?) -> Void) {
		done(nextRunResult, "freed 8.0 GiB")
	}

	func setModels(engine: EngineID, models: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void) {
		setModelCalls.append((engine, models))
		done(nextRunResult)
	}

	func checkUpdate(force: Bool, done: @escaping @MainActor (UpdateInfo?, String?) -> Void) {
		done(nil, nil)
	}

	func engines(checkUpdates: Bool, force: Bool, done: @escaping @MainActor (EngineCatalog?, String?) -> Void) {
		done(nil, nil)
	}

	func run(_ args: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void) {
		runCalls.append(args)
		done(nextRunResult)
	}

	@discardableResult
	func stream(
		_ args: [String],
		onLine: @escaping @MainActor (String) -> Void,
		done: @escaping @MainActor (ServeModeScript.Result) -> Void
	) -> Process? {
		runCalls.append(args)
		done(nextRunResult)
		return nil
	}
}

@MainActor
final class MockPrompting: UserPrompting {
	var allowHeavyJobs = true
	var allowQuitApps = true
	var failures: [String] = []
	var heavyPromptCount = 0

	func confirmHeavyJobs(_ jobs: [HeavyJob], targetLabel: String) -> Bool {
		heavyPromptCount += 1
		return allowHeavyJobs
	}

	func confirmQuitAllApps() -> Bool {
		allowQuitApps
	}

	func showFailure(_ title: String, _ result: ServeModeScript.Result) {
		failures.append(title)
	}
}

func makeStatus(
	darkbloomRunning: Bool = true,
	omlxAnswering: Bool = true,
	metalMB: Int = 196608,
	includeCatalog: Bool = true,
	heavyJobs: [HeavyJob] = []
) -> Status {
	let availJSON: String
	let selJSON: String
	if includeCatalog {
		availJSON = """
		{
			"darkbloom": [{"id": "gemma-4-26b-qat-4bit", "name": "Gemma 4 26B", "path": "/m/gemma", "size_gib": 16.0}],
			"omlx": [{"id": "Qwen4-35B-oQ8", "name": "Qwen4-35B oQ8", "path": "/m/qwen4", "size_gib": 36.0}],
			"splash": [{"id": "Qwen4-35B-oQ8", "name": "Qwen4-35B oQ8", "path": "/m/qwen4", "size_gib": 36.0}]
		}
		"""
		selJSON = """
		{
			"darkbloom": ["gemma-4-26b-qat-4bit"],
			"omlx": ["Qwen4-35B-oQ8"],
			"splash": ["Qwen4-35B-oQ8"]
		}
		"""
	} else {
		availJSON = "null"
		selJSON = "null"
	}
	let jobsJSON = heavyJobs.map {
		"{\"pid\":\($0.pid),\"gib\":\($0.gib),\"command\":\"\($0.command)\"}"
	}.joined(separator: ",")

	let json = """
	{
		"version": "0.4.1",
		"auto_update": true,
		"mode": "darkbloom,omlx",
		"darkbloom_running": \(darkbloomRunning),
		"darkbloom_loaded_models": ["gemma-4-26b-qat-4bit"],
		"mlx_answering": false,
		"tensorfold_running": false,
		"tensorfold_serving": false,
		"sushi_running": false,
		"sushi_answering": false,
		"omlx_running": \(omlxAnswering),
		"omlx_answering": \(omlxAnswering),
		"splash_running": false,
		"splash_answering": false,
		"dual_active": \(darkbloomRunning && omlxAnswering),
		"quit_apps_count": 0,
		"installed_engines": ["darkbloom", "omlx", "splash"],
		"engine_ports": {"darkbloom": 8001, "omlx": 8000, "splash": 11237, "sushi": 12345, "tensorfold": 11235, "mlx": 11234},
		"engine_specs": {
			"darkbloom": {"overhead_solo_gib": 14.0, "overhead_coserve_gib": 14.0, "fallback_budget_gib": 45.0},
			"omlx": {"overhead_solo_gib": 34.0, "overhead_coserve_gib": 20.0, "fallback_budget_gib": 80.0},
			"splash": {"overhead_solo_gib": 22.0, "overhead_coserve_gib": 14.0, "fallback_budget_gib": 75.0}
		},
		"router_running": true,
		"router_port": 11230,
		"router_auto_swap": true,
		"router_swapping_to": null,
		"router_in_flight": 0,
		"active_models": ["gemma-4-26b-qat-4bit", "Qwen4-35B-oQ8"],
		"backend_models": {"darkbloom": ["gemma-4-26b-qat-4bit"], "omlx": ["Qwen4-35B-oQ8"]},
		"engine_mem_gib": {"darkbloom": 20.0, "omlx": 42.0},
		"available_models": \(availJSON),
		"selected_models": \(selJSON),
		"mem_used_gib": 80.0,
		"mem_free_gib": 176.0,
		"mem_wired_gib": 60.0,
		"mem_apps_gib": 15.0,
		"mem_compressed_gib": 5.0,
		"mem_cached_gib": 20.0,
		"mem_pressure": "normal",
		"metal_wired_limit_mb": \(metalMB),
		"heavy_gib": 4.0,
		"heavy_jobs": [\(jobsJSON)]
	}
	"""
	return try! JSONDecoder().decode(Status.self, from: Data(json.utf8))
}

func assertTrue(_ cond: Bool, _ msg: String) {
	if !cond {
		fputs("FAIL: \(msg)\n", stderr)
		exit(1)
	}
}

@MainActor
func runAllTests() {
	// 1. Light status merge preserves cached model catalog
	let full = makeStatus(includeCatalog: true)
	let light = makeStatus(metalMB: 131072, includeCatalog: false)
	let merged = light.mergingCatalog(from: full)
	assertTrue(merged.availableModels(for: .omlx).count == 1, "mergingCatalog must preserve available_models")
	assertTrue(merged.selectedModels(for: .darkbloom) == ["gemma-4-26b-qat-4bit"], "mergingCatalog must preserve selected_models")
	assertTrue(merged.metal_wired_limit_mb == 131072, "mergingCatalog must keep fresh light telemetry")

	// 2. Engine specs budget & displayModelName
	assertTrue(full.estimatedEngineBudgetGiB(for: .omlx, models: ["Qwen4-35B-oQ8"], coServing: false) == 70.0, "solo oMLX budget should be 36 + 34")
	assertTrue(full.estimatedEngineBudgetGiB(for: .omlx, models: ["Qwen4-35B-oQ8"], coServing: true) == 56.0, "co-serve oMLX budget should be 36 + 20")
	assertTrue(full.displayModelName("gemma-4-26b-qat-4bit", for: .darkbloom) == "Gemma 4 26B", "displayModelName should read catalog name")

	// 3. MetalLimitStore draft protection, optimistic apply, and error rollback
	let client = MockServeModeClient()
	let prompts = MockPrompting()
	let store = MetalLimitStore(client: client, prompts: prompts)
	store.sync(wiredLimitMB: 131072) // 128 GB
	assertTrue(store.effectiveMB == 131072, "sync updates observedMB")
	store.updateDraft(160)
	assertTrue(store.draftDirty && store.hasUnsavedChange, "draftDirty tracks unsaved drag")
	store.sync(wiredLimitMB: 131072)
	assertTrue(store.draftGiB == 160, "background sync must not clobber dirty draft")

	client.nextRunResult = ServeModeScript.Result(status: 0, stdout: "", stderr: "")
	var applyOK = false
	store.apply(gib: 160) { applyOK = $0 }
	assertTrue(applyOK, "apply succeeded")
	assertTrue(client.runCalls.last == ["metal-limit", "160"], "apply invokes metal-limit 160")
	assertTrue(store.effectiveMB == 160 * 1024, "optimisticMB remains active until kernel confirms")

	client.nextRunResult = ServeModeScript.Result(status: 1, stdout: "", stderr: "auth denied")
	store.apply(gib: 192) { applyOK = $0 }
	assertTrue(!applyOK, "failed apply returns false")
	assertTrue(store.effectiveMB == 131072, "failed apply rolls back optimisticMB")
	assertTrue(prompts.failures == ["Set Metal memory limit failed"], "failed apply reports via UserPrompting")

	// 4. Visibility-aware adaptive polling + equality-guarded @Published updates
	let c2 = MockServeModeClient()
	let p2 = MockPrompting()
	let ctrl = Controller(client: c2, prompts: p2)
	c2.nextStatus = makeStatus(includeCatalog: true)
	var changeCount = 0
	ctrl.onChange = { changeCount += 1 }
	ctrl.refresh() // initial full fetch
	assertTrue(c2.statusCalls == [false], "initial refresh is full")
	assertTrue(changeCount == 1, "initial refresh triggers onChange once")

	// Hidden tray poll uses light=true and skips onChange when payload is identical
	c2.nextStatus = makeStatus(includeCatalog: false)
	ctrl.pollTick()
	assertTrue(c2.statusCalls == [false, true], "hidden tray pollTick uses light=true")
	assertTrue(changeCount == 1, "unchanged status must NOT fire redundant onChange")

	// Opening popover switches polling to full (light=false)
	ctrl.setSurfaceVisible("popover", visible: true)
	assertTrue(c2.statusCalls.last == false, "opening popover refreshes full catalog")
	ctrl.pollTick()
	assertTrue(c2.statusCalls.last == false, "visible surface pollTick stays full")
	ctrl.setSurfaceVisible("popover", visible: false)
	ctrl.pollTick()
	assertTrue(c2.statusCalls.last == true, "closing surface returns pollTick to light=true")

	// 5. Selective stop-engine plan & heavy job prompt guard via mock seam
	ctrl.toggleEngine(.omlx) // deselect omlx while darkbloom + omlx are running
	let plan = ctrl.pendingChangePlan
	assertTrue(plan.isStopOnly && plan.toStop == [.omlx] && plan.target == [.darkbloom], "unchecking omlx yields stop-only plan")
	c2.runCalls.removeAll()
	c2.nextRunResult = ServeModeScript.Result(status: 0, stdout: "", stderr: "")
	ctrl.applySelection()
	assertTrue(c2.runCalls.first == ["stop-engine", "omlx"], "stop-only apply invokes stop-engine omlx")

	// Heavy job refusal blocks serve cleanly
	let c3 = MockServeModeClient()
	let p3 = MockPrompting()
	p3.allowHeavyJobs = false
	let ctrl3 = Controller(client: c3, prompts: p3)
	c3.nextStatus = makeStatus(darkbloomRunning: false, omlxAnswering: false, includeCatalog: true, heavyJobs: [HeavyJob(pid: 42, gib: 12.0, command: "python train.py")])
	ctrl3.refresh()
	ctrl3.toggleEngine(.omlx)
	ctrl3.applySelection()
	assertTrue(p3.heavyPromptCount == 1, "heavy jobs must prompt user")
	assertTrue(c3.runCalls.isEmpty, "declined heavy job prompt must not start serve")

	// 6. ProcessManagerModel shares MetalLimitStore & memoizes filtered items
	let pm = ProcessManagerModel(controller: ctrl)
	pm.updateMetalDraft(144)
	assertTrue(ctrl.metalDraftGiB == 144, "ProcessManagerModel shares Controller's MetalLimitStore")

	let snapJSON = """
	{
		"memory": {"total_gib": 256, "used_gib": 80, "wired_gib": 50, "apps_gib": 20, "compressed_gib": 10, "cached_gib": 30, "free_gib": 176, "pressure": "normal", "metal_wired_limit_mb": 147456},
		"items": [
			{"id": "engine:omlx", "kind": "engine", "name": "oMLX", "detail": "LLM engine", "engine": "omlx", "bundle_id": "app.omlx", "bundle_path": null, "pid": 10, "pids": [10], "proc_count": 1, "rss_gib": 30.0, "cpu_pct": 1.0, "protected": false, "is_heavy": false, "command": "omlx-server"},
			{"id": "app:com.brave.Browser", "kind": "app", "name": "Brave", "detail": "3 procs", "engine": null, "bundle_id": "com.brave.Browser", "bundle_path": "/Applications/Brave.app", "pid": 20, "pids": [20], "proc_count": 3, "rss_gib": 8.5, "cpu_pct": 2.0, "protected": false, "is_heavy": false, "command": "Brave"},
			{"id": "app:com.apple.finder", "kind": "app", "name": "Finder", "detail": "1 proc", "engine": null, "bundle_id": "com.apple.finder", "bundle_path": "/System/Library/CoreServices/Finder.app", "pid": 30, "pids": [30], "proc_count": 1, "rss_gib": 2.0, "cpu_pct": 0.1, "protected": true, "is_heavy": false, "command": "Finder"}
		]
	}
	"""
	c2.nextProcs = try! JSONDecoder().decode(ProcSnapshot.self, from: Data(snapJSON.utf8))
	pm.refresh(force: true)
	assertTrue(pm.reclaimableAppsGiB == 8.5, "reclaimableAppsGiB excludes protected apps")
	pm.filterTab = .engines
	assertTrue(pm.filteredItems.count == 1 && pm.filteredItems[0].id == "engine:omlx", "ProcessManagerModel memoized filter works")

	// 7. ModelsWindowState memoizes & deduplicates shared paths on disk
	let mstate = ModelsWindowState()
	mstate.refreshDerived(from: ctrl)
	// gemma (16) + qwen4 shared across omlx & splash (36 once) = 52 GiB
	assertTrue(mstate.cachedAllEntries.count == 3, "ModelsWindowState collects all 3 entries")
	assertTrue(mstate.cachedTotalDiskGiB == 52.0, "ModelsWindowState deduplicates shared paths on disk (got \(mstate.cachedTotalDiskGiB))")
	mstate.searchText = "qwen4 omlx"
	mstate.refreshDerived(from: ctrl)
	assertTrue(mstate.cachedFilteredEntries.count == 1 && mstate.cachedFilteredEntries[0].engine == .omlx, "multi-token search filters engine+model")

	// 8. Splash visibility, switch plan, co-serve plan, stop plan, and EngineCatalogItem decoding
	let c4 = MockServeModeClient()
	let p4 = MockPrompting()
	let ctrl4 = Controller(client: c4, prompts: p4)
	c4.nextStatus = makeStatus(darkbloomRunning: true, omlxAnswering: false, includeCatalog: true)
	ctrl4.refresh()
	assertTrue(ctrl4.status?.visibleEngines.contains(.splash) == true, "Splash must appear in visibleEngines when installed")

	// Switch from Darkbloom -> Splash
	ctrl4.toggleEngine(.darkbloom)
	ctrl4.toggleEngine(.splash)
	let switchPlan = ctrl4.pendingChangePlan
	assertTrue(switchPlan.actionTitle == "Switch to Splash", "expected Switch to Splash, got \(switchPlan.actionTitle)")
	c4.runCalls.removeAll()
	ctrl4.applySelection()
	assertTrue(c4.runCalls.first == ["serve", "splash", "--keep-apps"], "switch to Splash invokes serve splash --keep-apps, got \(c4.runCalls)")

	// Decode Engines catalog item for headless Splash CLI
	let splashCatalogJSON = """
	{
		"id": "splash",
		"name": "Splash",
		"summary": "Standalone Apple Silicon inference engine.",
		"homepage": "https://github.com/incoai/splash",
		"source": "Homebrew / GitHub Release",
		"installed": true,
		"app_installed": false,
		"cli_installed": true,
		"version": "1.9.0",
		"latest_version": "1.9.1",
		"update_available": true,
		"app_path": null,
		"note": "Headless CLI · also used by oMLX",
		"recommended": true
	}
	"""
	let splashItem = try! JSONDecoder().decode(EngineCatalogItem.self, from: Data(splashCatalogJSON.utf8))
	assertTrue(splashItem.installed && splashItem.cli_installed && !splashItem.app_installed, "Splash CLI catalog item decodes installed=true")
	assertTrue(splashItem.hasUpdate && splashItem.engineID == .splash, "Splash CLI catalog item flags update_available")

	print("PASS: Swift unit tests (light status merge, engine specs, MetalLimitStore, adaptive polling, selection/prompt seam, shared Metal store, memoized catalog, Splash switching)")
}

@main
struct ServeModeTestRunner {
	static func main() {
		MainActor.assumeIsolated {
			runAllTests()
		}
	}
}

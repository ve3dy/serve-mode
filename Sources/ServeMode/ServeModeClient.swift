// Typed CLI & user-prompting seams for Controller, MetalLimitStore, and ProcessManagerModel.
// Enables pure in-memory Swift unit tests with zero shell spawns or modal NSAlerts.
import Foundation

struct CleanJSONPayload: Decodable, Equatable {
	let ram_freed_gib: Double
	let cache_purged_gib: Double
}

struct QuitAppsJSONPayload: Decodable, Equatable {
	let freed_gib: Double
}

@MainActor
protocol ServeModeClient: AnyObject {
	func status(light: Bool, done: @escaping @MainActor (Status?, String?) -> Void)
	func procs(done: @escaping @MainActor (ProcSnapshot?, String?) -> Void)
	func clean(deep: Bool, done: @escaping @MainActor (ServeModeScript.Result, CleanResult?) -> Void)
	func quitApps(done: @escaping @MainActor (ServeModeScript.Result, String?) -> Void)
	func setModels(engine: EngineID, models: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void)
	func checkUpdate(force: Bool, done: @escaping @MainActor (UpdateInfo?, String?) -> Void)
	func engines(checkUpdates: Bool, force: Bool, done: @escaping @MainActor (EngineCatalog?, String?) -> Void)
	func run(_ args: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void)
	@discardableResult
	func stream(
		_ args: [String],
		onLine: @escaping @MainActor (String) -> Void,
		done: @escaping @MainActor (ServeModeScript.Result) -> Void
	) -> Process?
}

@MainActor
protocol UserPrompting: AnyObject {
	func confirmHeavyJobs(_ jobs: [HeavyJob], targetLabel: String) -> Bool
	func confirmQuitAllApps() -> Bool
	func showFailure(_ title: String, _ result: ServeModeScript.Result)
}

@MainActor
final class AppKitPrompting: UserPrompting {
	static let shared = AppKitPrompting()
	func confirmHeavyJobs(_ jobs: [HeavyJob], targetLabel: String) -> Bool {
		Alerts.confirmHeavyJobs(jobs, targetLabel: targetLabel)
	}
	func confirmQuitAllApps() -> Bool {
		Alerts.confirmQuitAllApps()
	}
	func showFailure(_ title: String, _ result: ServeModeScript.Result) {
		Alerts.showFailure(title, result)
	}
}

@MainActor
final class CLIServeModeClient: ServeModeClient {
	static let shared = CLIServeModeClient()

	func status(light: Bool, done: @escaping @MainActor (Status?, String?) -> Void) {
		ServeModeScript.status(light: light, done: done)
	}

	func procs(done: @escaping @MainActor (ProcSnapshot?, String?) -> Void) {
		ServeModeScript.procs(done: done)
	}

	func clean(deep: Bool, done: @escaping @MainActor (ServeModeScript.Result, CleanResult?) -> Void) {
		ServeModeScript.clean(deep: deep, done: done)
	}

	func quitApps(done: @escaping @MainActor (ServeModeScript.Result, String?) -> Void) {
		ServeModeScript.quitApps(done: done)
	}

	func setModels(engine: EngineID, models: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void) {
		ServeModeScript.setModels(engine: engine, models: models, done: done)
	}

	func checkUpdate(force: Bool, done: @escaping @MainActor (UpdateInfo?, String?) -> Void) {
		ServeModeScript.checkUpdate(force: force, done: done)
	}

	func engines(checkUpdates: Bool, force: Bool, done: @escaping @MainActor (EngineCatalog?, String?) -> Void) {
		ServeModeScript.engines(checkUpdates: checkUpdates, force: force, done: done)
	}

	func run(_ args: [String], done: @escaping @MainActor (ServeModeScript.Result) -> Void) {
		ServeModeScript.run(args, done: done)
	}

	@discardableResult
	func stream(
		_ args: [String],
		onLine: @escaping @MainActor (String) -> Void,
		done: @escaping @MainActor (ServeModeScript.Result) -> Void
	) -> Process? {
		ServeModeScript.stream(args, onLine: onLine, done: done)
	}
}

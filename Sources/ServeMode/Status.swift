// The model: `serve-mode status --json` and `serve-mode procs --json`, decoded.
import Foundation
import Metal

enum MetalLimit {
	static var totalGiB: Int {
		max(16, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
	}
	static var minGiB: Int {
		max(8, min(64, totalGiB / 4))
	}
	/// Hard UI ceiling: leave at least 8 GiB for macOS on >=32 GB Macs (4 GiB on 16-24 GB Macs).
	static var maxGiB: Int {
		max(minGiB, totalGiB - (totalGiB >= 32 ? 8 : 4))
	}
	/// Values above this leave < 16 GiB for macOS (>=32 GB Macs) or < 8 GiB (<32 GB Macs).
	static var cautionGiB: Int {
		max(minGiB, totalGiB - (totalGiB >= 32 ? 16 : 8))
	}
	static var recommendedWorkingSetGiB: Double {
		guard let dev = MTLCreateSystemDefaultDevice() else { return Double(cautionGiB) }
		return Double(dev.recommendedMaxWorkingSetSize) / 1_073_741_824.0
	}
	static func effectiveGiB(wiredLimitMB: Int?) -> Double {
		if let mb = wiredLimitMB, mb > 0 { return Double(mb) / 1024.0 }
		return recommendedWorkingSetGiB
	}
	static func snappedGiB(_ value: Double) -> Double {
		let rounded = (value / 4.0).rounded() * 4.0
		return min(Double(maxGiB), max(Double(minGiB), rounded))
	}
	static var presetsGiB: [Int] {
		[totalGiB - 64, totalGiB - 32, totalGiB - 12].filter { $0 >= minGiB && $0 <= maxGiB }
	}
}

enum EngineID: String, CaseIterable, Identifiable, Hashable {
	case darkbloom, omlx, splash, sushi, tensorfold, mlx

	var id: String { rawValue }

	var displayName: String {
		switch self {
		case .darkbloom: return "Darkbloom"
		case .omlx: return "oMLX"
		case .splash: return "Splash"
		case .sushi: return "Sushi"
		case .tensorfold: return "TensorFold"
		case .mlx: return "MLX-Serve"
		}
	}

	/// Darkbloom, oMLX (multi-model LRU), and Sushi (--max-resident-models) can serve multiple models concurrently;
	/// Splash, TensorFold, and MLX-Serve host one active model per process.
	var supportsMultiModel: Bool {
		switch self {
		case .darkbloom, .omlx, .sushi: return true
		case .splash, .tensorfold, .mlx: return false
		}
	}

	/// Fallback peak RAM estimate when no on-disk model size is discovered.
	var fallbackBudgetGiB: Double {
		switch self {
		case .darkbloom: return 45
		case .omlx: return 80
		case .splash: return 75
		case .sushi: return 200
		case .tensorfold: return 210
		case .mlx: return 200
		}
	}

	/// KV + hot-cache overhead added on top of selected model weights.
	func overheadGiB(coServing: Bool) -> Double {
		switch self {
		case .darkbloom: return 14
		case .omlx: return coServing ? 20 : 34
		case .splash: return coServing ? 14 : 22
		case .sushi: return 18
		case .tensorfold: return 20
		case .mlx: return 18
		}
	}
}

struct EngineSpecDTO: Decodable, Equatable {
	let id: String?
	let display_name: String?
	let default_port: Int?
	let supports_multi_model: Bool?
	let overhead_solo_gib: Double
	let overhead_coserve_gib: Double
	let fallback_budget_gib: Double

	func overheadGiB(coServing: Bool) -> Double {
		coServing ? overhead_coserve_gib : overhead_solo_gib
	}
}

struct ModelInfo: Decodable, Equatable, Identifiable {
	let id: String
	let name: String
	let path: String
	let size_gib: Double
}

struct HeavyJob: Decodable, Equatable {
	let pid: Int
	let gib: Double
	let command: String

	/// "python quantize.py" for ".venv/bin/python ergo/quantize.py --rows …".
	var shortCommand: String {
		let words = command.split(separator: " ").prefix(2).map { ($0 as NSString).lastPathComponent }
		let short = words.joined(separator: " ")
		return short.count > 40 ? String(short.prefix(39)) + "…" : short
	}
}

struct CleanResult: Equatable {
	let ramFreedGiB: Double
	let cachePurgedGiB: Double
	let timeString: String

	var shortSummary: String {
		let hasRam = ramFreedGiB >= 0.1
		let hasCache = cachePurgedGiB >= 0.1
		if hasRam && hasCache {
			return "\(formatGiB(ramFreedGiB)) RAM · \(formatGiB(cachePurgedGiB)) cache"
		}
		if hasRam { return "\(formatGiB(ramFreedGiB)) RAM" }
		if hasCache { return "\(formatGiB(cachePurgedGiB)) cache" }
		return "Already clean"
	}

	var menuFlash: String {
		if ramFreedGiB >= 0.1 { return "\(formatGiB(ramFreedGiB)) RAM freed" }
		if cachePurgedGiB >= 0.1 { return "\(formatGiB(cachePurgedGiB)) cache purged" }
		return "Clean"
	}
}

struct UpdateInfo: Decodable, Equatable {
	let current: String
	let latest: String
	let tag: String
	let update_available: Bool
	let url: String
	let asset_url: String
	let asset_name: String
	let sums_url: String
	let notes: String
	let checked_at: Int
	let error: String?
}

struct EngineCatalogItem: Decodable, Equatable, Identifiable {
	let id: String
	let name: String
	let summary: String
	let homepage: String
	let source: String
	let installed: Bool
	let app_installed: Bool
	let cli_installed: Bool
	let version: String?
	let latest_version: String?
	let update_available: Bool?
	let app_path: String?
	let note: String?
	let recommended: Bool

	var engineID: EngineID? { EngineID(rawValue: id) }
	var hasUpdate: Bool { update_available == true }
}

struct EngineCatalog: Decodable, Equatable {
	let homebrew_installed: Bool
	let updates_checked_at: Int?
	let updates_available_count: Int?
	let check_error: String?
	let engines: [EngineCatalogItem]

	var updatesCount: Int {
		updates_available_count ?? engines.filter(\.hasUpdate).count
	}
}

struct Status: Decodable, Equatable {
	let version: String?
	let auto_update: Bool?
	let mode: String
	let darkbloom_running: Bool
	let darkbloom_loaded_models: [String]
	let mlx_answering: Bool
	let tensorfold_running: Bool
	let tensorfold_serving: Bool
	let sushi_running: Bool
	let sushi_answering: Bool
	let omlx_running: Bool
	let omlx_answering: Bool
	let splash_running: Bool?
	let splash_answering: Bool?
	let dual_active: Bool?
	let quit_apps_count: Int?
	let installed_engines: [String]?
	let engine_ports: [String: Int]?
	let engine_specs: [String: EngineSpecDTO]?
	let router_running: Bool?
	let router_port: Int?
	let router_auto_swap: Bool?
	let router_swapping_to: String?
	let router_in_flight: Int?
	let active_models: [String]?
	let backend_models: [String: [String]]?
	let engine_mem_gib: [String: Double]?
	var available_models: [String: [ModelInfo]]?
	var selected_models: [String: [String]]?
	let mem_used_gib: Double
	let mem_free_gib: Double
	let mem_wired_gib: Double?
	let mem_apps_gib: Double?
	let mem_compressed_gib: Double?
	let mem_cached_gib: Double?
	let mem_pressure: String?
	let metal_wired_limit_mb: Int?
	let heavy_gib: Double
	let heavy_jobs: [HeavyJob]

	var anyServerRunning: Bool { !runningEngines.isEmpty }
	var closedAppsCount: Int { quit_apps_count ?? 0 }

	/// Engines installed on this Mac (plus any engine currently running).
	var visibleEngines: [EngineID] {
		guard let installed = installed_engines else { return EngineID.allCases }
		let installedSet = Set(installed.compactMap(EngineID.init(rawValue:)))
		let visible = installedSet.union(runningEngines)
		return EngineID.allCases.filter { visible.contains($0) }
	}

	func port(for engine: EngineID) -> Int? {
		engine_ports?[engine.rawValue]
	}

	var runningEngines: Set<EngineID> {
		var set: Set<EngineID> = []
		if darkbloom_running { set.insert(.darkbloom) }
		if omlx_answering || omlx_running { set.insert(.omlx) }
		if (splash_answering ?? false) || (splash_running ?? false) { set.insert(.splash) }
		if sushi_answering || sushi_running { set.insert(.sushi) }
		if tensorfold_serving || tensorfold_running { set.insert(.tensorfold) }
		if mlx_answering { set.insert(.mlx) }
		return set
	}

	var modeEngines: Set<EngineID> {
		if mode == "off" || mode.isEmpty { return [] }
		let normalized = mode == "dual" ? "darkbloom,omlx" : mode
		let ids = normalized.split(separator: ",").compactMap { EngineID(rawValue: String($0)) }
		return Set(ids)
	}

	func isRunning(_ engine: EngineID) -> Bool {
		switch engine {
		case .darkbloom: return darkbloom_running
		case .omlx: return omlx_answering || omlx_running
		case .splash: return (splash_answering ?? false) || (splash_running ?? false)
		case .sushi: return sushi_answering || sushi_running
		case .tensorfold: return tensorfold_serving || tensorfold_running
		case .mlx: return mlx_answering
		}
	}

	func isAnswering(_ engine: EngineID) -> Bool {
		switch engine {
		case .darkbloom: return darkbloom_running
		case .omlx: return omlx_answering
		case .splash: return splash_answering ?? false
		case .sushi: return sushi_answering
		case .tensorfold: return tensorfold_serving
		case .mlx: return mlx_answering
		}
	}

	func models(for engine: EngineID) -> [String] {
		if let list = backend_models?[engine.rawValue], !list.isEmpty { return list }
		if engine == .darkbloom { return darkbloom_loaded_models }
		return []
	}

	func availableModels(for engine: EngineID) -> [ModelInfo] {
		available_models?[engine.rawValue] ?? []
	}

	func selectedModels(for engine: EngineID) -> [String] {
		selected_models?[engine.rawValue] ?? []
	}

	func memGiB(for engine: EngineID) -> Double {
		engine_mem_gib?[engine.rawValue] ?? 0
	}

	/// Estimates combined peak GPU/RAM footprint (weights + KV/cache overhead) for a chosen set of engines & models.
	func estimatedBudgetGiB(for engines: Set<EngineID>, chosenModels: [EngineID: [String]]) -> Double {
		let coServing = engines.count > 1
		var total = 0.0
		for eng in engines {
			let sel = chosenModels[eng] ?? selectedModels(for: eng)
			total += estimatedEngineBudgetGiB(for: eng, models: sel, coServing: coServing)
		}
		return total
	}

	func estimatedEngineBudgetGiB(for engine: EngineID, models: [String], coServing: Bool) -> Double {
		let avail = availableModels(for: engine)
		let matched = avail.filter { models.contains($0.id) }
		let weights = matched.reduce(0.0) { $0 + $1.size_gib }
		let spec = engine_specs?[engine.rawValue]
		if weights > 0 {
			let overhead = spec?.overheadGiB(coServing: coServing) ?? engine.overheadGiB(coServing: coServing)
			return weights + overhead
		}
		let fallback = spec?.fallback_budget_gib ?? engine.fallbackBudgetGiB
		return min(fallback, Double(MetalLimit.totalGiB) * 0.85)
	}

	/// Preserves cached model catalog fields when merging a lightweight status poll (`--light`).
	func mergingCatalog(from previous: Status?) -> Status {
		guard let prev = previous else { return self }
		var copy = self
		if copy.available_models == nil { copy.available_models = prev.available_models }
		if copy.selected_models == nil { copy.selected_models = prev.selected_models }
		return copy
	}

	/// Resolves display model name from Python's catalog (`ModelInfo.name`) before falling back to compact ID truncation.
	func displayModelName(_ id: String, for engine: EngineID? = nil) -> String {
		if let eng = engine, let hit = availableModels(for: eng).first(where: { $0.id == id }) {
			return hit.name
		}
		if let all = available_models {
			for list in all.values {
				if let hit = list.first(where: { $0.id == id }) { return hit.name }
			}
		}
		let base = id.split(separator: "/").last.map(String.init) ?? id
		return base.count > 22 ? String(base.prefix(21)) + "…" : base
	}
}

struct ProcMemory: Decodable, Equatable {
	let total_gib: Double
	let used_gib: Double
	let wired_gib: Double
	let apps_gib: Double
	let compressed_gib: Double
	let cached_gib: Double
	let free_gib: Double
	let pressure: String
	let metal_wired_limit_mb: Int?
}

struct ProcItem: Decodable, Equatable, Identifiable {
	let id: String
	let kind: String          // "app" | "engine" | "job" | "process"
	let name: String
	let detail: String
	let engine: String?
	let bundle_id: String?
	let bundle_path: String?
	let pid: Int
	let pids: [Int]
	let proc_count: Int
	let rss_gib: Double       // physical memory footprint (Activity Monitor parity: RAM + GPU + compressed)
	let resident_gib: Double?
	let wired_gib: Double?
	let peak_gib: Double?
	let cpu_pct: Double
	let protected: Bool
	let is_heavy: Bool
	let command: String
}

struct ProcSnapshot: Decodable, Equatable {
	let memory: ProcMemory
	let items: [ProcItem]
}

/// Activity Monitor's units: binary sizes labelled GB ("83.2 GB").
func formatGiB(_ value: Double) -> String {
	if value < 0.005 { return "0 GB" }
	return ByteCountFormatter.string(fromByteCount: Int64(max(0, value) * 1_073_741_824), countStyle: .memory)
}

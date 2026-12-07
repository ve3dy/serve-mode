// The model: `serve-mode status --json` and `serve-mode procs --json`, decoded.
import Foundation
import Metal

enum MetalLimit {
	static var totalGiB: Int {
		max(16, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
	}
	static var minGiB: Int {
		min(64, max(32, totalGiB / 4))
	}
	/// Hard UI ceiling: always leave at least 8 GiB for macOS kernel & desktop.
	static var maxGiB: Int {
		max(minGiB, totalGiB - 8)
	}
	/// Values above this leave < 16 GiB for macOS and show an orange caution tint.
	static var cautionGiB: Int {
		max(minGiB, totalGiB - 16)
	}
	static var recommendedWorkingSetGiB: Double {
		guard let dev = MTLCreateSystemDefaultDevice() else { return Double(cautionGiB) }
		return Double(dev.recommendedMaxWorkingSetSize) / 1_073_741_824.0
	}
	static func effectiveGiB(wiredLimitMB: Int?) -> Double {
		if let mb = wiredLimitMB, mb > 0 { return Double(mb) / 1024.0 }
		return recommendedWorkingSetGiB
	}
	static var presetsGiB: [Int] {
		[totalGiB - 64, totalGiB - 32, totalGiB - 12].filter { $0 >= minGiB && $0 <= maxGiB }
	}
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

enum ServeModeKind: String {
	case dual, darkbloom, mlx, tensorfold, sushi, omlx, off

	var displayName: String {
		switch self {
		case .dual: return "Darkbloom + oMLX"
		case .darkbloom: return "Darkbloom"
		case .mlx: return "MLX"
		case .tensorfold: return "TensorFold"
		case .sushi: return "Sushi"
		case .omlx: return "oMLX"
		case .off: return "Off"
		}
	}

	var shortName: String {
		switch self {
		case .dual: return "Dual"
		default: return displayName
		}
	}

	/// Fits comfortably alongside desktop apps on a 256 GB Mac Studio without quitting them.
	var fitsWithDesktopApps: Bool {
		switch self {
		case .dual, .darkbloom, .omlx: return true
		case .mlx, .tensorfold, .sushi, .off: return false
		}
	}
}

struct Status: Decodable, Equatable {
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
	let dual_active: Bool?
	let quit_apps_count: Int?
	let router_running: Bool?
	let router_auto_swap: Bool?
	let router_swapping_to: String?
	let router_in_flight: Int?
	let active_models: [String]?
	let backend_models: [String: [String]]?
	let engine_mem_gib: [String: Double]?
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

	var kind: ServeModeKind { ServeModeKind(rawValue: mode) ?? .off }
	var anyServerRunning: Bool {
		darkbloom_running || mlx_answering || tensorfold_running || tensorfold_serving
			|| sushi_running || sushi_answering || omlx_running || omlx_answering
	}
	var isDualActive: Bool { dual_active ?? (darkbloom_running && omlx_answering) }
	var closedAppsCount: Int { quit_apps_count ?? 0 }

	func models(for engine: String) -> [String] {
		if let list = backend_models?[engine], !list.isEmpty { return list }
		if engine == "darkbloom" { return darkbloom_loaded_models }
		return []
	}

	func memGiB(for engine: String) -> Double {
		engine_mem_gib?[engine] ?? 0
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
	let rss_gib: Double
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

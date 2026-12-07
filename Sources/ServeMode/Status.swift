// The model: `serve-mode status --json`, decoded.
import Foundation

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
	case darkbloom, mlx, tensorfold, sushi, omlx, off

	var displayName: String {
		switch self {
		case .darkbloom: return "Darkbloom"
		case .mlx: return "MLX"
		case .tensorfold: return "TensorFold"
		case .sushi: return "Sushi"
		case .omlx: return "oMLX"
		case .off: return "Off"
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
	let router_running: Bool?
	let router_auto_swap: Bool?
	let router_swapping_to: String?
	let router_in_flight: Int?
	let active_models: [String]?
	let mem_used_gib: Double
	let mem_free_gib: Double
	let heavy_gib: Double
	let heavy_jobs: [HeavyJob]

	var kind: ServeModeKind { ServeModeKind(rawValue: mode) ?? .off }
	var anyServerRunning: Bool {
		darkbloom_running || mlx_answering || tensorfold_running || tensorfold_serving
			|| sushi_running || sushi_answering || omlx_running || omlx_answering
	}
}

/// Activity Monitor's units: binary sizes labelled GB ("83.2 GB").
func formatGiB(_ value: Double) -> String {
	ByteCountFormatter.string(fromByteCount: Int64(value * 1_073_741_824), countStyle: .memory)
}

// Runs the serve-mode script. Every call runs off the main thread and completes on the main thread.
import Foundation

enum ServeModeScript {
	static let home = FileManager.default.homeDirectoryForCurrentUser.path
	/// The symlink into this project's bin/serve-mode; absolute, so no PATH lookup.
	static let path = home + "/.local/bin/serve-mode"
	static let logPath = home + "/Library/Logs/serve-mode.log"

	struct Result {
		let status: Int32
		let stdout: String
		let stderr: String

		/// stderr, else stdout, else a generic line: what to show when the script failed.
		var failureText: String {
			let text = stderr.isEmpty ? stdout : stderr
			return text.isEmpty ? "serve-mode exited with status \(status). See \(ServeModeScript.logPath)." : text
		}
	}

	/// Runs serve-mode with `args` in the background; `done` gets the result on the main thread.
	static func run(_ args: [String], done: @escaping @MainActor (Result) -> Void) {
		DispatchQueue.global(qos: .userInitiated).async {
			let result = runSync(args)
			DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
		}
	}

	/// `serve-mode status --json`; nil status plus an error text when it fails.
	static func status(done: @escaping @MainActor (Status?, String?) -> Void) {
		run(["status", "--json"]) { result in
			if result.status == 0, let status = try? JSONDecoder().decode(Status.self, from: Data(result.stdout.utf8)) {
				done(status, nil)
			} else {
				done(nil, result.stderr.isEmpty ? "serve-mode status --json failed (\(result.status))" : result.stderr)
			}
		}
	}

	/// `serve-mode procs --json`; nil snapshot plus an error text when it fails.
	static func procs(done: @escaping @MainActor (ProcSnapshot?, String?) -> Void) {
		run(["procs", "--json"]) { result in
			if result.status == 0, let snap = try? JSONDecoder().decode(ProcSnapshot.self, from: Data(result.stdout.utf8)) {
				done(snap, nil)
			} else {
				done(nil, result.stderr.isEmpty ? "serve-mode procs --json failed (\(result.status))" : result.stderr)
			}
		}
	}

	/// `serve-mode clean`; on success the "freed N GiB" part of its output.
	static func clean(done: @escaping @MainActor (Result, String?) -> Void) {
		run(["clean"]) { result in
			let freed = result.stdout.range(of: #"freed [0-9.]+ GiB"#, options: .regularExpression).map { String(result.stdout[$0]) }
			done(result, result.status == 0 ? (freed ?? "done") : nil)
		}
	}

	/// `serve-mode quit-apps`; on success the "freed N GiB" part of its output.
	static func quitApps(done: @escaping @MainActor (Result, String?) -> Void) {
		run(["quit-apps"]) { result in
			let freed = result.stdout.range(of: #"freed [0-9.]+ GiB"#, options: .regularExpression).map { String(result.stdout[$0]) }
			done(result, result.status == 0 ? (freed ?? "done") : nil)
		}
	}

	/// Blocking run; call off the main thread.
	static func runSync(_ args: [String]) -> Result {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: path)
		process.arguments = args
		var env = ProcessInfo.processInfo.environment
		// launchd's PATH is minimal; the script calls jq, curl, lsappinfo, sudo, purge.
		env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:\(home)/.local/bin"
		process.environment = env
		let out = Pipe(), err = Pipe()
		process.standardOutput = out
		process.standardError = err
		process.standardInput = FileHandle.nullDevice
		do { try process.run() } catch {
			return Result(status: -1, stdout: "", stderr: "Could not run \(path): \(error.localizedDescription)")
		}
		// Drain stderr concurrently so a full pipe can't stall the script.
		var errData = Data()
		let errDone = DispatchSemaphore(value: 0)
		DispatchQueue.global().async {
			errData = err.fileHandleForReading.readDataToEndOfFile()
			errDone.signal()
		}
		let outData = out.fileHandleForReading.readDataToEndOfFile()
		errDone.wait()
		process.waitUntilExit()
		return Result(status: process.terminationStatus,
		              stdout: String(decoding: outData, as: UTF8.self),
		              stderr: String(decoding: errData, as: UTF8.self))
	}
}

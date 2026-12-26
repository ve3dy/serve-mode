// Runs the serve-mode script. Every call runs off the main thread and completes on the main thread.
import Foundation

enum ServeModeScript {
	static let home = FileManager.default.homeDirectoryForCurrentUser.path
	/// Prefer ~/.local/bin/serve-mode when executable (dev & CLI installs),
	/// falling back to the self-contained script bundled inside ServeMode.app/Contents/Resources/bin/.
	static var path: String {
		let userPath = home + "/.local/bin/serve-mode"
		if FileManager.default.isExecutableFile(atPath: userPath) {
			return userPath
		}
		if let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/serve-mode").path,
		   FileManager.default.isExecutableFile(atPath: bundled) {
			return bundled
		}
		return userPath
	}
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

	/// Runs serve-mode and decodes JSON off the main thread before invoking `done` on `@MainActor`.
	/// Surfaces JSON decode failures explicitly instead of silently swallowing them.
	private static func runDecoded<T: Decodable>(
		_ args: [String],
		as type: T.Type,
		done: @escaping @MainActor (Result, T?, String?) -> Void
	) {
		DispatchQueue.global(qos: .userInitiated).async {
			let result = runSync(args)
			var decoded: T? = nil
			var decodeError: String? = nil
			if result.status == 0 {
				do {
					decoded = try JSONDecoder().decode(T.self, from: Data(result.stdout.utf8))
				} catch {
					decodeError = "Invalid JSON from serve-mode \(args.joined(separator: " ")): \(error.localizedDescription)"
				}
			}
			DispatchQueue.main.async { MainActor.assumeIsolated { done(result, decoded, decodeError) } }
		}
	}

	/// `serve-mode status --json [--light]`; nil status plus an error text when it fails.
	static func status(light: Bool = false, done: @escaping @MainActor (Status?, String?) -> Void) {
		let args = light ? ["status", "--json", "--light"] : ["status", "--json"]
		runDecoded(args, as: Status.self) { result, status, decodeError in
			if let status {
				done(status, nil)
			} else if let decodeError {
				done(nil, decodeError)
			} else {
				done(nil, result.stderr.isEmpty ? "serve-mode \(args.joined(separator: " ")) failed (\(result.status))" : result.stderr)
			}
		}
	}

	/// `serve-mode procs --json`; nil snapshot plus an error text when it fails.
	static func procs(done: @escaping @MainActor (ProcSnapshot?, String?) -> Void) {
		runDecoded(["procs", "--json"], as: ProcSnapshot.self) { result, snap, decodeError in
			if let snap {
				done(snap, nil)
			} else if let decodeError {
				done(nil, decodeError)
			} else {
				done(nil, result.stderr.isEmpty ? "serve-mode procs --json failed (\(result.status))" : result.stderr)
			}
		}
	}

	/// `serve-mode clean [--deep] --json`; decodes structured RAM freed and file cache purged directly.
	static func clean(deep: Bool = false, done: @escaping @MainActor (Result, CleanResult?) -> Void) {
		let args = deep ? ["clean", "--deep", "--json"] : ["clean", "--json"]
		runDecoded(args, as: CleanJSONPayload.self) { result, payload, _ in
			guard result.status == 0, let payload else {
				done(result, nil)
				return
			}
			let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
			done(result, CleanResult(ramFreedGiB: payload.ram_freed_gib, cachePurgedGiB: payload.cache_purged_gib, timeString: time))
		}
	}

	/// `serve-mode quit-apps --json`; decodes structured freed GiB directly.
	static func quitApps(done: @escaping @MainActor (Result, String?) -> Void) {
		runDecoded(["quit-apps", "--json"], as: QuitAppsJSONPayload.self) { result, payload, _ in
			guard result.status == 0 else {
				done(result, nil)
				return
			}
			if let payload {
				done(result, String(format: "freed %.1f GiB", payload.freed_gib))
			} else {
				done(result, "done")
			}
		}
	}

	/// Saves selected model IDs for a runner (`serve-mode set-models <engine> <m1,m2>`).
	static func setModels(engine: EngineID, models: [String], done: @escaping @MainActor (Result) -> Void) {
		run(["set-models", engine.rawValue, models.joined(separator: ",")], done: done)
	}

	/// `serve-mode check-update --json [--force]`; decodes GitHub release check metadata off the main thread.
	static func checkUpdate(force: Bool = false, done: @escaping @MainActor (UpdateInfo?, String?) -> Void) {
		let args = force ? ["check-update", "--json", "--force"] : ["check-update", "--json"]
		runDecoded(args, as: UpdateInfo.self) { result, info, decodeError in
			if let info {
				done(info, info.error)
			} else {
				done(nil, decodeError ?? result.failureText)
			}
		}
	}

	/// `serve-mode engines --json [--check-updates] [--force]`; full catalog decoded off the main thread.
	static func engines(
		checkUpdates: Bool = false,
		force: Bool = false,
		done: @escaping @MainActor (EngineCatalog?, String?) -> Void
	) {
		var args = ["engines", "--json"]
		if checkUpdates { args.append("--check-updates") }
		if force { args.append("--force") }
		runDecoded(args, as: EngineCatalog.self) { result, cat, decodeError in
			if let cat {
				done(cat, cat.check_error)
			} else {
				done(nil, decodeError ?? result.failureText)
			}
		}
	}

	/// Terminates a streamed process AND its entire process group (curl/brew/tee children),
	/// escalating to SIGKILL so pipe FDs close immediately on cancel.
	static func cancel(_ process: Process) {
		let pid = process.processIdentifier
		guard pid > 1 else {
			process.terminate()
			return
		}
		_ = Darwin.kill(-pid, SIGTERM)
		process.terminate()
		DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
			if process.isRunning {
				_ = Darwin.kill(-pid, SIGKILL)
			}
		}
	}

	/// Runs serve-mode streaming combined stdout+stderr lines on the main thread; returns the running Process for cancellation.
	/// Spawns inside its own process group (`os.setpgrp`) so `cancel(_:)` stops nested `curl`/`brew`/`tee` children cleanly.
	@discardableResult
	static func stream(
		_ args: [String],
		onLine: @escaping @MainActor (String) -> Void,
		done: @escaping @MainActor (Result) -> Void
	) -> Process? {
		let scriptPath = path
		guard FileManager.default.isExecutableFile(atPath: scriptPath) else {
			let msg = "Could not run \(scriptPath): file is missing or not executable"
			DispatchQueue.main.async { MainActor.assumeIsolated { done(Result(status: -1, stdout: "", stderr: msg)) } }
			return nil
		}
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
		process.arguments = [
			"-c",
			"import os,sys; os.setpgrp(); os.execv(sys.argv[1], sys.argv[1:])",
			scriptPath,
		] + args
		var env = ProcessInfo.processInfo.environment
		env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:\(home)/.local/bin"
		process.environment = env

		let outPipe = Pipe()
		let errPipe = Pipe()
		process.standardOutput = outPipe
		process.standardError = errPipe
		process.standardInput = FileHandle.nullDevice

		do {
			try process.run()
		} catch {
			let msg = "Could not run \(path): \(error.localizedDescription)"
			DispatchQueue.main.async { MainActor.assumeIsolated { done(Result(status: -1, stdout: "", stderr: msg)) } }
			return nil
		}

		DispatchQueue.global(qos: .userInitiated).async {
			let outLock = NSLock()
			var allOut = ""
			var allErr = ""

			func pump(_ handle: FileHandle, isErr: Bool) {
				var buf = Data()
				while true {
					let chunk = handle.availableData
					if chunk.isEmpty { break }
					buf.append(chunk)
					while let nl = buf.firstIndex(of: 0x0A) {
						let lineData = buf[..<nl]
						buf.removeSubrange(...nl)
						let line = String(decoding: lineData, as: UTF8.self)
							.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
						outLock.lock()
						if isErr { allErr += line + "\n" } else { allOut += line + "\n" }
						outLock.unlock()
						if !line.isEmpty {
							DispatchQueue.main.async { MainActor.assumeIsolated { onLine(line) } }
						}
					}
				}
				if !buf.isEmpty {
					let line = String(decoding: buf, as: UTF8.self)
						.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
					outLock.lock()
					if isErr { allErr += line } else { allOut += line }
					outLock.unlock()
					if !line.isEmpty {
						DispatchQueue.main.async { MainActor.assumeIsolated { onLine(line) } }
					}
				}
			}

			let errDone = DispatchSemaphore(value: 0)
			DispatchQueue.global(qos: .userInitiated).async {
				pump(errPipe.fileHandleForReading, isErr: true)
				errDone.signal()
			}
			pump(outPipe.fileHandleForReading, isErr: false)
			errDone.wait()
			process.waitUntilExit()
			let res = Result(status: process.terminationStatus, stdout: allOut, stderr: allErr)
			DispatchQueue.main.async { MainActor.assumeIsolated { done(res) } }
		}
		return process
	}

	/// Blocking run; call off the main thread.
	static func runSync(_ args: [String]) -> Result {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: path)
		process.arguments = args
		var env = ProcessInfo.processInfo.environment
		// launchd's PATH is minimal; the script calls jq, curl, lsappinfo, sudo, purge, memory_pressure.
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

// A small window that shows the end of serve-mode's log, follows new lines, and can clear it.
// The script also trims the log on its own past 1 MB (see trim_log), so clearing is optional.
import AppKit
import SwiftUI

@MainActor
final class LogWindow {
	static let shared = LogWindow()
	private var managed: ManagedWindow<LogView>?
	private let model = LogModel()

	func show() {
		if managed == nil {
			managed = ManagedWindow(
				title: "Serve Mode Log",
				size: NSSize(width: 640, height: 420),
				autosaveName: "ServeModeLog",
				onShow: { [model] in model.start() },
				onClose: { [model] in model.stop() }
			) { [model] in
				LogView(model: model)
			}
		}
		managed?.show()
	}
}

@MainActor
final class LogModel: ObservableObject {
	/// Bytes shown: the tail of the file. SwiftUI text stays responsive at this size.
	private nonisolated static let shownBytes: UInt64 = 64 * 1024
	@Published private(set) var text = ""
	@Published private(set) var size: UInt64 = 0
	let path = ServeModeScript.logPath
	private let ioQueue = DispatchQueue(label: "com.veedy.serve-mode.log-tail", qos: .utility)
	private var fileSource: DispatchSourceFileSystemObject?
	private var retryTimer: Timer?
	private var watching = false

	func start() {
		watching = true
		reloadAsync(force: true)
		attachWatcher()
	}

	func stop() {
		watching = false
		retryTimer?.invalidate()
		retryTimer = nil
		detachWatcher()
	}

	private func detachWatcher() {
		fileSource?.cancel()
		fileSource = nil
	}

	private func attachWatcher() {
		detachWatcher()
		retryTimer?.invalidate()
		retryTimer = nil
		guard watching else { return }

		let fd = open(path, O_EVTONLY)
		if fd < 0 {
			// File does not exist yet: poll lightly until created, then switch to kqueue DispatchSource.
			retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
				MainActor.assumeIsolated {
					guard let self, self.watching else { return }
					if FileManager.default.fileExists(atPath: self.path) {
						self.reloadAsync(force: true)
						self.attachWatcher()
					}
				}
			}
			return
		}

		let src = DispatchSource.makeFileSystemObjectSource(
			fileDescriptor: fd,
			eventMask: [.write, .extend, .delete, .rename, .attrib],
			queue: ioQueue
		)
		src.setEventHandler { [weak self] in
			let flags = src.data
			let rotated = flags.contains(.delete) || flags.contains(.rename)
			guard let self else { return }
			let path = self.path
			let result = Self.readTailOffMain(path: path)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard self.watching else { return }
					self.applyLoaded(result)
					if rotated {
						self.attachWatcher()
					}
				}
			}
		}
		src.setCancelHandler {
			close(fd)
		}
		fileSource = src
		src.resume()
	}

	private func reloadAsync(force: Bool) {
		let path = self.path
		let prevSize = self.size
		ioQueue.async { [weak self] in
			let current = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
			guard force || current != prevSize else { return }
			let result = Self.readTailOffMain(path: path)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self?.applyLoaded(result)
				}
			}
		}
	}

	private nonisolated static func readTailOffMain(path: String) -> (size: UInt64, tail: String) {
		let current = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
		guard let handle = FileHandle(forReadingAtPath: path) else { return (0, "") }
		defer { try? handle.close() }
		let start = current > shownBytes ? current - shownBytes : 0
		try? handle.seek(toOffset: start)
		var tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
		if start > 0, let newline = tail.firstIndex(of: "\n") {
			tail = String(tail[tail.index(after: newline)...])
		}
		return (current, tail)
	}

	private func applyLoaded(_ result: (size: UInt64, tail: String)) {
		if size != result.size { size = result.size }
		if text != result.tail { text = result.tail }
	}

	/// Truncates in place, so serve-mode's open appends keep landing in the same file.
	func clear() {
		let path = self.path
		ioQueue.async { [weak self] in
			if let handle = FileHandle(forWritingAtPath: path) {
				try? handle.truncate(atOffset: 0)
				try? handle.close()
			}
			let result = Self.readTailOffMain(path: path)
			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					self?.applyLoaded(result)
				}
			}
		}
	}

	func revealInFinder() {
		NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
	}
}

struct LogView: View {
	@ObservedObject var model: LogModel

	var body: some View {
		VStack(spacing: 0) {
			ScrollViewReader { proxy in
				ScrollView {
					Text(model.text.isEmpty ? "The log is empty." : model.text)
						.font(.system(size: 11, design: .monospaced))
						.foregroundStyle(model.text.isEmpty ? .secondary : .primary)
						.textSelection(.enabled)
						.frame(maxWidth: .infinity, alignment: .leading)
						.padding(12)
					Color.clear.frame(height: 1).id("end")
				}
				.defaultScrollAnchor(.bottom)
				.onChange(of: model.text) { proxy.scrollTo("end", anchor: .bottom) }
			}
			Divider()
			HStack(spacing: 8) {
				Text("\(ByteCountFormatter.string(fromByteCount: Int64(model.size), countStyle: .file)) · trimmed automatically past 1 MB")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
				Spacer()
				Button("Show in Finder") { model.revealInFinder() }
				Button("Clear Log", role: .destructive) { model.clear() }
					.disabled(model.size == 0)
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
		}
		.frame(minWidth: 480, minHeight: 280)
	}
}

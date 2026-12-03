// A small window that shows the end of serve-mode's log, follows new lines, and can clear it.
// The script also trims the log on its own past 1 MB (see trim_log), so clearing is optional.
import AppKit
import SwiftUI

@MainActor
final class LogWindow: NSObject, NSWindowDelegate {
	static let shared = LogWindow()
	private var window: NSWindow?
	private let model = LogModel()

	func show() {
		if window == nil {
			let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
			                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
			                      backing: .buffered, defer: false)
			window.title = "Serve Mode Log"
			window.isReleasedWhenClosed = false
			window.contentView = NSHostingView(rootView: LogView(model: model))
			window.center()
			window.setFrameAutosaveName("ServeModeLog")
			window.delegate = self
			self.window = window
		}
		model.start()
		NSApp.activate(ignoringOtherApps: true)
		window?.makeKeyAndOrderFront(nil)
	}

	func windowWillClose(_ notification: Notification) { model.stop() }
}

@MainActor
final class LogModel: ObservableObject {
	/// Bytes shown: the tail of the file. SwiftUI text stays responsive at this size.
	private static let shownBytes: UInt64 = 64 * 1024
	@Published private(set) var text = ""
	@Published private(set) var size: UInt64 = 0
	let path = ServeModeScript.logPath
	private var timer: Timer?

	func start() {
		reload(force: true)
		timer?.invalidate()
		timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.reload(force: false) }
		}
	}

	func stop() {
		timer?.invalidate()
		timer = nil
	}

	private func reload(force: Bool) {
		let current = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
		guard force || current != size else { return }
		size = current
		guard let handle = FileHandle(forReadingAtPath: path) else { text = ""; return }
		defer { try? handle.close() }
		let start = current > Self.shownBytes ? current - Self.shownBytes : 0
		try? handle.seek(toOffset: start)
		var tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
		if start > 0, let newline = tail.firstIndex(of: "\n") { tail = String(tail[tail.index(after: newline)...]) }
		text = tail
	}

	/// Truncates in place, so serve-mode's open appends keep landing in the same file.
	func clear() {
		if let handle = FileHandle(forWritingAtPath: path) {
			try? handle.truncate(atOffset: 0)
			try? handle.close()
		}
		reload(force: true)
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

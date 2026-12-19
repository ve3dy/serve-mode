// Reusable managed NSWindow lifecycle wrapper replacing duplicated singleton boilerplate
// across About, Log, Memory & Processes, Models, and Engines windows.
import AppKit
import SwiftUI

@MainActor
final class ManagedWindow<Content: View>: NSObject, NSWindowDelegate {
	private let title: String
	private let defaultSize: NSSize
	private let styleMask: NSWindow.StyleMask
	private let autosaveName: String?
	private let makeContent: () -> Content
	private let onShow: (() -> Void)?
	private let onClose: (() -> Void)?
	private let onVisibilityChange: ((Bool) -> Void)?

	private var window: NSWindow?
	private(set) var isVisible = false

	init(
		title: String,
		size: NSSize,
		styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable],
		autosaveName: String? = nil,
		onShow: (() -> Void)? = nil,
		onClose: (() -> Void)? = nil,
		onVisibilityChange: ((Bool) -> Void)? = nil,
		@ViewBuilder content: @escaping () -> Content
	) {
		self.title = title
		self.defaultSize = size
		self.styleMask = styleMask
		self.autosaveName = autosaveName
		self.onShow = onShow
		self.onClose = onClose
		self.onVisibilityChange = onVisibilityChange
		self.makeContent = content
		super.init()
	}

	func show() {
		if window == nil {
			let win = NSWindow(
				contentRect: NSRect(origin: .zero, size: defaultSize),
				styleMask: styleMask,
				backing: .buffered,
				defer: false
			)
			win.title = title
			win.isReleasedWhenClosed = false
			win.contentView = NSHostingView(rootView: makeContent())
			win.center()
			if let autosaveName {
				win.setFrameAutosaveName(autosaveName)
			}
			win.delegate = self
			self.window = win
		}
		if !isVisible {
			isVisible = true
			onVisibilityChange?(true)
		}
		onShow?()
		NSApp.activate(ignoringOtherApps: true)
		window?.makeKeyAndOrderFront(nil)
	}

	func windowWillClose(_ notification: Notification) {
		if isVisible {
			isVisible = false
			onVisibilityChange?(false)
		}
		onClose?()
	}
}

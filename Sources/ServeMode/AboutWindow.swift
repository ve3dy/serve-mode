// Native About Serve Mode window with version metadata, Check for Updates,
// Install & Restart, and automatic background update toggle.
import AppKit
import SwiftUI

@MainActor
final class AboutWindow: NSObject, NSWindowDelegate {
	static let shared = AboutWindow()
	private var window: NSWindow?

	func show(controller: Controller) {
		if window == nil {
			let win = NSWindow(
				contentRect: NSRect(x: 0, y: 0, width: 344, height: 332),
				styleMask: [.titled, .closable],
				backing: .buffered,
				defer: false
			)
			win.title = "About Serve Mode"
			win.isReleasedWhenClosed = false
			win.contentView = NSHostingView(rootView: AboutView(controller: controller))
			win.center()
			win.delegate = self
			self.window = win
		}
		controller.checkForUpdates(force: false, allowAutoInstall: false)
		NSApp.activate(ignoringOtherApps: true)
		window?.makeKeyAndOrderFront(nil)
	}
}

struct AboutView: View {
	@ObservedObject var controller: Controller

	var body: some View {
		VStack(spacing: 14) {
			VStack(spacing: 6) {
				if let icon = NSApp.applicationIconImage {
					Image(nsImage: icon)
						.resizable()
						.interpolation(.high)
						.frame(width: 64, height: 64)
				}
				Text("Serve Mode")
					.font(.system(size: 17, weight: .semibold))
				Text("Version \(controller.currentVersion) · Apple silicon")
					.font(.system(size: 11.5))
					.foregroundStyle(.secondary)
					.monospacedDigit()
				Text("Menu-bar manager for local LLM servers, unified memory, and Metal limits.")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
					.fixedSize(horizontal: false, vertical: true)
					.padding(.horizontal, 12)
					.padding(.top, 2)
			}
			.padding(.top, 6)

			Divider()

			VStack(alignment: .leading, spacing: 10) {
				HStack(spacing: 8) {
					updateStatusIcon
					VStack(alignment: .leading, spacing: 2) {
						Text(updateHeadline)
							.font(.system(size: 12, weight: .medium))
						if let sub = updateSubline {
							Text(sub)
								.font(.system(size: 10.5))
								.foregroundStyle(.secondary)
								.lineLimit(2)
						}
					}
					Spacer(minLength: 4)
				}

				HStack(spacing: 8) {
					if controller.updateInfo?.update_available == true {
						Button(controller.installingUpdate ? "Installing…" : "Install & Restart") {
							controller.installUpdate(silent: false)
						}
						.controlSize(.small)
						.buttonStyle(.borderedProminent)
						.disabled(controller.installingUpdate)
					}
					Button(controller.checkingUpdate ? "Checking…" : "Check for Updates") {
						controller.checkForUpdates(force: true, allowAutoInstall: false)
					}
					.controlSize(.small)
					.buttonStyle(.bordered)
					.disabled(controller.checkingUpdate || controller.installingUpdate)
					Spacer()
				}

				Toggle("Automatically install updates", isOn: Binding(
					get: { controller.autoUpdateEnabled },
					set: { controller.setAutoUpdate($0) }
				))
				.toggleStyle(.checkbox)
				.controlSize(.small)
				.font(.system(size: 11.5))
				.help("Checks GitHub Releases every 6 hours and installs verified updates without stopping running LLM servers.")
			}
			.padding(11)
			.background(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.fill(Color.primary.opacity(0.05))
			)

			HStack(spacing: 10) {
				Button("GitHub") {
					if let url = URL(string: "https://github.com/ve3dy/serve-mode") {
						NSWorkspace.shared.open(url)
					}
				}
				.controlSize(.small)
				.buttonStyle(.bordered)

				Button("Releases") {
					let raw = controller.updateInfo?.url ?? "https://github.com/ve3dy/serve-mode/releases"
					if let url = URL(string: raw) {
						NSWorkspace.shared.open(url)
					}
				}
				.controlSize(.small)
				.buttonStyle(.bordered)

				Spacer()

				Text("CLI: serve-mode update")
					.font(.system(size: 10.5, design: .monospaced))
					.foregroundStyle(.secondary)
			}
		}
		.padding(18)
		.frame(width: 344)
	}

	@ViewBuilder
	private var updateStatusIcon: some View {
		if controller.checkingUpdate || controller.installingUpdate {
			ProgressView().controlSize(.small).frame(width: 18, height: 18)
		} else if controller.updateInfo?.update_available == true {
			Image(systemName: "arrow.down.circle.fill")
				.font(.system(size: 16))
				.foregroundStyle(Color.accentColor)
		} else if controller.updateError != nil {
			Image(systemName: "exclamationmark.triangle.fill")
				.font(.system(size: 15))
				.foregroundStyle(UI.warn)
		} else {
			Image(systemName: "checkmark.circle.fill")
				.font(.system(size: 15))
				.foregroundStyle(UI.ok)
		}
	}

	private var updateHeadline: String {
		if controller.installingUpdate { return "Installing update…" }
		if controller.checkingUpdate { return "Checking for updates…" }
		if let info = controller.updateInfo, info.update_available {
			return "Update available: v\(info.latest)"
		}
		if controller.updateError != nil { return "Could not check for updates" }
		return "Serve Mode is up to date"
	}

	private var updateSubline: String? {
		if controller.installingUpdate { return "Running LLM servers stay uninterrupted." }
		if controller.checkingUpdate { return "Checking GitHub Releases…" }
		if let err = controller.updateError { return err }
		if let info = controller.updateInfo, info.update_available {
			return "v\(info.current) -> v\(info.latest) · SHA-256 verified"
		}
		return "No newer release available"
	}
}

// Native "Engines" window for discovering, downloading, updating, and removing local LLM engines.
// Shares ServeMode's Operate-mode tokens and ProcessManagerWindow's clean hairline-table structure.
import AppKit
import SwiftUI

@MainActor
final class EnginesWindow: NSObject, NSWindowDelegate {
	static let shared = EnginesWindow()
	private var window: NSWindow?

	func show(controller: Controller) {
		if window == nil {
			let win = NSWindow(
				contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
				styleMask: [.titled, .closable, .miniaturizable, .resizable],
				backing: .buffered,
				defer: false
			)
			win.title = "Engines"
			win.isReleasedWhenClosed = false
			win.contentView = NSHostingView(rootView: EnginesView(controller: controller))
			win.center()
			win.setFrameAutosaveName("ServeModeEngines")
			win.delegate = self
			self.window = win
		}
		if controller.engineCatalog == nil {
			controller.refreshEngineCatalog(force: false)
		}
		controller.checkEngineUpdates(force: false)
		NSApp.activate(ignoringOtherApps: true)
		window?.makeKeyAndOrderFront(nil)
	}
}

private enum EngineFilterTab: String, CaseIterable, Identifiable {
	case all = "All"
	case installed = "Installed"
	case available = "Available"

	var id: String { rawValue }
}

struct EnginesView: View {
	@ObservedObject var controller: Controller
	@State private var filterTab: EngineFilterTab = .all
	@State private var showOutput = false

	private var items: [EngineCatalogItem] {
		controller.engineCatalog?.engines ?? []
	}

	private var installedCount: Int {
		items.filter(\.installed).count
	}

	private var updatesCount: Int {
		controller.engineUpdatesCount
	}

	private var hasCheckedUpdates: Bool {
		controller.engineCatalog?.updates_checked_at != nil
	}

	private var filteredItems: [EngineCatalogItem] {
		switch filterTab {
		case .all: return items
		case .installed: return items.filter(\.installed)
		case .available: return items.filter { !$0.installed }
		}
	}

	var body: some View {
		VStack(spacing: 0) {
			headerBar
			Divider()

			if let err = controller.catalogError {
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.font(.system(size: 11))
						.foregroundStyle(UI.warn)
					Text(err)
						.font(.system(size: 11))
						.lineLimit(2)
					Spacer()
					Button("Retry") { controller.refreshEngineCatalog(force: true) }
						.controlSize(.mini)
						.buttonStyle(.bordered)
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 7)
				.background(UI.warn.opacity(0.08))
				Divider()
			}

			if !items.isEmpty && installedCount == 0 {
				HStack(spacing: 8) {
					Image(systemName: "sparkles")
						.font(.system(size: 12))
						.foregroundStyle(Color.accentColor)
					Text("New Mac setup: install any engine below to start serving local models. Model weights stay safe if you remove an engine later.")
						.font(.system(size: 11.5))
						.foregroundStyle(.secondary)
						.fixedSize(horizontal: false, vertical: true)
					Spacer(minLength: 4)
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 9)
				.background(Color.accentColor.opacity(0.07))
				Divider()
			}

			engineList

			if showOutput && !controller.installLogLines.isEmpty {
				Divider()
				outputDrawer
			}

			Divider()
			footerBar
		}
		.frame(minWidth: 640, minHeight: 440)
	}

	private var headerBar: some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 8) {
					Text("Local LLM Engines")
						.font(.system(size: 14, weight: .semibold))
					if let banner = controller.engineBanner {
						Text(banner)
							.font(.system(size: 11, weight: .medium))
							.foregroundStyle(UI.ok)
							.padding(.horizontal, 7)
							.padding(.vertical, 2)
							.background(Capsule().fill(UI.ok.opacity(0.14)))
					}
				}
				HStack(spacing: 5) {
					if items.isEmpty {
						Text(controller.loadingCatalog ? "Checking installed engines…" : "Apple silicon inference engines")
							.foregroundStyle(.secondary)
					} else {
						Text("\(installedCount) of \(items.count) installed")
							.foregroundStyle(.secondary)
						Text("·").foregroundStyle(.tertiary)
						if controller.checkingEngineUpdates {
							Text("Checking for updates…")
								.foregroundStyle(.secondary)
						} else if updatesCount > 0 {
							Text("\(updatesCount) update\(updatesCount == 1 ? "" : "s") available")
								.foregroundStyle(Color.accentColor)
								.fontWeight(.medium)
						} else if hasCheckedUpdates {
							Text("All up to date")
								.foregroundStyle(.secondary)
						} else {
							Text("Official releases for Apple silicon")
								.foregroundStyle(.secondary)
						}
					}
				}
				.font(.system(size: 11))
				.monospacedDigit()
			}

			Spacer(minLength: 10)

			Picker("", selection: $filterTab) {
				ForEach(EngineFilterTab.allCases) { tab in
					Text(tab.rawValue).tag(tab)
				}
			}
			.pickerStyle(.segmented)
			.controlSize(.small)
			.labelsHidden()
			.fixedSize()

			Button { controller.checkEngineUpdates(force: true) } label: {
				HStack(spacing: 5) {
					if controller.checkingEngineUpdates {
						ProgressView()
							.controlSize(.mini)
							.scaleEffect(0.75)
							.frame(width: 11, height: 11)
					} else {
						Image(systemName: "arrow.clockwise")
							.font(.system(size: 10.5))
					}
					Text(controller.checkingEngineUpdates ? "Checking…" : "Check for Updates")
				}
			}
			.controlSize(.small)
			.buttonStyle(.bordered)
			.fixedSize()
			.disabled(controller.checkingEngineUpdates || controller.activeInstallEngine != nil)
			.help("Check GitHub Releases and Darkbloom for newer engine versions")
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 12)
	}

	private var engineList: some View {
		Group {
			if items.isEmpty && controller.loadingCatalog {
				VStack(spacing: 8) {
					Spacer()
					ProgressView().controlSize(.small)
					Text("Checking installed engines…")
						.font(.system(size: 12))
						.foregroundStyle(.secondary)
					Spacer()
				}
				.frame(maxWidth: .infinity)
			} else if filteredItems.isEmpty {
				VStack(spacing: 6) {
					Spacer()
					Text(filterTab == .available ? "All supported engines are installed" : "No engines installed yet")
						.font(.system(size: 12.5, weight: .medium))
						.foregroundStyle(.secondary)
					if filterTab != .all {
						Button("Show All Engines") { filterTab = .all }
							.controlSize(.small)
							.buttonStyle(.bordered)
							.padding(.top, 2)
					}
					Spacer()
				}
				.frame(maxWidth: .infinity)
			} else {
				ScrollView {
					LazyVStack(spacing: 0) {
						ForEach(filteredItems) { item in
							EngineCatalogRow(
								item: item,
								isRunning: item.engineID.map { controller.status?.isRunning($0) == true } ?? false,
								isActiveJob: controller.activeInstallEngine == item.id,
								activeMode: controller.activeInstallMode,
								anyJobRunning: controller.activeInstallEngine != nil,
								stepText: controller.activeInstallEngine == item.id ? controller.installStepText : nil,
								errorText: controller.installErrors[item.id],
								hasLogs: controller.activeInstallEngine == item.id && !controller.installLogLines.isEmpty,
								showOutput: $showOutput,
								hasCheckedUpdates: hasCheckedUpdates,
								highlightRecommended: installedCount == 0 && item.recommended,
								onInstall: { controller.installEngine(item.id, displayName: item.name) },
								onCancel: { controller.cancelEngineInstall() },
								onRemove: { confirmRemove(item) }
							)
							Divider().padding(.leading, 58)
						}
					}
				}
			}
		}
	}

	private var outputDrawer: some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack {
				Text("Installer Output")
					.font(.system(size: 10.5, weight: .semibold))
					.foregroundStyle(.secondary)
				Spacer()
				Button("Hide") { showOutput = false }
					.controlSize(.mini)
					.buttonStyle(.borderless)
			}
			ScrollView {
				Text(controller.installLogLines.suffix(40).joined(separator: "\n"))
					.font(.system(size: 10.5, design: .monospaced))
					.foregroundStyle(.secondary)
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
			}
			.frame(height: 92)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
		.background(Color.primary.opacity(0.03))
	}

	private var footerBar: some View {
		HStack(spacing: 10) {
			Text("Installs to /Applications or ~/.local · Model weights are never deleted")
				.font(.system(size: 11))
				.foregroundStyle(.secondary)
			Spacer()
			Text(controller.engineCatalog?.homebrew_installed == true
				? "Homebrew + GitHub Releases"
				: "Direct GitHub Releases")
				.font(.system(size: 11))
				.foregroundStyle(.tertiary)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 8)
	}

	private func confirmRemove(_ item: EngineCatalogItem) {
		let running = item.engineID.map { controller.status?.isRunning($0) == true } ?? false
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = running ? "Stop and remove \(item.name)?" : "Remove \(item.name)?"
		alert.informativeText = "Removes the \(item.name) application/binary from this Mac. Your downloaded models and configs will be preserved."
		alert.addButton(withTitle: "Remove")
		alert.addButton(withTitle: "Cancel")
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		controller.uninstallEngine(item.id, displayName: item.name)
	}
}

private struct EngineCatalogRow: View {
	let item: EngineCatalogItem
	let isRunning: Bool
	let isActiveJob: Bool
	let activeMode: String?
	let anyJobRunning: Bool
	let stepText: String?
	let errorText: String?
	let hasLogs: Bool
	@Binding var showOutput: Bool
	let hasCheckedUpdates: Bool
	let highlightRecommended: Bool
	let onInstall: () -> Void
	let onCancel: () -> Void
	let onRemove: () -> Void
	@State private var hovered = false

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			if let eng = item.engineID {
				EngineBadgeIcon(engine: eng)
					.frame(width: 32, height: 32)
			} else {
				Image(systemName: "cpu")
					.font(.system(size: 16))
					.foregroundStyle(.secondary)
					.frame(width: 32, height: 32)
			}

			VStack(alignment: .leading, spacing: 3) {
				HStack(spacing: 6) {
					Text(item.name)
						.font(.system(size: 13, weight: .medium))
					if isRunning {
						EnginePill(
							text: item.version.map { "Running · v\($0)" } ?? "Running",
							color: UI.ok
						)
					} else if item.installed {
						EnginePill(
							text: item.version.map { "Installed · v\($0)" } ?? "Installed",
							color: .secondary
						)
					} else if highlightRecommended {
						EnginePill(text: "Recommended", color: .accentColor)
					}
					if item.hasUpdate, let latest = item.latest_version {
						EnginePill(text: "v\(latest) available", color: .accentColor)
					}
				}

				Text(item.summary)
					.font(.system(size: 11.5))
					.foregroundStyle(.secondary)
					.lineLimit(2)
					.fixedSize(horizontal: false, vertical: true)

				if isActiveJob, let step = stepText {
					HStack(spacing: 6) {
						Text(step)
							.font(.system(size: 10.5, weight: .medium))
							.foregroundStyle(Color.accentColor)
							.lineLimit(1)
						if hasLogs {
							Button(showOutput ? "Hide output" : "Output") { showOutput.toggle() }
								.font(.system(size: 10.5))
								.buttonStyle(.borderless)
								.foregroundStyle(.secondary)
						}
					}
				} else if let err = errorText {
					HStack(spacing: 5) {
						Image(systemName: "exclamationmark.triangle.fill")
							.font(.system(size: 10))
							.foregroundStyle(UI.danger)
						Text(err)
							.font(.system(size: 10.5))
							.foregroundStyle(UI.danger)
							.lineLimit(2)
					}
				} else {
					HStack(spacing: 6) {
						Text(item.source)
							.font(.system(size: 10.5))
							.foregroundStyle(.tertiary)
						if let note = item.note, !note.isEmpty {
							Text("·")
								.font(.system(size: 10.5))
								.foregroundStyle(.tertiary)
							Text(note)
								.font(.system(size: 10.5))
								.foregroundStyle(.secondary)
						}
					}
				}
			}

			Spacer(minLength: 10)

			actionCluster
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
		.background(hovered ? Color.primary.opacity(0.035) : Color.clear)
		.onHover { hovered = $0 }
	}

	@ViewBuilder
	private var actionCluster: some View {
		if isActiveJob {
			HStack(spacing: 8) {
				ProgressView().controlSize(.small)
				if activeMode == "install" {
					Button("Cancel", action: onCancel)
						.controlSize(.small)
						.buttonStyle(.bordered)
				}
			}
		} else {
			HStack(spacing: 6) {
				if item.installed {
					if item.hasUpdate {
						Button("Update", action: onInstall)
							.controlSize(.small)
							.buttonStyle(.borderedProminent)
							.disabled(anyJobRunning)
							.help(item.latest_version.map { "Update \(item.name) to v\($0)" } ?? "Update \(item.name)")
					} else {
						Button("Update") {}
							.controlSize(.small)
							.buttonStyle(.bordered)
							.disabled(true)
							.help(hasCheckedUpdates
								? "\(item.name) is up to date"
								: "Click Check for Updates to check for a newer release")
					}
					Button("Remove", action: onRemove)
						.controlSize(.small)
						.buttonStyle(.bordered)
						.disabled(anyJobRunning)
						.help("Remove \(item.name) (keeps downloaded models)")
				} else {
					if highlightRecommended {
						Button(errorText != nil ? "Retry" : "Install", action: onInstall)
							.controlSize(.small)
							.buttonStyle(.borderedProminent)
							.disabled(anyJobRunning)
							.help("Download and install \(item.name)")
					} else {
						Button(errorText != nil ? "Retry" : "Install", action: onInstall)
							.controlSize(.small)
							.buttonStyle(.bordered)
							.disabled(anyJobRunning)
							.help("Download and install \(item.name)")
					}
				}

				if let url = URL(string: item.homepage) {
					Button { NSWorkspace.shared.open(url) } label: {
						Image(systemName: "arrow.up.right.square")
							.font(.system(size: 12))
					}
					.buttonStyle(.borderless)
					.foregroundStyle(.secondary)
					.help("Open \(item.name) homepage (\(item.homepage))")
				}
			}
		}
	}
}

private struct EnginePill: View {
	let text: String
	let color: Color

	var body: some View {
		Text(text)
			.font(.system(size: 9.5, weight: .semibold))
			.foregroundStyle(color)
			.monospacedDigit()
			.padding(.horizontal, 6)
			.padding(.vertical, 1.5)
			.background(Capsule().fill(color.opacity(0.13)))
	}
}

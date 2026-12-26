// Menu-bar popover: Operate-mode macOS utility for multi-select LLM co-serving,
// inline per-runner model picking, unified memory & Metal working-set control, and RAM cleanup.
import AppKit
import SwiftUI

// MARK: Status item + popover

@MainActor
final class StatusPanel: NSObject, NSPopoverDelegate {
	let controller: Controller
	private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
	private let popover = NSPopover()
	private var showSignal: DispatchSourceSignal?
	private var lastServingIcon: Bool?
	private lazy var servingIconImage: NSImage = markIcon(serving: true)
	private lazy var idleIconImage: NSImage = markIcon(serving: false)

	init(controller: Controller) {
		self.controller = controller
		super.init()
		let hosting = NSHostingController(rootView: PanelView(controller: controller, perform: { [weak self] action in self?.perform(action) }))
		hosting.sizingOptions = .preferredContentSize
		popover.contentViewController = hosting
		popover.behavior = .transient
		popover.animates = true
		popover.delegate = self
		if popover.responds(to: NSSelectorFromString("setShouldHideAnchor:")) {
			popover.setValue(true, forKey: "shouldHideAnchor")
		}

		statusItem.autosaveName = "ServeModeStatusItem"
		if let button = statusItem.button {
			button.target = self
			button.action = #selector(toggle)
			button.sendAction(on: [.leftMouseDown, .rightMouseDown])
			button.imagePosition = .imageLeading
		}
		controller.onChange = { [weak self] in
			self?.updateIcon()
		}
		controller.onFlash = { [weak self] text in self?.flash(text) }

		signal(SIGUSR1, SIG_IGN)
		let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
		source.setEventHandler { [weak self] in self?.show() }
		source.resume()
		showSignal = source
		updateIcon()
	}

	private func updateIcon() {
		guard let button = statusItem.button else { return }
		let running = controller.status?.runningEngines ?? []
		let serving = !running.isEmpty
		if lastServingIcon != serving {
			lastServingIcon = serving
			button.image = serving ? servingIconImage : idleIconImage
			button.image?.accessibilityDescription = serving ? "Serve Mode: serving" : "Serve Mode: idle"
		}
		if let s = controller.status {
			let label = running.isEmpty ? "Idle" : EngineID.allCases.filter { running.contains($0) }.map(\.displayName).joined(separator: " + ")
			let updSuffix = (controller.updateInfo?.update_available == true) ? " · Update v\(controller.updateInfo!.latest) available" : ""
			button.toolTip = "Serve Mode: \(label) · \(formatGiB(s.mem_used_gib)) used (\(formatGiB(s.mem_free_gib)) free)\(updSuffix)"
		}
	}

	private func flash(_ text: String) {
		statusItem.button?.title = text
		DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
			if self?.statusItem.button?.title == text {
				self?.statusItem.button?.title = ""
			}
		}
	}

	@objc private func toggle() {
		if popover.isShown && popover.contentViewController?.view.window?.isVisible == true {
			popover.performClose(nil)
		} else {
			if popover.isShown { popover.performClose(nil) }
			show()
		}
	}

	private func show() {
		guard let button = statusItem.button else { return }
		controller.setSurfaceVisible("popover", visible: true)
		controller.refresh(light: false)
		controller.refreshEngineCatalog(force: false)
		popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
		NSRunningApplication.current.activate()
		if let win = popover.contentViewController?.view.window {
			win.level = .popUpMenu
			win.makeKeyAndOrderFront(nil)
		}
		button.highlight(true)
	}

	func popoverDidClose(_ notification: Notification) {
		statusItem.button?.highlight(false)
		controller.setSurfaceVisible("popover", visible: false)
		controller.discardUnsavedDrafts()
	}

	private func perform(_ action: PanelAction) {
		switch action {
		case .applySelection:
			controller.applySelection()
		case .stopEngine(let engine):
			controller.stopEngines([engine])
		case .stopServers:
			controller.stopServers()
		case .cleanRAM:
			controller.cleanRAM(deep: false)
		case .reopenApps:
			controller.turnOff()
		case .openProcessManager:
			popover.performClose(nil)
			controller.openProcessManager()
		case .openModels(let engine, let focusSearch):
			popover.performClose(nil)
			controller.openModels(engine: engine, focusSearch: focusSearch)
		case .openEngines:
			popover.performClose(nil)
			controller.openEngines()
		case .openLog:
			popover.performClose(nil)
			controller.openLog()
		case .openAbout:
			popover.performClose(nil)
			controller.openAbout()
		case .quit:
			popover.performClose(nil)
			NSApp.terminate(nil)
		}
	}
}

// MARK: SwiftUI content

enum PanelAction {
	case applySelection, stopEngine(EngineID), stopServers, cleanRAM, reopenApps, openProcessManager, openModels(EngineID?, Bool), openEngines, openLog, openAbout, quit
}

struct PanelView: View {
	@ObservedObject var controller: Controller
	let perform: (PanelAction) -> Void
	@State var expandedEngine: EngineID? = nil

	var body: some View {
		let status = controller.status
		let idle = controller.busy == nil

		VStack(alignment: .leading, spacing: 0) {
			header(status: status)

			if let upd = controller.updateInfo, upd.update_available {
				HStack(spacing: 8) {
					Image(systemName: "arrow.down.circle.fill")
						.font(.system(size: 12))
						.foregroundStyle(Color.accentColor)
					Text("Update v\(upd.latest) available")
						.font(.system(size: 11, weight: .medium))
						.lineLimit(1)
					Spacer(minLength: 4)
					if controller.installingUpdate {
						ProgressView().controlSize(.mini)
					} else {
						Button("Install") { controller.installUpdate(silent: false) }
							.controlSize(.mini)
							.buttonStyle(.borderedProminent)
					}
				}
				.padding(.horizontal, 10)
				.padding(.vertical, 6)
				.background(
					RoundedRectangle(cornerRadius: UI.rowRadius, style: .continuous)
						.fill(Color.accentColor.opacity(0.11))
				)
				.padding(.horizontal, 8)
				.padding(.bottom, 7)
			}

			if let error = controller.statusError {
				HStack(alignment: .top, spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.font(.system(size: 10))
						.foregroundStyle(UI.warn)
						.padding(.top, 1)
					Text(error.split(separator: "\n").first.map(String.init) ?? error)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
				.padding(.horizontal, UI.insetX)
				.padding(.bottom, 8)
				.help(error)
			}

			// Zone 1: Multi-select runners (auto-filtered to installed engines) + inline model drawers
			let engines = status?.visibleEngines ?? EngineID.allCases
			if engines.isEmpty {
				NewMacOnboardingCard(
					controller: controller,
					onBrowseAll: { perform(.openEngines) }
				)
				.padding(.horizontal, 8)
				.padding(.vertical, 4)
			} else {
				VStack(spacing: 2) {
					ForEach(engines) { engine in
						RunnerRow(
							engine: engine,
							status: status,
							selected: controller.selectedEngines.contains(engine),
							isStarting: controller.startingEngines.contains(engine),
							isReloading: controller.reloadingEngines.contains(engine),
							isStopping: controller.stoppingEngines.contains(engine),
							willReload: controller.selectedEngines.contains(engine) && controller.hasPendingModelChange(for: engine),
							selectedModels: controller.selectedModels[engine] ?? status.map { controller.baselineModels(for: engine, in: $0) } ?? [],
							multiModelActive: controller.isMultiModelActive(for: engine),
							expanded: expandedEngine == engine,
							enabled: idle && status != nil,
							onToggleEngine: { controller.toggleEngine(engine) },
							onStopEngine: { perform(.stopEngine(engine)) },
							onToggleExpand: {
								expandedEngine = (expandedEngine == engine) ? nil : engine
							},
							onToggleModel: { modelID in controller.toggleModel(modelID, for: engine) },
							onToggleMultiModel: { enabled in controller.setMultiModel(enabled, for: engine) },
							canAddModel: { modelID in controller.canAddModel(modelID, to: engine) },
							projectedBudget: { modelID in controller.projectedBudgetIfAdding(modelID, to: engine) },
							metalLimitGiB: controller.effectiveMetalGiB,
							onBrowseModels: { perform(.openModels(engine, true)) }
						)
					}
				}
				.padding(.horizontal, 6)
			}

			if controller.hasPendingRunnerChanges {
				ApplySelectionBar(
					controller: controller,
					enabled: idle,
					onApply: { perform(.applySelection) },
					onReset: { controller.resetSelection() }
				)
				.padding(.horizontal, 8)
				.padding(.top, 8)
			}

			PanelDivider()

			// Zone 2: Router, Unified Memory, and Metal Working Set Limit
			if let status {
				RouterStatusRow(status: status, controller: controller)
				MemoryTelemetryBlock(status: status, controller: controller)
			}

			PanelDivider()

			// Zone 3: Primary memory & server actions
			VStack(spacing: 1) {
				ActionRow(
					title: "Memory & Processes",
					symbol: "macwindow.on.rectangle",
					detail: status.map { $0.heavy_jobs.isEmpty ? nil : "\($0.heavy_jobs.count) heavy" } ?? nil,
					detailTint: (status?.heavy_jobs.isEmpty == false) ? UI.warn : nil,
					showsDisclosure: true,
					enabled: true
				) { perform(.openProcessManager) }
					.help("Inspect grouped apps, jobs, and servers; stop selectively or run Deep Clean.")

				let totalModels = controller.totalLocalModelsCount
				ActionRow(
					title: "Models",
					symbol: "square.stack.3d.up",
					detail: totalModels >= 10 ? "\(totalModels) local" : nil,
					showsDisclosure: true,
					enabled: true
				) { perform(.openModels(nil, false)) }
					.help("Search, sort, and manage local models across all installed engines (⌘F).")

				let engineUpdates = controller.engineUpdatesCount
				ActionRow(
					title: "Engines",
					symbol: "square.and.arrow.down",
					detail: controller.activeInstallEngine != nil
						? "Installing…"
						: (engineUpdates > 0 ? plural(engineUpdates, "update") : nil),
					detailTint: (controller.activeInstallEngine != nil || engineUpdates > 0) ? Color.accentColor : nil,
					showsDisclosure: true,
					enabled: true
				) { perform(.openEngines) }
					.help("Download, update, or remove local LLM engines for Apple silicon.")

				ActionRow(
					title: "Clean RAM",
					glyph: AnyView(BroomGlyph()),
					detail: controller.lastClean?.shortSummary,
					enabled: idle
				) { perform(.cleanRAM) }
					.help("Stops idle Apple daemons, trims volatile app caches (when safe), and purges file cache. Reports active RAM and cache separately.")

				if let closed = status?.closedAppsCount, closed > 0 {
					ActionRow(
						title: "Reopen Apps",
						symbol: "arrow.uturn.backward.circle",
						detail: plural(closed, "app"),
						enabled: idle
					) { perform(.reopenApps) }
						.help("Reopens desktop apps previously closed by Serve Mode without stopping running LLM servers.")
				}

				if status?.anyServerRunning == true {
					ActionRow(title: "Stop Servers", symbol: "stop.circle", enabled: idle) { perform(.stopServers) }
						.help("Stops all local LLM servers and purges file cache so ComfyUI or other GPU jobs get full RAM.")
				}
			}
			.padding(.horizontal, 6)

			PanelDivider()

			// Compact utility footer: About/version, Log, and Quit
			PopoverFooterBar(
				version: controller.currentVersion,
				updateAvailableVersion: controller.updateInfo?.update_available == true ? controller.updateInfo?.latest : nil,
				onAbout: { perform(.openAbout) },
				onLog: { perform(.openLog) },
				onQuit: { perform(.quit) }
			)
		}
		.padding(.top, 8)
		.padding(.bottom, 6)
		.frame(width: UI.panelWidth)
		.fixedSize(horizontal: false, vertical: true)
		.onDisappear { expandedEngine = nil }
	}

	private func header(status: Status?) -> some View {
		let running = status.map { s in EngineID.allCases.filter { s.isRunning($0) } } ?? []
		return HStack(spacing: 8) {
			Text("Serve Mode")
				.font(.system(size: 13, weight: .semibold))
			Spacer(minLength: 6)
			if controller.totalLocalModelsCount > 0 {
				HeaderIconButton(symbol: "magnifyingglass", help: "Search local models") {
					perform(.openModels(nil, true))
				}
			}
			if let busy = controller.busy {
				HStack(spacing: 5) {
					ProgressView().controlSize(.mini)
					Text(busy).font(.system(size: 11)).foregroundStyle(.secondary)
				}
			} else {
				HStack(spacing: 5) {
					if !running.isEmpty {
						Circle().fill(UI.ok).frame(width: 6, height: 6)
					}
					Text(headerState(running: running, hasStatus: status != nil))
						.font(.system(size: 11, weight: running.isEmpty ? .regular : .medium))
						.foregroundStyle(running.isEmpty ? .secondary : .primary)
				}
				.padding(.horizontal, 7)
				.padding(.vertical, 2)
				.background(
					Capsule().fill(running.isEmpty ? Color.clear : UI.ok.opacity(0.14))
				)
			}
		}
		.padding(.horizontal, UI.insetX)
		.padding(.top, 2)
		.padding(.bottom, 8)
	}

	private func headerState(running: [EngineID], hasStatus: Bool) -> String {
		guard hasStatus else { return "Checking…" }
		if running.isEmpty { return "Idle" }
		if running.count == 1 { return running[0].displayName }
		return "Co-serving · \(running.count)"
	}
}

// MARK: First-run onboarding empty state (brand-new Mac with zero engines installed)

private struct NewMacOnboardingCard: View {
	@ObservedObject var controller: Controller
	let onBrowseAll: () -> Void

	private struct QuickPick: Identifiable {
		let engine: EngineID
		let tagline: String
		var id: String { engine.rawValue }
	}

	private let picks: [QuickPick] = [
		QuickPick(engine: .omlx, tagline: "MLX + DFlash2 drafting"),
		QuickPick(engine: .darkbloom, tagline: "Multi-model serving"),
		QuickPick(engine: .splash, tagline: "Apple Silicon Metal"),
	]

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			VStack(alignment: .leading, spacing: 2) {
				Text("Set up local LLMs")
					.font(.system(size: 12.5, weight: .semibold))
				Text("Pick an engine to download and start serving.")
					.font(.system(size: 11))
					.foregroundStyle(.secondary)
			}
			.padding(.horizontal, 4)

			VStack(spacing: 2) {
				ForEach(picks) { pick in
					let isInstalling = controller.activeInstallEngine == pick.id
					let err = controller.installErrors[pick.id]
					HStack(spacing: 9) {
						EngineBadgeIcon(engine: pick.engine)
							.frame(width: 24, height: 24)
						VStack(alignment: .leading, spacing: 1) {
							Text(pick.engine.displayName)
								.font(.system(size: 12, weight: .medium))
							Text(isInstalling
								? (controller.installStepText ?? "Installing…")
								: (err ?? pick.tagline))
								.font(.system(size: 10.5))
								.foregroundStyle(isInstalling ? Color.accentColor : (err != nil ? UI.danger : .secondary))
								.lineLimit(1)
						}
						Spacer(minLength: 6)
						if isInstalling {
							ProgressView().controlSize(.mini)
						} else {
							Button(err != nil ? "Retry" : "Install") {
								controller.installEngine(pick.id, displayName: pick.engine.displayName)
							}
							.controlSize(.mini)
							.buttonStyle(.bordered)
							.disabled(controller.activeInstallEngine != nil)
						}
					}
					.padding(.horizontal, 6)
					.padding(.vertical, 4.5)
					.background(
						RoundedRectangle(cornerRadius: UI.rowRadius, style: .continuous)
							.fill(Color.primary.opacity(0.04))
					)
				}
			}

			Button(action: onBrowseAll) {
				HStack(spacing: 4) {
					Text("Browse all \(EngineID.allCases.count) engines")
						.font(.system(size: 11, weight: .medium))
					Image(systemName: "chevron.right")
						.font(.system(size: 9.5, weight: .semibold))
				}
				.foregroundStyle(Color.accentColor)
				.padding(.horizontal, 4)
				.padding(.top, 1)
			}
			.buttonStyle(.plain)
		}
		.padding(6)
	}
}

// MARK: Multi-select runner row + inline model drawer

private struct RunnerRow: View {
	let engine: EngineID
	let status: Status?
	let selected: Bool
	let isStarting: Bool
	let isReloading: Bool
	let isStopping: Bool
	let willReload: Bool
	let selectedModels: [String]
	let multiModelActive: Bool
	let expanded: Bool
	let enabled: Bool
	let onToggleEngine: () -> Void
	let onStopEngine: () -> Void
	let onToggleExpand: () -> Void
	let onToggleModel: (String) -> Void
	let onToggleMultiModel: (Bool) -> Void
	let canAddModel: (String) -> Bool
	let projectedBudget: (String) -> Double
	let metalLimitGiB: Double
	let onBrowseModels: () -> Void
	@State private var hovered = false
	@State private var chevronHovered = false

	private var running: Bool { status?.isRunning(engine) == true }
	private var answering: Bool { status?.isAnswering(engine) == true }
	private var avail: [ModelInfo] { status?.availableModels(for: engine) ?? [] }
	private var busyRow: Bool { isStarting || isReloading || isStopping }
	private var willStop: Bool { running && !selected && !busyRow }
	private var willStart: Bool { !running && selected && !busyRow }
	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(spacing: 8) {
				Button(action: onToggleEngine) {
					HStack(spacing: 10) {
						EngineBadgeIcon(engine: engine)
							.frame(width: 28, height: 28)

						VStack(alignment: .leading, spacing: 1.5) {
							Text(engine.displayName)
								.font(.system(size: 13, weight: .medium))
								.foregroundStyle(.primary)

							HStack(spacing: 5) {
								if busyRow {
									ProgressView()
										.controlSize(.mini)
										.scaleEffect(0.75)
										.frame(width: 10, height: 10)
								} else if running {
									Circle()
										.fill(willStop ? UI.danger : (willReload ? UI.warn : (answering ? UI.ok : UI.warn)))
										.frame(width: 5.5, height: 5.5)
								} else if willStart {
									Circle()
										.fill(Color.accentColor)
										.frame(width: 5.5, height: 5.5)
								}
								Text(subtitleText)
									.font(.system(size: 11))
									.foregroundStyle(
										willStop ? UI.danger.opacity(0.9) :
										(willReload ? UI.warn :
										(willStart ? Color.accentColor :
										((running || busyRow) ? Color.primary.opacity(0.78) : Color.secondary)))
									)
									.lineLimit(1)
									.monospacedDigit()
							}
						}
						Spacer(minLength: 4)
					}
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.disabled(!enabled)

				if !avail.isEmpty {
					Button(action: onToggleExpand) {
						Image(systemName: "chevron.down")
							.font(.system(size: 10, weight: .semibold))
							.foregroundStyle(expanded ? Color.primary : Color.secondary)
							.rotationEffect(.degrees(expanded ? 180 : 0))
							.frame(width: 22, height: 22)
							.background(
								Circle().fill(Color.primary.opacity(expanded || chevronHovered ? 0.10 : 0))
							)
					}
					.buttonStyle(.plain)
					.onHover { chevronHovered = $0 }
					.help("Choose model\(multiModelActive ? "s" : "") for \(engine.displayName) (\(avail.count) available)")
				}

				if busyRow {
					ProgressView()
						.controlSize(.small)
						.frame(width: 20, height: 20)
				} else {
					Button(action: onToggleEngine) {
						Image(systemName: selected ? "checkmark.circle.fill" : "circle")
							.font(.system(size: 16, weight: selected ? .regular : .light))
							.foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
							.frame(width: 20, height: 20)
					}
					.buttonStyle(.plain)
					.disabled(!enabled)
					.help(selected ? "Unselect \(engine.displayName)" : "Select \(engine.displayName) (multi-select supported)")
				}
			}
			.padding(.horizontal, 6)
			.padding(.vertical, 5)
			.background(
				RoundedRectangle(cornerRadius: UI.rowRadius, style: .continuous)
					.fill(Color.primary.opacity((selected || busyRow) ? 0.08 : (hovered && enabled ? 0.05 : 0)))
			)
			.opacity((enabled || busyRow) ? 1 : 0.55)
			.onHover { hovered = $0 }
			.contextMenu {
				if running && enabled && !busyRow {
					Button("Stop \(engine.displayName)") { onStopEngine() }
				}
			}
			if expanded && !avail.isEmpty {
				ModelDrawerView(
					engineName: engine.displayName,
					models: avail,
					selectedModels: selectedModels,
					supportsMultiModel: engine.supportsMultiModel,
					multi: multiModelActive,
					enabled: enabled,
					onToggleModel: onToggleModel,
					onToggleMultiModel: onToggleMultiModel,
					canAddModel: canAddModel,
					projectedBudget: projectedBudget,
					metalLimitGiB: metalLimitGiB,
					onBrowseAll: onBrowseModels
				)
			}
		}
	}

	private var subtitleText: String {
		if isStarting { return "Starting…" }
		if isReloading { return "Reloading…" }
		if isStopping { return "Stopping…" }
		guard let s = status else { return "–" }
		let mem = s.memGiB(for: engine)
		let memStr = mem >= 1 ? " · \(formatGiB(mem))" : ""
		if willStop { return "Will stop\(memStr)" }
		if willReload {
			if selectedModels.count == 1 { return "Will reload · \(s.displayModelName(selectedModels[0], for: engine))" }
			return "Will reload · \(plural(selectedModels.count, "model"))"
		}
		if willStart {
			if selectedModels.count == 1 { return "Will start · \(s.displayModelName(selectedModels[0], for: engine))" }
			if selectedModels.count > 1 { return "Will start · \(plural(selectedModels.count, "model"))" }
			return "Will start"
		}
		if answering {
			let live = s.models(for: engine)
			if live.count == 1 { return "\(s.displayModelName(live[0], for: engine))\(memStr)" }
			if live.count > 1 { return "\(plural(live.count, "model"))\(memStr)" }
			return "Answering\(memStr)"
		}
		if running { return "Starting…" }
		if !selectedModels.isEmpty {
			if selectedModels.count == 1 { return s.displayModelName(selectedModels[0], for: engine) }
			return "\(plural(selectedModels.count, "model")) ready"
		}
		return "Stopped"
	}
}

/// Inline model picker drawer hardened for large model libraries:
/// stays compact for 1–6 models, adds search + pinned initial selection + bounded scroll above 6.
private struct ModelDrawerView: View {
	let engineName: String
	let models: [ModelInfo]
	let selectedModels: [String]
	let supportsMultiModel: Bool
	let multi: Bool
	let enabled: Bool
	let onToggleModel: (String) -> Void
	let onToggleMultiModel: (Bool) -> Void
	let canAddModel: (String) -> Bool
	let projectedBudget: (String) -> Double
	let metalLimitGiB: Double
	let onBrowseAll: () -> Void

	@State private var query = ""
	@State private var pinnedIDs: Set<String> = []

	private let searchThreshold = 6
	private let maxVisibleRows = 7
	private let scrollViewportHeight: CGFloat = 176

	private var showSearch: Bool { models.count > searchThreshold }
	private var showMultiModelToggle: Bool { supportsMultiModel && models.count > 1 }

	/// Keeps selected models at the top on open without jumping rows mid-click.
	private var orderedModels: [ModelInfo] {
		guard showSearch, !pinnedIDs.isEmpty else { return models }
		let pinned = models.filter { pinnedIDs.contains($0.id) }
		let rest = models.filter { !pinnedIDs.contains($0.id) }
		return pinned + rest
	}

	private var filteredModels: [ModelInfo] {
		let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		guard !q.isEmpty else { return orderedModels }
		return orderedModels.filter {
			$0.name.lowercased().contains(q) || $0.id.lowercased().contains(q)
		}
	}

	var body: some View {
		let items = filteredModels
		let isTrimmedQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

		HStack(alignment: .top, spacing: 8) {
			Rectangle()
				.fill(Color.primary.opacity(0.14))
				.frame(width: 1.5)
				.padding(.vertical, 3)

			VStack(alignment: .leading, spacing: 4) {
				if showSearch {
					HStack(spacing: 5) {
						Image(systemName: "magnifyingglass")
							.font(.system(size: 10))
							.foregroundStyle(.secondary)
						TextField("Filter \(models.count) models…", text: $query)
							.textFieldStyle(.plain)
							.font(.system(size: 11))
						if !query.isEmpty {
							Button { query = "" } label: {
								Image(systemName: "xmark.circle.fill")
									.font(.system(size: 10.5))
									.foregroundStyle(.secondary)
							}
							.buttonStyle(.plain)
							.help("Clear model filter")
						}
					}
					.padding(.horizontal, 7)
					.padding(.vertical, 4)
					.background(
						RoundedRectangle(cornerRadius: 6, style: .continuous)
							.fill(Color.primary.opacity(0.06))
					)
				}

				if items.isEmpty {
					HStack(spacing: 6) {
						Text("No models match “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”")
							.font(.system(size: 10.5))
							.foregroundStyle(.secondary)
							.lineLimit(1)
							.truncationMode(.tail)
						Spacer(minLength: 4)
						Button("Clear") { query = "" }
							.font(.system(size: 10.5, weight: .medium))
							.buttonStyle(.plain)
							.foregroundStyle(Color.accentColor)
					}
					.padding(.horizontal, 7)
					.padding(.vertical, 6)
				} else if items.count > maxVisibleRows {
					ScrollView(.vertical, showsIndicators: true) {
						LazyVStack(alignment: .leading, spacing: 1) {
							ForEach(items) { item in
								let picked = selectedModels.contains(item.id)
								let allowed = picked || canAddModel(item.id)
								ModelOptionRow(
									item: item,
									picked: picked,
									multi: multi,
									overBudget: !allowed,
									projectedGiB: allowed ? nil : projectedBudget(item.id),
									metalLimitGiB: metalLimitGiB,
									action: { onToggleModel(item.id) }
								)
								.disabled(!enabled)
							}
						}
						.padding(.trailing, 4)
					}
					.frame(height: scrollViewportHeight)
				} else {
					VStack(alignment: .leading, spacing: 1) {
						ForEach(items) { item in
							let picked = selectedModels.contains(item.id)
							let allowed = picked || canAddModel(item.id)
							ModelOptionRow(
								item: item,
								picked: picked,
								multi: multi,
								overBudget: !allowed,
								projectedGiB: allowed ? nil : projectedBudget(item.id),
								metalLimitGiB: metalLimitGiB,
								action: { onToggleModel(item.id) }
							)
							.disabled(!enabled)
						}
					}
				}

				if showMultiModelToggle {
					VStack(alignment: .leading, spacing: 5) {
						Rectangle()
							.fill(Color.primary.opacity(0.11))
							.frame(height: 0.75)
							.padding(.horizontal, 7)

						HStack(spacing: 6) {
							Text("Multi-model")
								.font(.system(size: 10.5))
								.foregroundStyle(.secondary)
							Spacer(minLength: 4)
							Toggle("", isOn: Binding(
								get: { multi },
								set: { onToggleMultiModel($0) }
							))
							.labelsHidden()
							.toggleStyle(.switch)
							.controlSize(.mini)
							.disabled(!enabled)
						}
						.padding(.horizontal, 7)
					}
					.padding(.top, 2)
					.help(multi
						? "Serving multiple \(engineName) models at once. Turn off for single-click switching."
						: "Turn on to serve multiple \(engineName) models concurrently (within the \(Int(metalLimitGiB.rounded())) GB Metal limit).")
				}

				if showSearch {
					HStack(spacing: 4) {
						if isTrimmedQuery {
							Text("\(items.count) of \(models.count) models")
						} else if multi {
							Text("\(selectedModels.count) selected · \(models.count) models")
						} else {
							Text("\(models.count) models")
						}
						Spacer(minLength: 4)
						Button("Browse all…", action: onBrowseAll)
							.font(.system(size: 10, weight: .medium))
							.buttonStyle(.plain)
							.foregroundStyle(Color.accentColor)
							.help("Open full Models window with search and sorting")
					}
					.font(.system(size: 10))
					.foregroundStyle(.tertiary)
					.monospacedDigit()
					.padding(.horizontal, 7)
					.padding(.top, 1)
				}
			}
		}
		.padding(.leading, 20)
		.padding(.trailing, 6)
		.padding(.top, 3)
		.padding(.bottom, 5)
		.onAppear { pinnedIDs = Set(selectedModels) }
	}
}

private struct ModelOptionRow: View {
	let item: ModelInfo
	let picked: Bool
	let multi: Bool
	var overBudget: Bool = false
	var projectedGiB: Double? = nil
	var metalLimitGiB: Double = 0
	let action: () -> Void
	@State private var hovered = false

	private var sizeLabel: String? {
		guard item.size_gib > 0 else { return nil }
		if item.size_gib < 1.0 { return String(format: "%.1f GB", item.size_gib) }
		return "\(Int(item.size_gib.rounded())) GB"
	}

	private var helpText: String {
		if overBudget, let proj = projectedGiB {
			return "\(item.id) — adding this needs ~\(Int(proj.rounded())) GB, exceeding the \(Int(metalLimitGiB.rounded())) GB Metal limit. Unselect another model or turn off Multi-model."
		}
		return item.size_gib > 0 ? "\(item.id) (\(formatGiB(item.size_gib)))" : item.id
	}

	var body: some View {
		Button {
			if !overBudget { action() }
		} label: {
			HStack(spacing: 7) {
				Image(systemName: multi
					? (picked ? "checkmark.circle.fill" : "circle")
					: (picked ? "largecircle.fill.circle" : "circle"))
					.font(.system(size: 11))
					.foregroundStyle(picked ? Color.accentColor : Color.secondary.opacity(overBudget ? 0.35 : 0.6))
				Text(item.name)
					.font(.system(size: 11, weight: picked ? .medium : .regular))
					.foregroundStyle(picked ? Color.primary : (overBudget ? Color.primary.opacity(0.48) : Color.secondary))
					.lineLimit(1)
					.truncationMode(.middle)
				Spacer(minLength: 6)
				if let label = sizeLabel {
					Text(label)
						.font(.system(size: 10))
						.foregroundStyle(overBudget ? Color.secondary.opacity(0.55) : Color.secondary.opacity(0.7))
						.monospacedDigit()
						.fixedSize()
				}
			}
			.padding(.horizontal, 7)
			.padding(.vertical, 3.5)
			.contentShape(Rectangle())
			.background(
				RoundedRectangle(cornerRadius: 6, style: .continuous)
					.fill(picked ? Color.accentColor.opacity(0.11) : (hovered && !overBudget ? Color.primary.opacity(0.05) : Color.clear))
			)
		}
		.buttonStyle(.plain)
		.onHover { hovered = $0 }
		.help(helpText)
	}
}

/// Appears cleanly when selected engines or models differ from live state.
private struct ApplySelectionBar: View {
	@ObservedObject var controller: Controller
	let enabled: Bool
	let onApply: () -> Void
	let onReset: () -> Void

	var body: some View {
		let plan = controller.pendingChangePlan
		let isStopOnly = plan.isStopOnly
		let est = controller.estimatedSelectedGiB
		let limit = controller.effectiveMetalGiB
		let overBudget = !isStopOnly && !plan.target.isEmpty && est > limit
		let tightBudget = !isStopOnly && !plan.target.isEmpty && !overBudget && est > limit * 0.88
		let actionTitle = plan.actionTitle

		VStack(alignment: .leading, spacing: 7) {
			HStack(spacing: 6) {
				if isStopOnly {
					Image(systemName: "stop.circle.fill")
						.font(.system(size: 10.5))
						.foregroundStyle(UI.danger.opacity(0.85))
					Text(plan.stopSummary)
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.lineLimit(1)
				} else {
					Image(systemName: overBudget ? "exclamationmark.octagon.fill" : (tightBudget ? "exclamationmark.triangle.fill" : "memorychip"))
						.font(.system(size: 10.5))
						.foregroundStyle(overBudget ? UI.danger : (tightBudget ? UI.warn : .secondary))
					Text(overBudget
						? "Exceeds limit · ~\(Int(est.rounded())) / \(Int(limit.rounded())) GB"
						: "Est. ~\(Int(est.rounded())) of \(Int(limit.rounded())) GB Metal")
						.font(.system(size: 11, weight: (overBudget || tightBudget) ? .semibold : .regular))
						.foregroundStyle(overBudget ? UI.danger : (tightBudget ? UI.warn : .secondary))
						.monospacedDigit()
				}
				Spacer(minLength: 4)
			}

			HStack(spacing: 8) {
				if !isStopOnly && !plan.target.isEmpty {
					Toggle("Keep apps", isOn: Binding(
						get: { controller.keepAppsOnApply },
						set: { controller.setKeepApps($0) }
					))
					.toggleStyle(.checkbox)
					.controlSize(.small)
					.font(.system(size: 11))
					.disabled(overBudget)
					.help("Keep desktop apps open (purges file cache only) instead of quitting them.")
				}
				Spacer(minLength: 4)
				Button("Cancel", action: onReset)
					.controlSize(.small)
					.buttonStyle(.bordered)
				if overBudget || !enabled {
					Button(actionTitle) {}
						.controlSize(.small)
						.buttonStyle(.bordered)
						.disabled(true)
						.help(overBudget
							? "Estimated ~\(Int(est.rounded())) GB exceeds the \(Int(limit.rounded())) GB Metal limit. Unselect an engine or pick smaller models."
							: "")
				} else if isStopOnly {
					Button(actionTitle, action: onApply)
						.controlSize(.small)
						.buttonStyle(.borderedProminent)
						.tint(UI.danger)
				} else {
					Button(actionTitle, action: onApply)
						.controlSize(.small)
						.buttonStyle(.borderedProminent)
				}
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 8)
		.background(
			RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
				.fill(overBudget ? UI.danger.opacity(0.13) : (isStopOnly ? UI.danger.opacity(0.08) : (tightBudget ? UI.warn.opacity(0.10) : Color.accentColor.opacity(0.09))))
				.overlay(
					RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
						.stroke(overBudget ? UI.danger.opacity(0.45) : Color.clear, lineWidth: 1)
				)
		)
	}
}

// MARK: Router + Unified Memory + Metal Working Set Limit

private struct RouterStatusRow: View {
	let status: Status
	@ObservedObject var controller: Controller
	@State private var hovered = false

	private var port: Int { status.router_port ?? 11230 }

	private var label: String {
		if let target = status.router_swapping_to, !target.isEmpty {
			return "Swapping to \(target)…"
		}
		guard status.router_running == true else { return "Stopped" }
		let inFlight = status.router_in_flight ?? 0
		if inFlight > 0 { return "\(plural(inFlight, "request")) active" }
		if status.runningEngines.count > 1 { return "Co-serving · \(status.runningEngines.count) active" }
		return status.router_auto_swap == true ? "Auto-swap ready" : "Manual"
	}

	private var dotColor: Color {
		if let target = status.router_swapping_to, !target.isEmpty { return UI.warn }
		guard status.router_running == true else { return .secondary }
		return (status.router_in_flight ?? 0) > 0 ? Color.accentColor : UI.ok
	}

	var body: some View {
		HStack(spacing: 6) {
			if status.router_running == true {
				Button { controller.copyRouterURL() } label: {
					HStack(spacing: 6) {
						Circle().fill(dotColor).frame(width: 6, height: 6)
						Text("Router :\(String(port))").font(.system(size: 11, weight: .medium))
						Spacer(minLength: 8)
						Text(hovered ? "Copy /v1 URL" : label)
							.font(.system(size: 11))
							.foregroundStyle(hovered ? Color.accentColor : Color.secondary)
							.lineLimit(1)
					}
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.onHover { hovered = $0 }
				.help("Click to copy http://127.0.0.1:\(String(port))/v1 (unified OpenAI router with co-serve & auto-swap)")
			} else {
				Circle().fill(dotColor).frame(width: 6, height: 6)
				Text("Router :\(String(port))").font(.system(size: 11, weight: .medium))
				Spacer(minLength: 8)
				Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
				Button("Start") { controller.startRouter() }
					.controlSize(.mini)
					.buttonStyle(.bordered)
					.disabled(controller.busy != nil)
					.help("Start built-in OpenAI router on http://127.0.0.1:\(String(port))/v1")
			}
		}
		.padding(.horizontal, UI.insetX)
		.padding(.bottom, 8)
	}
}

private struct MemoryTelemetryBlock: View {
	let status: Status
	@ObservedObject var controller: Controller
	private let total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824

	private var pressureColor: Color {
		switch status.mem_pressure {
		case "critical": return UI.danger
		case "warn": return UI.warn
		default: return .secondary
		}
	}

	var body: some View {
		let wired = status.mem_wired_gib ?? 0
		let apps = status.mem_apps_gib ?? max(0, status.mem_used_gib - wired)
		let comp = status.mem_compressed_gib ?? 0
		let cached = status.mem_cached_gib ?? 0
		let previewMetal = controller.metalDraftDirty ? controller.metalDraftGiB : controller.effectiveMetalGiB

		VStack(alignment: .leading, spacing: 6) {
			HStack(alignment: .firstTextBaseline) {
				Text("Memory")
					.font(.system(size: 12, weight: .semibold))
				if let p = status.mem_pressure, p != "normal" {
					Text(p.capitalized)
						.font(.system(size: 10, weight: .semibold))
						.foregroundStyle(pressureColor)
						.padding(.horizontal, 5)
						.padding(.vertical, 1)
						.background(Capsule().fill(pressureColor.opacity(0.15)))
				}
				Spacer()
				HStack(spacing: 3) {
					Text(formatGiB(status.mem_used_gib))
						.font(.system(size: 11.5, weight: .medium))
						.foregroundStyle(.primary)
					Text("of \(formatGiB(total))")
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
				}
				.monospacedDigit()
			}

			SegmentedMemoryBar(
				wired: wired,
				apps: apps,
				compressed: comp,
				cached: cached,
				total: total,
				metalLimitGiB: previewMetal,
				height: 6
			)

			HStack(spacing: 8) {
				MiniDotStat(color: UI.memWired, text: "\(formatGiB(wired)) wired")
				MiniDotStat(color: UI.memApps, text: "\(formatGiB(apps)) apps")
				if cached >= 1 {
					MiniDotStat(color: UI.memCache, text: "\(formatGiB(cached)) cache")
				}
				Spacer(minLength: 0)
			}
			.lineLimit(1)
			.minimumScaleFactor(0.9)

			MetalLimitControl(controller: controller)
				.padding(.top, 4)

			if !status.heavy_jobs.isEmpty {
				let shownJobs = Array(status.heavy_jobs.prefix(3))
				let hiddenCount = status.heavy_jobs.count - shownJobs.count
				VStack(alignment: .leading, spacing: 3) {
					ForEach(shownJobs, id: \.pid) { job in
						HStack(spacing: 6) {
							Image(systemName: "exclamationmark.triangle.fill")
								.font(.system(size: 10))
								.foregroundStyle(UI.warn)
							Text(job.shortCommand).lineLimit(1)
							Spacer(minLength: 8)
							Text(formatGiB(job.gib)).monospacedDigit()
						}
						.font(.system(size: 11))
						.foregroundStyle(.secondary)
						.help("pid \(String(job.pid)): \(job.command)\nOpen Memory & Processes to stop individually.")
					}
					if hiddenCount > 0 {
						Text("+\(hiddenCount) more heavy job\(hiddenCount == 1 ? "" : "s") in Memory & Processes")
							.font(.system(size: 10))
							.foregroundStyle(.tertiary)
							.padding(.leading, 16)
					}
				}
				.padding(.top, 2)
			}
		}
		.padding(.horizontal, UI.insetX)
		.padding(.bottom, 2)
	}
}

private struct MiniDotStat: View {
	let color: Color
	let text: String
	var body: some View {
		HStack(spacing: 4) {
			Circle().fill(color).frame(width: 5.5, height: 5.5)
			Text(text)
				.font(.system(size: 10))
				.foregroundStyle(.secondary)
				.monospacedDigit()
		}
	}
}

/// Lag-free Metal Working Set Limit slider with just Auto + Apply (closing the tray resets unsaved drags).
private struct MetalLimitControl: View {
	@ObservedObject var controller: Controller

	var body: some View {
		let isCustomActive = controller.effectiveMetalMB > 0
		let isDirty = controller.metalHasUnsavedChange
		let shownGiB = Int((isDirty ? controller.metalDraftGiB : controller.effectiveMetalGiB).rounded())
		let osReserveGiB = max(0, MetalLimit.totalGiB - shownGiB)
		let isCaution = shownGiB > MetalLimit.cautionGiB
		let milestoneTicks: [Double] = [64, 128, 192, Double(MetalLimit.cautionGiB)]
			.filter { $0 >= Double(MetalLimit.minGiB) && $0 <= Double(MetalLimit.maxGiB) }

		VStack(alignment: .leading, spacing: 4) {
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Text("Metal Limit")
					.font(.system(size: 11, weight: .medium))
					.foregroundStyle(.secondary)
				Spacer(minLength: 4)
				Text(!isCustomActive && !isDirty
					? "\(shownGiB) GB · Auto"
					: "\(shownGiB) GB · \(osReserveGiB) GB OS")
					.font(.system(size: 11, weight: (isCaution || isDirty) ? .semibold : .regular))
					.foregroundStyle(isCaution ? UI.warn : (isDirty ? Color.accentColor : .secondary))
					.monospacedDigit()
			}

			SmoothSlider(
				value: controller.metalDraftGiB,
				range: Double(MetalLimit.minGiB)...Double(MetalLimit.maxGiB),
				step: 4,
				accentColor: isCaution ? UI.warn : .accentColor,
				ticks: milestoneTicks,
				onChange: { controller.updateMetalDraft($0) }
			)
			.frame(height: 20)

			HStack(spacing: 6) {
				if controller.applyingMetal {
					ProgressView().controlSize(.mini)
					Text("Applying…")
						.font(.system(size: 10))
						.foregroundStyle(.secondary)
				} else if isDirty {
					Text("Unsaved")
						.font(.system(size: 10, weight: .medium))
						.foregroundStyle(isCaution ? UI.warn : Color.accentColor)
				}
				Spacer(minLength: 4)
				Button("Auto") { controller.resetMetalLimitToAuto() }
					.controlSize(.mini)
					.buttonStyle(.bordered)
					.disabled((!isCustomActive && !isDirty) || controller.applyingMetal)
					.help("Reset iogpu.wired_limit_mb to 0 (macOS automatic default)")
				if isDirty {
					Button("Apply") { controller.applyMetalDraft() }
						.controlSize(.mini)
						.buttonStyle(.borderedProminent)
						.disabled(controller.applyingMetal)
						.help("Apply \(shownGiB) GB Metal working set limit via sysctl iogpu.wired_limit_mb")
				} else {
					Button("Apply") {}
						.controlSize(.mini)
						.buttonStyle(.bordered)
						.disabled(true)
						.help("Drag the slider to choose a custom Metal limit, then click Apply")
				}
			}
		}
	}
}

// MARK: Shared row chrome & glyphs

private struct ActionRow: View {
	let title: String
	var symbol: String = ""
	var glyph: AnyView? = nil
	var detail: String? = nil
	var detailTint: Color? = nil
	var showsDisclosure: Bool = false
	var subtle: Bool = false
	let enabled: Bool
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 9) {
				Group {
					if let glyph {
						glyph.frame(width: 15, height: 15)
					} else {
						Image(systemName: symbol).font(.system(size: 12.5))
					}
				}
				.foregroundStyle(subtle && !hovered ? .secondary : .primary)
				.frame(width: 18)

				Text(title)
					.font(.system(size: 12.5, weight: .regular))
					.foregroundStyle(subtle && !hovered ? .secondary : .primary)

				Spacer(minLength: 6)

				if let detail {
					Text(detail)
						.font(.system(size: 10.5, weight: detailTint != nil ? .medium : .regular))
						.foregroundStyle(detailTint ?? .secondary)
						.monospacedDigit()
						.lineLimit(1)
				}

				if showsDisclosure {
					Image(systemName: "chevron.right")
						.font(.system(size: 10, weight: .semibold))
						.foregroundStyle(.secondary.opacity(hovered ? 0.9 : 0.55))
				}
			}
			.padding(.horizontal, 8)
			.padding(.vertical, 5.5)
			.contentShape(Rectangle())
			.background(
				RoundedRectangle(cornerRadius: UI.rowRadius, style: .continuous)
					.fill(Color.primary.opacity(hovered && enabled ? 0.08 : 0))
			)
		}
		.buttonStyle(.plain)
		.disabled(!enabled)
		.opacity(enabled ? 1 : 0.45)
		.onHover { hovered = $0 }
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isButton)
	}
}

private struct PopoverFooterBar: View {
	let version: String
	let updateAvailableVersion: String?
	let onAbout: () -> Void
	let onLog: () -> Void
	let onQuit: () -> Void

	var body: some View {
		HStack(spacing: 4) {
			FooterPillButton(
				symbol: updateAvailableVersion != nil ? "arrow.down.circle.fill" : "info.circle",
				label: updateAvailableVersion.map { "v\($0) Update" } ?? "v\(version)",
				tint: updateAvailableVersion != nil ? Color.accentColor : nil,
				action: onAbout
			)
			.help("About Serve Mode & software updates")

			Spacer(minLength: 8)

			FooterPillButton(symbol: "doc.text", label: "Log", action: onLog)
				.help("Open Serve Mode log")

			FooterPillButton(symbol: "power", label: "Quit", action: onQuit)
				.help("Quit Serve Mode menu-bar app (running LLM servers keep serving)")
		}
		.padding(.horizontal, 8)
	}
}

private struct FooterPillButton: View {
	let symbol: String
	let label: String
	var tint: Color? = nil
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 4.5) {
				Image(systemName: symbol)
					.font(.system(size: 11, weight: .medium))
				Text(label)
					.font(.system(size: 11, weight: tint != nil ? .medium : .regular))
					.monospacedDigit()
			}
			.foregroundStyle(tint ?? (hovered ? Color.primary : Color.secondary))
			.padding(.horizontal, 7)
			.padding(.vertical, 4)
			.contentShape(Rectangle())
			.background(
				RoundedRectangle(cornerRadius: 6, style: .continuous)
					.fill(tint != nil
						? tint!.opacity(hovered ? 0.18 : 0.12)
						: Color.primary.opacity(hovered ? 0.08 : 0))
			)
		}
		.buttonStyle(.plain)
		.onHover { hovered = $0 }
	}
}

private struct BroomGlyph: View {
	var body: some View {
		Canvas { context, size in
			let unit = size.width / 18
			func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * unit, y: y * unit) }
			var broom = Path()
			broom.move(to: point(9, 0.8)); broom.addLine(to: point(9, 8.6))
			broom.addRoundedRect(in: CGRect(origin: point(6.6, 8.6), size: CGSize(width: 4.8 * unit, height: 1.8 * unit)),
			                     cornerSize: CGSize(width: 0.6 * unit, height: 0.6 * unit))
			broom.move(to: point(6.8, 10.4)); broom.addLine(to: point(4.6, 15.6))
			broom.addLine(to: point(13.4, 15.6)); broom.addLine(to: point(11.2, 10.4))
			broom.move(to: point(8.3, 11.2)); broom.addLine(to: point(7.6, 15.6))
			broom.move(to: point(9.7, 11.2)); broom.addLine(to: point(10.4, 15.6))
			let tilt = CGAffineTransform(translationX: 10.4 * unit, y: 8.4 * unit)
				.rotated(by: .pi / 5)
				.scaledBy(x: 0.9, y: 0.9)
				.translatedBy(x: -9.6 * unit, y: -9.6 * unit)
			var motion = Path()
			motion.move(to: point(1.0, 13.4)); motion.addLine(to: point(3.6, 13.4))
			motion.move(to: point(2.4, 16.2)); motion.addLine(to: point(7.4, 16.2))
			let stroke = StrokeStyle(lineWidth: 1.35 * unit, lineCap: .round, lineJoin: .round)
			context.stroke(broom.applying(tilt), with: .foreground, style: stroke)
			context.stroke(motion, with: .foreground, style: stroke)
		}
		.accessibilityHidden(true)
	}
}

private struct HeaderIconButton: View {
	let symbol: String
	let help: String
	let action: () -> Void
	@State private var hovered = false

	var body: some View {
		Button(action: action) {
			Image(systemName: symbol)
				.font(.system(size: 11, weight: .medium))
				.foregroundStyle(hovered ? Color.primary : Color.secondary)
				.frame(width: 22, height: 22)
				.background(
					Circle().fill(Color.primary.opacity(hovered ? 0.10 : 0))
				)
		}
		.buttonStyle(.plain)
		.onHover { hovered = $0 }
		.help(help)
	}
}

private struct PanelDivider: View {
	var body: some View {
		Rectangle()
			.fill(.separator)
			.frame(height: 1)
			.padding(.horizontal, UI.insetX)
			.padding(.vertical, 7)
	}
}

// MARK: Formatting

private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

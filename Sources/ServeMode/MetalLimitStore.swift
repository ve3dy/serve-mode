// Single shared Metal GPU wired working-set draft/commit store used by both
// the menu-bar popover and the Memory & Processes window.
import Combine
import Foundation

@MainActor
final class MetalLimitStore: ObservableObject {
	@Published private(set) var draftGiB: Double = MetalLimit.snappedGiB(MetalLimit.recommendedWorkingSetGiB)
	@Published private(set) var draftDirty = false
	@Published private(set) var applying = false
	@Published private var optimisticMB: Int?
	@Published private(set) var observedMB: Int = 0
	private var awaitingPostApplySync = false

	private let client: ServeModeClient
	private let prompts: UserPrompting
	var onDraftChange: () -> Void = {}
	var onCommitted: (_ gib: Int?) -> Void = { _ in }

	init(client: ServeModeClient, prompts: UserPrompting) {
		self.client = client
		self.prompts = prompts
	}

	var effectiveMB: Int {
		optimisticMB ?? observedMB
	}

	var effectiveGiB: Double {
		MetalLimit.effectiveGiB(wiredLimitMB: effectiveMB)
	}

	var hasUnsavedChange: Bool {
		draftDirty && Int(draftGiB.rounded()) != Int(effectiveGiB.rounded())
	}

	/// Synchronize observed kernel value from either `Status` or `ProcSnapshot`.
	func sync(wiredLimitMB: Int?) {
		guard let mb = wiredLimitMB else { return }
		if observedMB != mb {
			observedMB = mb
		}
		if !applying, let opt = optimisticMB, (mb == opt || awaitingPostApplySync) {
			optimisticMB = nil
			awaitingPostApplySync = false
		}
		if !draftDirty {
			let snapped = MetalLimit.snappedGiB(effectiveGiB)
			if draftGiB != snapped {
				draftGiB = snapped
			}
		}
	}

	func updateDraft(_ gib: Double) {
		let snapped = MetalLimit.snappedGiB(gib)
		guard snapped != draftGiB || !draftDirty else { return }
		draftGiB = snapped
		draftDirty = true
		onDraftChange()
	}

	func cancelDraft() {
		let snapped = MetalLimit.snappedGiB(effectiveGiB)
		guard draftDirty || draftGiB != snapped else { return }
		draftDirty = false
		draftGiB = snapped
		onDraftChange()
	}

	func apply(gib: Int?, done: ((Bool) -> Void)? = nil) {
		// Short-circuit Auto reset when kernel is already Auto (avoids unnecessary admin prompt).
		if gib == nil && effectiveMB == 0 {
			cancelDraft()
			done?(true)
			return
		}
		let arg = gib.map(String.init) ?? "auto"
		let targetMB = gib.map { $0 * 1024 } ?? 0
		optimisticMB = targetMB
		awaitingPostApplySync = false
		draftDirty = false
		draftGiB = MetalLimit.snappedGiB(MetalLimit.effectiveGiB(wiredLimitMB: targetMB))
		applying = true
		client.run(["metal-limit", arg]) { [weak self] result in
			guard let self else { return }
			self.applying = false
			if result.status != 0 {
				self.optimisticMB = nil
				self.awaitingPostApplySync = false
				self.draftGiB = MetalLimit.snappedGiB(self.effectiveGiB)
				self.prompts.showFailure("Set Metal memory limit failed", result)
			} else {
				self.awaitingPostApplySync = true
				self.onCommitted(gib)
			}
			done?(result.status == 0)
		}
	}
}

// Shared visual tokens, icons, and native controls for ServeMode (Operate-mode macOS utility).
import AppKit
import SwiftUI

enum UI {
	// Spacing & layout rhythm
	static let panelWidth: CGFloat = 324
	static let insetX: CGFloat = 12
	static let rowRadius: CGFloat = 8
	static let cardRadius: CGFloat = 10

	// Restrained semantic memory palette (consistent across popover & Memory & Processes)
	static let memWired = Color(red: 0.23, green: 0.55, blue: 0.98)
	static let memApps = Color(red: 0.91, green: 0.60, blue: 0.25)
	static let memCompressed = Color(red: 0.65, green: 0.47, blue: 0.92)
	static let memCache = Color.primary.opacity(0.22)

	// Semantic status colors
	static let ok = Color(red: 0.20, green: 0.78, blue: 0.35)
	static let warn = Color(red: 0.96, green: 0.62, blue: 0.14)
	static let danger = Color(red: 0.96, green: 0.32, blue: 0.28)
}

/// Cached Finder app icons looked up once by bundle ID (zero LaunchServices churn during interaction).
enum AppIconCache {
	private static var icons: [String: NSImage] = [:]
	private static var misses: Set<String> = []
	private static var pathIcons: [String: NSImage] = [:]

	static func icon(forBundleID bundleID: String) -> NSImage? {
		if let hit = icons[bundleID] { return hit }
		if misses.contains(bundleID) { return nil }
		if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
			let img = NSWorkspace.shared.icon(forFile: url.path)
			icons[bundleID] = img
			return img
		}
		misses.insert(bundleID)
		return nil
	}

	static func icon(forPath path: String) -> NSImage? {
		if let hit = pathIcons[path] { return hit }
		guard FileManager.default.fileExists(atPath: path) else { return nil }
		let img = NSWorkspace.shared.icon(forFile: path)
		pathIcons[path] = img
		return img
	}
}

struct AppIconView: View {
	let bundleID: String
	let fallbackSymbol: String
	var body: some View {
		if let img = AppIconCache.icon(forBundleID: bundleID) {
			Image(nsImage: img)
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else {
			Image(systemName: fallbackSymbol)
				.font(.system(size: 14, weight: .medium))
				.foregroundStyle(.secondary)
		}
	}
}

struct EngineBadgeIcon: View {
	let engine: EngineID
	var body: some View {
		switch engine {
		case .darkbloom: DarkbloomIcon()
		case .omlx: AppIconView(bundleID: "app.omlx", fallbackSymbol: "cpu")
		case .splash: SplashIcon()
		case .sushi: SushiIcon()
		case .tensorfold: TensorFoldIcon()
		case .mlx: AppIconView(bundleID: "com.dalcu.mlx-core", fallbackSymbol: "server.rack")
		}
	}
}

/// Inco AI (`incoai`) logo badge: coral-orange squircle (#F88C73) with the 3-ribbon white mark.
struct SplashIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.82
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(Color(red: 248 / 255, green: 140 / 255, blue: 115 / 255))
					.shadow(color: .black.opacity(0.24), radius: 1, y: 0.5)
				IncoMark()
					.fill(Color(red: 250 / 255, green: 249 / 255, blue: 247 / 255))
					.frame(width: side, height: side)
			}
			.frame(width: side, height: side)
			.position(x: geo.size.width / 2, y: geo.size.height / 2)
		}
	}
}

private struct IncoMark: Shape {
	// Normalized to the 256×256 official incoai logo grid.
	private static let polygons: [[(CGFloat, CGFloat)]] = [
		[(97, 57), (199, 57), (158, 93), (94, 93), (76, 109), (56, 109), (56, 93)],
		[(181, 93), (199, 93), (199, 109), (158, 146), (94, 146), (76, 162), (56, 162), (56, 146), (97, 109), (162, 109)],
		[(181, 146), (199, 146), (199, 162), (158, 198), (56, 198), (97, 162), (162, 162)],
	]

	func path(in rect: CGRect) -> Path {
		let scale = min(rect.width, rect.height) / 256.0
		var path = Path()
		for points in Self.polygons {
			path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
			path.closeSubpath()
		}
		return path
	}
}

/// Official TensorFold Studio icon (ashhart/TensorFold, Apache-2.0, `app/build/icon.png`), bundled as
/// a resource so the badge stays intact when TensorFold.app is not installed.
struct TensorFoldIcon: View {
	var body: some View {
		if let img = Self.image {
			Image(nsImage: img)
				.resizable()
				.interpolation(.high)
				.aspectRatio(contentMode: .fit)
		} else {
			AppIconView(bundleID: "dev.tensorfold.studio", fallbackSymbol: "cube.transparent")
		}
	}

	@MainActor private static let image: NSImage? = {
		guard let url = Bundle.main.url(forResource: "TensorFoldIcon", withExtension: "png") else { return nil }
		return NSImage(contentsOf: url)
	}()
}

/// Official Sushi logo (beamivalice/sushi, `docs/assets/sushi-logo.png`), cropped to the artwork
/// and bundled so the badge works for Homebrew/CLI installs without an app bundle.
struct SushiIcon: View {
	var body: some View {
		if let img = Self.image {
			GeometryReader { geo in
				let side = geo.size.width * 0.82
				Image(nsImage: img)
					.resizable()
					.interpolation(.high)
					.aspectRatio(contentMode: .fit)
					.frame(width: side, height: side)
					.clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
					.shadow(color: .black.opacity(0.24), radius: 1, y: 0.5)
					.position(x: geo.size.width / 2, y: geo.size.height / 2)
			}
		} else {
			AppIconView(bundleID: "com.beamivalice.sushi", fallbackSymbol: "fish")
		}
	}

	@MainActor private static let image: NSImage? = {
		guard let url = Bundle.main.url(forResource: "SushiIcon", withExtension: "png") else { return nil }
		return NSImage(contentsOf: url)
	}()
}

struct DarkbloomIcon: View {
	var body: some View {
		GeometryReader { geo in
			let side = geo.size.width * 0.82
			ZStack {
				RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
					.fill(Color.white)
					.shadow(color: .black.opacity(0.24), radius: 1, y: 0.5)
				DarkbloomMark()
					.fill(Color(red: 0x14 / 255, green: 0x56 / 255, blue: 1))
					.frame(width: side * 0.5, height: side * 0.5 * 252.91 / 221.31)
			}
			.frame(width: side, height: side)
			.position(x: geo.size.width / 2, y: geo.size.height / 2)
		}
	}
}

private struct DarkbloomMark: Shape {
	private static let polygons: [[(CGFloat, CGFloat)]] = [
		[(126.46, 126.46), (94.85, 126.46), (94.85, 189.67), (63.22, 189.67), (63.22, 0), (0, 0),
		 (0, 252.91), (63.22, 252.91), (63.22, 252.89), (94.85, 252.89), (94.85, 252.91), (126.46, 252.91),
		 (126.46, 252.89), (189.69, 252.89), (189.69, 189.67), (126.46, 189.67)],
		[(221.31, 0), (189.7, 0), (189.7, 63.22), (221.31, 63.22)],
		[(158.08, 0), (126.46, 0), (126.46, 0.01), (96.13, 0.01), (96.13, 31.62), (126.46, 31.62),
		 (126.46, 126.44), (158.08, 126.44), (158.08, 126.43), (189.69, 126.43), (189.69, 63.2), (158.08, 63.2)],
	]

	func path(in rect: CGRect) -> Path {
		let scale = min(rect.width / 221.31, rect.height / 252.91)
		var path = Path()
		for points in Self.polygons {
			path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * scale, y: rect.minY + $0.1 * scale) })
			path.closeSubpath()
		}
		return path
	}
}

/// Shared segmented unified-memory bar with a crisp vertical Metal Working Set cap notch.
struct SegmentedMemoryBar: View {
	let wired: Double
	let apps: Double
	let compressed: Double
	let cached: Double
	let total: Double
	let metalLimitGiB: Double
	var height: CGFloat = 6

	var body: some View {
		let denom = max(total, 1)
		let isCaution = metalLimitGiB > Double(MetalLimit.cautionGiB)
		GeometryReader { geo in
			let w = geo.size.width
			let wiredW = w * min(1, wired / denom)
			let appsW = w * min(max(0, 1 - wired / denom), apps / denom)
			let compW = w * min(max(0, 1 - (wired + apps) / denom), compressed / denom)
			let cacheW = w * min(max(0, 1 - (wired + apps + compressed) / denom), cached / denom)
			let limitX = max(2, min(w - 2, w * min(1, metalLimitGiB / denom)))

			ZStack(alignment: .leading) {
				Capsule()
					.fill(Color.primary.opacity(0.10))
					.frame(height: height)
				HStack(spacing: 0) {
					Rectangle().fill(UI.memWired).frame(width: wiredW)
					Rectangle().fill(UI.memApps).frame(width: appsW)
					Rectangle().fill(UI.memCompressed).frame(width: compW)
					Rectangle().fill(UI.memCache).frame(width: cacheW)
				}
				.frame(height: height)
				.clipShape(Capsule())
				Capsule()
					.fill(isCaution ? UI.warn : Color.primary.opacity(0.85))
					.frame(width: 2, height: height + 4)
					.offset(x: limitX - 1)
			}
			.frame(height: height + 4)
		}
		.frame(height: height + 4)
		.accessibilityHidden(true)
	}
}

/// Native AppKit slider (`acceptsFirstMouse = true`, direct `mouseDown`/`mouseDragged`)
/// with subtle milestone ticks and Control-Center-style thumb so popover dragging is 120Hz silky-smooth.
struct SmoothSlider: NSViewRepresentable {
	let value: Double
	let range: ClosedRange<Double>
	let step: Double
	var accentColor: Color = .accentColor
	var ticks: [Double] = []
	let onChange: (Double) -> Void

	func makeNSView(context: Context) -> SmoothSliderNSView {
		let view = SmoothSliderNSView()
		view.minValue = range.lowerBound
		view.maxValue = range.upperBound
		view.step = step
		view.currentValue = value
		view.fillColor = NSColor(accentColor)
		view.ticks = ticks
		view.onChange = onChange
		return view
	}

	func updateNSView(_ nsView: SmoothSliderNSView, context: Context) {
		let newColor = NSColor(accentColor)
		let visualChanged = nsView.minValue != range.lowerBound
			|| nsView.maxValue != range.upperBound
			|| nsView.step != step
			|| nsView.ticks != ticks
			|| nsView.fillColor != newColor
		nsView.minValue = range.lowerBound
		nsView.maxValue = range.upperBound
		nsView.step = step
		nsView.fillColor = newColor
		nsView.ticks = ticks
		nsView.onChange = onChange
		if !nsView.isDragging && nsView.currentValue != value {
			nsView.currentValue = value
			nsView.needsDisplay = true
		} else if visualChanged {
			nsView.needsDisplay = true
		}
	}
}

final class SmoothSliderNSView: NSView {
	var minValue: Double = 64
	var maxValue: Double = 248
	var step: Double = 4
	var currentValue: Double = 240
	var fillColor: NSColor = .controlAccentColor
	var ticks: [Double] = []
	var onChange: ((Double) -> Void)?
	private(set) var isDragging = false

	private let thumbSize: CGFloat = 14
	private let trackHeight: CGFloat = 5

	override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }
	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func draw(_ dirtyRect: NSRect) {
		let b = bounds
		let usable = max(b.width - thumbSize, 1)
		let span = max(maxValue - minValue, 1)
		let clamped = min(maxValue, max(minValue, currentValue))
		let frac = CGFloat((clamped - minValue) / span)
		let thumbX = frac * usable
		let midY = b.midY + 1

		// Subtle milestone ticks beneath the track
		if !ticks.isEmpty {
			NSColor.labelColor.withAlphaComponent(0.22).setFill()
			for tick in ticks where tick >= minValue && tick <= maxValue {
				let tf = CGFloat((tick - minValue) / span)
				let tx = thumbSize / 2 + tf * usable
				NSRect(x: tx - 0.5, y: midY - trackHeight / 2 - 4, width: 1, height: 2.5).fill()
			}
		}

		// Background track
		let trackRect = NSRect(x: thumbSize / 2, y: midY - trackHeight / 2, width: usable, height: trackHeight)
		let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2)
		NSColor.labelColor.withAlphaComponent(0.16).setFill()
		trackPath.fill()

		// Active filled track
		let fillW = max(trackHeight, thumbX)
		let fillRect = NSRect(x: thumbSize / 2, y: midY - trackHeight / 2, width: min(usable, fillW), height: trackHeight)
		let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackHeight / 2, yRadius: trackHeight / 2)
		fillColor.setFill()
		fillPath.fill()

		// Circular white thumb with subtle ring & soft elevation
		NSGraphicsContext.saveGraphicsState()
		let shadow = NSShadow()
		shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
		shadow.shadowBlurRadius = 3
		shadow.shadowOffset = NSSize(width: 0, height: -0.8)
		shadow.set()
		let thumbRect = NSRect(x: thumbX, y: midY - thumbSize / 2, width: thumbSize, height: thumbSize)
		let thumbPath = NSBezierPath(ovalIn: thumbRect)
		NSColor.white.setFill()
		thumbPath.fill()
		NSGraphicsContext.restoreGraphicsState()

		NSColor.black.withAlphaComponent(0.12).setStroke()
		thumbPath.lineWidth = 0.5
		thumbPath.stroke()
	}

	override func mouseDown(with event: NSEvent) {
		isDragging = true
		updateFromEvent(event)
	}

	override func mouseDragged(with event: NSEvent) {
		updateFromEvent(event)
	}

	override func mouseUp(with event: NSEvent) {
		updateFromEvent(event)
		isDragging = false
	}

	private func updateFromEvent(_ event: NSEvent) {
		let pt = convert(event.locationInWindow, from: nil)
		let usable = max(bounds.width - thumbSize, 1)
		let span = max(maxValue - minValue, 1)
		let frac = min(1.0, max(0.0, Double((pt.x - thumbSize / 2) / usable)))
		let raw = minValue + frac * span
		let snapped = (raw / step).rounded() * step
		let clamped = min(maxValue, max(minValue, snapped))
		if clamped != currentValue {
			currentValue = clamped
			needsDisplay = true
			onChange?(clamped)
		}
	}
}

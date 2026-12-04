// Generates Resources/AppIcon.iconset (all 10 macOS icon sizes) matching Serve Mode's server+signal mark.
import AppKit
import CoreGraphics
import Foundation

func renderIcon(size: Int) -> NSBitmapImageRep {
	let s = CGFloat(size)
	let rep = NSBitmapImageRep(
		bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
		bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
		colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
	)!
	let ctx = NSGraphicsContext(bitmapImageRep: rep)!
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = ctx
	let c = ctx.cgContext
	c.setAllowsAntialiasing(true)
	c.setShouldAntialias(true)

	// macOS HIG icon body: 824/1024 inset, continuous squircle (corner radius ~22.5% of body).
	let margin = s * (100.0 / 1024.0)
	let body = CGRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
	let radius = body.width * 0.225
	let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

	// Soft drop shadow beneath squircle.
	c.saveGState()
	c.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.032, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42))
	c.addPath(squircle)
	c.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1))
	c.fillPath()
	c.restoreGState()

	// Clip inside squircle for metallic gradient + ambient top glow.
	c.saveGState()
	c.addPath(squircle)
	c.clip()

	let cs = CGColorSpaceCreateDeviceRGB()
	let bgColors = [
		CGColor(red: 0.16, green: 0.19, blue: 0.24, alpha: 1),
		CGColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 1),
		CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1),
	] as CFArray
	let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0])!
	c.drawLinearGradient(bgGrad, start: CGPoint(x: s / 2, y: body.maxY), end: CGPoint(x: s / 2, y: body.minY), options: [])

	// Subtle cool blue-teal radial radiance behind the signal arcs.
	let glowColors = [
		CGColor(red: 0.22, green: 0.68, blue: 0.96, alpha: 0.26),
		CGColor(red: 0.22, green: 0.68, blue: 0.96, alpha: 0.0),
	] as CFArray
	let glowGrad = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0])!
	let glowCenter = CGPoint(x: s * 0.5, y: s * 0.62)
	c.drawRadialGradient(glowGrad, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: body.width * 0.56, options: [])

	// Inner subtle rim border.
	c.addPath(squircle)
	c.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
	c.setLineWidth(max(1.0, s * 0.004))
	c.strokePath()

	// --- Mark geometry (Core Graphics y-up; centered inside body) ---
	let unitW = body.width * 0.62
	let unitH = body.height * 0.23
	let unitX = body.midX - unitW / 2
	let unitY = body.minY + body.height * 0.21
	let unitRect = CGRect(x: unitX, y: unitY, width: unitW, height: unitH)
	let unitR = unitH * 0.30
	let unitPath = CGPath(roundedRect: unitRect, cornerWidth: unitR, cornerHeight: unitR, transform: nil)

	// Server unit body (anodized silver-white card with soft depth).
	c.saveGState()
	c.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.025, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45))
	c.addPath(unitPath)
	c.setFillColor(CGColor(red: 0.92, green: 0.94, blue: 0.97, alpha: 1))
	c.fillPath()
	c.restoreGState()

	c.saveGState()
	c.addPath(unitPath)
	c.clip()
	let unitColors = [
		CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 1),
		CGColor(red: 0.84, green: 0.87, blue: 0.92, alpha: 1),
	] as CFArray
	let unitGrad = CGGradient(colorsSpace: cs, colors: unitColors, locations: [0.0, 1.0])!
	c.drawLinearGradient(unitGrad, start: CGPoint(x: unitRect.midX, y: unitRect.maxY), end: CGPoint(x: unitRect.midX, y: unitRect.minY), options: [])
	c.restoreGState()

	// Emerald active status LED with soft halo on the left of the server chassis.
	let ledR = unitH * 0.165
	let ledCenter = CGPoint(x: unitRect.minX + unitH * 0.50, y: unitRect.midY)
	let ledHaloColors = [
		CGColor(red: 0.18, green: 0.88, blue: 0.48, alpha: 0.55),
		CGColor(red: 0.18, green: 0.88, blue: 0.48, alpha: 0.0),
	] as CFArray
	let ledHalo = CGGradient(colorsSpace: cs, colors: ledHaloColors, locations: [0.0, 1.0])!
	c.drawRadialGradient(ledHalo, startCenter: ledCenter, startRadius: ledR * 0.4, endCenter: ledCenter, endRadius: ledR * 2.5, options: [])
	c.setFillColor(CGColor(red: 0.10, green: 0.78, blue: 0.39, alpha: 1))
	c.fillEllipse(in: CGRect(x: ledCenter.x - ledR, y: ledCenter.y - ledR, width: ledR * 2, height: ledR * 2))
	// Tiny specular highlight on LED.
	let hlR = ledR * 0.35
	c.setFillColor(CGColor(red: 0.82, green: 1.0, blue: 0.88, alpha: 0.9))
	c.fillEllipse(in: CGRect(x: ledCenter.x - hlR * 1.1, y: ledCenter.y + hlR * 0.2, width: hlR * 1.4, height: hlR * 1.4))

	// Subtle dark slot pill on the right side of the server chassis (Mac Studio front-slot motif).
	let slotW = unitW * 0.34
	let slotH = unitH * 0.16
	let slotRect = CGRect(x: unitRect.maxX - unitH * 0.36 - slotW, y: unitRect.midY - slotH / 2, width: slotW, height: slotH)
	c.addPath(CGPath(roundedRect: slotRect, cornerWidth: slotH / 2, cornerHeight: slotH / 2, transform: nil))
	c.setFillColor(CGColor(red: 0.18, green: 0.21, blue: 0.27, alpha: 0.32))
	c.fillPath()

	// Broadcast signal arcs rising above the server unit (matching Mark.swift).
	let arcOrigin = CGPoint(x: body.midX, y: unitRect.maxY + body.height * 0.02)
	let strokeW = body.width * 0.056
	c.setLineCap(.round)
	c.setLineWidth(strokeW)

	// Inner arc (crisp bright white)
	c.saveGState()
	c.setShadow(offset: .zero, blur: s * 0.018, color: CGColor(red: 0.30, green: 0.78, blue: 1.0, alpha: 0.55))
	c.setStrokeColor(CGColor(red: 0.97, green: 0.99, blue: 1.0, alpha: 0.98))
	c.addArc(center: arcOrigin, radius: body.width * 0.155, startAngle: .pi * 0.24, endAngle: .pi * 0.76, clockwise: false)
	c.strokePath()

	// Outer arc (luminous sky-cyan tint)
	c.setStrokeColor(CGColor(red: 0.42, green: 0.82, blue: 1.0, alpha: 0.95))
	c.addArc(center: arcOrigin, radius: body.width * 0.295, startAngle: .pi * 0.26, endAngle: .pi * 0.74, clockwise: false)
	c.strokePath()
	c.restoreGState()

	c.restoreGState()
	NSGraphicsContext.restoreGraphicsState()
	return rep
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outDir)
try! fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let specs: [(String, Int)] = [
	("icon_16x16.png", 16),
	("icon_16x16@2x.png", 32),
	("icon_32x32.png", 32),
	("icon_32x32@2x.png", 64),
	("icon_128x128.png", 128),
	("icon_128x128@2x.png", 256),
	("icon_256x256.png", 256),
	("icon_256x256@2x.png", 512),
	("icon_512x512.png", 512),
	("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
	let rep = renderIcon(size: px)
	let data = rep.representation(using: .png, properties: [:])!
	try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
print("Generated \(specs.count) iconset PNGs in \(outDir)")

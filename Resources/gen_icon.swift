// Generates Resources/AppIcon.iconset (all 10 macOS icon sizes): clean flat two-tone server+signal mark.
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

	// Pure flat two-tone palette: deep matte ink tile + crisp alabaster mark.
	let toneBg = CGColor(red: 0.067, green: 0.071, blue: 0.082, alpha: 1.0)
	let toneFg = CGColor(red: 0.957, green: 0.957, blue: 0.965, alpha: 1.0)
	let rimColor = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)

	// macOS HIG icon body: 824/1024 inset, continuous squircle (corner radius ~22.5% of body).
	let margin = s * (100.0 / 1024.0)
	let body = CGRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
	let radius = body.width * 0.225
	let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

	// Flat solid squircle with standard subtle macOS tile drop shadow.
	c.saveGState()
	c.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.022, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28))
	c.addPath(squircle)
	c.setFillColor(toneBg)
	c.fillPath()
	c.restoreGState()

	// Clip inside squircle for crisp edge hairline and two-tone mark.
	c.saveGState()
	c.addPath(squircle)
	c.clip()

	// Subtle 1px hairline border so the matte tile stays well-defined on dark backgrounds.
	c.addPath(squircle)
	c.setStrokeColor(rimColor)
	c.setLineWidth(max(1.0, s * 0.004))
	c.strokePath()

	// --- Mark geometry (Core Graphics y-up; optically centered inside body) ---
	let unitW = body.width * 0.60
	let unitH = body.height * 0.22
	let unitX = body.midX - unitW / 2
	let unitY = body.minY + body.height * 0.215
	let unitRect = CGRect(x: unitX, y: unitY, width: unitW, height: unitH)
	let unitR = unitH * 0.30
	let unitPath = CGPath(roundedRect: unitRect, cornerWidth: unitR, cornerHeight: unitR, transform: nil)

	// Flat server chassis (Tone 2).
	c.addPath(unitPath)
	c.setFillColor(toneFg)
	c.fillPath()

	// Status dot knocked out in Tone 1 (left side of chassis).
	let dotR = unitH * 0.18
	let dotCenter = CGPoint(x: unitRect.minX + unitH * 0.50, y: unitRect.midY)
	c.setFillColor(toneBg)
	c.fillEllipse(in: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2))

	// Front-slot pill knocked out in Tone 1 (right side of chassis).
	let slotW = unitW * 0.28
	let slotH = unitH * 0.18
	let slotRect = CGRect(x: unitRect.maxX - unitH * 0.34 - slotW, y: unitRect.midY - slotH / 2, width: slotW, height: slotH)
	c.addPath(CGPath(roundedRect: slotRect, cornerWidth: slotH / 2, cornerHeight: slotH / 2, transform: nil))
	c.setFillColor(toneBg)
	c.fillPath()

	// Flat broadcast signal arcs rising above the server unit (Tone 2, matching Mark.swift).
	let arcOrigin = CGPoint(x: body.midX, y: unitRect.maxY + body.height * 0.015)
	let strokeW = body.width * 0.062
	c.setLineCap(.round)
	c.setLineWidth(strokeW)
	c.setStrokeColor(toneFg)

	c.addArc(center: arcOrigin, radius: body.width * 0.16, startAngle: .pi * 0.24, endAngle: .pi * 0.76, clockwise: false)
	c.strokePath()

	c.addArc(center: arcOrigin, radius: body.width * 0.305, startAngle: .pi * 0.26, endAngle: .pi * 0.74, clockwise: false)
	c.strokePath()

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

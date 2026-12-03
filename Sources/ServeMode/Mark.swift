// Serve Mode's menu-bar mark, drawn in Core Graphics so it renders crisply as a template image.
import AppKit

/// A server unit sending a signal: the Mac serving a model over the network. The signal arcs are faint
/// while nothing is serving and full strength while a server is serving. Template image, so the menu
/// bar draws it plain white (or black on a light bar).
func markIcon(serving: Bool) -> NSImage {
	let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
		guard let c = NSGraphicsContext.current?.cgContext else { return false }
		c.setStrokeColor(.black)
		c.setFillColor(.black)
		c.setLineWidth(1.5)
		c.setLineCap(.round)
		c.setLineJoin(.round)
		// Server unit with its status light.
		c.addPath(CGPath(roundedRect: CGRect(x: 2.25, y: 10.5, width: 13.5, height: 5.5),
		                 cornerWidth: 1.6, cornerHeight: 1.6, transform: nil))
		c.strokePath()
		c.fillEllipse(in: CGRect(x: 4.6, y: 12.35, width: 1.8, height: 1.8))
		// Signal.
		c.setAlpha(serving ? 1 : 0.35)
		let origin = CGPoint(x: 9, y: 9)
		c.addArc(center: origin, radius: 3.2, startAngle: .pi * 1.22, endAngle: .pi * 1.78, clockwise: false)
		c.strokePath()
		c.addArc(center: origin, radius: 6.4, startAngle: .pi * 1.25, endAngle: .pi * 1.75, clockwise: false)
		c.strokePath()
		return true
	}
	image.isTemplate = true
	return image
}

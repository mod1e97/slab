// Draws the app icon: a stone slab with code carved into it. icon/make.sh turns it into slab.icns.
// icon FOLDER: writes the ten PNGs of an .iconset
import AppKit

func c(_ h: Int, _ a: CGFloat = 1) -> CGColor {
	CGColor(srgbRed: CGFloat(h >> 16 & 255)/255, green: CGFloat(h >> 8 & 255)/255, blue: CGFloat(h & 255)/255, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func draw(_ size: Int) -> Data {
	let k = CGFloat(size)/1024 // everything is in a 1024 square, except shadows, which ignore the scale
	let small = size <= 32     // fewer, thicker lines and a bigger slab
	let g = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
	g.scaleBy(x: k, y: k)
	func gradient(_ colors: [CGColor], _ at: [CGFloat], _ from: CGPoint, _ to: CGPoint) {
		let gr = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: at)!
		g.drawLinearGradient(gr, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
	}
	func shadowed(_ p: CGPath, _ color: CGColor, _ dy: CGFloat, _ blur: CGFloat, _ alpha: CGFloat) {
		g.saveGState()
		g.setShadow(offset: CGSize(width: 0, height: -dy*k), blur: blur*k, color: c(0, alpha))
		g.addPath(p); g.setFillColor(color); g.fillPath()
		g.restoreGState()
	}

	// background tile, on Apple's 824 grid
	let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
	shadowed(tile, c(0x0c0e10), 10, 24, 0.35)
	g.addPath(tile); g.clip()
	gradient([c(0x343b44), c(0x0d0f12)], [0, 1], CGPoint(x: 512, y: 924), CGPoint(x: 512, y: 100))

	// The slab's top is a 0...1 square seen from a corner; "down" moves it down the screen.
	let hw: CGFloat = small ? 385 : 350, hh: CGFloat = small ? 235 : 210, thick: CGFloat = small ? 135 : 125
	let cy: CGFloat = 512 + thick/2
	func top(_ r: CGRect, _ radius: CGFloat, down: CGFloat = 0) -> CGPath {
		var t = CGAffineTransform(a: hw, b: -hh, c: -hw, d: -hh, tx: 512, ty: cy + hh - down)
		return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: &t)
	}
	let unit = CGRect(x: 0, y: 0, width: 1, height: 1), face = top(unit, 0.09)
	shadowed(top(unit, 0.09, down: thick), c(0x6f695d), 40, 70, 0.8)
	g.saveGState()
	var body = face
	for d in stride(from: CGFloat(2), through: thick, by: 2) { body = body.union(top(unit, 0.09, down: d)) }
	g.addPath(body); g.clip()
	gradient([c(0xb3ab9b), c(0xa39b8b), c(0x736c5f), c(0x5d574c)], [0, 0.47, 0.53, 1], CGPoint(x: 512 - hw, y: 0), CGPoint(x: 512 + hw, y: 0))
	g.restoreGState()
	g.saveGState()
	g.addPath(face); g.clip()
	gradient([c(0xfffcf5), c(0xdbd4c6)], [0, 1], CGPoint(x: 512 - hw*0.6, y: cy + hh), CGPoint(x: 512 + hw*0.6, y: cy - hh))
	g.addPath(face); g.setStrokeColor(c(0xffffff, 0.9)); g.setLineWidth(8); g.strokePath()
	g.restoreGState()

	// Code: (row, indent, length, color, shaded wall of the groove)
	let red = (0xe9493d, 0x8f1f18), purple = (0x8d55e6, 0x4b2494), blue = (0x2381ea, 0x0f468a), orange = (0xf08a1c, 0x95500a)
	let runs: [(CGFloat, CGFloat, CGFloat, (Int, Int))] = small
		? [(0, 0.13, 0.62, red), (1, 0.33, 0.54, blue), (2, 0.13, 0.40, orange)]
		: [(0, 0.11, 0.27, red), (0, 0.45, 0.42, purple), (1, 0.27, 0.60, blue), (2, 0.27, 0.22, orange), (2, 0.56, 0.26, blue), (3, 0.11, 0.27, red)]
	let first: CGFloat = small ? 0.13 : 0.12, pitch: CGFloat = small ? 0.275 : 0.21, h: CGFloat = small ? 0.19 : 0.13
	for (row, x, w, color) in runs {
		let r = CGRect(x: x, y: first + row*pitch, width: w, height: h)
		g.saveGState()
		g.addPath(top(r, h/2)); g.clip()
		g.setFillColor(c(color.1)); g.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
		g.addPath(top(r, h/2, down: small ? 0 : 11)); g.setFillColor(c(color.0)); g.fillPath()
		g.restoreGState()
	}
	return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
}

for pt in [16, 32, 128, 256, 512] {
	for scale in [1, 2] {
		let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
		try! draw(pt*scale).write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/" + name))
	}
}

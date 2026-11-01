// Renders the 1024 px app icons. Both share the brand: blue gradient, dark cursor, connection waves.
// Host = Mac display on a stand, client = iPad showing the remote Mac.
// Usage: swift scripts/make-icon.swift <output.png> host|client
//   host is drawn as a macOS tile (transparent margin, rounded, shadow); client is full bleed without alpha (App Store).
import AppKit

let args = CommandLine.arguments
let out = args[1]
let host = args.count > 2 && args[2] == "host"
let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: (host ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let white = rgb(1, 1, 1)
let ink = rgb(0.05, 0.10, 0.28)

// macOS icons sit on a transparent canvas with ~10 % margin and rounded corners; iOS is full bleed.
let tile = host ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: size, height: size)
let s = tile.width / 1024
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: tile.minX + x * s, y: tile.minY + y * s) }
func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(origin: p(x, y), size: CGSize(width: w * s, height: h * s))
}
func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius * s, cornerHeight: radius * s, transform: nil)
}
func fill(_ path: CGPath, _ color: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(color)
    ctx.fillPath()
}
func fillGradient(_ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    let box = path.boundingBox
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    ctx.restoreGState()
}

// Background tile
let tilePath = host ? CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil) : CGPath(rect: tile, transform: nil)
if host {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
    fill(tilePath, rgb(0.08, 0.30, 0.80))
    ctx.restoreGState()
}
fillGradient(tilePath, rgb(0.13, 0.62, 1.00), rgb(0.16, 0.18, 0.66))
// Soft highlight in the upper left
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let glow = CGGradient(colorsSpace: cs, colors: [rgb(1, 1, 1, 0.22), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: p(250, 860), startRadius: 0, endCenter: p(250, 860), endRadius: 700 * s, options: [])
ctx.restoreGState()

// Device
let screenTop = rgb(0.90, 0.95, 1.00)
let screenBottom = rgb(0.70, 0.83, 1.00)
func shadowed(_ draw: () -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 40 * s, color: rgb(0.02, 0.05, 0.25, 0.45))
    draw()
    ctx.restoreGState()
}
let cursorTip: CGPoint
if host {
    // Mac display on a stand
    shadowed {
        fill(rounded(r(410, 200, 100, 90), 0), white)
        fill(rounded(r(300, 172, 320, 44), 22), white)
        fill(rounded(r(130, 270, 660, 420), 46), white)
    }
    fillGradient(rounded(r(162, 302, 596, 356), 20), screenTop, screenBottom)
    cursorTip = p(420, 596)
} else {
    // iPad in landscape with an even bezel, showing the remote Mac's display
    shadowed { fill(rounded(r(110, 230, 690, 480), 68), white) }
    fillGradient(rounded(r(142, 262, 626, 416), 36), screenTop, screenBottom)
    // Miniature Mac on the iPad screen
    let mini = rgb(0.43, 0.60, 0.92)
    fill(rounded(r(375, 318, 140, 22), 11), mini)
    fill(rounded(r(430, 336, 30, 36), 0), mini)
    fill(rounded(r(275, 370, 340, 230), 22), mini)
    fill(rounded(r(291, 386, 308, 198), 12), rgb(0.82, 0.89, 1.00))
    cursorTip = p(512, 548)
}

// Connection waves in the upper right corner of the device
ctx.setLineCap(.round)
ctx.setLineWidth(38 * s)
ctx.setStrokeColor(white)
let waveCenter = host ? p(790, 690) : p(800, 710)
for radius: CGFloat in [92, 166] {
    ctx.addArc(center: waveCenter, radius: radius * s, startAngle: .pi * 0.06, endAngle: .pi * 0.44, clockwise: false)
    ctx.strokePath()
}

// Cursor arrow (tip at upper left), dark with white outline
let k: CGFloat = host ? 0.95 : 0.80
let pts: [CGPoint] = [(0, 0), (0, -300), (70, -235), (125, -350), (180, -325), (125, -212), (215, -212)]
    .map { CGPoint(x: cursorTip.x + $0.0 * s * k, y: cursorTip.y + $0.1 * s * k) }
let arrow = CGMutablePath()
arrow.addLines(between: pts)
arrow.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8 * s), blur: 18 * s, color: rgb(0, 0, 0, 0.35))
ctx.addPath(arrow)
ctx.setLineJoin(.round)
ctx.setLineWidth(38 * s * k)
ctx.setStrokeColor(white)
ctx.strokePath()
ctx.restoreGState()
fill(arrow, ink)

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

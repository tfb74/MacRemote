// Renders the 1024 px app icon: screen with a cursor on a blue gradient.
// Usage: swift scripts/make-icon.swift <output.png> [--mac]  (--mac: rounded tile with margin)
import AppKit

let args = CommandLine.arguments
let out = args[1]
let mac = args.contains("--mac")
let size: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// macOS icons sit on a transparent canvas with ~10 % margin and rounded corners; iOS is full bleed.
let tile = mac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: size, height: size)
if mac {
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil))
    ctx.clip()
}
let gradient = CGGradient(colorsSpace: cs, colors: [
    CGColor(srgbRed: 0.10, green: 0.45, blue: 0.98, alpha: 1),
    CGColor(srgbRed: 0.03, green: 0.20, blue: 0.62, alpha: 1),
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

func scaled(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: tile.minX + x / 1024 * tile.width, y: tile.minY + y / 1024 * tile.height)
}
let s = tile.width / 1024

// Screen
let screen = CGRect(origin: scaled(182, 330), size: CGSize(width: 660 * s, height: 430 * s))
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 44 * s, cornerHeight: 44 * s, transform: nil))
ctx.fillPath()
let inner = screen.insetBy(dx: 30 * s, dy: 30 * s)
ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.91, blue: 1, alpha: 1))
ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 20 * s, cornerHeight: 20 * s, transform: nil))
ctx.fillPath()
// Stand
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
ctx.fill(CGRect(origin: scaled(462, 250), size: CGSize(width: 100 * s, height: 80 * s)))
ctx.addPath(CGPath(roundedRect: CGRect(origin: scaled(352, 222), size: CGSize(width: 320 * s, height: 40 * s)),
                   cornerWidth: 20 * s, cornerHeight: 20 * s, transform: nil))
ctx.fillPath()

// Cursor arrow (tip at upper left), dark with white outline
let tip = scaled(470, 640)
let pts: [CGPoint] = [(0, 0), (0, -300), (70, -235), (125, -350), (180, -325), (125, -212), (215, -212)]
    .map { CGPoint(x: tip.x + $0.0 * s, y: tip.y + $0.1 * s) }
let arrow = CGMutablePath()
arrow.addLines(between: pts)
arrow.closeSubpath()
ctx.addPath(arrow)
ctx.setLineJoin(.round)
ctx.setLineWidth(36 * s)
ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
ctx.strokePath()
ctx.addPath(arrow)
ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.12, blue: 0.30, alpha: 1))
ctx.fillPath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

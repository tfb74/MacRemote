// Renders the DMG window background (640 x 400 pt): arrow from the app to Applications, install hint.
// Icon centers must match the Finder layout in scripts/make-dmg.sh (170 / 470, 190 from the top).
// Usage: swift scripts/make-dmg-background.swift <output.png> <scale>
import AppKit

let args = CommandLine.arguments
let out = args[1]
let scale = CGFloat(Double(args[2]) ?? 1)
let width: CGFloat = 640, height: CGFloat = 400
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.scaleBy(x: scale, y: scale)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

// Light background with a faint blue tint toward the bottom
let gradient = CGGradient(colorsSpace: cs, colors: [rgb(0.98, 0.99, 1.00), rgb(0.89, 0.93, 0.99)] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])

// Arrow between the two icons (Finder y = 190 from the top)
let y = height - 190
let blue = rgb(0.13, 0.42, 0.92)
ctx.setStrokeColor(blue)
ctx.setFillColor(blue)
ctx.setLineCap(.round)
ctx.setLineWidth(7)
ctx.setLineDash(phase: 0, lengths: [1, 16])
ctx.move(to: CGPoint(x: 262, y: y))
ctx.addLine(to: CGPoint(x: 360, y: y))
ctx.strokePath()
ctx.setLineDash(phase: 0, lengths: [])
let head = CGMutablePath()
head.addLines(between: [CGPoint(x: 362, y: y + 16), CGPoint(x: 384, y: y), CGPoint(x: 362, y: y - 16)])
head.closeSubpath()
ctx.addPath(head)
ctx.setLineJoin(.round)
ctx.setLineWidth(5)
ctx.drawPath(using: .fillStroke)

// Texts
func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, top: CGFloat) {
    let attributed = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color,
    ])
    let line = CTLineCreateWithAttributedString(attributed)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    ctx.textPosition = CGPoint(x: (width - bounds.width) / 2, y: height - top - size)
    CTLineDraw(line, ctx)
}
draw("MacRemote Host", size: 22, weight: .semibold, color: NSColor(srgbRed: 0.07, green: 0.12, blue: 0.28, alpha: 1), top: 34)
draw("Drag the app onto Applications to install it.", size: 13, weight: .regular,
     color: NSColor(srgbRed: 0.30, green: 0.36, blue: 0.48, alpha: 1), top: 318)

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
rep.size = NSSize(width: width, height: height)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

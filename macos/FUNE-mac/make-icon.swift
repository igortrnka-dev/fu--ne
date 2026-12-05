// Draws the FU—NE app icon (1024 px PNG) on Apple's macOS icon grid: an 824 px rounded square
// with a soft shadow, the brand's near-black #161719, a faint green glow and "fu—ne" in #26B265.
import AppKit

let size: CGFloat = 1024
let green = NSColor(srgbRed: 0x26 / 255, green: 0xB2 / 255, blue: 0x65 / 255, alpha: 1)
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: rect, xRadius: 186, yRadius: 186)

// Shadow under the tile, as macOS icons have.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: NSColor.black.withAlphaComponent(0.45).cgColor)
NSColor(srgbRed: 0x16 / 255, green: 0x17 / 255, blue: 0x19 / 255, alpha: 1).setFill()
shape.fill()
ctx.restoreGState()

// The tile: a gentle top-to-bottom gradient.
NSGradient(colors: [NSColor(srgbRed: 0.137, green: 0.145, blue: 0.157, alpha: 1), NSColor(srgbRed: 0.075, green: 0.08, blue: 0.088, alpha: 1)])!.draw(in: shape, angle: -90)

// A faint green glow behind the word.
ctx.saveGState()
shape.addClip()
let glow = NSGradient(colors: [green.withAlphaComponent(0.28), green.withAlphaComponent(0)])!
glow.draw(fromCenter: NSPoint(x: 512, y: 470), radius: 0, toCenter: NSPoint(x: 512, y: 470), radius: 430, options: [])
// Light on the top edge.
NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
    .draw(in: NSRect(x: 100, y: 700, width: 824, height: 224), angle: -90)
ctx.restoreGState()

// Hairline edge.
NSColor.white.withAlphaComponent(0.08).setStroke()
let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: 185, yRadius: 185)
edge.lineWidth = 3
edge.stroke()

// The word mark.
let font = NSFont.systemFont(ofSize: 196, weight: .semibold)
let text = NSAttributedString(string: "fu—ne", attributes: [.font: font, .foregroundColor: green, .kern: -7])
let t = text.size()
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 28, color: green.withAlphaComponent(0.55).cgColor)
text.draw(at: NSPoint(x: (size - t.width) / 2, y: (size - t.height) / 2 - 6))
ctx.restoreGState()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

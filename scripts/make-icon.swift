// Draws the YTDeck app icon with Core Graphics and writes Resources/AppIcon.icns.
// Run: swift scripts/make-icon.swift   (from the project folder)
//
// Design: a stack of three video cards on a deep indigo squircle; the front card carries
// a rounded play glyph in a warm amber-to-coral gradient and a thin progress bar.
import AppKit
import CoreGraphics
import Foundation

let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func draw(_ ctx: CGContext) {
    // Core Graphics origin is bottom-left.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the squircle.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: color(0x000000, 0.35))
    ctx.addPath(bodyPath); ctx.setFillColor(color(0x1E1B4B)); ctx.fillPath()
    ctx.restoreGState()

    // Background gradient + a gentle top glow.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    linear(ctx, [color(0x4F46E5), color(0x1E1B4B)], from: CGPoint(x: 300, y: 924), to: CGPoint(x: 724, y: 100))
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0x8B5CF6, 0.55), color(0x8B5CF6, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 330, y: 860), endRadius: 560, options: [])
    ctx.restoreGState()

    // Card geometry: 16:9-ish rounded rectangles stacked and fanned.
    let cw: CGFloat = 560, ch: CGFloat = 350
    func card(center: CGPoint, angle: CGFloat, fill: [CGColor], shadow: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle * .pi / 180)
        let r = CGRect(x: -cw / 2, y: -ch / 2, width: cw, height: ch)
        let p = CGPath(roundedRect: r, cornerWidth: 58, cornerHeight: 58, transform: nil)
        if shadow > 0 { ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: color(0x0B0A2A, shadow)) }
        ctx.addPath(p); ctx.setFillColor(fill[0]); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        if fill.count > 1 {
            ctx.addPath(p); ctx.clip()
            linear(ctx, fill, from: CGPoint(x: 0, y: ch / 2), to: CGPoint(x: 0, y: -ch / 2))
        }
        ctx.restoreGState()
    }
    card(center: CGPoint(x: 492, y: 590), angle: 9, fill: [color(0xFFFFFF, 0.22)], shadow: 0.25)
    card(center: CGPoint(x: 502, y: 522), angle: 4, fill: [color(0xFFFFFF, 0.42)], shadow: 0.3)
    card(center: CGPoint(x: 512, y: 420), angle: -2, fill: [color(0xFFFFFF), color(0xFFFFFF), color(0xE6E4FF)], shadow: 0.45)

    // Front card content: rounded play glyph and a progress bar.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 420)
    ctx.rotate(by: -2 * .pi / 180)

    let tri = CGMutablePath()
    let tw: CGFloat = 150, th: CGFloat = 170, tx: CGFloat = 12, ty: CGFloat = 22
    tri.move(to: CGPoint(x: tx - tw / 2, y: ty + th / 2))
    tri.addLine(to: CGPoint(x: tx + tw / 2, y: ty))
    tri.addLine(to: CGPoint(x: tx - tw / 2, y: ty - th / 2))
    tri.closeSubpath()
    let rounded = tri.copy(strokingWithWidth: 44, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.addPath(tri); ctx.addPath(rounded)
    ctx.clip(using: .winding)
    linear(ctx, [color(0xFFB547), color(0xFF5A6E)], from: CGPoint(x: -80, y: 130), to: CGPoint(x: 110, y: -90))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.translateBy(x: 512, y: 420)
    ctx.rotate(by: -2 * .pi / 180)
    let track = CGRect(x: -cw / 2 + 52, y: -ch / 2 + 44, width: cw - 104, height: 16)
    ctx.addPath(CGPath(roundedRect: track, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.setFillColor(color(0x1E1B4B, 0.12)); ctx.fillPath()
    let done = CGRect(x: track.minX, y: track.minY, width: track.width * 0.62, height: track.height)
    ctx.addPath(CGPath(roundedRect: done, cornerWidth: 8, cornerHeight: 8, transform: nil)); ctx.clip()
    linear(ctx, [color(0xFFB547), color(0xFF5A6E)], from: CGPoint(x: done.minX, y: 0), to: CGPoint(x: done.maxX, y: 0))
    ctx.restoreGState()
}

func render(size: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / S, y: CGFloat(size) / S)
    draw(ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(size: 1024).write(to: root.appendingPathComponent("Resources/AppIcon-1024.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")

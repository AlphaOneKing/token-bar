// Draws Token bar's app icon and writes Resources/AppIcon.icns.
//
//   swiftc -O Scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon [--options <png>]
//
// The designs are original and minimal: one idea each on a macOS-grid
// squircle. `shipped` goes into the .icns; `--options <png>` renders all
// candidates side by side on light and dark strips.
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let workingRoot = FileManager.default.fileExists(atPath: "Resources") ? URL(fileURLWithPath: ".") : root

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// macOS app icons keep the artwork inside an 824/1024 squircle.
func bodyRect(_ size: CGFloat) -> CGRect {
    let inset = size * 100 / 1024
    return CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
}

func squircle(_ rect: CGRect) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: rect.width * 185 / 824, cornerHeight: rect.width * 185 / 824, transform: nil)
}

func gradient(_ colors: [UInt32]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { rgb($0) } as CFArray, locations: nil)!
}

/// The squircle with the standard soft shadow, a vertical gradient and a
/// very faint light at the top. Returns the body rect.
@discardableResult
func body(_ ctx: CGContext, _ size: CGFloat, top: UInt32, bottom: UInt32) -> CGRect {
    let rect = bodyRect(size)
    let path = squircle(rect)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.01), blur: size * 0.025, color: rgb(0x000000, 0.28))
    ctx.addPath(path)
    ctx.setFillColor(rgb(bottom))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient([top, bottom]), start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    let light = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0xffffff, 0.10), rgb(0xffffff, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(light, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.1), options: [])
    ctx.restoreGState()
    return rect
}

/// Fills `path` with a gradient running from `from` to `to`.
func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [UInt32], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// MARK: Designs

/// 1 Gauge: one thick 270° arc, open at the bottom, blue to cyan.
func gauge(_ ctx: CGContext, _ size: CGFloat) {
    let rect = body(ctx, size, top: 0x15233F, bottom: 0x0A1222)
    let c = CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.01)
    let radius = rect.width * 0.27
    let arc = CGMutablePath()
    arc.addArc(center: c, radius: radius, startAngle: -.pi / 4, endAngle: .pi * 5 / 4, clockwise: false)
    let stroke = arc.copy(strokingWithWidth: rect.width * 0.11, lineCap: .round, lineJoin: .round, miterLimit: 1)
    fill(ctx, stroke, [0x2F6BFF, 0x35D2F5], from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
}

/// 2 Bars: three white bars of rising height on soft blue.
func bars(_ ctx: CGContext, _ size: CGFloat) {
    let rect = body(ctx, size, top: 0x4C9BFF, bottom: 0x2563EB)
    let w = rect.width * 0.13, gap = rect.width * 0.075
    let heights: [CGFloat] = [0.26, 0.40, 0.54]
    let total = 3 * w + 2 * gap
    let base = rect.minY + rect.height * 0.23
    for (i, h) in heights.enumerated() {
        let r = CGRect(x: rect.midX - total / 2 + CGFloat(i) * (w + gap), y: base, width: w, height: rect.height * h)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
        ctx.setFillColor(rgb(0xFFFFFF, 0.97))
        ctx.fillPath()
    }
}

/// 3 Dots: a 2×2 slice of the heatmap in four shades of one blue, on white.
func dots(_ ctx: CGContext, _ size: CGFloat) {
    let rect = body(ctx, size, top: 0xFFFFFF, bottom: 0xEEF1F6)
    let cell = rect.width * 0.24, gap = rect.width * 0.05
    let shades: [[UInt32]] = [[0x9CC3FF, 0x2F6BFF], [0x5C92FF, 0xC9DDFF]]
    let side = 2 * cell + gap
    for (row, line) in shades.enumerated() {
        for (col, shade) in line.enumerated() {
            let r = CGRect(x: rect.midX - side / 2 + CGFloat(col) * (cell + gap), y: rect.midY + side / 2 - CGFloat(row + 1) * cell - CGFloat(row) * gap,
                           width: cell, height: cell)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: cell * 0.26, cornerHeight: cell * 0.26, transform: nil))
            ctx.setFillColor(rgb(shade))
            ctx.fillPath()
        }
    }
}

/// 4 Token: one solid coin with a thin inner highlight.
func token(_ ctx: CGContext, _ size: CGFloat) {
    let rect = body(ctx, size, top: 0x15233F, bottom: 0x0A1222)
    let d = rect.width * 0.5
    let coin = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
    fill(ctx, CGPath(ellipseIn: coin, transform: nil), [0x5AA8FF, 0x2457E8], from: CGPoint(x: coin.midX, y: coin.maxY), to: CGPoint(x: coin.midX, y: coin.minY))
    ctx.addEllipse(in: coin.insetBy(dx: d * 0.09, dy: d * 0.09))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.35))
    ctx.setLineWidth(max(1, d * 0.02))
    ctx.strokePath()
}

// MARK: Light designs (v3)
// A bright style: a white, slightly cool squircle and one bold mark in a
// lively indigo -> blue -> cyan gradient with a soft coloured shadow.

let vivid: [UInt32] = [0x5B4BF5, 0x2F6BFF, 0x1FC7F0]

func lightBody(_ ctx: CGContext, _ size: CGFloat) -> CGRect {
    body(ctx, size, top: 0xFFFFFF, bottom: 0xEEF2F8)
}

/// Draws `path` filled with the vivid gradient over a soft blue shadow.
func vividMark(_ ctx: CGContext, _ path: CGPath, _ rect: CGRect, size: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.018), blur: size * 0.045, color: rgb(0x2F6BFF, 0.35))
    ctx.addPath(path)
    ctx.setFillColor(rgb(0x2F6BFF))
    ctx.fillPath()
    ctx.restoreGState()
    let box = path.boundingBox
    fill(ctx, path, vivid, from: CGPoint(x: box.minX, y: box.maxY), to: CGPoint(x: box.maxX, y: box.minY))
}

/// v3-1 Arc: one bold 270-degree gauge arc.
func lightGauge(_ ctx: CGContext, _ size: CGFloat) {
    let rect = lightBody(ctx, size)
    let arc = CGMutablePath()
    arc.addArc(center: CGPoint(x: rect.midX, y: rect.midY - rect.height * 0.01), radius: rect.width * 0.27,
               startAngle: -.pi / 4, endAngle: .pi * 5 / 4, clockwise: false)
    vividMark(ctx, arc.copy(strokingWithWidth: rect.width * 0.13, lineCap: .round, lineJoin: .round, miterLimit: 1), rect, size: size)
}

/// v3-2 Bars: three bold rising bars as one mark.
func lightBars(_ ctx: CGContext, _ size: CGFloat) {
    let rect = lightBody(ctx, size)
    let w = rect.width * 0.14, gap = rect.width * 0.07
    let total = 3 * w + 2 * gap
    let base = rect.minY + rect.height * 0.22
    let path = CGMutablePath()
    for (i, h) in [0.24, 0.39, 0.56].enumerated() {
        let r = CGRect(x: rect.midX - total / 2 + CGFloat(i) * (w + gap), y: base, width: w, height: rect.height * h)
        path.addRoundedRect(in: r, cornerWidth: w / 2, cornerHeight: w / 2)
    }
    vividMark(ctx, path, rect, size: size)
}

/// v3-3 Token: a bold coin with a white crescent highlight.
func lightToken(_ ctx: CGContext, _ size: CGFloat) {
    let rect = lightBody(ctx, size)
    let d = rect.width * 0.54
    let coin = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
    vividMark(ctx, CGPath(ellipseIn: coin, transform: nil), rect, size: size)
    let ring = CGMutablePath()
    ring.addArc(center: CGPoint(x: coin.midX, y: coin.midY), radius: d * 0.32, startAngle: .pi * 0.55, endAngle: .pi * 1.05, clockwise: false)
    ctx.addPath(ring.copy(strokingWithWidth: d * 0.07, lineCap: .round, lineJoin: .round, miterLimit: 1))
    ctx.setFillColor(rgb(0xFFFFFF, 0.85))
    ctx.fillPath()
}

/// v3-4 Tiles: a 2x2 heatmap slice, each tile a different step of the gradient.
func lightTiles(_ ctx: CGContext, _ size: CGFloat) {
    let rect = lightBody(ctx, size)
    let cell = rect.width * 0.25, gap = rect.width * 0.05
    let side = 2 * cell + gap
    let colors: [[UInt32]] = [[0x1FC7F0, 0x2F6BFF], [0x7FB2FF, 0x5B4BF5]]
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.015), blur: size * 0.04, color: rgb(0x2F6BFF, 0.3))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    for (row, line) in colors.enumerated() {
        for (col, color) in line.enumerated() {
            let r = CGRect(x: rect.midX - side / 2 + CGFloat(col) * (cell + gap),
                           y: rect.midY + side / 2 - CGFloat(row + 1) * cell - CGFloat(row) * gap, width: cell, height: cell)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: cell * 0.28, cornerHeight: cell * 0.28, transform: nil))
            ctx.setFillColor(rgb(color))
            ctx.fillPath()
        }
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

/// Earlier dark candidates (v2), kept for reference.
let darkCandidates: [(String, (CGContext, CGFloat) -> Void)] = [("Gauge", gauge), ("Bars", bars), ("Dots", dots), ("Token", token)]
let candidates: [(String, (CGContext, CGFloat) -> Void)] = [("1 Arc", lightGauge), ("2 Bars", lightBars), ("3 Token", lightToken), ("4 Tiles", lightTiles)]
/// The design written to AppIcon.icns.
let shipped = lightGauge

// MARK: Output

func render(_ size: Int, _ draw: (CGContext, CGFloat) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    draw(ctx, CGFloat(size))
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, _ url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(base, shipped), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(base * 2, shipped), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let icns = workingRoot.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try! task.run()
task.waitUntilExit()
try? fm.removeItem(at: iconset)
print("wrote \(icns.path) (status \(task.terminationStatus))")

if let i = CommandLine.arguments.firstIndex(of: "--options"), i + 1 < CommandLine.arguments.count {
    let out = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    let tile = 256, pad = 36, labelH = 44, stripH = 120
    let column = tile + 2 * pad
    let width = column * candidates.count, height = pad + labelH + tile + pad + 2 * stripH
    let sheet = NSImage(size: NSSize(width: width, height: height))
    sheet.lockFocus()
    NSColor(white: 0.97, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    // Two Dock-like strips at the bottom: light and dark.
    NSColor(white: 0.88, alpha: 1).setFill()
    NSRect(x: 0, y: stripH, width: width, height: stripH).fill()
    NSColor(white: 0.13, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: stripH).fill()
    for (k, entry) in candidates.enumerated() {
        let x = k * column + pad
        let label = NSAttributedString(string: entry.0, attributes: [.font: NSFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: NSColor.black])
        label.draw(at: NSPoint(x: x, y: height - pad - 30))
        NSImage(cgImage: render(1024, entry.1), size: NSSize(width: tile, height: tile))
            .draw(in: NSRect(x: x, y: 2 * stripH + pad / 2, width: tile, height: tile))
        for strip in 0..<2 {
            var sx = x
            for s in [64, 32, 16] {
                let img = NSImage(cgImage: render(s * 2, entry.1), size: NSSize(width: s, height: s))
                img.draw(in: NSRect(x: sx, y: strip * stripH + (stripH - s) / 2, width: s, height: s))
                sx += s + 28
            }
        }
    }
    sheet.unlockFocus()
    let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: out)
    print("wrote \(out.path)")
}

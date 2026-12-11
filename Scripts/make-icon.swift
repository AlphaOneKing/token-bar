// Draws Token bar's app icon and writes Resources/AppIcon.icns.
//
//   swiftc -O Scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon [--options <png>]
//
// The design is original: a deep-blue to cyan glass squircle with a small
// token heatmap (graded blue cells) inside a thin white quota ring.
// `--options <png>` also renders the three candidate designs side by side.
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
    CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
}

func glassBody(_ ctx: CGContext, _ size: CGFloat, top: UInt32, bottom: UInt32) {
    let rect = bodyRect(size)
    let path = squircle(rect)
    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03, color: rgb(0x000000, 0.35))
    ctx.addPath(path)
    ctx.setFillColor(rgb(bottom))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    // Soft top highlight, like light on glass.
    let shine = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [rgb(0xffffff, 0.38), rgb(0xffffff, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(shine, startCenter: CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.1), startRadius: 0,
                           endCenter: CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.1), endRadius: rect.height * 0.75, options: [])
    ctx.restoreGState()

    // Hairline rim.
    ctx.saveGState()
    ctx.addPath(squircle(rect.insetBy(dx: size * 0.004, dy: size * 0.004)))
    ctx.setStrokeColor(rgb(0xffffff, 0.35))
    ctx.setLineWidth(max(1, size * 0.006))
    ctx.strokePath()
    ctx.restoreGState()
}

/// Heatmap cell colours, dim to bright.
let cellColors: [UInt32] = [0x2A4F9E, 0x3D7BE0, 0x63A8FF, 0xA9D4FF, 0xFFFFFF]

func heatmap(_ ctx: CGContext, center: CGPoint, side: CGFloat, levels: [[Int]]) {
    let n = CGFloat(levels.count)
    let gap = side * 0.07
    let cell = (side - gap * (n - 1)) / n
    let origin = CGPoint(x: center.x - side / 2, y: center.y - side / 2)
    for (row, line) in levels.enumerated() {
        for (col, level) in line.enumerated() {
            let r = CGRect(x: origin.x + CGFloat(col) * (cell + gap), y: origin.y + CGFloat(levels.count - 1 - row) * (cell + gap),
                           width: cell, height: cell)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: cell * 0.28, cornerHeight: cell * 0.28, transform: nil))
            ctx.setFillColor(rgb(cellColors[level], level == 0 ? 0.55 : 1))
            ctx.fillPath()
        }
    }
}

// MARK: Designs

/// A: glass squircle, 4×4 heatmap, thin quota ring.
func designA(_ ctx: CGContext, _ size: CGFloat) {
    glassBody(ctx, size, top: 0x1FC8F0, bottom: 0x0B2A7A)
    let rect = bodyRect(size)
    let c = CGPoint(x: rect.midX, y: rect.midY)
    // Quota ring: a faint full track and a bright 75% arc.
    let radius = rect.width * 0.36
    ctx.setLineCap(.round)
    ctx.setLineWidth(rect.width * 0.045)
    ctx.setStrokeColor(rgb(0xffffff, 0.22))
    ctx.addArc(center: c, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.setStrokeColor(rgb(0xffffff, 0.95))
    ctx.addArc(center: c, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - .pi * 1.5, clockwise: true)
    ctx.strokePath()
    heatmap(ctx, center: c, side: rect.width * 0.4, levels: [
        [1, 2, 0, 3],
        [2, 4, 3, 1],
        [0, 3, 4, 2],
        [3, 1, 2, 4],
    ])
}

/// B: a stack of token coins with a small gauge.
func designB(_ ctx: CGContext, _ size: CGFloat) {
    glassBody(ctx, size, top: 0x5B7CFF, bottom: 0x1A1F6B)
    let rect = bodyRect(size)
    let w = rect.width * 0.46, h = rect.width * 0.12
    for i in 0..<4 {
        let y = rect.minY + rect.height * 0.2 + CGFloat(i) * h * 0.85
        let coin = CGRect(x: rect.midX - w / 2 - rect.width * 0.08, y: y, width: w, height: h)
        ctx.addEllipse(in: coin)
        ctx.setFillColor(rgb(i == 3 ? 0xFFFFFF : 0xA9D4FF, i == 3 ? 1 : 0.85))
        ctx.fillPath()
        ctx.addEllipse(in: coin.insetBy(dx: w * 0.18, dy: h * 0.22))
        ctx.setStrokeColor(rgb(0x3D7BE0, 0.8))
        ctx.setLineWidth(rect.width * 0.012)
        ctx.strokePath()
    }
    let c = CGPoint(x: rect.midX + rect.width * 0.2, y: rect.maxY - rect.height * 0.3)
    ctx.setLineCap(.round)
    ctx.setLineWidth(rect.width * 0.05)
    ctx.setStrokeColor(rgb(0xffffff, 0.25))
    ctx.addArc(center: c, radius: rect.width * 0.16, startAngle: .pi, endAngle: 0, clockwise: true)
    ctx.strokePath()
    ctx.setStrokeColor(rgb(0xffffff))
    ctx.addArc(center: c, radius: rect.width * 0.16, startAngle: .pi, endAngle: .pi * 0.35, clockwise: true)
    ctx.strokePath()
}

/// C: a minimal glass "T" over heatmap dots.
func designC(_ ctx: CGContext, _ size: CGFloat) {
    glassBody(ctx, size, top: 0x8FE3FF, bottom: 0x2B6FD6)
    let rect = bodyRect(size)
    let n = 6
    let step = rect.width * 0.12
    let start = CGPoint(x: rect.midX - step * CGFloat(n - 1) / 2, y: rect.midY - step * CGFloat(n - 1) / 2)
    for i in 0..<n { for j in 0..<n {
        let level = (i * 3 + j * 5) % 5
        let d = rect.width * 0.045
        ctx.addEllipse(in: CGRect(x: start.x + CGFloat(i) * step - d / 2, y: start.y + CGFloat(j) * step - d / 2, width: d, height: d))
        ctx.setFillColor(rgb(cellColors[level], 0.5))
        ctx.fillPath()
    } }
    ctx.setFillColor(rgb(0xffffff, 0.95))
    let bar = rect.width * 0.12
    ctx.addPath(CGPath(roundedRect: CGRect(x: rect.midX - rect.width * 0.28, y: rect.maxY - rect.height * 0.3, width: rect.width * 0.56, height: bar),
                       cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    ctx.addPath(CGPath(roundedRect: CGRect(x: rect.midX - bar / 2, y: rect.minY + rect.height * 0.18, width: bar, height: rect.height * 0.56),
                       cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    ctx.fillPath()
}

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
    writePNG(render(base, designA), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(base * 2, designA), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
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
    let tile = 360, small = 32, pad = 30, labelH = 50
    let width = pad + 3 * (tile + pad), height = pad + tile + 20 + small * 2 + labelH + pad
    let sheet = NSImage(size: NSSize(width: width, height: height))
    sheet.lockFocus()
    NSColor(white: 0.93, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    for (k, entry) in [("A（采用）", designA), ("B", designB), ("C", designC)].enumerated() {
        let x = pad + k * (tile + pad)
        let big = NSImage(cgImage: render(1024, entry.1), size: NSSize(width: tile, height: tile))
        big.draw(in: NSRect(x: x, y: height - pad - tile, width: tile, height: tile))
        // Small sizes, as in Finder lists and the Dock at its smallest.
        for (m, s) in [16, 32, 64].enumerated() {
            let img = NSImage(cgImage: render(s * 2, entry.1), size: NSSize(width: s, height: s))
            img.draw(in: NSRect(x: x + m * 80, y: pad + labelH, width: s, height: s))
        }
        let label = NSAttributedString(string: entry.0, attributes: [.font: NSFont.boldSystemFont(ofSize: 26), .foregroundColor: NSColor.black])
        label.draw(at: NSPoint(x: x + 230, y: pad + labelH + 10))
    }
    sheet.unlockFocus()
    let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: out)
    print("wrote \(out.path)")
}

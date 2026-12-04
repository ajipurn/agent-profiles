#!/usr/bin/env swift
// Draws the Agent Profiles app icon and writes Resources/AppIcon.icns plus a
// preview at docs/icon.png. Usage: swift scripts/make-icon.swift [repo root]
//
// The mark is a profile picture whose shoulders are a meter: a head over a
// half-ring gauge, two-thirds filled with Claude's orange. It reads as an
// account and as what that account has left. The menu bar icon
// (UsageIcon.swift) is drawn separately and keeps its two live meters.
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)

let canvas: CGFloat = 1024
// macOS icon grid: an 824 pt body centered on the 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)

let orange = NSColor(srgbRed: 0.95, green: 0.55, blue: 0.38, alpha: 1)
let orangeDeep = NSColor(srgbRed: 0.80, green: 0.35, blue: 0.23, alpha: 1)
let cream = NSColor(srgbRed: 0.95, green: 0.92, blue: 0.86, alpha: 1)
let creamDeep = NSColor(srgbRed: 0.82, green: 0.78, blue: 0.71, alpha: 1)
let ink = NSColor(srgbRed: 0.14, green: 0.15, blue: 0.20, alpha: 1)
let inkDeep = NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1)

/// Superellipse close to Apple's continuous-corner icon body.
func squircle(_ rect: CGRect, exponent n: CGFloat = 5.2) -> NSBezierPath {
    let path = NSBezierPath()
    let a = rect.width / 2, b = rect.height / 2
    for step in 0...1440 {
        let t = CGFloat(step) / 1440 * 2 * .pi
        let c = cos(t), s = sin(t)
        let point = NSPoint(x: rect.midX + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n),
                            y: rect.midY + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n))
        step == 0 ? path.move(to: point) : path.line(to: point)
    }
    path.close()
    return path
}

func withShadow(_ color: NSColor, blur: CGFloat, offset: NSSize = .zero, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = offset
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func drawBackground() {
    let shape = squircle(body)
    withShadow(NSColor.black.withAlphaComponent(0.32), blur: 30, offset: NSSize(width: 0, height: -12)) {
        ink.setFill()
        shape.fill()
    }
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(starting: ink, ending: inkDeep)!.draw(in: body, angle: -90)
    // Faint orange light behind the gauge.
    NSGradient(colors: [orange.withAlphaComponent(0.20), orange.withAlphaComponent(0)])!
        .draw(fromCenter: NSPoint(x: 420, y: 380), radius: 0, toCenter: NSPoint(x: 420, y: 380), radius: 480, options: [])
    // Top sheen.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.09), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    // Hairline edge catches the light on dark menus and docks.
    let edge = squircle(body.insetBy(dx: 1.5, dy: 1.5))
    edge.lineWidth = 3
    NSColor.white.withAlphaComponent(0.09).setStroke()
    edge.stroke()
}

/// Placement on the 1024 canvas, from the approved sketch: the head sits
/// above a half-ring whose round ends rest where shoulders would.
let headCenter = NSPoint(x: 512, y: 684)
let headRadius: CGFloat = 86
let gaugeCenter = NSPoint(x: 512, y: 297)
let gaugeRadius: CGFloat = 206
let gaugeWidth: CGFloat = 103
let gaugeShare: CGFloat = 0.65

/// The upper half-ring from its left end, `share` of the way round, as a
/// filled outline so it can be clipped to and lit like the rest.
func band(share: CGFloat, width: CGFloat) -> CGPath {
    let arc = CGMutablePath()
    arc.addArc(center: gaugeCenter, radius: gaugeRadius,
               startAngle: .pi, endAngle: .pi * (1 - share), clockwise: true)
    return arc.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func fill(_ path: CGPath, _ color: NSColor) {
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.addPath(path)
    ctx.setFillColor(color.cgColor)
    ctx.fillPath()
}

func clipped(to path: CGPath, _ draw: () -> Void) {
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    draw()
    ctx.restoreGState()
}

func drawGauge() {
    let bounds = CGRect(x: gaugeCenter.x - gaugeRadius - gaugeWidth, y: gaugeCenter.y - gaugeWidth,
                        width: 2 * (gaugeRadius + gaugeWidth), height: gaugeRadius + 2 * gaugeWidth)
    // Recessed track, darker than the body, with a faint lit rim.
    fill(band(share: 1, width: gaugeWidth + 6), NSColor.white.withAlphaComponent(0.09))
    fill(band(share: 1, width: gaugeWidth), inkDeep.withAlphaComponent(0.95))

    // The fill: a slimmer band inside the track, so it reads as liquid in a tube.
    let level = band(share: gaugeShare, width: gaugeWidth * 0.8)
    withShadow(orange.withAlphaComponent(0.6), blur: 56) { fill(level, orange) }
    clipped(to: level) {
        NSGradient(starting: orangeDeep, ending: orange)!.draw(in: bounds, angle: 0)
        NSGradient(colorsAndLocations: (NSColor.white.withAlphaComponent(0.30), 0),
                   (NSColor.white.withAlphaComponent(0.06), 0.5),
                   (NSColor.white.withAlphaComponent(0), 1))!
            .draw(in: bounds, angle: -90)
    }
}

func drawHead() {
    let disc = NSBezierPath(ovalIn: CGRect(x: headCenter.x - headRadius, y: headCenter.y - headRadius,
                                           width: 2 * headRadius, height: 2 * headRadius))
    withShadow(NSColor.black.withAlphaComponent(0.45), blur: 28, offset: NSSize(width: 0, height: -10)) {
        cream.setFill()
        disc.fill()
    }
    NSGradient(starting: cream, ending: creamDeep)!.draw(in: disc, angle: -90)
}

func drawIcon() {
    drawBackground()
    drawGauge()
    drawHead()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: canvas, height: canvas)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AgentProfiles-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let icns = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
try? fm.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }

let docs = root.appendingPathComponent("docs")
try fm.createDirectory(at: docs, withIntermediateDirectories: true)
try png(pixels: 512).write(to: docs.appendingPathComponent("icon.png"))
print("wrote \(icns.path) and docs/icon.png")

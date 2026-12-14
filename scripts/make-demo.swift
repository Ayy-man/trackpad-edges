// Draws the README's demo animation and writes docs/demo.gif.
//
//   swift scripts/make-demo.swift          (run from the repo root)
//
// It is a drawing, not a recording: a trackpad with a fingertip, and above it a screen with the level
// pill, going through the four gestures in turn. The pill follows the app's own (symbol, bar, capsule).
// The .gif is kept in the repo; rerun this only to change the animation.

import AppKit
import ImageIO
import UniformTypeIdentifiers

let width = 800, height = 450
let frameTime = 0.06
let duration = 10.2

// MARK: Small helpers

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func clamp(_ value: Double, _ low: Double = 0, _ high: Double = 1) -> Double { min(max(value, low), high) }

/// 0 before `start`, 1 after `end`, eased in between.
func ramp(_ t: Double, _ start: Double, _ end: Double) -> Double {
    let x = clamp((t - start) / (end - start))
    return x * x * (3 - 2 * x)
}

func mix(_ a: Double, _ b: Double, _ amount: Double) -> Double { a + (b - a) * amount }

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func symbol(_ name: String, pointSize: CGFloat, color: NSColor) -> NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
}

// MARK: What is happening at time t

enum Pill {
    case volume(Double, muted: Bool)
    case brightness(Double)
    case playPause

    var symbolName: String {
        switch self {
        case .volume(let level, let muted):
            if muted || level <= 0 { return "speaker.slash.fill" }
            if level < 0.25 { return "speaker.fill" }
            if level < 0.5 { return "speaker.wave.1.fill" }
            if level < 0.75 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness(let level): return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .playPause: return "playpause.fill"
        }
    }
}

struct Moment {
    var caption = ""
    /// Fingertip on the trackpad: x and y as fractions of it (y up), and how visible.
    var finger: (x: Double, y: Double, alpha: Double)?
    var rightEdgeLit = 0.0
    var leftEdgeLit = 0.0
    var topRightLit = 0.0
    var topLeftLit = 0.0
    var pill: Pill?
    var pillAlpha = 0.0
    var screenBrightness = 0.6
}

/// A finger that is down from `down` to `up`, fading in and out over a few frames.
func touchAlpha(_ t: Double, down: Double, up: Double) -> Double {
    ramp(t, down - 0.08, down) * (1 - ramp(t, up, up + 0.1))
}

/// A slide: down, up the edge, part of the way back, lift. Returns the y of the finger.
func slideY(_ t: Double, start: Double, from: Double, peak: Double, rest: Double) -> Double {
    let up = ramp(t, start + 0.25, start + 1.25)
    let back = ramp(t, start + 1.35, start + 2.15)
    return mix(mix(from, peak, up), rest, back)
}

func moment(at t: Double) -> Moment {
    var m = Moment()
    let pillIn = 0.12, pillOut = 0.25

    if t < 3.2 {
        m.caption = "Slide the right edge for volume"
        let y = slideY(t, start: 0.3, from: 0.25, peak: 0.85, rest: 0.55)
        let alpha = touchAlpha(t, down: 0.3, up: 2.6)
        m.finger = (0.975, y, alpha)
        m.rightEdgeLit = alpha
        m.pill = .volume(clamp(0.30 + (y - 0.25) * 1.0), muted: false)
        m.pillAlpha = ramp(t, 0.55, 0.55 + pillIn) * (1 - ramp(t, 2.9, 2.9 + pillOut))
    } else if t < 6.4 {
        let s = t - 3.2
        m.caption = "Slide the left edge for brightness"
        let y = slideY(s, start: 0.3, from: 0.6, peak: 0.2, rest: 0.8)
        let alpha = touchAlpha(s, down: 0.3, up: 2.6)
        m.finger = (0.025, y, alpha)
        m.leftEdgeLit = alpha
        let level = clamp(0.6 + (y - 0.6) * 1.0)
        m.pill = .brightness(level)
        m.pillAlpha = ramp(s, 0.55, 0.55 + pillIn) * (1 - ramp(s, 2.9, 2.9 + pillOut))
        m.screenBrightness = level
        // Ease the screen back to where the next scene starts from.
        m.screenBrightness = mix(level, 0.6, ramp(s, 2.9, 3.2))
    } else if t < 8.1 {
        let s = t - 6.4
        m.caption = "Tap the top right corner to mute"
        let alpha = touchAlpha(s, down: 0.35, up: 0.5)
        m.finger = (0.955, 0.93, alpha)
        m.topRightLit = max(alpha, 1 - ramp(s, 0.5, 0.9)) * (s > 0.27 ? 1 : 0)
        m.pill = .volume(0.6, muted: true)
        m.pillAlpha = ramp(s, 0.5, 0.5 + pillIn) * (1 - ramp(s, 1.4, 1.4 + pillOut))
    } else {
        let s = t - 8.1
        m.caption = "Double tap the top left corner to play or pause"
        let first = touchAlpha(s, down: 0.35, up: 0.47)
        let second = touchAlpha(s, down: 0.67, up: 0.79)
        m.finger = (0.045, 0.93, max(first, second))
        m.topLeftLit = max(max(first, second), 1 - ramp(s, 0.79, 1.2)) * (s > 0.27 ? 1 : 0)
        m.pill = .playPause
        m.pillAlpha = ramp(s, 0.79, 0.79 + pillIn) * (1 - ramp(s, 1.6, 1.6 + pillOut))
    }
    return m
}

// MARK: Drawing

let screenRect = NSRect(x: 170, y: 232, width: 460, height: 196)
let padRect = NSRect(x: 276, y: 56, width: 248, height: 150)

func draw(_ m: Moment) {
    rgb(0x0F1014).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    // The screen: a wallpaper that gets brighter and darker with the brightness level.
    let screen = rounded(screenRect, 12)
    rgb(0x000000).setFill()
    screen.fill()
    NSGraphicsContext.saveGraphicsState()
    screen.addClip()
    let light = CGFloat(mix(0.22, 1.0, m.screenBrightness))
    NSGradient(colors: [rgb(0x3D6BE0, light), rgb(0x8A4FD6, light), rgb(0xE0708A, light)])?
        .draw(in: screenRect, angle: -35)
    // The notch, hanging from the top edge.
    rgb(0x000000).setFill()
    rounded(NSRect(x: screenRect.midX - 38, y: screenRect.maxY - 14, width: 76, height: 28), 7).fill()
    NSGraphicsContext.restoreGraphicsState()
    rgb(0xFFFFFF, 0.14).setStroke()
    let border = rounded(screenRect.insetBy(dx: 0.5, dy: 0.5), 12)
    border.lineWidth = 1
    border.stroke()

    // The pill, under the notch.
    if let pill = m.pill, m.pillAlpha > 0.001 {
        let alpha = CGFloat(m.pillAlpha)
        let pillHeight: CGFloat = 32
        var pillWidth: CGFloat = 210
        if case .playPause = pill { pillWidth = 58 }
        let rect = NSRect(x: screenRect.midX - pillWidth / 2, y: screenRect.maxY - 24 - pillHeight,
                          width: pillWidth, height: pillHeight)
        rgb(0x1C1D22, 0.86 * alpha).setFill()
        rounded(rect, pillHeight / 2).fill()
        rgb(0xFFFFFF, 0.16 * alpha).setStroke()
        let edge = rounded(rect.insetBy(dx: 0.5, dy: 0.5), pillHeight / 2)
        edge.lineWidth = 1
        edge.stroke()

        if let image = symbol(pill.symbolName, pointSize: 14, color: rgb(0xFFFFFF, alpha)) {
            let box: CGFloat = 24
            let boxX = pillWidth < 100 ? rect.midX - box / 2 : rect.minX + 12
            let origin = NSPoint(x: (boxX + (box - image.size.width) / 2).rounded(),
                                 y: (rect.midY - image.size.height / 2).rounded())
            image.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
        }
        var level: Double?
        var dimmed = false
        switch pill {
        case .volume(let value, let muted): level = value; dimmed = muted
        case .brightness(let value): level = value
        case .playPause: break
        }
        if let level {
            let bar = NSRect(x: rect.minX + 44, y: rect.midY - 3, width: rect.width - 44 - 14, height: 6)
            rgb(0xFFFFFF, 0.22 * alpha).setFill()
            rounded(bar, 3).fill()
            let filled = max(bar.height, (bar.width * CGFloat(clamp(level))).rounded())
            rgb(0xFFFFFF, (dimmed ? 0.3 : 0.95) * alpha).setFill()
            rounded(NSRect(x: bar.minX, y: bar.minY, width: filled, height: bar.height), 3).fill()
        }
    }

    // The trackpad, with its edge strips and top corners.
    rgb(0x23252B).setFill()
    rounded(padRect, 14).fill()
    NSGraphicsContext.saveGraphicsState()
    rounded(padRect, 14).addClip()
    let strip: CGFloat = 14, corner: CGFloat = 30
    let accent: UInt32 = 0x5B9DFF
    rgb(accent, 0.10 + 0.45 * CGFloat(m.leftEdgeLit)).setFill()
    NSRect(x: padRect.minX, y: padRect.minY, width: strip, height: padRect.height).fill()
    rgb(accent, 0.10 + 0.45 * CGFloat(m.rightEdgeLit)).setFill()
    NSRect(x: padRect.maxX - strip, y: padRect.minY, width: strip, height: padRect.height).fill()
    rgb(accent, 0.10 + 0.50 * CGFloat(m.topLeftLit)).setFill()
    NSRect(x: padRect.minX, y: padRect.maxY - corner, width: corner, height: corner).fill()
    rgb(accent, 0.10 + 0.50 * CGFloat(m.topRightLit)).setFill()
    NSRect(x: padRect.maxX - corner, y: padRect.maxY - corner, width: corner, height: corner).fill()
    NSGraphicsContext.restoreGraphicsState()
    rgb(0xFFFFFF, 0.16).setStroke()
    let padBorder = rounded(padRect.insetBy(dx: 0.5, dy: 0.5), 14)
    padBorder.lineWidth = 1
    padBorder.stroke()

    // The fingertip.
    if let finger = m.finger, finger.alpha > 0.001 {
        let centre = NSPoint(x: padRect.minX + padRect.width * CGFloat(finger.x),
                             y: padRect.minY + padRect.height * CGFloat(finger.y))
        let alpha = CGFloat(finger.alpha)
        rgb(0xFFFFFF, 0.18 * alpha).setFill()
        NSBezierPath(ovalIn: NSRect(x: centre.x - 19, y: centre.y - 19, width: 38, height: 38)).fill()
        rgb(0xFFFFFF, 0.92 * alpha).setFill()
        NSBezierPath(ovalIn: NSRect(x: centre.x - 11, y: centre.y - 11, width: 22, height: 22)).fill()
    }

    // The caption.
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let text = NSAttributedString(string: m.caption, attributes: [
        .font: NSFont.systemFont(ofSize: 17, weight: .medium),
        .foregroundColor: rgb(0xFFFFFF, 0.88),
        .paragraphStyle: style,
    ])
    text.draw(in: NSRect(x: 0, y: 14, width: width, height: 24))
}

func frame(at t: Double) -> CGImage? {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    draw(moment(at: t))
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.cgImage
}

// MARK: Writing the file

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let output = root.appendingPathComponent("docs/demo.gif")
let still = root.appendingPathComponent("docs/demo-frames")
let wantStills = CommandLine.arguments.contains("--stills")

do {
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    let count = Int((duration / frameTime).rounded())
    guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationSetProperties(destination, [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
    ] as CFDictionary)
    if wantStills { try FileManager.default.createDirectory(at: still, withIntermediateDirectories: true) }
    for index in 0..<count {
        let t = Double(index) * frameTime
        guard let image = frame(at: t) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frameTime, kCGImagePropertyGIFUnclampedDelayTime: frameTime],
        ] as CFDictionary)
        // A few stills for checking the drawing by eye.
        if wantStills, [1.4, 2.0, 4.6, 5.6, 7.0, 9.1].contains(where: { abs($0 - t) < frameTime / 2 }) {
            let png = still.appendingPathComponent(String(format: "t%04.1f.png", t))
            if let out = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(out, image, nil)
                CGImageDestinationFinalize(out)
            }
        }
    }
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
    print("Wrote \(output.path): \(count) frames, \(size / 1024) KB")
} catch {
    FileHandle.standardError.write(Data("make-demo: \(error)\n".utf8))
    exit(1)
}

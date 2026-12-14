// Draws the app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift          (run from the repo root)
//
// The icon is a trackpad with its right edge strip lit and a fingertip on it. It is drawn with Core
// Graphics into bitmaps, so it needs no window server. The .icns is kept in the repo; rerun this only
// to change the drawing.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resources = root.appendingPathComponent("Resources")
let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
let output = resources.appendingPathComponent("AppIcon.icns")

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func gradient(_ top: UInt32, _ bottom: UInt32) -> CGGradient {
    CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Draws the icon on a 1024 x 1024 canvas (origin bottom left).
func draw(in context: CGContext) {
    // The tile: macOS's icon grid puts an 824 pt rounded square in the 1024 canvas.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = rounded(tile, 186)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    context.addPath(tilePath)
    context.setFillColor(color(0x2A2E37))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    context.drawLinearGradient(gradient(0x444A57, 0x1D2027),
                               start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    context.restoreGState()

    // The trackpad, in a real one's proportions (122 x 74 mm).
    let padWidth: CGFloat = 600
    let padHeight = (padWidth * 74 / 122).rounded()
    let pad = CGRect(x: 512 - padWidth / 2, y: 512 - padHeight / 2, width: padWidth, height: padHeight)
    let padPath = rounded(pad, 44)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(0x000000, 0.45))
    context.addPath(padPath)
    context.setFillColor(color(0xE6E8EC))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(padPath)
    context.clip()
    context.drawLinearGradient(gradient(0xF6F7F9, 0xD3D6DC),
                               start: CGPoint(x: 0, y: pad.maxY), end: CGPoint(x: 0, y: pad.minY), options: [])

    // The lit strip along the right edge.
    let stripWidth: CGFloat = 104
    let strip = CGRect(x: pad.maxX - stripWidth, y: pad.minY, width: stripWidth, height: pad.height)
    context.clip(to: strip)
    context.drawLinearGradient(gradient(0x4DB2FF, 0x0A6DF2),
                               start: CGPoint(x: 0, y: pad.maxY), end: CGPoint(x: 0, y: pad.minY), options: [])
    context.restoreGState()

    // The fingertip on the strip, a little above the middle, as if part way up a slide.
    let tip = CGRect(x: strip.midX - 30, y: pad.minY + pad.height * 0.58 - 30, width: 60, height: 60)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: color(0x003A8C, 0.5))
    context.setFillColor(color(0xFFFFFF))
    context.fillEllipse(in: tip)
    context.restoreGState()

    // A hairline around the pad so it holds its edge at small sizes.
    context.addPath(padPath)
    context.setStrokeColor(color(0x000000, 0.18))
    context.setLineWidth(3)
    context.strokePath()
}

func render(pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(in: context)
    return context.makeImage()!
}

func write(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

do {
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

    for points in [16, 32, 128, 256, 512] {
        try write(render(pixels: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        try write(render(pixels: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", "-o", output.path, iconset.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    try? FileManager.default.removeItem(at: iconset)
    guard iconutil.terminationStatus == 0 else {
        FileHandle.standardError.write(Data("iconutil failed\n".utf8))
        exit(1)
    }
    print("wrote \(output.path)")
} catch {
    FileHandle.standardError.write(Data("make-icon: \(error)\n".utf8))
    exit(1)
}

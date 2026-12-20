#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle padding (approx 10% inset)
    let inset = s * 0.09
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Outer subtle drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.04, color: CGColor(gray: 0, alpha: 0.32))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.08, green: 0.10, blue: 0.22, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for gradient fill
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep midnight indigo -> royal blue -> electric cyan gradient
    let bgColors = [
        CGColor(red: 0.06, green: 0.08, blue: 0.19, alpha: 1.0),
        CGColor(red: 0.13, green: 0.22, blue: 0.56, alpha: 1.0),
        CGColor(red: 0.07, green: 0.58, blue: 0.78, alpha: 1.0),
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: rect.minX, y: rect.minY),
        end: CGPoint(x: rect.maxX, y: rect.maxY),
        options: []
    )

    // Luminous top glass sheen
    let sheenColors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.28),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.02),
    ] as CFArray
    let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        sheen,
        startCenter: CGPoint(x: s * 0.35, y: s * 0.78),
        startRadius: s * 0.02,
        endCenter: CGPoint(x: s * 0.5, y: s * 0.5),
        endRadius: s * 0.55,
        options: []
    )

    // Prism spectral accent band behind the play glyph
    ctx.saveGState()
    let bandPath = CGMutablePath()
    bandPath.move(to: CGPoint(x: rect.minX, y: s * 0.25))
    bandPath.addLine(to: CGPoint(x: rect.maxX, y: s * 0.62))
    bandPath.addLine(to: CGPoint(x: rect.maxX, y: s * 0.44))
    bandPath.addLine(to: CGPoint(x: rect.minX, y: s * 0.12))
    bandPath.closeSubpath()
    ctx.addPath(bandPath)
    ctx.clip()

    let prismColors = [
        CGColor(red: 0.48, green: 0.32, blue: 0.98, alpha: 0.36),
        CGColor(red: 0.16, green: 0.84, blue: 0.96, alpha: 0.36),
        CGColor(red: 0.98, green: 0.42, blue: 0.72, alpha: 0.28),
    ] as CFArray
    let prismGrad = CGGradient(colorsSpace: colorSpace, colors: prismColors, locations: [0.0, 0.5, 1.0])!
    ctx.drawLinearGradient(
        prismGrad,
        start: CGPoint(x: rect.minX, y: rect.minY),
        end: CGPoint(x: rect.maxX, y: rect.maxY),
        options: []
    )
    ctx.restoreGState()

    // Frosted glass TV screen frame inside
    let tvRect = CGRect(x: s * 0.23, y: s * 0.28, width: s * 0.54, height: s * 0.44)
    let tvPath = CGPath(roundedRect: tvRect, cornerWidth: s * 0.08, cornerHeight: s * 0.08, transform: nil)
    ctx.addPath(tvPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.fillPath()
    ctx.addPath(tvPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.45))
    ctx.setLineWidth(max(1.0, s * 0.018))
    ctx.strokePath()

    // Crisp luminous play triangle centered in the screen
    let tri = CGMutablePath()
    let cx = s * 0.515
    let cy = s * 0.50
    let r = s * 0.13
    tri.move(to: CGPoint(x: cx - r * 0.72, y: cy - r * 0.85))
    tri.addLine(to: CGPoint(x: cx + r * 0.95, y: cy))
    tri.addLine(to: CGPoint(x: cx - r * 0.72, y: cy + r * 0.85))
    tri.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(tri)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.fillPath()
    ctx.restoreGState()

    // Minimalist TV stand bar
    let standRect = CGRect(x: s * 0.38, y: s * 0.20, width: s * 0.24, height: s * 0.032)
    let standPath = CGPath(roundedRect: standRect, cornerWidth: s * 0.016, cornerHeight: s * 0.016, transform: nil)
    ctx.addPath(standPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.65))
    ctx.fillPath()

    // Glass rim highlight
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconsetDir = root.appendingPathComponent("build/Icon.iconset", isDirectory: true)
let outputICNS = root.appendingPathComponent("Sources/PrismTV/Resources/Icon.icns")

try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    let data = renderIcon(size: px)
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
try? FileManager.default.removeItem(at: iconsetDir)
print("Generated \(outputICNS.path)")

#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let fileManager = FileManager.default
let tempDir = fileManager.temporaryDirectory
    .appendingPathComponent("yap-icon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

defer {
    try? fileManager.removeItem(at: tempDir)
}

func renderIconPNG(pixelSize: Int) throws -> Data {
    let size = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "YapIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }

    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }

    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "YapIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.current = nsContext
    let cg = nsContext.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    let inset = size * (100.0 / 1024.0)
    let tileRect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = tileRect.width * 0.2237
    let tilePath = NSBezierPath(roundedRect: tileRect, xRadius: radius, yRadius: radius)

    cg.saveGState()
    tilePath.addClip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let topColor = CGColor(colorSpace: colorSpace, components: [0.145, 0.153, 0.180, 1.0])!
    let bottomColor = CGColor(colorSpace: colorSpace, components: [0.078, 0.082, 0.098, 1.0])!
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: [bottomColor, topColor] as CFArray, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: tileRect.midX, y: tileRect.minY),
            end: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            options: []
        )
    }

    let fontSize = tileRect.width * 0.43
    let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor(calibratedWhite: 0.96, alpha: 1.0),
        .kern: -fontSize * 0.055,
    ]
    let text = NSAttributedString(string: "yap", attributes: attributes)
    let textSize = text.size()
    let dotDiameter = max(1.5, fontSize * 0.145)
    let dotGap = fontSize * 0.055
    let totalWidth = textSize.width + dotGap + dotDiameter

    let baselineOffset = abs(font.descender)
    let opticalGlyphHeight = font.xHeight + baselineOffset * 0.55
    let textOriginX = tileRect.midX - totalWidth / 2
    let textOriginY = tileRect.midY - (baselineOffset + opticalGlyphHeight / 2) + baselineOffset * 0.45
    text.draw(at: NSPoint(x: textOriginX, y: textOriginY))

    let baselineY = textOriginY + baselineOffset
    let cutHeight = max(1.0, fontSize * 0.048)
    let cutY = baselineY + font.xHeight * 0.64
    let cutRect = CGRect(
        x: textOriginX - tileRect.width * 0.04,
        y: cutY - cutHeight / 2,
        width: textSize.width + tileRect.width * 0.08,
        height: cutHeight
    )
    cg.setFillColor(CGColor(colorSpace: colorSpace, components: [0.112, 0.118, 0.140, 1.0])!)
    cg.fill(cutRect)

    let dotX = textOriginX + textSize.width + dotGap
    let dotY = baselineY - fontSize * 0.015
    let dotRect = CGRect(x: dotX, y: dotY, width: dotDiameter, height: dotDiameter)
    cg.setFillColor(CGColor(colorSpace: colorSpace, components: [0.96, 0.96, 0.98, 1.0])!)
    cg.fillEllipse(in: dotRect)

    cg.restoreGState()

    let borderWidth = max(1.0, size * (12.0 / 1024.0))
    let strokeRect = tileRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
    let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: radius - borderWidth / 2, yRadius: radius - borderWidth / 2)
    strokePath.lineWidth = borderWidth
    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    strokePath.stroke()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "YapIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    return pngData
}

let entries: [(String, Int)] = [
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

try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

for (filename, size) in entries {
    let data = try renderIconPNG(pixelSize: size)
    try data.write(to: iconsetDir.appendingPathComponent(filename))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputURL.path]
let errPipe = Pipe()
process.standardError = errPipe
try process.run()
let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    let msg = String(decoding: errData, as: UTF8.self)
    fputs("iconutil failed: \(msg)\n", stderr)
    exit(process.terminationStatus)
}

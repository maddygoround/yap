#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

struct Arguments {
    let outputPath: String
    let archLabel: String
    let previewPNGPath: String?

    static func parse(_ args: [String]) -> Arguments {
        var positional: [String] = []
        var archLabel = "Apple Silicon"
        var previewPNGPath: String?

        var index = 1
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--arch-label":
                guard index + 1 < args.count else { usageAndExit() }
                archLabel = args[index + 1]
                index += 2
            case "--preview-png":
                guard index + 1 < args.count else { usageAndExit() }
                previewPNGPath = args[index + 1]
                index += 2
            default:
                positional.append(arg)
                index += 1
            }
        }

        guard positional.count == 1 else { usageAndExit() }
        return Arguments(
            outputPath: positional[0],
            archLabel: archLabel,
            previewPNGPath: previewPNGPath
        )
    }

    static func usageAndExit() -> Never {
        fputs(
            "Usage: generate-dmg-background.swift <output.tiff> [--arch-label <label>] [--preview-png <path>]\n",
            stderr
        )
        exit(1)
    }
}

let arguments = Arguments.parse(CommandLine.arguments)
let canvasWidth: CGFloat = 560
let canvasHeight: CGFloat = 360

func cgY(_ topY: CGFloat) -> CGFloat {
    canvasHeight - topY
}

func renderBackgroundPNG(scale: Int, archLabel: String) throws -> Data {
    let pixelWidth = Int(canvasWidth) * scale
    let pixelHeight = Int(canvasHeight) * scale

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "YapDMG", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }

    rep.size = NSSize(width: canvasWidth, height: canvasHeight)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }

    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "YapDMG", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.current = nsContext
    let cg = nsContext.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.setAllowsFontSmoothing(true)
    cg.setShouldSmoothFonts(true)

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Soft monochrome canvas matching yap's light surface (#F9FAFC -> #F2F4F8)
    let topCanvas = CGColor(colorSpace: colorSpace, components: [0.984, 0.986, 0.992, 1.0])!
    let bottomCanvas = CGColor(colorSpace: colorSpace, components: [0.953, 0.957, 0.968, 1.0])!
    if let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [bottomCanvas, topCanvas] as CFArray,
        locations: [0.0, 1.0]
    ) {
        cg.drawLinearGradient(
            gradient,
            start: CGPoint(x: canvasWidth / 2, y: 0),
            end: CGPoint(x: canvasWidth / 2, y: canvasHeight),
            options: []
        )
    }

    // L1 Acoustic Cut wordmark ("yap.") centered in upper header
    let logoFontSize: CGFloat = 30
    let logoFont = NSFont.systemFont(ofSize: logoFontSize, weight: .bold)
    let inkColor = NSColor(calibratedRed: 0.086, green: 0.094, blue: 0.114, alpha: 1.0)
    let logoAttrs: [NSAttributedString.Key: Any] = [
        .font: logoFont,
        .foregroundColor: inkColor,
        .kern: -logoFontSize * 0.055,
    ]
    let logoText = NSAttributedString(string: "yap", attributes: logoAttrs)
    let logoSize = logoText.size()
    let dotDiameter = logoFontSize * 0.145
    let dotGap = logoFontSize * 0.055
    let totalLogoWidth = logoSize.width + dotGap + dotDiameter

    let baselineOffset = abs(logoFont.descender)
    let logoCenterY = cgY(50)
    let logoOriginX = (canvasWidth - totalLogoWidth) / 2
    let logoOriginY = logoCenterY - (baselineOffset + logoFont.xHeight / 2)
    logoText.draw(at: NSPoint(x: logoOriginX, y: logoOriginY))

    let baselineY = logoOriginY + baselineOffset
    let cutHeight = max(1.2, logoFontSize * 0.048)
    let cutY = baselineY + logoFont.xHeight * 0.64
    let cutRect = CGRect(
        x: logoOriginX - 4,
        y: cutY - cutHeight / 2,
        width: logoSize.width + 8,
        height: cutHeight
    )
    cg.setFillColor(CGColor(colorSpace: colorSpace, components: [0.979, 0.982, 0.989, 1.0])!)
    cg.fill(cutRect)

    let dotRect = CGRect(
        x: logoOriginX + logoSize.width + dotGap,
        y: baselineY - logoFontSize * 0.015,
        width: dotDiameter,
        height: dotDiameter
    )
    cg.setFillColor(inkColor.cgColor)
    cg.fillEllipse(in: dotRect)

    // Subtitle below wordmark
    let subtitleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.39, green: 0.42, blue: 0.47, alpha: 1.0),
    ]
    let subtitle = NSAttributedString(string: "Drag yap to Applications to install", attributes: subtitleAttrs)
    let subtitleSize = subtitle.size()
    subtitle.draw(at: NSPoint(x: (canvasWidth - subtitleSize.width) / 2, y: cgY(86) - subtitleSize.height / 2))

    // Minimal hairline vector arrow centered between Yap.app (162, 188) and Applications (398, 188)
    let arrowY = cgY(188)
    let arrowStartX: CGFloat = 250
    let arrowEndX: CGFloat = 310
    let arrowHeadSize: CGFloat = 6.5

    cg.saveGState()
    cg.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.086, 0.094, 0.114, 0.30])!)
    cg.setLineWidth(1.5)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)

    cg.beginPath()
    cg.move(to: CGPoint(x: arrowStartX, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    cg.move(to: CGPoint(x: arrowEndX - arrowHeadSize, y: arrowY + arrowHeadSize))
    cg.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowEndX - arrowHeadSize, y: arrowY - arrowHeadSize))
    cg.strokePath()
    cg.restoreGState()

    // Quiet footer line
    let footerAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.50, green: 0.53, blue: 0.58, alpha: 1.0),
    ]
    let footerText = NSAttributedString(
        string: "100% offline · 4 languages · \(archLabel)",
        attributes: footerAttrs
    )
    let footerSize = footerText.size()
    footerText.draw(at: NSPoint(x: (canvasWidth - footerSize.width) / 2, y: cgY(324) - footerSize.height / 2))

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "YapDMG", code: 3, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
    }
    return pngData
}

let fileManager = FileManager.default
let outputURL = URL(fileURLWithPath: arguments.outputPath)
let tempDir = fileManager.temporaryDirectory
    .appendingPathComponent("yap-dmg-bg-\(UUID().uuidString)", isDirectory: true)
defer {
    try? fileManager.removeItem(at: tempDir)
}

try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let png1xURL = tempDir.appendingPathComponent("background@1x.png")
let png2xURL = tempDir.appendingPathComponent("background@2x.png")

let data1x = try renderBackgroundPNG(scale: 1, archLabel: arguments.archLabel)
let data2x = try renderBackgroundPNG(scale: 2, archLabel: arguments.archLabel)
try data1x.write(to: png1xURL)
try data2x.write(to: png2xURL)

if let previewPath = arguments.previewPNGPath {
    let previewURL = URL(fileURLWithPath: previewPath)
    try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data2x.write(to: previewURL)
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
process.arguments = ["-cathidpicheck", png1xURL.path, png2xURL.path, "-out", outputURL.path]
let errPipe = Pipe()
process.standardError = errPipe
try process.run()
let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    let msg = String(decoding: errData, as: UTF8.self)
    fputs("tiffutil failed: \(msg)\n", stderr)
    exit(process.terminationStatus)
}

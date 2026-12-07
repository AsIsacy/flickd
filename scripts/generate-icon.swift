#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

struct IconSpec {
    let filename: String
    let pixels: Int
}

let iconSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixels: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixels: 32),
    IconSpec(filename: "icon_32x32.png", pixels: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixels: 64),
    IconSpec(filename: "icon_128x128.png", pixels: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixels: 256),
    IconSpec(filename: "icon_256x256.png", pixels: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixels: 512),
    IconSpec(filename: "icon_512x512.png", pixels: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixels: 1024),
]

@inline(__always)
func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// Builds a macOS-style continuous squircle path inside `rect`.
func makeSquirclePath(in rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let k: CGFloat = r * 1.28
    let c: CGFloat = r * 0.44

    let path = CGMutablePath()
    path.move(to: CGPoint(x: minX + k, y: maxY))
    path.addLine(to: CGPoint(x: maxX - k, y: maxY))
    path.addCurve(
        to: CGPoint(x: maxX, y: maxY - k),
        control1: CGPoint(x: maxX - c, y: maxY),
        control2: CGPoint(x: maxX, y: maxY - c)
    )
    path.addLine(to: CGPoint(x: maxX, y: minY + k))
    path.addCurve(
        to: CGPoint(x: maxX - k, y: minY),
        control1: CGPoint(x: maxX, y: minY + c),
        control2: CGPoint(x: maxX - c, y: minY)
    )
    path.addLine(to: CGPoint(x: minX + k, y: minY))
    path.addCurve(
        to: CGPoint(x: minX, y: minY + k),
        control1: CGPoint(x: minX + c, y: minY),
        control2: CGPoint(x: minX, y: minY + c)
    )
    path.addLine(to: CGPoint(x: minX, y: maxY - k))
    path.addCurve(
        to: CGPoint(x: minX + k, y: maxY),
        control1: CGPoint(x: minX, y: maxY - c),
        control2: CGPoint(x: minX + c, y: maxY)
    )
    path.closeSubpath()
    return path
}

func drawIcon(in cg: CGContext, pixelSize: Int) {
    let designSize: CGFloat = 1024.0
    let scale = CGFloat(pixelSize) / designSize
    cg.saveGState()
    cg.scaleBy(x: scale, y: scale)

    cg.clear(CGRect(x: 0, y: 0, width: designSize, height: designSize))

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: tileRect, cornerRadius: 185)

    // Subtle outer shadow for Finder/Dock depth
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 28,
        color: rgba(0.02, 0.03, 0.08, 0.45)
    )
    cg.addPath(squircle)
    cg.setFillColor(rgba(0.10, 0.13, 0.24, 1.0))
    cg.fillPath()
    cg.restoreGState()

    // Clip to squircle for tile interior
    cg.saveGState()
    cg.addPath(squircle)
    cg.clip()

    // Dark slate-indigo background gradient (bottom -> top in CG bottom-left coords)
    let bgColors = [
        rgba(0.075, 0.094, 0.176, 1.0),
        rgba(0.133, 0.165, 0.302, 1.0),
        rgba(0.200, 0.247, 0.431, 1.0),
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        cg.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 512, y: tileRect.minY),
            end: CGPoint(x: 512, y: tileRect.maxY),
            options: []
        )
    }

    // Subtle cool-indigo ambient glow behind swipe strokes
    let glowColors = [
        rgba(0.35, 0.58, 1.0, 0.24),
        rgba(0.35, 0.58, 1.0, 0.0),
    ] as CFArray
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: 525, y: 540),
            startRadius: 20,
            endCenter: CGPoint(x: 525, y: 540),
            endRadius: 370,
            options: []
        )
    }

    // Subtle inner rim highlight
    cg.saveGState()
    cg.addPath(squircle)
    cg.setStrokeColor(rgba(0.75, 0.84, 1.0, 0.18))
    cg.setLineWidth(6.0)
    cg.strokePath()
    cg.restoreGState()

    // Trackpad gesture zone subtle frame
    let padRect = CGRect(x: 206, y: 210, width: 612, height: 604)
    let padPath = makeSquirclePath(in: padRect, cornerRadius: 96)
    cg.saveGState()
    cg.addPath(padPath)
    cg.setFillColor(rgba(1.0, 1.0, 1.0, 0.04))
    cg.fillPath()
    cg.addPath(padPath)
    cg.setStrokeColor(rgba(0.68, 0.78, 1.0, 0.14))
    cg.setLineWidth(4.0)
    cg.strokePath()
    cg.restoreGState()

    // 3-finger upward/diagonal swipe strokes + motion trails
    struct FingerStroke {
        let baseX: CGFloat
        let yStart: CGFloat
        let yEnd: CGFloat
        let xLean: CGFloat
    }

    let strokes: [FingerStroke] = [
        FingerStroke(baseX: 344, yStart: 312, yEnd: 626, xLean: 52),
        FingerStroke(baseX: 492, yStart: 350, yEnd: 688, xLean: 58),
        FingerStroke(baseX: 640, yStart: 312, yEnd: 626, xLean: 52),
    ]

    let strokeWidth: CGFloat = pixelSize <= 32 ? 68 : 56

    for (idx, s) in strokes.enumerated() {
        let p0 = CGPoint(x: s.baseX - s.xLean * 0.35, y: s.yStart)
        let p1 = CGPoint(x: s.baseX + s.xLean * 0.65, y: s.yEnd)

        cg.saveGState()
        let linePath = CGMutablePath()
        linePath.move(to: p0)
        linePath.addLine(to: p1)
        let strokedPath = linePath.copy(
            strokingWithWidth: strokeWidth,
            lineCap: .round,
            lineJoin: .round,
            miterLimit: 2
        )
        cg.addPath(strokedPath)
        cg.clip()

        let bottomColor = idx == 1
            ? rgba(0.46, 0.78, 1.00, 0.42)
            : rgba(0.40, 0.68, 0.98, 0.34)
        let topColor = idx == 1
            ? rgba(0.97, 0.99, 1.00, 1.0)
            : rgba(0.85, 0.92, 1.00, 0.96)

        if let strokeGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [bottomColor, topColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            cg.drawLinearGradient(
                strokeGrad,
                start: p0,
                end: p1,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        cg.restoreGState()

        // Crisp bright fingertip cap at the leading end
        let capR = strokeWidth * 0.50
        let capRect = CGRect(x: p1.x - capR, y: p1.y - capR, width: capR * 2, height: capR * 2)
        cg.setFillColor(rgba(0.98, 0.99, 1.0, idx == 1 ? 1.0 : 0.95))
        cg.fillEllipse(in: capRect)
    }

    // Crisp directional chevron / flick accent above the leading stroke
    let chevronWidth: CGFloat = pixelSize <= 32 ? 46 : 36
    let chevron = CGMutablePath()
    chevron.move(to: CGPoint(x: 616, y: 744))
    chevron.addLine(to: CGPoint(x: 734, y: 722))
    chevron.addLine(to: CGPoint(x: 706, y: 606))

    cg.saveGState()
    cg.addPath(chevron)
    cg.setStrokeColor(rgba(0.47, 0.84, 1.0, 1.0))
    cg.setLineWidth(chevronWidth)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.strokePath()
    cg.restoreGState()

    cg.restoreGState() // End squircle clip
    cg.restoreGState() // End design scale
}

func renderPNG(pixelSize: Int, to url: URL) throws {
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
        throw NSError(domain: "GenerateIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate NSBitmapImageRep for \(pixelSize)px"])
    }

    // Force 1:1 pixel-to-point size so Retina hosts never double the output PNG dimensions.
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "GenerateIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create NSGraphicsContext"])
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    drawIcon(in: ctx.cgContext, pixelSize: pixelSize)
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: url, options: .atomic)
}

func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let outputPath = args.first ?? "assets/AppIcon.icns"
    let outputURL = URL(fileURLWithPath: outputPath)
    let outputDir = outputURL.deletingLastPathComponent()

    let fm = FileManager.default
    try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

    let tempRoot = fm.temporaryDirectory.appendingPathComponent("flickd-icon-\(UUID().uuidString)", isDirectory: true)
    let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempRoot) }

    for spec in iconSpecs {
        let pngURL = iconsetURL.appendingPathComponent(spec.filename)
        try renderPNG(pixelSize: spec.pixels, to: pngURL)
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    let pipe = Pipe()
    proc.standardError = pipe
    try proc.run()
    proc.waitUntilExit()

    if proc.terminationStatus != 0 {
        let errData = pipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8) ?? "unknown error"
        throw NSError(domain: "GenerateIcon", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "iconutil failed: \(errText)"])
    }

    print("Generated \(outputURL.path)")
}

do {
    try main()
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}

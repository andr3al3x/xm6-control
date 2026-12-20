#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a 1024x1024 macOS Sequoia-style squircle app icon for XM6Control.

let canvasSize: CGFloat = 1024
let iconInset: CGFloat = 100
let iconRect = CGRect(
    x: iconInset,
    y: iconInset,
    width: canvasSize - iconInset * 2,
    height: canvasSize - iconInset * 2
)
let cornerRadius: CGFloat = 186

func makeContinuousRoundedRect(in rect: CGRect, radius: CGFloat) -> CGPath {
    // Smooth continuous-curvature squircle approximation matching macOS HIG icon shape
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    return path.cgPath
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r / 255, g / 255, b / 255, a])!
}

func renderIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    let scale = size / canvasSize
    ctx.scaleBy(x: scale, y: scale)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let squircle = makeContinuousRoundedRect(in: iconRect, radius: cornerRadius)
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. Soft macOS icon drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 36, color: color(0, 0, 0, 0.42))
    ctx.addPath(squircle)
    ctx.setFillColor(color(14, 18, 30, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to squircle for all interior layers
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Base rich midnight-slate to deep obsidian linear gradient
    let bgGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(34, 42, 66),
            color(18, 23, 38),
            color(10, 13, 22),
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.midX, y: iconRect.minY),
        options: []
    )

    // Subtle top ambient sheen
    let topSheen = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(148, 184, 255, 0.16),
            color(59, 130, 246, 0.04),
            color(59, 130, 246, 0.0),
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawRadialGradient(
        topSheen,
        startCenter: CGPoint(x: 512, y: 860),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 820),
        endRadius: 520,
        options: [.drawsBeforeStartLocation]
    )

    // Center luminous ANC blue/cyan acoustic glow
    let centerGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(56, 189, 248, 0.34),
            color(37, 99, 235, 0.22),
            color(29, 78, 216, 0.05),
            color(15, 23, 42, 0.0),
        ] as CFArray,
        locations: [0.0, 0.35, 0.68, 1.0]
    )!
    ctx.drawRadialGradient(
        centerGlow,
        startCenter: CGPoint(x: 512, y: 470),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 470),
        endRadius: 370,
        options: [.drawsBeforeStartLocation]
    )

    // 3. Concentric ANC acoustic wave rings
    let ringCenter = CGPoint(x: 512, y: 468)
    let ringSpecs: [(radius: CGFloat, width: CGFloat, alpha: CGFloat)] = [
        (155, 4.5, 0.32),
        (230, 3.5, 0.20),
        (308, 2.5, 0.11),
    ]
    for ring in ringSpecs {
        ctx.saveGState()
        ctx.setStrokeColor(color(96, 195, 255, ring.alpha))
        ctx.setLineWidth(ring.width)
        ctx.addArc(center: ringCenter, radius: ring.radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Subtle acoustic wave equalizer bars in the center (between the earcups)
    let barHeights: [CGFloat] = [36, 74, 114, 74, 36]
    let barWidth: CGFloat = 18
    let barSpacing: CGFloat = 34
    let barsStartX = 512 - CGFloat(barHeights.count - 1) * barSpacing / 2
    let barsCenterY: CGFloat = 445

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 18, color: color(56, 189, 248, 0.65))
    for (idx, h) in barHeights.enumerated() {
        let bx = barsStartX + CGFloat(idx) * barSpacing - barWidth / 2
        let by = barsCenterY - h / 2
        let barRect = CGRect(x: bx, y: by, width: barWidth, height: h)
        let barPath = CGPath(roundedRect: barRect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)

        ctx.saveGState()
        ctx.addPath(barPath)
        ctx.clip()
        let barGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                color(125, 211, 252, 0.95),
                color(59, 130, 246, 0.92),
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(
            barGrad,
            start: CGPoint(x: barRect.midX, y: barRect.maxY),
            end: CGPoint(x: barRect.midX, y: barRect.minY),
            options: []
        )
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // 4. Sculpted Over-Ear Headphones (WH-1000XM6 silhouette)
    drawHeadphones(in: ctx, colorSpace: colorSpace)

    // 5. Crisp inner glass rim bevel (Apple macOS icon signature)
    let innerRect = iconRect.insetBy(dx: 2, dy: 2)
    let innerSquircle = makeContinuousRoundedRect(in: innerRect, radius: cornerRadius - 2)
    ctx.saveGState()
    ctx.addPath(innerSquircle)
    ctx.setLineWidth(4)
    ctx.setStrokeColor(color(255, 255, 255, 0.16))
    ctx.strokePath()
    ctx.restoreGState()

    // Extra subtle top-edge highlight
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(255, 255, 255, 0.14),
            color(255, 255, 255, 0.0),
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGrad,
        start: CGPoint(x: 512, y: iconRect.maxY),
        end: CGPoint(x: 512, y: iconRect.maxY - 90),
        options: []
    )
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip
    image.unlockFocus()
    return image
}

func drawHeadphones(in ctx: CGContext, colorSpace: CGColorSpace) {
    // Overall drop shadow behind headphones
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 34, color: color(0, 0, 0, 0.65))

    // --- Headband outer arch ---
    let bandPath = CGMutablePath()
    // Outer curve
    bandPath.move(to: CGPoint(x: 248, y: 472))
    bandPath.addCurve(
        to: CGPoint(x: 512, y: 760),
        control1: CGPoint(x: 242, y: 656),
        control2: CGPoint(x: 356, y: 760)
    )
    bandPath.addCurve(
        to: CGPoint(x: 776, y: 472),
        control1: CGPoint(x: 668, y: 760),
        control2: CGPoint(x: 782, y: 656)
    )
    // Right stem down to yoke
    bandPath.addLine(to: CGPoint(x: 734, y: 472))
    // Inner curve back to left
    bandPath.addCurve(
        to: CGPoint(x: 512, y: 706),
        control1: CGPoint(x: 736, y: 622),
        control2: CGPoint(x: 642, y: 706)
    )
    bandPath.addCurve(
        to: CGPoint(x: 290, y: 472),
        control1: CGPoint(x: 382, y: 706),
        control2: CGPoint(x: 288, y: 622)
    )
    bandPath.closeSubpath()

    // Fill headband with brushed titanium-silver metallic gradient
    ctx.saveGState()
    ctx.addPath(bandPath)
    ctx.clip()
    let bandGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(241, 245, 249),
            color(203, 213, 225),
            color(148, 163, 184),
            color(100, 116, 139),
        ] as CFArray,
        locations: [0.0, 0.35, 0.72, 1.0]
    )!
    ctx.drawLinearGradient(
        bandGrad,
        start: CGPoint(x: 512, y: 762),
        end: CGPoint(x: 512, y: 468),
        options: []
    )
    ctx.restoreGState()

    // Subtle specular highlight along top of headband
    ctx.saveGState()
    let highlightArch = CGMutablePath()
    highlightArch.move(to: CGPoint(x: 274, y: 550))
    highlightArch.addCurve(
        to: CGPoint(x: 512, y: 752),
        control1: CGPoint(x: 300, y: 682),
        control2: CGPoint(x: 394, y: 752)
    )
    highlightArch.addCurve(
        to: CGPoint(x: 750, y: 550),
        control1: CGPoint(x: 630, y: 752),
        control2: CGPoint(x: 724, y: 682)
    )
    ctx.addPath(highlightArch)
    ctx.setStrokeColor(color(255, 255, 255, 0.55))
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // --- Left & Right Earcups ---
    drawEarcup(in: ctx, colorSpace: colorSpace, isLeft: true)
    drawEarcup(in: ctx, colorSpace: colorSpace, isLeft: false)

    ctx.restoreGState() // end headphone shadow
}

func drawEarcup(in ctx: CGContext, colorSpace: CGColorSpace, isLeft: Bool) {
    // Outer shell (sleek matte-silver/titanium rounded capsule)
    let shellWidth: CGFloat = 104
    let shellHeight: CGFloat = 232
    let shellY: CGFloat = 316
    let shellX: CGFloat = isLeft ? 228 : (1024 - 228 - shellWidth)
    let shellRect = CGRect(x: shellX, y: shellY, width: shellWidth, height: shellHeight)
    let shellPath = CGPath(roundedRect: shellRect, cornerWidth: 50, cornerHeight: 50, transform: nil)

    // Inner plush ear cushion (deep charcoal-slate, sits slightly inward)
    let cushionWidth: CGFloat = 58
    let cushionHeight: CGFloat = 204
    let cushionY: CGFloat = shellY + 14
    let cushionX: CGFloat = isLeft ? (shellRect.maxX - 24) : (shellRect.minX - cushionWidth + 24)
    let cushionRect = CGRect(x: cushionX, y: cushionY, width: cushionWidth, height: cushionHeight)
    let cushionPath = CGPath(roundedRect: cushionRect, cornerWidth: 28, cornerHeight: 28, transform: nil)

    // Draw cushion first (behind outer shell edge)
    ctx.saveGState()
    ctx.addPath(cushionPath)
    ctx.clip()
    let cushionGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(51, 65, 85),
            color(30, 41, 59),
            color(15, 23, 42),
        ] as CFArray,
        locations: [0.0, 0.5, 1.0]
    )!
    ctx.drawLinearGradient(
        cushionGrad,
        start: CGPoint(x: cushionRect.midX, y: cushionRect.maxY),
        end: CGPoint(x: cushionRect.midX, y: cushionRect.minY),
        options: []
    )
    ctx.restoreGState()

    // Draw outer earcup shell with studio metallic shading
    ctx.saveGState()
    ctx.addPath(shellPath)
    ctx.clip()
    let shellGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            color(248, 250, 252),
            color(203, 213, 225),
            color(148, 163, 184),
            color(100, 116, 139),
        ] as CFArray,
        locations: [0.0, 0.28, 0.70, 1.0]
    )!
    ctx.drawLinearGradient(
        shellGrad,
        start: CGPoint(x: isLeft ? shellRect.minX : shellRect.maxX, y: shellRect.maxY),
        end: CGPoint(x: isLeft ? shellRect.maxX : shellRect.minX, y: shellRect.minY),
        options: []
    )

    // Subtle dark recessed acoustic mic/accent pill on outer face
    let accentWidth: CGFloat = 12
    let accentHeight: CGFloat = 68
    let accentX: CGFloat = isLeft ? (shellRect.minX + 20) : (shellRect.maxX - 20 - accentWidth)
    let accentRect = CGRect(x: accentX, y: shellRect.midY - accentHeight / 2, width: accentWidth, height: accentHeight)
    let accentPath = CGPath(roundedRect: accentRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
    ctx.addPath(accentPath)
    ctx.setFillColor(color(59, 130, 246, 0.85))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp rim stroke on outer shell
    ctx.saveGState()
    ctx.addPath(shellPath)
    ctx.setLineWidth(2.5)
    ctx.setStrokeColor(color(255, 255, 255, 0.45))
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Main

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Resources/AppIcon-1024.png"
let outURL = URL(fileURLWithPath: outPath)

try FileManager.default.createDirectory(
    at: outURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let img = renderIcon(size: 1024)
guard
    let tiff = img.tiffRepresentation,
    let rep = NSBitmapImageRep(data: tiff),
    let png = rep.representation(using: .png, properties: [:])
else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

try png.write(to: outURL)
print("Wrote \(outURL.path)")

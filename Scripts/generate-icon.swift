#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let outputIconsetPath = args.count > 1 ? args[1] : "build/AppIcon.iconset"
let assetsAppIconsetPath = args.count > 2 ? args[2] : "KeepClick/Resources/Assets.xcassets/AppIcon.appiconset"

func renderIcon(pixelSize: Int) -> CGImage {
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext")
    }

    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    let padding = size * 0.09
    let squircleRect = CGRect(x: padding, y: padding, width: size - padding * 2, height: size - padding * 2)
    let cornerRadius = squircleRect.width * 0.225
    let bgPath = CGPath(roundedRect: squircleRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle drop shadow
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -size * 0.02),
        blur: size * 0.045,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
    )
    context.addPath(bgPath)
    context.setFillColor(CGColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1.0))
    context.fillPath()
    context.restoreGState()

    // Gradient fill (#1E2430 -> #12161E)
    context.saveGState()
    context.addPath(bgPath)
    context.clip()
    let gradientColors = [
        CGColor(red: 0.16, green: 0.20, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0)
    ] as CFArray
    let locations: [CGFloat] = [0.0, 1.0]
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: size * 0.5, y: squircleRect.maxY),
            end: CGPoint(x: size * 0.5, y: squircleRect.minY),
            options: []
        )
    }
    context.restoreGState()

    // Subtle border
    context.saveGState()
    context.addPath(bgPath)
    context.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.14))
    context.setLineWidth(max(1.0, size * 0.012))
    context.strokePath()
    context.restoreGState()

    // Viewfinder corner brackets (white)
    let frameInset = size * 0.27
    let frameRect = CGRect(x: frameInset, y: frameInset, width: size - frameInset * 2, height: size - frameInset * 2)
    let arm = frameRect.width * 0.28
    let strokeWidth = max(1.5, size * 0.055)
    let bracketRadius = strokeWidth * 0.45

    context.saveGState()
    context.setStrokeColor(CGColor(red: 0.97, green: 0.98, blue: 1.0, alpha: 1.0))
    context.setLineWidth(strokeWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)

    let minX = frameRect.minX
    let maxX = frameRect.maxX
    let minY = frameRect.minY
    let maxY = frameRect.maxY

    // Top-left
    let tl = CGMutablePath()
    tl.move(to: CGPoint(x: minX, y: maxY - arm))
    tl.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX + arm, y: maxY), radius: bracketRadius)
    tl.addLine(to: CGPoint(x: minX + arm, y: maxY))
    context.addPath(tl)
    context.strokePath()

    // Top-right
    let tr = CGMutablePath()
    tr.move(to: CGPoint(x: maxX - arm, y: maxY))
    tr.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: maxX, y: maxY - arm), radius: bracketRadius)
    tr.addLine(to: CGPoint(x: maxX, y: maxY - arm))
    context.addPath(tr)
    context.strokePath()

    // Bottom-left
    let bl = CGMutablePath()
    bl.move(to: CGPoint(x: minX, y: minY + arm))
    bl.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: minX + arm, y: minY), radius: bracketRadius)
    bl.addLine(to: CGPoint(x: minX + arm, y: minY))
    context.addPath(bl)
    context.strokePath()

    // Bottom-right
    let br = CGMutablePath()
    br.move(to: CGPoint(x: maxX - arm, y: minY))
    br.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: minY + arm), radius: bracketRadius)
    br.addLine(to: CGPoint(x: maxX, y: minY + arm))
    context.addPath(br)
    context.strokePath()
    context.restoreGState()

    // Center record dot (vibrant coral-red #EF4444)
    let dotRadius = size * 0.085
    let dotRect = CGRect(
        x: size * 0.5 - dotRadius,
        y: size * 0.5 - dotRadius,
        width: dotRadius * 2,
        height: dotRadius * 2
    )
    context.saveGState()
    context.setShadow(
        offset: .zero,
        blur: size * 0.04,
        color: CGColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 0.65)
    )
    context.setFillColor(CGColor(red: 0.94, green: 0.27, blue: 0.27, alpha: 1.0))
    context.fillEllipse(in: dotRect)
    context.restoreGState()

    guard let cgImage = context.makeImage() else {
        fatalError("Failed to create CGImage")
    }
    return cgImage
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2)
    }
}

let fm = FileManager.default
try fm.createDirectory(atPath: outputIconsetPath, withIntermediateDirectories: true)
try fm.createDirectory(atPath: assetsAppIconsetPath, withIntermediateDirectories: true)

let specs: [(base: Int, scale: Int, name: String)] = [
    (16, 1, "icon_16x16.png"),
    (16, 2, "icon_16x16@2x.png"),
    (32, 1, "icon_32x32.png"),
    (32, 2, "icon_32x32@2x.png"),
    (128, 1, "icon_128x128.png"),
    (128, 2, "icon_128x128@2x.png"),
    (256, 1, "icon_256x256.png"),
    (256, 2, "icon_256x256@2x.png"),
    (512, 1, "icon_512x512.png"),
    (512, 2, "icon_512x512@2x.png")
]

for spec in specs {
    let px = spec.base * spec.scale
    let img = renderIcon(pixelSize: px)
    let iconsetURL = URL(fileURLWithPath: outputIconsetPath).appendingPathComponent(spec.name)
    let assetURL = URL(fileURLWithPath: assetsAppIconsetPath).appendingPathComponent(spec.name)
    try writePNG(img, to: iconsetURL)
    try writePNG(img, to: assetURL)
}

let contentsJSON = """
{
  "images" : [
    { "filename" : "icon_16x16.png", "idiom" : "mac", "scale" : "1x", "size" : "16x16" },
    { "filename" : "icon_16x16@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "16x16" },
    { "filename" : "icon_32x32.png", "idiom" : "mac", "scale" : "1x", "size" : "32x32" },
    { "filename" : "icon_32x32@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "32x32" },
    { "filename" : "icon_128x128.png", "idiom" : "mac", "scale" : "1x", "size" : "128x128" },
    { "filename" : "icon_128x128@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "128x128" },
    { "filename" : "icon_256x256.png", "idiom" : "mac", "scale" : "1x", "size" : "256x256" },
    { "filename" : "icon_256x256@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "256x256" },
    { "filename" : "icon_512x512.png", "idiom" : "mac", "scale" : "1x", "size" : "512x512" },
    { "filename" : "icon_512x512@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "512x512" }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try contentsJSON.write(
    to: URL(fileURLWithPath: assetsAppIconsetPath).appendingPathComponent("Contents.json"),
    atomically: true,
    encoding: .utf8
)

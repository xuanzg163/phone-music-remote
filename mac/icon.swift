#!/usr/bin/swift
// Rebuild with "swift icon.swift" from the mac directory. No window server needed.
import Foundation
import CoreGraphics
import ImageIO

enum IconError: Error { case render, encode, iconutil }
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [CGFloat((rgb >> 16) & 255) / 255,
                      CGFloat((rgb >> 8) & 255) / 255,
                      CGFloat(rgb & 255) / 255, alpha]
    return CGColor(colorSpace: space, components: components)!
}

func drawIcon(_ px: Int) throws -> CGImage {
    guard let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw IconError.render }
    let p = CGFloat(px) / 1024
    c.scaleBy(x: p, y: p)
    c.setAllowsAntialiasing(true)
    c.setShouldAntialias(true)
    let body = CGMutablePath()
    // Continuous curves through the corners of a standard 824-point macOS tile.
    body.move(to: CGPoint(x: 100, y: 402))
    body.addCurve(to: CGPoint(x: 402, y: 100), control1: CGPoint(x: 100, y: 173),
                  control2: CGPoint(x: 173, y: 100))
    body.addLine(to: CGPoint(x: 622, y: 100))
    body.addCurve(to: CGPoint(x: 924, y: 402), control1: CGPoint(x: 851, y: 100),
                  control2: CGPoint(x: 924, y: 173))
    body.addLine(to: CGPoint(x: 924, y: 622))
    body.addCurve(to: CGPoint(x: 622, y: 924), control1: CGPoint(x: 924, y: 851),
                  control2: CGPoint(x: 851, y: 924))
    body.addLine(to: CGPoint(x: 402, y: 924))
    body.addCurve(to: CGPoint(x: 100, y: 622), control1: CGPoint(x: 173, y: 924),
                  control2: CGPoint(x: 100, y: 851))
    body.closeSubpath()

    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -15*p), blur: 30*p, color: color(0x180602, 0.28))
    c.addPath(body)
    c.setFillColor(color(0xf55450))
    c.fillPath()
    c.restoreGState()
    c.addPath(body)
    c.clip()
    let background = CGGradient(colorsSpace: space,
        colors: [color(0xff9081), color(0xff6c62), color(0xf3404d)] as CFArray,
        locations: [0, 0.42, 1])!
    let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    c.drawLinearGradient(background, start: CGPoint(x: 415, y: 932), end: CGPoint(x: 616, y: 90), options: extend)

    // Soft inner rim, restricted to the top and sides.
    if px >= 64 {
        c.saveGState()
        c.addPath(body)
        c.setLineWidth(12)
        c.replacePathWithStrokedPath()
        c.clip()
        let rim = CGGradient(colorsSpace: space, colors: [color(0xffffff,0.44),color(0xffffff,0)] as CFArray,
                             locations: [0,1])!
        c.drawLinearGradient(rim,start: CGPoint(x: 512,y: 924),end: CGPoint(x: 512,y: 300),options: extend)
        c.restoreGState()
    }

    // The five rounded strokes of the web logo. Slightly heavier for menu-size icons.
    let bars: [(CGFloat, CGFloat, CGFloat)] = [(13,28,37),(22,20,44),(32,12,52),(42,22,42),(51,26,38)]
    let wave = CGMutablePath()
    let width: CGFloat = px <= 32 ? 80 : 70
    for (x, y1, y2) in bars {
        let center = 512 + (x - 32) * 13.2
        let bottom = 512 - (y2 - 32) * 12.6
        let rect = CGRect(x: center - width/2, y: bottom - width/2,
                          width: width, height: (y2 - y1) * 12.6 + width)
        wave.addRoundedRect(in: rect,cornerWidth: width/2,cornerHeight: width/2)
    }
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -8*p), blur: 16*p, color: color(0x920f23, 0.23))
    c.addPath(wave)
    c.setFillColor(color(0xffffff))
    c.fillPath()
    c.restoreGState()
    guard let image = c.makeImage() else { throw IconError.render }
    return image
}

func makeIcon() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let set = directory.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try fm.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    for logicalSize in [16, 32, 128, 256, 512] {
        for factor in 1...2 {
            let suffix = factor == 2 ? "@2x" : ""
            let name = "icon_\(logicalSize)x\(logicalSize)\(suffix).png"
            let url = set.appendingPathComponent(name)
            let image = try drawIcon(logicalSize * factor)
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
                else { throw IconError.encode }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw IconError.encode }
        }
    }
    let bundle = directory.appendingPathComponent("AppIcon.icns")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", set.path, "-o", bundle.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw IconError.iconutil }
    let target = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AppIcon.icns")
    try Data(contentsOf: bundle).write(to: target, options: .atomic)
    print(target.path)
}
try makeIcon()

import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift gen-icon.swift <output_iconset_dir>\n", stderr)
    exit(2)
}

let outDir = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(px: Int) -> Data {
    let size = NSSize(width: px, height: px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = size

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let s = CGFloat(px)
    let inset = s * 0.095
    let box = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = box.width * 0.225

    // Soft drop shadow beneath dark Lucid Indigo squircle
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.015),
        blur: s * 0.035,
        color: NSColor(calibratedWhite: 0, alpha: 0.38).cgColor
    )
    let bgPath = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
    NSColor(calibratedRed: 0.043, green: 0.051, blue: 0.071, alpha: 1.0).setFill() // #0B0D12
    bgPath.fill()
    ctx.restoreGState()

    // Subtle vertical dark surface gradient + indigo border + inner rim
    ctx.saveGState()
    bgPath.addClip()
    let gradColors = [
        NSColor(calibratedRed: 0.098, green: 0.118, blue: 0.165, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.043, green: 0.051, blue: 0.071, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.5, y: box.maxY),
            end: CGPoint(x: s * 0.5, y: box.minY),
            options: []
        )
    }

    let rimPath = NSBezierPath(
        roundedRect: box.insetBy(dx: s * 0.012, dy: s * 0.012),
        xRadius: radius * 0.92,
        yRadius: radius * 0.92
    )
    rimPath.lineWidth = max(1.0, s * 0.014)
    NSColor(calibratedRed: 0.949, green: 0.957, blue: 0.973, alpha: 0.10).setStroke()
    rimPath.stroke()
    ctx.restoreGState()

    // Outer indigo border (#6895FF @ 55%)
    bgPath.lineWidth = max(1.0, s * 0.023)
    NSColor(calibratedRed: 0.408, green: 0.584, blue: 1.0, alpha: 0.55).setStroke()
    bgPath.stroke()

    // Emerald battery arc (#34D399) hugging the lower-right / outer ring
    let arcCenter = CGPoint(x: box.midX, y: box.midY)
    let arcRadius = box.width * 0.325
    let trackPath = NSBezierPath()
    trackPath.appendArc(withCenter: arcCenter, radius: arcRadius, startAngle: 0, endAngle: 360)
    trackPath.lineWidth = max(1.2, s * 0.036)
    NSColor(calibratedRed: 0.408, green: 0.584, blue: 1.0, alpha: 0.14).setStroke()
    trackPath.stroke()

    let emeraldArc = NSBezierPath()
    emeraldArc.appendArc(withCenter: arcCenter, radius: arcRadius, startAngle: 225, endAngle: 45, clockwise: false)
    emeraldArc.lineCapStyle = .round
    emeraldArc.lineWidth = max(1.2, s * 0.038)
    NSColor(calibratedRed: 0.204, green: 0.827, blue: 0.600, alpha: 0.95).setStroke() // #34D399
    emeraldArc.stroke()

    // Center indigo bolt/plug SF Symbol (#6895FF)
    let symPointSize = box.width * 0.34
    let indigo = NSColor(calibratedRed: 0.408, green: 0.584, blue: 1.0, alpha: 1.0)
    let cfg = NSImage.SymbolConfiguration(pointSize: symPointSize, weight: .bold)
        .applying(.init(paletteColors: [indigo]))
    if let sym = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
        let symSize = sym.size
        let targetRect = NSRect(
            x: box.midX - symSize.width / 2.0,
            y: box.midY - symSize.height / 2.0,
            width: symSize.width,
            height: symSize.height
        )
        ctx.saveGState()
        ctx.setShadow(
            offset: .zero,
            blur: s * 0.045,
            color: NSColor(calibratedRed: 0.408, green: 0.584, blue: 1.0, alpha: 0.40).cgColor
        )
        sym.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        ctx.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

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

for (name, px) in specs {
    let data = renderIcon(px: px)
    try data.write(to: URL(fileURLWithPath: (outDir as NSString).appendingPathComponent(name)))
}

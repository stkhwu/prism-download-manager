import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = side * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)!
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                xRadius: 193, yRadius: 193)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 20,
                      color: NSColor.black.withAlphaComponent(0.28).cgColor)
        NSColor.systemIndigo.setFill()
        tile.fill()
        ctx.restoreGState()
        NSGradient(colors: [NSColor(srgbRed: 0.26, green: 0.14, blue: 0.75, alpha: 1),
                            NSColor(srgbRed: 0.39, green: 0.34, blue: 0.97, alpha: 1),
                            NSColor(srgbRed: 0.49, green: 0.64, blue: 1.0, alpha: 1)])!.draw(in: tile, angle: 67)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(n < 64 ? 62 : 51)
        ctx.translateBy(x: 512, y: 512)
        for _ in 0..<2 {
            ctx.move(to: CGPoint(x: -272, y: 19))
            ctx.addCurve(to: CGPoint(x: 199, y: 186), control1: CGPoint(x: -256, y: 259), control2: CGPoint(x: 38, y: 361))
            ctx.addLine(to: CGPoint(x: 218, y: 164))
            ctx.addLine(to: CGPoint(x: 218, y: 287))
            ctx.move(to: CGPoint(x: 218, y: 164))
            ctx.addLine(to: CGPoint(x: 93, y: 164))
            ctx.strokePath()
            ctx.rotate(by: .pi)
        }
        ctx.setLineWidth(n < 64 ? 64 : 55)
        ctx.move(to: CGPoint(x: 0, y: 119))
        ctx.addLine(to: CGPoint(x: 0, y: -114))
        ctx.move(to: CGPoint(x: -101, y: -20))
        ctx.addLine(to: CGPoint(x: 0, y: -121))
        ctx.addLine(to: CGPoint(x: 101, y: -20))
        ctx.strokePath()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try image.representation(using: .png, properties: [:])!.write(
            to: out.appendingPathComponent("icon_\(side)x\(side)\(suffix).png"))
    }
}

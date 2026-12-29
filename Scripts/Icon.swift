import AppKit

// Older Xcode versions can render the same vector layers without Icon Composer.
let assets = URL(fileURLWithPath: "Resources/AppIcon.icon/Assets")
let loop = NSImage(contentsOf: assets.appendingPathComponent("Loop.svg"))!
let nib = NSImage(contentsOf: assets.appendingPathComponent("Nib.svg"))!
loop.cacheMode = .never
nib.cacheMode = .never
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for point in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = point * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let ctx = NSGraphicsContext.current!.cgContext
        let unit = CGFloat(pixels) / 1024
        ctx.scaleBy(x: unit, y: unit)
        let tile = NSBezierPath(roundedRect: NSRect(x: 98, y: 98, width: 828, height: 828), xRadius: 196, yRadius: 196)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -17 * unit), blur: 32 * unit,
                      color: NSColor.black.withAlphaComponent(0.25).cgColor)
        let blue = NSColor(srgbRed: 0.027, green: 0.494, blue: 1, alpha: 1)
        let ink = NSColor(srgbRed: 0.071, green: 0.078, blue: 0.561, alpha: 1)
        ink.setFill()
        tile.fill()
        ctx.restoreGState()
        NSGradient(colors: [blue, ink])!.draw(in: tile, angle: -90)
        NSColor.white.withAlphaComponent(0.28).setStroke()
        tile.lineWidth = 7
        tile.stroke()
        loop.draw(in: tile.bounds)
        nib.draw(in: tile.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(point)x\(point)" + (scale == 1 ? "" : "@2x") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
    }
}

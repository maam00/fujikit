// Draw the aperture mark into each size at its native resolution.
import AppKit
let output = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = base * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let g = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = g
        let c = g.cgContext
        c.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
        let box = CGRect(x: 92, y: 92, width: 840, height: 840)
        c.addPath(CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil))
        c.setFillColor(NSColor(white: 0.097, alpha: 1).cgColor)
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: NSColor.black.withAlphaComponent(0.36).cgColor)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.translateBy(x: 512, y: 512)
        for i in 0..<6 {
            c.setFillColor(NSColor(calibratedRed: 1, green: 0.80 - 0.065 * CGFloat(i),
                                   blue: 0.42 - 0.057 * CGFloat(i), alpha: 1).cgColor)
            c.move(to: CGPoint(x: 124, y: 63))
            c.addLine(to: CGPoint(x: 124, y: -262))
            c.addArc(center: .zero, radius: 295, startAngle: -1.13, endAngle: -0.15, clockwise: false)
            c.closePath()
            c.fillPath()
            c.rotate(by: .pi / 3)
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}

import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

enum PrintStyle: String, CaseIterable {
    case matte = "Story · Matte", fill = "Story · Fill", post = "Post · 4×5", spread = "Magazine · PDF"

    var size: CGSize {
        switch self {
        case .matte, .fill: CGSize(width: 1080, height: 1920)
        case .post: CGSize(width: 1080, height: 1350)
        case .spread: CGSize(width: 1440, height: 900)
        }
    }

    func imageRect(_ image: CGSize, in box: CGRect) -> CGRect {
        let x = box.width / image.width, y = box.height / image.height
        let scale = self == .fill ? max(x, y) : min(x, y)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: box.midX - w/2, y: box.midY - h/2, width: w, height: h)
    }

    static func thumbnail(_ url: URL, pixels: Int) throws -> CGImage {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw Failure("Could not decode \(url.lastPathComponent). Select a valid JPEG or PNG.")
        }
        return image
    }

    // Draw pixels into a fresh canvas. Never copy GPS, EXIF or source filenames into layouts.
    func draw(_ urls: [URL], into ctx: CGContext) throws {
        let canvas = CGRect(origin: .zero, size: size)
        let paper = self == .spread || self == .post
        ctx.setFillColor(gray: paper ? 0.965 : 0.048, alpha: 1)
        ctx.fill(canvas)
        ctx.interpolationQuality = .high
        for (i, url) in urls.enumerated() {
            var box = canvas
            if urls.count == 2 {
                box.size.width /= 2
                box.origin.x = CGFloat(i) * box.width
            }
            let margin: CGFloat = self == .fill ? 0 : (self == .spread ? 42 : 24)
            let photo = try Self.thumbnail(url, pixels: self == .spread ? 3600 : 3072)
            ctx.draw(photo, in: imageRect(CGSize(width: photo.width, height: photo.height),
                                         in: box.insetBy(dx: margin, dy: margin)))
        }
    }

    func export(_ urls: [URL], parent: URL) throws -> URL {
        guard !urls.isEmpty else { throw Failure("Pick a photograph first.") }
        let dir = try Session.newFolder(in: parent, prefix: "FujiKit")
        if self == .spread {
            var media = CGRect(origin: .zero, size: size)
            let file = dir.appendingPathComponent("Spreads.pdf")
            guard let ctx = CGContext(file as CFURL, mediaBox: &media, nil) else { throw Failure("Cannot create PDF.") }
            defer { ctx.closePDF() }
            for i in stride(from: 0, to: urls.count, by: 2) {
                ctx.beginPDFPage(nil)
                defer { ctx.endPDFPage() }
                try autoreleasepool { try draw(Array(urls[i..<min(i+2,urls.count)]), into: ctx) }
            }
        } else {
            for (i,url) in urls.enumerated() {
                try autoreleasepool {
                    let file = dir.appendingPathComponent(String(format: "%02d.jpg", i+1))
                    guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                          let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
                    else { throw Failure("Cannot create the output JPEG.") }
                    try draw([url], into: ctx)
                    guard let result = ctx.makeImage() else { throw Failure("Unable to draw the layout.") }
                    CGImageDestinationAddImage(output, result, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
                    guard CGImageDestinationFinalize(output) else { throw Failure("Could not save the layout. Check free disk space.") }
                }
            }
        }
        return dir
    }
}

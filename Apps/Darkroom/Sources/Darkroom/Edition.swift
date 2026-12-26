import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// A finished PDF spread per page, plus one uncropped social frame per photograph.
enum Edition {
    private static let paper = CGColor(srgbRed: 0.962, green: 0.95, blue: 0.927, alpha: 1)
    private static let ink = CGColor(srgbRed: 0.105, green: 0.098, blue: 0.09, alpha: 1)
    private static let spread = CGRect(x: 0, y: 0, width: 1080, height: 720)

    static func export(_ urls: [URL], title: String, into folder: URL,
                       progress: @Sendable (String) async -> Void) async throws {
        try Task.checkCancellation()
        guard (1...20).contains(urls.count) else { throw Failure("Choose between 1 and 20 photographs.") }
        let fm = FileManager.default
        let items = ["Magazine.pdf", "Carousel", "Stories"]
        guard !items.contains(where: { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }) else {
            throw Failure("Choose a fresh folder for this edition.")
        }
        let work = try Session.newFolder(in: folder, prefix: ".Edition")
        defer { try? fm.removeItem(at: work) }
        for name in items.dropFirst() {
            try fm.createDirectory(at: work.appendingPathComponent(name), withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
        let cleaned = title.prefix(120).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let heading = cleaned.isEmpty ? "Photographs" : cleaned
        await progress("Sequencing \(urls.count) photographs…")
        let ratios = try urls.map { url in
            try Task.checkCancellation()
            return try autoreleasepool {
                let thumb = try PrintStyle.thumbnail(url, pixels: 128)
                return CGFloat(thumb.width) / CGFloat(thumb.height)
            }
        }
        let pages = sequence(ratios)
        let pdf = work.appendingPathComponent(items[0])
        var media = spread
        guard let context = CGContext(pdf as CFURL, mediaBox: &media, nil) else {
            throw Failure("Could not start the magazine.")
        }
        do {
            defer { context.closePDF() }
            for (page, indices) in pages.enumerated() {
                try Task.checkCancellation()
                await progress("Magazine · spread \(page + 1) of \(pages.count)")
                context.beginPDFPage(nil)
                defer { context.endPDFPage() }
                let closing = page > 0 && page == pages.count - 1
                let color = closing ? paper : ink
                fill(context, spread, closing ? ink : paper)
                if page == 0 {
                    let count = urls.count == 1 ? "ONE PHOTOGRAPH" : "\(urls.count) PHOTOGRAPHS"
                    label(count, in: context, x: 56, y: 638, size: 11, color: ink)
                    rule(context, x: 56, y: 614, width: 46, color: ink)
                    headline(heading, in: context, box: CGRect(x: 53, y: 166, width: 440, height: 395),
                             size: 83, color: ink)
                }
                label(String(format: "%02d", page + 1), in: context, x: 1015, y: 26, size: 12, color: color)
                for index in indices {
                    try Task.checkCancellation()
                    await progress("Preparing photograph \(index + 1) of \(urls.count)")
                    try autoreleasepool {
                        let photo = try PrintStyle.thumbnail(urls[index], pixels: 2800)
                        let box = plate(page: page, indices: indices, index: index, ratios: ratios)
                        let frame = fitted(photo, in: box)
                        context.interpolationQuality = .high
                        context.draw(try printImage(photo), in: frame)
                        label(String(format: "PL.   %02d", index + 1), in: context, x: frame.minX,
                              y: frame.minY - 23, size: 9, color: color)
                        for story in [false, true] {
                            try Task.checkCancellation()
                            let file = work.appendingPathComponent(story ? "Stories" : "Carousel")
                                .appendingPathComponent(String(format: "%02d.jpg", index + 1))
                            try social(photo, title: heading, index: index, count: urls.count, story: story, to: file)
                        }
                    }
                }
            }
        }
        guard let book = CGPDFDocument(pdf as CFURL), book.numberOfPages == pages.count else {
            throw Failure("Could not finish the magazine. Check available disk space.")
        }
        try Task.checkCancellation()
        for name in items {
            try fm.moveItem(at: work.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
    }

    /// Preserve the edit. Reserve the opener and closing image, pair adjacent verticals,
    /// and give landscapes a full spread after a diptych.
    static func sequence(_ ratios: [CGFloat]) -> [Range<Int>] {
        var pages: [Range<Int>] = []
        var i = 0
        while i < ratios.count {
            let pair = i > 0 && i + 2 < ratios.count &&
                (ratios[i] < 1.1 || (ratios[i+1] < 1.1 && pages.last?.count == 1)
                    || (pages.count % 3 == 1 && ratios[i] < 1.7 && ratios[i+1] < 1.7))
            let end = i + (pair ? 2 : 1)
            pages.append(i..<end)
            i = end
        }
        return pages
    }

    private static func plate(page: Int, indices: Range<Int>, index: Int, ratios: [CGFloat]) -> CGRect {
        if page == 0 { return CGRect(x: 513, y: 66, width: 526, height: 607) }
        if indices.count == 1 { return CGRect(x: 42, y: 66, width: 996, height: 612) }
        let left = index == indices.lowerBound
        let similar = (ratios[indices.lowerBound] < 1) == (ratios[indices.lowerBound + 1] < 1)
        let larger = similar ? left == page.isMultiple(of: 2) : ratios[index] >= 1
        let box = CGRect(x: left ? 0 : 540, y: 64, width: 540, height: 608)
        return box.insetBy(dx: larger ? 30 : 63, dy: larger ? 0 : 68)
    }

    private static func fitted(_ image: CGImage, in box: CGRect) -> CGRect {
        let scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    private static func fill(_ ctx: CGContext, _ box: CGRect, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.fill(box)
    }

    private static func rule(_ ctx: CGContext, x: CGFloat, y: CGFloat, width: CGFloat, color: CGColor) {
        fill(ctx, CGRect(x: x, y: y, width: width, height: 1), color)
    }

    private static func text(_ value: String, font: String, size: CGFloat, color: CGColor, kern: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
            .init(kCTForegroundColorAttributeName as String): color,
            .init(kCTKernAttributeName as String): kern
        ])
    }

    private static func label(_ value: String, in ctx: CGContext, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor) {
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(text(value, font: "HelveticaNeue-Medium", size: size,
                                                        color: color, kern: size * 0.17)), ctx)
    }

    private static func headline(_ value: String, in ctx: CGContext, box: CGRect, size: CGFloat, color: CGColor) {
        ctx.textMatrix = .identity
        let range = CFRange(location: 0, length: 0)
        let widest = value.split(separator: " ").map {
            let word = text(String($0), font: "Didot", size: size, color: color, kern: -0.02 * size)
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(word), nil, nil, nil)
        }.max() ?? 0
        var point = size * min(1, max(0.4, box.width / max(widest, 1)))
        while point >= 8 {
            let copy = text(value, font: "Didot", size: point, color: color, kern: -0.02 * point)
            let setter = CTFramesetterCreateWithAttributedString(copy)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, range, nil, box.size, nil)
            let rect = CGRect(x: box.minX, y: box.midY - fit.height / 2 - 2,
                              width: box.width, height: min(box.height, ceil(fit.height) + 4))
            let frame = CTFramesetterCreateFrame(setter, range, CGPath(rect: rect, transform: nil), nil)
            if CTFrameGetVisibleStringRange(frame).length == copy.length {
                CTFrameDraw(frame, ctx)
                return
            }
            point *= 0.9
        }
    }

    private static func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure("Could not allocate the print canvas.")
        }
        ctx.interpolationQuality = .high
        return ctx
    }

    /// Encode fresh pixels before embedding to keep camera metadata and filenames out of the PDF.
    private static func printImage(_ photo: CGImage) throws -> CGImage {
        let ctx = try bitmap(photo.width, photo.height)
        let box = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        fill(ctx, box, paper)
        ctx.draw(photo, in: box)
        let bytes = try encode(ctx)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure("Could not prepare a magazine plate.") }
        return image
    }

    private static func encode(_ ctx: CGContext) throws -> Data {
        let data = NSMutableData()
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure("Could not prepare the JPEG.") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure("Could not finish the JPEG.") }
        return data as Data
    }

    private static func social(_ photo: CGImage, title: String, index: Int, count: Int, story: Bool, to file: URL) throws {
        let height = story ? 1920 : 1350
        let ctx = try bitmap(1080, height)
        let background = story ? ink : paper, color = story ? paper : ink
        let box = CGRect(x: 0, y: 0, width: 1080, height: height)
        fill(ctx, box, background)
        let plate = box.insetBy(dx: 52, dy: story ? 272 : 134)
        let image = fitted(photo, in: plate)
        ctx.draw(photo, in: image)
        let y = image.minY - 66
        headline(title, in: ctx, box: CGRect(x: 52, y: y - 32, width: 774, height: 88),
                 size: 48, color: color)
        label(String(format: "%02d   /   %02d", index + 1, count), in: ctx, x: 862, y: y, size: 22, color: color)
        try encode(ctx).write(to: file, options: .withoutOverwriting)
    }
}

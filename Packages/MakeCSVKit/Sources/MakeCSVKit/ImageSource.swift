import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One page to recognize: an image file, or one page of a PDF.
public struct ImageItem: Sendable, Hashable, Identifiable {
    public var url: URL
    public var pageIndex: Int
    public var id: String { "\(url.path)#\(pageIndex)" }

    public init(url: URL, pageIndex: Int = 0) {
        self.url = url; self.pageIndex = pageIndex
    }

    public var displayName: String {
        pageIndex == 0 && !ImageLoader.isPDF(url) ? url.lastPathComponent : "\(url.lastPathComponent), page \(pageIndex + 1)"
    }
}

public enum ImageLoader {
    public static let supportedTypes: [UTType] = [.png, .jpeg, .heic, .heif, .webP, .tiff, .gif, .bmp, .pdf, .image]

    public static let supportedSummary = "PNG, JPEG, HEIC, WebP, TIFF, GIF, BMP and PDF"

    public static func isPDF(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .pdf)) == true
            || url.pathExtension.lowercased() == "pdf"
    }

    public static func isSupported(_ url: URL) -> Bool {
        if isPDF(url) { return true }
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()) {
            return type.conforms(to: .image)
        }
        return false
    }

    /// Expands files and folders (recursively) into the pages to recognize, in Finder order.
    public static func items(from urls: [URL]) -> [ImageItem] {
        var result: [ImageItem] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let files = (FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )?.compactMap { $0 as? URL } ?? [])
                    .filter(isSupported)
                    .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                result += files.flatMap(pages(of:))
            } else if isSupported(url) {
                result += pages(of: url)
            }
        }
        return result
    }

    static func pages(of url: URL) -> [ImageItem] {
        if isPDF(url), let doc = CGPDFDocument(url as CFURL) {
            return (0..<doc.numberOfPages).map { ImageItem(url: url, pageIndex: $0) }
        }
        return [ImageItem(url: url)]
    }

    /// Decodes the full-resolution image. PDF pages are rendered at 300 dpi.
    public static func load(_ item: ImageItem) throws -> CGImage {
        if isPDF(item.url) { return try renderPDFPage(item) }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, options),
              CGImageSourceGetCount(source) > 0
        else { throw MakeCSVError.unreadableImage(item.url) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        // A tiny file can declare billions of pixels: check before decoding.
        if let w = properties?[kCGImagePropertyPixelWidth] as? Double, let h = properties?[kCGImagePropertyPixelHeight] as? Double,
           w * h > maxPixels {
            throw MakeCSVError.imageTooLarge(item.url)
        }
        let decode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, decode) else {
            throw MakeCSVError.unreadableImage(item.url)
        }
        // Photos are stored as the sensor saw them, with a note on which way is up.
        if let raw = properties?[kCGImagePropertyOrientation] as? UInt32, raw != 1, let orientation = CGImagePropertyOrientation(rawValue: raw),
           let upright = GPUImaging.shared.oriented(image, orientation) {
            return upright
        }
        return image
    }

    /// Largest image decoded: 600 megapixels, about 2.4 GB in memory.
    static let maxPixels = 600_000_000.0

    /// Pixel size without decoding.
    public static func pixelSize(_ item: ImageItem) -> CGSize? {
        if isPDF(item.url) {
            guard let page = CGPDFDocument(item.url as CFURL)?.page(at: item.pageIndex + 1) else { return nil }
            return pdfLayout(page).map { CGSize(width: $0.width, height: $0.height) }
        }
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: w, height: h)
    }

    static let pdfScale = 300.0 / 72.0
    /// Largest PDF page rendered. Bigger pages (posters, or a page size that makes no sense) get fewer dots per inch.
    static let maxPDFPixels = 200_000_000.0

    /// The pixel size and scale of a page as it is shown, rotation included. Nil when its size isn't usable.
    static func pdfLayout(_ page: CGPDFPage) -> (width: Int, height: Int, scale: Double)? {
        let box = page.getBoxRect(.cropBox)
        let sideways = page.rotationAngle % 180 != 0
        let w = sideways ? box.height : box.width, h = sideways ? box.width : box.height
        guard w.isFinite, h.isFinite, w > 0, h > 0, w < 1e6, h < 1e6 else { return nil }
        let scale = min(pdfScale, (maxPDFPixels / (w * h)).squareRoot())
        return (max(1, Int((w * scale).rounded())), max(1, Int((h * scale).rounded())), scale)
    }

    static func renderPDFPage(_ item: ImageItem) throws -> CGImage {
        guard let page = CGPDFDocument(item.url as CFURL)?.page(at: item.pageIndex + 1), let layout = pdfLayout(page) else {
            throw MakeCSVError.unreadableImage(item.url)
        }
        guard let ctx = CGContext(
            data: nil, width: layout.width, height: layout.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw MakeCSVError.unreadableImage(item.url) }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
        ctx.scaleBy(x: layout.scale, y: layout.scale)
        // Maps the page's crop box, turned the way the page asks, onto the page at its own size.
        let shown = CGRect(x: 0, y: 0, width: Double(layout.width) / layout.scale, height: Double(layout.height) / layout.scale)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: shown, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { throw MakeCSVError.unreadableImage(item.url) }
        return image
    }
}

/// GPU image work (Lanczos upscaling, crops) through Core Image on Metal.
public final class GPUImaging: @unchecked Sendable {
    public static let shared = GPUImaging()

    private let context: CIContext

    private init() {
        context = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: false,
            .highQualityDownsample: true,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        ])
    }

    /// The image turned upright.
    func oriented(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> CGImage? {
        let ci = CIImage(cgImage: image).oriented(orientation)
        return context.createCGImage(ci, from: ci.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Crops `rect` (top-left pixel coordinates) and scales the crop by `scale` with Lanczos resampling.
    public func render(_ image: CGImage, crop rect: Box? = nil, scale: Double) -> CGImage? {
        var ci = CIImage(cgImage: image)
        let fullH = Double(image.height)
        if let rect {
            // Core Image's origin is the bottom left.
            let r = CGRect(x: rect.minX, y: fullH - rect.maxY, width: rect.width, height: rect.height)
                .integral.intersection(ci.extent)
            guard !r.isEmpty else { return nil }
            ci = ci.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        }
        if abs(scale - 1) > 0.001 {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(scale, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            guard let out = f.outputImage else { return nil }
            ci = out
        }
        let extent = ci.extent.integral
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        return context.createCGImage(ci, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

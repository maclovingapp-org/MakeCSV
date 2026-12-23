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
        let decode = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, decode) else {
            throw MakeCSVError.unreadableImage(item.url)
        }
        return image
    }

    /// Pixel size without decoding.
    public static func pixelSize(_ item: ImageItem) -> CGSize? {
        if isPDF(item.url) {
            guard let page = CGPDFDocument(item.url as CFURL)?.page(at: item.pageIndex + 1) else { return nil }
            let r = page.getBoxRect(.cropBox)
            return CGSize(width: r.width * pdfScale, height: r.height * pdfScale)
        }
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: w, height: h)
    }

    static let pdfScale = 300.0 / 72.0

    static func renderPDFPage(_ item: ImageItem) throws -> CGImage {
        guard let page = CGPDFDocument(item.url as CFURL)?.page(at: item.pageIndex + 1) else {
            throw MakeCSVError.unreadableImage(item.url)
        }
        let rect = page.getBoxRect(.cropBox)
        let w = Int((rect.width * pdfScale).rounded()), h = Int((rect.height * pdfScale).rounded())
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw MakeCSVError.unreadableImage(item.url) }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: pdfScale, y: pdfScale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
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

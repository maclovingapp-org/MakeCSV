import Foundation

public enum BatchEvent: Sendable {
    case started(index: Int)
    case finished(index: Int, ImageExtraction)
    case failed(index: Int, String)
}

/// Recognizes many images at once. Several images run in parallel (each one already spreads its own work over
/// the GPU, Neural Engine and CPU cores); a pixel budget keeps memory in check with very large images.
public enum BatchExtractor {
    /// Images in flight at once.
    public static var maxConcurrentImages: Int { max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 3)) }

    /// Decoded pixels allowed in flight (an RGBA pixel is 4 bytes; 400 MP is about 1.6 GB of image data).
    static let pixelBudget: Double = 400_000_000

    /// Reads one image, and once more after a pause if the system's recognizer failed. MakeCSV's own errors (not
    /// an image, no text) are final and not retried.
    static func extractRetrying(_ item: ImageItem, options: ExtractionOptions) async throws -> ImageExtraction {
        do {
            return try await Extractor.extract(item, options: options)
        } catch let error as MakeCSVError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try await Task.sleep(for: .seconds(2))
            return try await Extractor.extract(item, options: options)
        }
    }

    public static func run(_ items: [ImageItem], options: ExtractionOptions,
                           onEvent: @escaping @Sendable (BatchEvent) -> Void) async {
        let sizes = items.map { ImageLoader.pixelSize($0).map { Double($0.width * $0.height) } ?? 4_000_000 }
        await withTaskGroup(of: (Int, Double).self) { group in
            var next = 0
            var inFlight = 0
            var pixels = 0.0
            func canStart(_ i: Int) -> Bool {
                inFlight == 0 || (inFlight < maxConcurrentImages && pixels + sizes[i] <= pixelBudget)
            }
            while next < items.count || inFlight > 0 {
                while next < items.count, canStart(next), !Task.isCancelled {
                    let i = next
                    next += 1
                    inFlight += 1
                    pixels += sizes[i]
                    let item = items[i]
                    group.addTask {
                        onEvent(.started(index: i))
                        do {
                            let result = try await extractRetrying(item, options: options)
                            onEvent(.finished(index: i, result))
                        } catch is CancellationError {
                            onEvent(.failed(index: i, "Cancelled"))
                        } catch let error as MakeCSVError {
                            onEvent(.failed(index: i, error.localizedDescription))
                        } catch {
                            // Vision's own errors ("CRImageReaderError error 1") mean nothing to a reader.
                            onEvent(.failed(index: i, "macOS’s text recognizer couldn’t read this screenshot. Try again."))
                        }
                        return (i, sizes[i])
                    }
                }
                guard let (_, size) = await group.next() else { break }
                inFlight -= 1
                pixels -= size
                if Task.isCancelled { group.cancelAll() }
            }
        }
    }
}

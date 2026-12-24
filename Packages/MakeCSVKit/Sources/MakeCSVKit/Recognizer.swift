import CoreGraphics
import Foundation
import Vision

/// How thorough recognition is. Every level reads the whole image; higher levels add passes.
public enum Thoroughness: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Three scales plus a re-read of every cell. The default.
    case maximum
    /// Two scales plus a re-read of uncertain cells only.
    case balanced

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .maximum: "Maximum accuracy"
        case .balanced: "Faster"
        }
    }
}

/// Which text recognizer reads the screenshots.
public enum RecognitionEngine: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Apple Vision reads everything; PaddleOCR breaks ties on cells Vision's readings disagree on. The default.
    case auto
    /// Apple Vision only.
    case vision
    /// PaddleOCR only, through the same passes, voting and cell checks.
    case paddle

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .auto: "Auto"
        case .vision: "Apple Vision"
        case .paddle: "PaddleOCR"
        }
    }
    public var detail: String {
        switch self {
        case .auto: "Apple Vision reads the screenshot. When its readings of a cell disagree, PaddleOCR reads that cell too."
        case .vision: "Only Apple’s text recognizer."
        case .paddle: "Only PaddleOCR, with the same checks."
        }
    }
}

public struct RecognitionOptions: Sendable, Hashable {
    public var thoroughness: Thoroughness = .maximum
    public var engine: RecognitionEngine = .auto
    /// Empty means automatic language detection.
    public var languages: [String] = []
    /// Largest side of one Vision tile, in pixels after scaling.
    public var maxTileSide: Int = 3200
    /// Set per image: small UI text reads best with Vision's automatic language detection on every read.
    var autoLanguageEverywhere = false

    public init(thoroughness: Thoroughness = .maximum, engine: RecognitionEngine = .auto, languages: [String] = []) {
        self.thoroughness = thoroughness; self.engine = engine; self.languages = languages
    }
}

/// A word as one pass read it, in source-image pixels.
struct RawWord: Sendable {
    var text: String
    var box: Box
    var visionConfidence: Float
    var pass: Int
}

/// Runs Vision text recognition on the Neural Engine, at several scales and in tiles, concurrently.
enum Recognizer {
    static let concurrency = max(2, ProcessInfo.processInfo.activeProcessorCount)

    /// One read of the whole image at `scale`. Upscaling is done per tile on the GPU, so the full upscaled
    /// image is never held in memory.
    static func read(_ image: CGImage, scale: Double, pass: Int, options: RecognitionOptions, lineHeightHint: Double?, autoLanguage: Bool = false) async throws -> [RawWord] {
        let w = Double(image.width), h = Double(image.height)
        let tileSide = Double(options.maxTileSide) / scale
        let overlap = max(256, (lineHeightHint ?? 24) * 6)
        let tiles = tileRects(width: w, height: h, side: tileSide, overlap: overlap)

        let words = try await withThrowingTaskGroup(of: [RawWord].self) { group in
            var results: [RawWord] = []
            var next = 0
            func add() {
                let tile = tiles[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return try await readTile(image, tile: tile, scale: scale, pass: pass, options: options, autoLanguage: autoLanguage)
                }
            }
            while next < tiles.count && next < concurrency { add() }
            while let words = try await group.next() {
                results += words
                if next < tiles.count { add() }
            }
            return results
        }
        // Tiles finish in any order; sort so every run is identical.
        return words.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
    }

    struct Tile: Sendable {
        var rect: Box
        /// Words whose centre falls here belong to this tile; the rest is overlap another tile owns.
        var core: Box
    }

    static func tileRects(width: Double, height: Double, side: Double, overlap: Double) -> [Tile] {
        func spans(_ length: Double) -> [(Double, Double, Double, Double)] {
            if length <= side { return [(0, length, 0, length)] }
            // Very large text asks for more overlap than a tile holds; the step must stay positive.
            let overlap = min(overlap, side / 2)
            let step = side - overlap
            let count = Int(ceil((length - overlap) / step))
            let realStep = (length - side) / Double(max(1, count - 1))
            let starts = (0..<count).map { Double($0) * realStep }
            let ends = starts.map { min(length, $0 + side) }
            return (0..<count).map { i in
                // Core boundaries sit in the middle of each overlap.
                let coreStart = i == 0 ? 0 : (starts[i] + ends[i - 1]) / 2
                let coreEnd = i == count - 1 ? length : (starts[i + 1] + ends[i]) / 2
                return (starts[i], ends[i], coreStart, coreEnd)
            }
        }
        var tiles: [Tile] = []
        for (y0, y1, cy0, cy1) in spans(height) {
            for (x0, x1, cx0, cx1) in spans(width) {
                tiles.append(Tile(
                    rect: Box(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                    core: Box(x: cx0, y: cy0, width: cx1 - cx0, height: cy1 - cy0)
                ))
            }
        }
        return tiles
    }

    static func readTile(_ image: CGImage, tile: Tile, scale: Double, pass: Int, options: RecognitionOptions, autoLanguage: Bool) async throws -> [RawWord] {
        let whole = tile.rect.width >= Double(image.width) && tile.rect.height >= Double(image.height)
        let input: CGImage?
        if whole && abs(scale - 1) < 0.001 {
            input = image
        } else if abs(scale - 1) < 0.001 {
            input = image.cropping(to: tile.rect.cgRect.integral)
        } else {
            input = GPUImaging.shared.render(image, crop: tile.rect, scale: scale)
        }
        guard let input else { return [] }
        let tileOrigin = CGPoint(x: tile.rect.cgRect.integral.minX, y: tile.rect.cgRect.integral.minY)
        let words = try await recognize(input, options: options, autoLanguage: autoLanguage)
        let size = CGSize(width: input.width, height: input.height)
        return words.compactMap { word in
            let r = word.rect.toImageCoordinates(size, origin: .upperLeft)
            let box = Box(
                x: tileOrigin.x + r.minX / scale, y: tileOrigin.y + r.minY / scale,
                width: r.width / scale, height: r.height / scale
            )
            guard tile.core.minX <= box.midX, box.midX < tile.core.maxX,
                  tile.core.minY <= box.midY, box.midY < tile.core.maxY
            else { return nil }
            return RawWord(text: word.text, box: box, visionConfidence: word.confidence, pass: pass)
        }
    }

    nonisolated(unsafe) private static var cachedLanguages: [Locale.Language]?
    private static let languageLock = NSLock()

    static func defaultLanguages(supported: [Locale.Language]) -> [Locale.Language] {
        languageLock.withLock {
            if let cachedLanguages { return cachedLanguages }
            var result: [Locale.Language] = []
            func add(_ identifier: String) {
                let wanted = Locale.Language(identifier: identifier)
                // Match on language and script; Vision lists regional variants such as en-US and zh-Hans.
                if let match = supported.first(where: { $0.minimalIdentifier == wanted.minimalIdentifier })
                    ?? supported.first(where: { $0.languageCode == wanted.languageCode && ($0.script == wanted.script || wanted.script == nil) }),
                   !result.contains(match) {
                    result.append(match)
                }
            }
            for id in Locale.preferredLanguages { add(id) }
            add("en-US")
            cachedLanguages = result
            return result
        }
    }

    struct VisionWord: Sendable {
        var text: String
        var rect: NormalizedRect
        var confidence: Float
    }

    /// Vision text recognition split into words with their own boxes.
    static func recognize(_ image: CGImage, options: RecognitionOptions, autoLanguage: Bool = false) async throws -> [VisionWord] {
        if options.engine == .paddle {
            try FaultInjection.shared.failIfArmed()
            return try await PaddleOCR.shared.recognize(image)
        }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction "fixes" emails, codes, names and numbers into dictionary words.
        request.usesLanguageCorrection = false
        request.minimumTextHeightFraction = 0
        // Automatic language detection sometimes picks a language whose letters replace digits ("2021" → "202lł"),
        // so the default is the Mac's own preferred languages, which Vision supports, plus English.
        let languages = options.languages.isEmpty ? Self.defaultLanguages(supported: request.supportedRecognitionLanguages) : options.languages.map { Locale.Language(identifier: $0) }
        if (autoLanguage || options.autoLanguageEverywhere) && options.languages.isEmpty {
            // One pass lets Vision detect the language: it reads some tiny UI text better, and its occasional
            // wrong-alphabet readings are outvoted by the other passes.
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = languages
        }
        let observations = try await performWithRetry(request, on: image)
        var words: [VisionWord] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let string = candidate.string
            var index = string.startIndex
            while index < string.endIndex {
                guard let start = string[index...].firstIndex(where: { !$0.isWhitespace }) else { break }
                let end = string[start...].firstIndex(where: \.isWhitespace) ?? string.endIndex
                let range = start..<end
                // When Vision has no box for the word, estimate it from the word's share of the line.
                let rect = candidate.boundingBox(for: range)?.boundingBox ?? proportionalBox(observation.boundingBox, string: string, range: range)
                // Full-width forms ("（571）") are the same characters as ASCII on screen.
                let text = String(string[range]).applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? String(string[range])
                words.append(VisionWord(text: text, rect: rect, confidence: candidate.confidence))
                index = end
            }
        }
        return words
    }

    /// Vision reads allowed at once across every image. Batches of many screenshots used to start hundreds of
    /// reads together, and Vision then failed some of them ("CRImageReaderError error 1").
    static let visionSlots = AsyncLimiter(max(4, min(12, ProcessInfo.processInfo.activeProcessorCount)))

    /// Runs one Vision read in a slot, retrying a failed read up to four more times with a growing pause (about 7 s in all). The
    /// failures seen under load are transient: the same image reads fine moments later.
    static func performWithRetry(_ request: RecognizeTextRequest, on image: CGImage) async throws -> [RecognizedTextObservation] {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await visionSlots.run {
                    try FaultInjection.shared.failIfArmed()
                    return try await request.perform(on: image)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempt += 1
                if attempt > 4 { throw error }
                try await Task.sleep(for: .milliseconds(250 * attempt * attempt))
            }
        }
    }

    static func proportionalBox(_ line: NormalizedRect, string: String, range: Range<String.Index>) -> NormalizedRect {
        let total = max(1, string.count)
        let start = string.distance(from: string.startIndex, to: range.lowerBound)
        let length = string.distance(from: range.lowerBound, to: range.upperBound)
        let x = line.origin.x + line.width * Double(start) / Double(total)
        let w = line.width * Double(length) / Double(total)
        return NormalizedRect(x: x, y: line.origin.y, width: w, height: line.height)
    }

    /// Reads a crop of the image, upscaled so text is about `targetHeight` pixels tall. Used to verify cells.
    static func readCrop(_ image: CGImage, crop: Box, textHeight: Double, targetHeight: Double, options: RecognitionOptions, autoLanguage: Bool = false) async throws -> [RawWord] {
        let scale = min(6, max(0.4, targetHeight / max(1, textHeight)))
        guard let input = GPUImaging.shared.render(image, crop: crop, scale: scale) else { return [] }
        let size = CGSize(width: input.width, height: input.height)
        return try await recognize(input, options: options, autoLanguage: autoLanguage).map { word in
            let r = word.rect.toImageCoordinates(size, origin: .upperLeft)
            return RawWord(
                text: word.text,
                box: Box(x: crop.minX + r.minX / scale, y: crop.minY + r.minY / scale, width: r.width / scale, height: r.height / scale),
                visionConfidence: word.confidence, pass: -1
            )
        }
    }
}

/// A counting semaphore for async work: at most `limit` closures run at once, the rest wait in order.
final class AsyncLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { self.limit = max(1, limit) }

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await work()
    }

    private func acquire() async {
        let acquired: Bool = lock.withLock {
            if running < limit { running += 1; return true }
            return false
        }
        if acquired { return }
        await withCheckedContinuation { continuation in
            let resumeNow: Bool = lock.withLock {
                // A slot may have opened between the two locks.
                if running < limit { running += 1; return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    private func release() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiters.isEmpty { running -= 1; return nil }
            return waiters.removeFirst()   // the slot passes straight to the next waiter
        }
        next?.resume()
    }
}

/// Test hook: makes the next `count` Vision reads fail the way an overloaded recognizer does.
final class FaultInjection: @unchecked Sendable {
    static let shared = FaultInjection()
    struct TransientFailure: Error {}
    private let lock = NSLock()
    private var remaining = 0
    func arm(_ count: Int) { lock.withLock { remaining = count } }
    func failIfArmed() throws {
        let fail: Bool = lock.withLock {
            if remaining > 0 { remaining -= 1; return true }
            return false
        }
        if fail { throw TransientFailure() }
    }
}

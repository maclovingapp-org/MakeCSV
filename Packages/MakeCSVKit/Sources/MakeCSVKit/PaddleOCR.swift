import CoreGraphics
import CoreML
import Foundation
import Vision

/// PaddleOCR PP-OCRv6 small (Apache-2.0), converted to Core ML (see Scripts/paddleocr): DB text detection, then CTC
/// recognition of each detected line. Returns words with boxes in the same form as Vision, so every pass, cell
/// re-read and empty-cell check can use it.
final class PaddleOCR: @unchecked Sendable {
    static let shared = PaddleOCR()

    /// Recognition input widths, one Core ML function each; a line is right-padded to the next one.
    static let widths = [80, 160, 320, 640, 1280, 2560]
    static let lineHeight = 48
    /// Detection settings from the model's inference.yml.
    static let binaryThreshold: Float = 0.2
    static let boxThreshold: Float = 0.45
    static let unclipRatio = 1.4
    /// The detector's input side is capped here; larger inputs are scaled down for detection only.
    static let detectionLimit = 3200
    /// Line height over ink height, to match Vision's word boxes.
    static let lineHeightFactor = 1.3

    private let lock = NSLock()
    private var detector: MLModel?
    private var recognizers: [Int: MLModel] = [:]
    private var loadError: Error?
    /// Index 0 is the CTC blank, then the model's characters, then a space.
    let characters: [String]

    /// Core ML runs the models on the Neural Engine; a few reads at once keep it busy without piling up memory.
    static let slots = AsyncLimiter(4)

    private static var directory: URL? { Bundle.module.url(forResource: "PaddleOCR", withExtension: nil) }

    private init() {
        var chars = ["<blank>"]
        if let url = Self.directory?.appendingPathComponent("characters.json"),
           let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            chars += list
        }
        chars.append(" ")
        characters = chars
    }

    private func configuration(function: String? = nil) -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        config.functionName = function
        return config
    }

    func detectorModel() throws -> MLModel {
        try lock.withLock {
            if let detector { return detector }
            guard let url = Self.directory?.appendingPathComponent("PaddleDet.mlmodelc") else { throw MakeCSVError.paddleUnavailable }
            let model = try MLModel(contentsOf: url, configuration: configuration())
            detector = model
            return model
        }
    }

    func recognizerModel(width: Int) throws -> MLModel {
        try lock.withLock {
            if let model = recognizers[width] { return model }
            guard let url = Self.directory?.appendingPathComponent("PaddleRec.mlmodelc") else { throw MakeCSVError.paddleUnavailable }
            let model = try MLModel(contentsOf: url, configuration: configuration(function: "w\(width)"))
            recognizers[width] = model
            return model
        }
    }

    // MARK: Reading

    /// Detects and reads every text line in `image`, split into words with their own boxes.
    func recognize(_ image: CGImage) async throws -> [Recognizer.VisionWord] {
        guard let pixels = RGBImage(image) else { return [] }
        let lines = try await detect(pixels)
        // The image's typical text height: a line of only "--" or "..." has almost no ink height of its own.
        let inkHeights = lines.compactMap { line -> Int? in
            let ink = InkProfile(pixels.cropped(line))
            guard let t = ink.lineTop, let b = ink.lineBottom else { return nil }
            return b - t
        }.sorted()
        let typical = inkHeights.isEmpty ? 0 : Double(inkHeights[inkHeights.count / 2])
        var words: [Recognizer.VisionWord] = []
        for line in lines {
            try Task.checkCancellation()
            words += try await read(pixels, line: line, typicalHeight: typical)
        }
        return Self.evenHeights(words)
    }

    /// Ink boxes vary in height with the letters ("--" is 2 px, "Jun 1,…" includes a comma's descender). Vision gives
    /// every word on a line about the same height, and rows group by vertical overlap, so each word gets the median
    /// text height: centred on its ink, or hanging from its top when a descender makes it taller.
    static func evenHeights(_ words: [Recognizer.VisionWord]) -> [Recognizer.VisionWord] {
        let heights = words.map(\.rect.height).filter { $0 > 0 }.sorted()
        guard !heights.isEmpty else { return words }
        let inkMedian = heights[heights.count / 2]
        // Vision's boxes span the font's line height, about 1.3 times the ink of typical text; the layout's gap
        // thresholds are tuned to that.
        let median = inkMedian * lineHeightFactor
        return words.map { word in
            var w = word
            let r = word.rect
            // Normalized rects grow upward: origin.y is the bottom edge.
            let top = r.origin.y + r.height
            let center = r.origin.y + r.height / 2
            let newBottom = r.height > inkMedian * 1.2 ? top + (median - inkMedian) / 2 - median : center - median / 2
            w.rect = NormalizedRect(x: r.origin.x, y: newBottom, width: r.width, height: median)
            return w
        }
    }

    struct Line: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
    }

    /// DB detection: a text-probability map, thresholded into connected regions, each grown by the unclip margin.
    func detect(_ pixels: RGBImage) async throws -> [Line] {
        let scale = min(1, Double(Self.detectionLimit) / Double(max(pixels.width, pixels.height)))
        let w = max(32, Int((Double(pixels.width) * scale / 32).rounded()) * 32)
        let h = max(32, Int((Double(pixels.height) * scale / 32).rounded()) * 32)
        let resized = pixels.resized(width: w, height: h)
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: h), NSNumber(value: w)], dataType: .float32)
        resized.fill(input, mean: [0.485, 0.456, 0.406], std: [0.229, 0.224, 0.225])
        guard let map = try await Self.predict(try detectorModel(), input) else { return [] }
        let probability = Self.floats(map)
        let sx = Double(pixels.width) / Double(w), sy = Double(pixels.height) / Double(h)
        return Self.regions(probability, width: w, height: h).compactMap { region in
            let bw = Double(region.x1 - region.x0), bh = Double(region.y1 - region.y0)
            guard bw >= 2, bh >= 2 else { return nil }
            let d = Self.unclipRatio * bw * bh / (2 * (bw + bh))
            let line = Line(
                x0: max(0, Int(((Double(region.x0) - d) * sx).rounded(.down))),
                y0: max(0, Int(((Double(region.y0) - d) * sy).rounded(.down))),
                x1: min(pixels.width, Int(((Double(region.x1) + d) * sx).rounded(.up))),
                y1: min(pixels.height, Int(((Double(region.y1) + d) * sy).rounded(.up)))
            )
            return line.width >= 2 && line.height >= 2 ? line : nil
        }
        .sorted { ($0.y0, $0.x0) < ($1.y0, $1.x0) }
    }

    /// Connected regions (8-neighbour) above the binary threshold whose mean probability passes the box threshold.
    /// Boxes are axis-aligned: screenshots aren't rotated. Coordinates are half-open (x1, y1 exclusive).
    static func regions(_ p: [Float], width w: Int, height h: Int) -> [Line] {
        var label = [Int32](repeating: 0, count: w * h)
        var result: [Line] = []
        var stack: [Int] = []
        var next: Int32 = 0
        for start in 0..<(w * h) where p[start] > binaryThreshold && label[start] == 0 {
            next += 1
            label[start] = next
            stack.append(start)
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            var sum: Float = 0, count = 0
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                x0 = min(x0, x); x1 = max(x1, x + 1); y0 = min(y0, y); y1 = max(y1, y + 1)
                sum += p[i]; count += 1
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < h else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < w else { continue }
                        let j = ny * w + nx
                        if label[j] == 0, p[j] > binaryThreshold {
                            label[j] = next
                            stack.append(j)
                        }
                    }
                }
            }
            if sum / Float(count) >= boxThreshold {
                result.append(Line(x0: x0, y0: y0, x1: x1, y1: y1))
            }
        }
        return result
    }

    /// Reads one detected line and splits it into words, each boxed from the CTC steps its characters came from.
    func read(_ pixels: RGBImage, line: Line, typicalHeight: Double = 0) async throws -> [Recognizer.VisionWord] {
        let natural = Int((Double(Self.lineHeight) * Double(line.width) / Double(max(1, line.height))).rounded(.up))
        let width = max(16, min(Self.widths.last!, natural))
        let bucket = Self.widths.first { $0 >= width } ?? Self.widths.last!
        let crop = pixels.cropped(line).resized(width: width, height: Self.lineHeight)
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: Self.lineHeight), NSNumber(value: bucket)], dataType: .float32)
        // Right-padded with 0 after normalizing, as PaddleOCR pads its batches.
        crop.fill(input, mean: [0.5, 0.5, 0.5], std: [0.5, 0.5, 0.5], paddedWidth: bucket)
        guard let y = try await Self.predict(try recognizerModel(width: bucket), input) else { return [] }
        let raw = decode(y)
        guard !raw.isEmpty else { return [] }

        // Each CTC step covers bucket / steps input pixels; map back to the line's pixels. CTC steps say roughly where
        // a character is; the word's box is then snapped to the ink segments those characters fall in.
        let steps = y.shape[1].intValue
        let stepWidth = Double(bucket) / Double(steps) * Double(line.width) / Double(width)
        let ink = InkProfile(pixels.cropped(line))
        let decoded = ink.corrected(raw, stepWidth: stepWidth, typicalHeight: typicalHeight)
        var words: [Recognizer.VisionWord] = []
        var current: [DecodedChar] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.char).joined()
            let c0 = (Double(first.step) + 0.5) * stepWidth, c1 = (Double(last.step) + 0.5) * stepWidth
            var (wx0, wx1, wy0, wy1) = (c0 - stepWidth, c1 + stepWidth, 0.0, Double(line.height))
            if let snapped = ink.box(from: c0, to: c1, reach: stepWidth * 1.5) {
                (wx0, wx1, wy0, wy1) = snapped
            }
            let conf = current.map(\.probability).reduce(0, +) / Float(current.count)
            let normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
            let x0 = Double(line.x0) + max(0, wx0), x1 = Double(line.x0) + min(Double(line.width), wx1)
            words.append(Recognizer.VisionWord(
                text: normalized,
                rect: Self.normalizedRect(x0: x0, y0: Double(line.y0) + wy0, x1: max(x0 + 1, x1), y1: Double(line.y0) + max(wy0 + 1, wy1),
                                          width: Double(pixels.width), height: Double(pixels.height)),
                confidence: conf
            ))
            current = []
        }
        for c in decoded {
            if c.char.allSatisfy(\.isWhitespace) { flush() } else { current.append(c) }
        }
        flush()
        return words
    }

    /// Core ML's models and arrays aren't Sendable; each prediction owns its input and output, and MLModel
    /// predictions may run concurrently.
    private struct Unchecked<T>: @unchecked Sendable { let value: T }

    private static func predict(_ model: MLModel, _ input: MLMultiArray) async throws -> MLMultiArray? {
        let m = Unchecked(value: model), x = Unchecked(value: input)
        let y = try await slots.run {
            let out = try await m.value.prediction(from: MLDictionaryFeatureProvider(dictionary: ["x": x.value]))
            return Unchecked(value: out.featureValue(for: "y")?.multiArrayValue)
        }
        return y.value
    }

    struct DecodedChar {
        var char: String
        var step: Int
        var probability: Float
    }

    /// Greedy CTC decoding: the best class per step, repeats merged, blanks dropped.
    func decode(_ y: MLMultiArray) -> [DecodedChar] {
        let steps = y.shape[1].intValue, classes = y.shape[2].intValue
        let values = Self.floats(y)
        var result: [DecodedChar] = []
        var previous = -1
        for t in 0..<steps {
            var best = 0
            var bestValue = -Float.infinity
            let base = t * classes
            for k in 0..<classes where values[base + k] > bestValue {
                bestValue = values[base + k]
                best = k
            }
            if best != previous, best != 0, best < characters.count {
                result.append(DecodedChar(char: characters[best], step: t, probability: bestValue))
            }
            previous = best
        }
        return result
    }

    /// A pixel box (upper-left origin) as Vision's normalized rectangle (lower-left origin).
    static func normalizedRect(x0: Double, y0: Double, x1: Double, y1: Double, width: Double, height: Double) -> NormalizedRect {
        NormalizedRect(x: x0 / width, y: 1 - y1 / height, width: (x1 - x0) / width, height: (y1 - y0) / height)
    }

    /// The array's values in row-major order. Core ML may pad rows (its strides can exceed the shape), so values are
    /// read through the strides rather than as one packed buffer.
    static func floats(_ array: MLMultiArray) -> [Float] {
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        let last = shape.count - 1
        func gather<T>(_ buffer: UnsafeBufferPointer<T>, _ convert: (T) -> Float) -> [Float] {
            var out = [Float](); out.reserveCapacity(count)
            var index = [Int](repeating: 0, count: shape.count)
            let rowLength = shape[last], rowStride = strides[last]
            let rows = count / max(1, rowLength)
            for _ in 0..<rows {
                var base = 0
                for d in 0..<last { base += index[d] * strides[d] }
                for k in 0..<rowLength { out.append(convert(buffer[base + k * rowStride])) }
                // Advance the outer index like an odometer.
                var d = last - 1
                while d >= 0 {
                    index[d] += 1
                    if index[d] < shape[d] { break }
                    index[d] = 0; d -= 1
                }
            }
            return out
        }
        switch array.dataType {
        case .float32:
            return array.withUnsafeBufferPointer(ofType: Float.self) { gather($0) { $0 } }
        #if arch(arm64)
        // Float16 exists only on Apple silicon; the app ships for it alone, but the package also builds for Intel.
        case .float16:
            return array.withUnsafeBufferPointer(ofType: Float16.self) { gather($0) { Float($0) } }
        #endif
        default:
            return (0..<count).map { array[$0].floatValue }
        }
    }
}

/// Where a text line has ink: runs of columns that differ from the line's background (roughly one letter each).
struct InkProfile {
    /// Ink column runs, half-open, in line pixels.
    var runs: [(x0: Int, x1: Int)] = []
    fileprivate var columnTop: [Int] = []
    fileprivate var columnBottom: [Int] = []

    init(_ line: RGBImage) {
        let w = line.width, h = line.height
        guard w > 0, h > 0 else { return }
        var luma = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let p = i * 4
            luma[i] = UInt8((Int(line.rgba[p]) * 299 + Int(line.rgba[p + 1]) * 587 + Int(line.rgba[p + 2]) * 114) / 1000)
        }
        // The background is the line's most common brightness: text covers less of a line than its background.
        var histogram = [Int](repeating: 0, count: 256)
        for v in luma { histogram[Int(v)] += 1 }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        let threshold = 48
        columnTop = [Int](repeating: h, count: w)
        columnBottom = [Int](repeating: 0, count: w)
        var hasInk = [Bool](repeating: false, count: w)
        for y in 0..<h {
            for x in 0..<w where abs(Int(luma[y * w + x]) - background) > threshold {
                hasInk[x] = true
                columnTop[x] = min(columnTop[x], y)
                columnBottom[x] = max(columnBottom[x], y + 1)
            }
        }
        var x = 0
        while x < w {
            guard hasInk[x] else { x += 1; continue }
            var end = x
            while end < w, hasInk[end] { end += 1 }
            runs.append((x, end))
            x = end
        }
    }

    /// The run holding x, or the nearest one within `reach`.
    private func run(near x: Double, reach: Double) -> (x0: Int, x1: Int)? {
        runs.filter { Double($0.x0) - reach <= x && x <= Double($0.x1) + reach }
            .min { distance($0, x) < distance($1, x) }
    }

    func distance(_ r: (x0: Int, x1: Int), _ x: Double) -> Double {
        x < Double(r.x0) ? Double(r.x0) - x : (x > Double(r.x1) ? x - Double(r.x1) : 0)
    }

    /// A word's box: its outer edges snapped to the letter runs under its first and last character centres.
    func box(from: Double, to: Double, reach: Double) -> (Double, Double, Double, Double)? {
        guard let first = run(near: from, reach: reach), let last = run(near: to, reach: reach), first.x0 < last.x1 else { return nil }
        let x0 = first.x0, x1 = last.x1
        // Every word on a line shares the line's ink height, as Vision's do, so rows group by line.
        guard let top = lineTop, let bottom = lineBottom else { return nil }
        return (Double(x0), Double(x1), Double(top), Double(bottom))
    }

    /// The line's ink extent: the top of its tallest letters to the bottom of its descenders.
    var lineTop: Int? { columnTop.min().flatMap { $0 < columnBottom.count ? $0 : nil }.flatMap { t in runs.isEmpty ? nil : t } }
    var lineBottom: Int? { runs.isEmpty ? nil : columnBottom.max() }
}

extension InkProfile {
    /// Characters CTC tends to merge when they repeat ("--" read as "-", "..." as "..").
    static let repeatable: Set<String> = ["-", ".", "_", "·"]

    /// Fixes two CTC habits against the ink: narrow spaces it drops ("+1 472" read as "+1472") come back where the
    /// gap between two letters is as wide as a space, and repeated marks it merged are counted from their ink runs.
    func corrected(_ chars: [PaddleOCR.DecodedChar], stepWidth: Double, typicalHeight: Double = 0) -> [PaddleOCR.DecodedChar] {
        guard let top = lineTop, let bottom = lineBottom, !runs.isEmpty else { return chars }
        let spaceGap = max(Double(bottom - top), typicalHeight) * 0.26
        let center = { (c: PaddleOCR.DecodedChar) in (Double(c.step) + 0.5) * stepWidth }
        func runIndex(near x: Double) -> Int? {
            runs.indices.min { distance(runs[$0], x) < distance(runs[$1], x) }
        }

        // Each ink run belongs to the nearest character; a repeatable mark repeats once per similar run it owns.
        var owner = [Int](repeating: -1, count: runs.count)
        let centers = chars.map(center)
        for (r, run) in runs.enumerated() {
            let mid = Double(run.x0 + run.x1) / 2
            owner[r] = centers.indices.min { abs(centers[$0] - mid) < abs(centers[$1] - mid) } ?? -1
        }
        var result: [PaddleOCR.DecodedChar] = []
        for (i, c) in chars.enumerated() {
            if i > 0, let prev = result.last, !prev.char.allSatisfy(\.isWhitespace), !c.char.allSatisfy(\.isWhitespace),
               let a = runIndex(near: centers[i - 1]), let b = runIndex(near: centers[i]), a < b,
               (a..<b).contains(where: { Double(runs[$0 + 1].x0 - runs[$0].x1) >= spaceGap }) {
                result.append(PaddleOCR.DecodedChar(char: " ", step: c.step, probability: c.probability))
            }
            result.append(c)
            guard Self.repeatable.contains(c.char), let own = runIndex(near: centers[i]) else { continue }
            let w = Double(runs[own].x1 - runs[own].x0)
            let (t, b) = extent(runs[own])
            let similar = runs.indices.filter { r in
                guard owner[r] == i, r != own else { return false }
                let rw = Double(runs[r].x1 - runs[r].x0)
                let (rt, rb) = extent(runs[r])
                return rw >= w * 0.6 && rw <= w * 1.67 && abs(rt - t) <= 2 && abs(rb - b) <= 2
            }
            for _ in similar.prefix(3) { result.append(c) }
        }
        return result
    }

    /// The top and bottom of a run's ink.
    private func extent(_ run: (x0: Int, x1: Int)) -> (Int, Int) {
        ((run.x0..<run.x1).map { columnTop[$0] }.min() ?? 0, (run.x0..<run.x1).map { columnBottom[$0] }.max() ?? 0)
    }
}

/// An image as tightly packed 8-bit RGB, upper-left origin.
struct RGBImage {
    var width: Int
    var height: Int
    var rgba: [UInt8]

    init?(_ image: CGImage) {
        guard let img = Self.draw(image, width: image.width, height: image.height) else { return nil }
        self = img
    }

    private init(width: Int, height: Int, rgba: [UInt8]) {
        self.width = width; self.height = height; self.rgba = rgba
    }

    /// Draws into RGBA over white, so transparent screenshots read as dark text on white.
    private static func draw(_ image: CGImage, width: Int, height: Int) -> RGBImage? {
        guard width > 0, height > 0 else { return nil }
        var data = [UInt8](repeating: 255, count: width * height * 4)
        let ok = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? RGBImage(width: width, height: height, rgba: data) : nil
    }

    func cgImage() -> CGImage? {
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func resized(width w: Int, height h: Int) -> RGBImage {
        if w == width && h == height { return self }
        guard let image = cgImage(), let out = Self.draw(image, width: w, height: h) else { return self }
        return out
    }

    func cropped(_ line: PaddleOCR.Line) -> RGBImage {
        let w = max(1, line.width), h = max(1, line.height)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let src = ((line.y0 + y) * width + line.x0) * 4
            out.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: rgba[src..<(src + w * 4)])
        }
        return RGBImage(width: w, height: h, rgba: out)
    }

    /// Fills a [1, 3, height, paddedWidth] array in BGR order, normalized as (value / 255 - mean) / std. Columns past
    /// the image stay 0.
    func fill(_ array: MLMultiArray, mean: [Float], std: [Float], paddedWidth: Int? = nil) {
        let pw = paddedWidth ?? width
        let plane = height * pw
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            buffer.initialize(repeating: 0)
            for y in 0..<height {
                for x in 0..<width {
                    let p = (y * width + x) * 4
                    let o = y * pw + x
                    // Channel order B, G, R; mean and std are given per output channel.
                    for (c, source) in [2, 1, 0].enumerated() {
                        buffer[c * plane + o] = (Float(rgba[p + source]) / 255 - mean[c]) / std[c]
                    }
                }
            }
        }
    }
}

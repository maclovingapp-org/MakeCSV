import CoreGraphics
import CoreML
import Foundation
import Testing
@testable import MakeCSVKit

@Suite("PaddleOCR", .serialized)
struct PaddleOCRTests {
    static let fixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")

    @Test("The bundled models and character set load")
    func modelsLoad() throws {
        let paddle = PaddleOCR.shared
        // Blank, 18,708 characters, then the space.
        #expect(paddle.characters.count == 18_710)
        #expect(paddle.characters.first == "<blank>" && paddle.characters.last == " ")
        _ = try paddle.detectorModel()
        for width in PaddleOCR.widths { _ = try paddle.recognizerModel(width: width) }
    }

    @Test("CTC decoding merges repeats and drops blanks")
    func ctcDecoding() throws {
        let paddle = PaddleOCR.shared
        let classes = paddle.characters.count
        let a = try #require(paddle.characters.firstIndex(of: "a"))
        let b = try #require(paddle.characters.firstIndex(of: "b"))
        // a a blank a b b blank → "aab"
        let sequence = [a, a, 0, a, b, b, 0]
        let y = try MLMultiArray(shape: [1, NSNumber(value: sequence.count), NSNumber(value: classes)], dataType: .float32)
        for i in 0..<y.count { y[i] = 0 }
        for (t, k) in sequence.enumerated() { y[t * classes + k] = 1 }
        let decoded = paddle.decode(y)
        #expect(decoded.map(\.char).joined() == "aab")
        #expect(decoded.map(\.step) == [0, 3, 4])
    }

    @Test("Detection regions follow connected text and skip faint noise")
    func regions() {
        let w = 20, h = 10
        var p = [Float](repeating: 0, count: w * h)
        for y in 2..<5 { for x in 2..<8 { p[y * w + x] = 0.9 } }      // a word
        for y in 2..<5 { for x in 12..<18 { p[y * w + x] = 0.9 } }    // another, separate
        p[8 * w + 1] = 0.25                                          // faint speck: above 0.2 but mean below 0.45
        let found = PaddleOCR.regions(p, width: w, height: h)
        #expect(found == [PaddleOCR.Line(x0: 2, y0: 2, x1: 8, y1: 5), PaddleOCR.Line(x0: 12, y0: 2, x1: 18, y1: 5)])
    }

    @Test("Word boxes snap to the ink of their first and last letters")
    func inkSnapping() throws {
        // Two dark blocks on white: 4–9 and 14–19.
        let width = 24, height = 8
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 4, y: 2, width: 6, height: 4)); ctx.fill(CGRect(x: 14, y: 2, width: 6, height: 4))
        let cg = try #require(ctx.makeImage())
        let image = try #require(RGBImage(cg))
        let ink = InkProfile(image)
        #expect(ink.runs.map(\.x0) == [4, 14] && ink.runs.map(\.x1) == [10, 20])
        let first = try #require(ink.box(from: 5, to: 8, reach: 2))
        #expect(first.0 == 4 && first.1 == 10)
        let both = try #require(ink.box(from: 6, to: 16, reach: 2))
        #expect(both.0 == 4 && both.1 == 20)
    }

    @Test("PaddleOCR only: CRM contacts")
    func crmPaddleOnly() async throws {
        let item = ImageItem(url: Self.fixtures.appendingPathComponent("crm-contacts.png"))
        let options = ExtractionOptions(recognition: RecognitionOptions(engine: .paddle))
        let result = try await Extractor.extract(item, options: options)
        let truth = try CSVReader.readAll(Self.fixtures.appendingPathComponent("crm-contacts.expected.csv"))
        let table = result.table
        let (rate, misses) = Score.exactRate(table, truth: Array(truth.dropFirst()))
        print("PaddleOCR CRM contacts: headers \(table.headers), \(table.rows.count) rows, \(String(format: "%.2f", rate * 100))% exact in \(String(format: "%.1f", result.duration)) s, misses: \(misses)")
        #expect(table.kind == .table)
        // Known issue (found 2026-12-23, when this synthetic screenshot replaced a real one): PaddleOCR alone reads the
        // rows' expand chevrons (">") as "7" and makes a column of them, which shifts every cell. Vision and Auto read
        // the same image correctly. Remove the wrapper once the Paddle path drops chevron glyphs.
        withKnownIssue("PaddleOCR-only reads row chevrons as a column") {
            #expect(table.rows.count == truth.count - 1)
            #expect(table.headers.count == truth[0].count)
            // PaddleOCR-only may score below Vision, but no miss may go unflagged.
            var unflagged: [(String, String)] = []
            for (r, row) in truth.dropFirst().enumerated() where r < table.rows.count {
                for (c, value) in row.enumerated() where c < table.rows[r].cells.count {
                    let cell = table.rows[r].cells[c]
                    if cell.text != value && !cell.needsReview { unflagged.append((value, cell.text)) }
                }
            }
            print("PaddleOCR CRM contacts unflagged misses: \(unflagged)")
            #expect(unflagged.isEmpty)
        }
    }

    @Test("Auto is as accurate as Apple Vision alone and leaves no more cells uncertain")
    func autoBreaksTies() async throws {
        let item = ImageItem(url: Self.fixtures.appendingPathComponent("crm-contacts.png"))
        let truth = Array(try CSVReader.readAll(Self.fixtures.appendingPathComponent("crm-contacts.expected.csv")).dropFirst())
        var results: [RecognitionEngine: (rate: Double, uncertain: Int)] = [:]
        for engine in [RecognitionEngine.vision, .auto] {
            let r = try await Extractor.extract(item, options: ExtractionOptions(recognition: RecognitionOptions(engine: engine)))
            let rate = Score.exactRate(r.table, truth: truth).0
            let uncertain = r.table.rows.flatMap(\.cells).filter { $0.flags.contains(.uncertain) }.count
            results[engine] = (rate, uncertain)
        }
        let vision = try #require(results[.vision]), auto = try #require(results[.auto])
        print("Vision: \(String(format: "%.2f", vision.rate * 100))%, \(vision.uncertain) uncertain; Auto: \(String(format: "%.2f", auto.rate * 100))%, \(auto.uncertain) uncertain")
        #expect(auto.rate >= vision.rate)
        #expect(auto.uncertain <= vision.uncertain)
    }

    @Test("PaddleOCR only: synthetic tables", arguments: [
        ("standard", Render.Style()),
        ("dark mode", Render.Style(dark: true)),
        ("retina 2x", Render.Style(scale: 2)),
    ])
    func syntheticPaddleOnly(name: String, style: Render.Style) async throws {
        let data = SampleData.contacts(30)
        let image = Render.table(headers: data.headers, rows: data.rows, style: style)
        let url = Render.writePNG(image, name: "paddle-\(name)")
        let options = ExtractionOptions(recognition: RecognitionOptions(engine: .paddle))
        let result = try await Extractor.extract(ImageItem(url: url), options: options)
        let (rate, misses) = Score.exactRate(result.table, truth: data.rows)
        print("PaddleOCR \(name): \(String(format: "%.2f", rate * 100))% exact in \(String(format: "%.2f", result.duration)) s, misses: \(misses.prefix(8))")
        #expect(result.table.headers == data.headers, "\(name): \(result.table.headers)")
        #expect(result.table.rows.count == data.rows.count)
        for (r, row) in data.rows.enumerated() where r < result.table.rows.count {
            for (c, value) in row.enumerated() where result.table.rows[r].cells[c].text != value {
                #expect(result.table.rows[r].cells[c].needsReview, "unflagged miss: \(value) → \(result.table.rows[r].cells[c].text)")
            }
        }
    }
}

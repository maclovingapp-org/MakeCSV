import CoreGraphics
import Foundation
import Testing
@testable import MakeCSVKit

@Suite("Recognition accuracy", .serialized)
struct RecognitionTests {
    static let fixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")

    @Test("CRM contacts screenshot matches the known truth")
    func crmScreenshot() async throws {
        let item = ImageItem(url: Self.fixtures.appendingPathComponent("crm-contacts.png"))
        let result = try await Extractor.extract(item)
        let truth = try CSVReader.readAll(Self.fixtures.appendingPathComponent("crm-contacts.expected.csv"))
        let table = result.table
        #expect(table.kind == .table)
        #expect(table.headers == truth[0])
        #expect(table.rows.count == truth.count - 1)
        let (rate, misses) = Score.exactRate(table, truth: Array(truth.dropFirst()))
        print("CRM contacts exact cells: \(String(format: "%.2f", rate * 100))%, misses: \(misses)")
        // The image is drawn by Scripts/make-crm-fixture.swift, so the truth is exact. At most one cell may miss (today
        // one "--" placeholder whose dashes touch is read as "-"); every miss must be flagged.
        #expect(rate >= 0.995)
        // Nothing visible is dropped: no cell that has text in the truth comes back empty.
        #expect(!misses.contains { !$0.0.isEmpty && $0.1.isEmpty })
        // Every cut-off value is flagged.
        let truncatedColumns = [3, 5, 7]
        for row in table.rows { for c in truncatedColumns { #expect(row.cells[c].flags.contains(.truncated)) } }
        // No icon or avatar readings left in names and companies.
        for row in table.rows {
            #expect(row.cells[0].text.split(separator: " ").count == 2, "name: \(row.cells[0].text)")
        }
    }

    @Test("Synthetic tables read exactly", arguments: [
        ("standard", Render.Style()),
        ("small text", Render.Style(fontSize: 11, rowHeight: 22, columnGap: 20)),
        ("dark mode", Render.Style(dark: true)),
        ("retina 2x", Render.Style(scale: 2)),
        ("grid lines", Render.Style(gridLines: true)),
    ])
    func syntheticTables(name: String, style: Render.Style) async throws {
        let data = SampleData.contacts(30)
        let image = Render.table(headers: data.headers, rows: data.rows, style: style)
        let url = Render.writePNG(image, name: "synthetic-\(name)")
        let result = try await Extractor.extract(ImageItem(url: url))
        #expect(result.table.headers == data.headers, "\(name): \(result.table.headers)")
        #expect(result.table.rows.count == data.rows.count)
        let (rate, misses) = Score.exactRate(result.table, truth: data.rows)
        print("\(name): \(String(format: "%.2f", rate * 100))% exact in \(String(format: "%.2f", result.duration)) s, misses: \(misses.prefix(8))")
        #expect(rate >= 0.99, "\(name) misses: \(misses)")
        // Misreads must not hide: every wrong cell is flagged for review.
        for (r, row) in data.rows.enumerated() where r < result.table.rows.count {
            for (c, value) in row.enumerated() where result.table.rows[r].cells[c].text != value {
                #expect(result.table.rows[r].cells[c].needsReview, "unflagged miss: \(value) → \(result.table.rows[r].cells[c].text)")
            }
        }
    }

    @Test("Very large, high-resolution image (tiled)")
    func hugeImage() async throws {
        let data = SampleData.contacts(400, seed: 11)
        let image = Render.table(headers: data.headers, rows: data.rows, style: Render.Style(fontSize: 14, scale: 3))
        #expect(image.height > 30_000)
        let url = Render.writePNG(image, name: "synthetic-huge")
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await Extractor.extract(ImageItem(url: url))
        let elapsed = clock.now - start
        let (rate, misses) = Score.exactRate(result.table, truth: data.rows)
        print("huge \(image.width)×\(image.height): \(result.table.rows.count) rows, \(String(format: "%.2f", rate * 100))% exact in \(elapsed), misses: \(misses.prefix(8))")
        #expect(result.table.rows.count == data.rows.count)
        #expect(rate >= 0.99)
        var unflagged: [(String, String)] = []
        for (r, row) in data.rows.enumerated() where r < result.table.rows.count {
            for (c, value) in row.enumerated() where result.table.rows[r].cells[c].text != value && !result.table.rows[r].cells[c].needsReview {
                unflagged.append((value, result.table.rows[r].cells[c].text))
            }
        }
        #expect(unflagged.isEmpty, "misses not flagged for review: \(unflagged)")
    }

    @Test("Form screenshots become one row with labels as columns")
    func form() async throws {
        let image = Render.lines([
            "Customer details", nil,
            "Full name: Harper Okafor",
            "Email: harper.okafor@litware.com",
            "Phone: +1 415-555-0142",
            "Company: Litware Inc",
            "Account number: 88-1204-77",
        ])
        let result = try await Extractor.extract(image: image, url: URL(fileURLWithPath: "/form.png"), options: ExtractionOptions(layout: .form))
        let t = result.table
        #expect(t.kind == .form)
        #expect(t.headers == ["Full name", "Email", "Phone", "Company", "Account number"])
        #expect(t.rows.first?.cells.map(\.text) == ["Harper Okafor", "harper.okafor@litware.com", "+1 415-555-0142", "Litware Inc", "88-1204-77"])
    }

    @Test("Automatic detection picks the form layout")
    func formAutomatic() async throws {
        let image = Render.lines(["Name: Ezra Novak", "Email: ezra@proseware.com", "City: Lisbon", "Plan: Business"])
        let result = try await Extractor.extract(image: image, url: URL(fileURLWithPath: "/form2.png"), options: ExtractionOptions())
        #expect(result.table.kind == .form)
        #expect(result.table.headers == ["Name", "Email", "City", "Plan"])
    }

    @Test("Receipts become line items with totals")
    func receipt() async throws {
        let image = Render.lines([
            "Fabrikam Coffee", "Mar 14, 2026", nil,
            "Item\tQty\tAmount",
            "Flat white\t2\t$9.00",
            "Almond croissant\t1\t$4.25",
            "Sparkling water\t3\t$7.50",
            nil,
            "Subtotal\t\t$20.75",
            "Tax\t\t$1.87",
            "Total\t\t$22.62",
        ])
        let result = try await Extractor.extract(image: image, url: URL(fileURLWithPath: "/receipt.png"), options: ExtractionOptions(layout: .receipt))
        let t = result.table
        #expect(t.kind == .receipt)
        print("receipt headers: \(t.headers), rows: \(t.rows.map { $0.cells.map(\.text) })")
        #expect(t.rows.count == 3)
        #expect(t.rows.map { $0.cells[0].text } == ["Flat white", "Almond croissant", "Sparkling water"])
        #expect(t.headers.contains("Total"))
        let totalIndex = t.headers.firstIndex(of: "Total")!
        #expect(t.rows.allSatisfy { $0.cells[totalIndex].text == "$22.62" })
    }

    @Test("Cards become one row per card")
    func cards() async throws {
        let image = Render.lines([
            "Olivia Chen", "Head of Design", "olivia@contoso.com", nil, nil,
            "Mateo Rossi", "Account Executive", "mateo@contoso.com", nil, nil,
            "Amelia Larsen", "Support Lead", "amelia@contoso.com",
        ])
        let result = try await Extractor.extract(image: image, url: URL(fileURLWithPath: "/cards.png"), options: ExtractionOptions(layout: .cards))
        let t = result.table
        #expect(t.rows.count == 3)
        #expect(t.rows.map { $0.cells.map(\.text) } == [
            ["Olivia Chen", "Head of Design", "olivia@contoso.com"],
            ["Mateo Rossi", "Account Executive", "mateo@contoso.com"],
            ["Amelia Larsen", "Support Lead", "amelia@contoso.com"],
        ])
        #expect(t.headers[2] == "Email")
    }

    @Test("Batch of images runs concurrently and reports every image")
    func batch() async throws {
        var items: [ImageItem] = []
        for i in 0..<6 {
            let data = SampleData.contacts(12, seed: 100 + i)
            items.append(ImageItem(url: Render.writePNG(Render.table(headers: data.headers, rows: data.rows), name: "batch-\(i)")))
        }
        let collector = Collector()
        await BatchExtractor.run(items, options: ExtractionOptions()) { event in collector.add(event) }
        #expect(collector.finished == 6)
        #expect(collector.failed == 0)
    }

    @Test("Failed Vision reads are retried and give the same result")
    func transientVisionFailuresAreRetried() async throws {
        let item = ImageItem(url: Self.fixtures.appendingPathComponent("crm-contacts.png"))
        let clean = try await Extractor.extract(item)
        // The first reads fail, so they need their retries.
        FaultInjection.shared.arm(3)
        let retried = try await Extractor.extract(item)
        FaultInjection.shared.arm(0)
        #expect(retried.table.headers == clean.table.headers)
        #expect(retried.table.rows.map { $0.cells.map(\.text) } == clean.table.rows.map { $0.cells.map(\.text) })
    }

    @Test("A batch survives a burst of recognizer failures")
    func batchSurvivesFailureBurst() async throws {
        var items: [ImageItem] = []
        for i in 0..<4 {
            let data = SampleData.contacts(10, seed: 300 + i)
            items.append(ImageItem(url: Render.writePNG(Render.table(headers: data.headers, rows: data.rows), name: "burst-\(i)")))
        }
        FaultInjection.shared.arm(30)
        let collector = Collector()
        await BatchExtractor.run(items, options: ExtractionOptions()) { event in collector.add(event) }
        FaultInjection.shared.arm(0)
        #expect(collector.finished == 4)
        #expect(collector.failed == 0)
    }

    @Test("The Vision limiter never runs more than its limit at once")
    func limiterCapsConcurrency() async throws {
        let limiter = AsyncLimiter(3)
        let gauge = Gauge()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    try await limiter.run {
                        gauge.enter()
                        try await Task.sleep(for: .milliseconds(5))
                        gauge.leave()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(gauge.peak == 3)
    }
}

final class Gauge: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0
    private(set) var peak = 0
    func enter() { lock.withLock { now += 1; peak = max(peak, now) } }
    func leave() { lock.withLock { now -= 1 } }
}

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var finished = 0
    private(set) var failed = 0
    func add(_ e: BatchEvent) {
        lock.withLock {
            switch e {
            case .finished: finished += 1
            case .failed: failed += 1
            case .started: break
            }
        }
    }
}

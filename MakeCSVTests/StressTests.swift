import Foundation
import MakeCSVKit
import Testing

/// Many screenshots in parallel inside the sandboxed app, the way a big drop runs. Opt-in (MAKECSV_STRESS=<count>)
/// because it takes minutes. Every image must read; none may fail with a Vision error.
@Suite("Stress")
struct StressTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAKECSV_STRESS"] != nil))
    func manyScreenshotsInParallel() async throws {
        let count = Int(ProcessInfo.processInfo.environment["MAKECSV_STRESS"] ?? "") ?? 80
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packages/MakeCSVKit/Tests/MakeCSVKitTests/Fixtures/crm-contacts.png")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stress", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try Data(contentsOf: fixture)
        let items = try (1...count).map { i -> ImageItem in
            let url = dir.appendingPathComponent(String(format: "contacts_%03d.png", i))
            try data.write(to: url)
            return ImageItem(url: url)
        }
        let failures = Failures()
        await BatchExtractor.run(items, options: ExtractionOptions()) { event in
            if case .failed(let i, let message) = event { failures.add("\(items[i].displayName): \(message)") }
        }
        let list = failures.list
        print("STRESS \(count) images, \(list.count) failed")
        for f in list.prefix(10) { print("STRESS FAIL \(f)") }
        #expect(list.isEmpty)
    }
}

final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var list: [String] { lock.withLock { items } }
}

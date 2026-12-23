import Foundation
import Testing
@testable import MakeCSVKit

/// Writes synthetic screenshots (no real people) for listing screenshots and demos.
/// Opt-in: MAKECSV_DEMO_DIR=/path swift test --filter DemoImages
@Suite("Demo images")
struct DemoImages {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAKECSV_DEMO_DIR"] != nil))
    func write() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MAKECSV_DEMO_DIR"]!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = SampleData.contacts(60, seed: 2026)
        // Three scrolled screenshots of one CRM list, overlapping by a few rows.
        for (i, range) in [0..<24, 20..<44, 40..<60].enumerated() {
            let image = Render.table(headers: data.headers, rows: Array(data.rows[range]), style: Render.Style(fontSize: 14, scale: 2))
            let url = Render.writePNG(image, name: "demo-\(i)")
            let target = dir.appendingPathComponent(String(format: "Contacts page %d.png", i + 1))
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: url, to: target)
        }
    }
}

import Foundation
import MakeCSVKit

// Headless command line: makecsv extract <images…> [--fast] [--engine auto|vision|paddle] [--layout table|form|cards|receipt]
let args = Array(CommandLine.arguments.dropFirst())
guard args.first == "extract" else {
    print("usage: makecsv extract <image or folder>… [--fast] [--engine auto|vision|paddle] [--layout automatic|table|form|cards|receipt]")
    exit(2)
}
var options = ExtractionOptions()
var paths: [String] = []
var dumpWords = false
var batch = false
var i = 1
while i < args.count {
    switch args[i] {
    case "--fast": options.recognition.thoroughness = .balanced
    case "--words": dumpWords = true
    case "--engine": i += 1; options.recognition.engine = RecognitionEngine(rawValue: args[i]) ?? .auto
    case "--batch": batch = true
    case "--layout": i += 1; options.layout = LayoutChoice(rawValue: args[i]) ?? .automatic
    default: paths.append(args[i])
    }
    i += 1
}
let items = ImageLoader.items(from: paths.map { URL(fileURLWithPath: $0) })
if batch {
    // The app's path: many images in parallel. Prints one line per image and a failure count.
    let start = Date()
    let failures = Counter()
    await BatchExtractor.run(items, options: options) { event in
        switch event {
        case .started: break
        case .finished(let i, let r): print("ok   \(items[i].displayName): \(r.table.rows.count) rows, \(r.table.headers.count) columns")
        case .failed(let i, let message): failures.add(); print("FAIL \(items[i].displayName): \(message)")
        }
    }
    print("\(items.count) images, \(failures.value) failed, \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    exit(failures.value == 0 ? 0 : 1)
}
for item in items {
    let r = try await Extractor.extract(item, options: options)
    FileHandle.standardError.write("\(item.displayName): \(r.table.kind.title), \(r.table.rows.count) rows, \(r.table.headers.count) columns, \(r.table.reviewCount) to review, \(String(format: "%.2f", r.duration)) s\n".data(using: .utf8)!)
    if dumpWords {
        for line in r.lines {
            print(line.words.map { String(format: "%@[%.0f-%.0f h%.0f c%.2f]", $0.text, $0.box.minX, $0.box.maxX, $0.box.height, $0.confidence) }.joined(separator: " "))
        }
    }
    print(r.table.headers.joined(separator: " | "))
    for row in r.table.rows {
        print(row.cells.map { c in c.text + (c.flags.contains(.uncertain) ? " ⚠︎" : "") + (c.flags.contains(.truncated) ? " ✂︎" : "") }.joined(separator: " | "))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

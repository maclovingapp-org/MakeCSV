import CoreGraphics
import Foundation

/// A rectangle in source-image pixels, origin at the top left.
public struct Box: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(_ rect: CGRect) {
        self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public func union(_ other: Box) -> Box {
        let nx = min(minX, other.minX), ny = min(minY, other.minY)
        return Box(x: nx, y: ny, width: max(maxX, other.maxX) - nx, height: max(maxY, other.maxY) - ny)
    }

    public func intersectionArea(_ other: Box) -> Double {
        let w = min(maxX, other.maxX) - max(minX, other.minX)
        let h = min(maxY, other.maxY) - max(minY, other.minY)
        return w > 0 && h > 0 ? w * h : 0
    }

    public func iou(_ other: Box) -> Double {
        let inter = intersectionArea(other)
        let uni = width * height + other.width * other.height - inter
        return uni > 0 ? inter / uni : 0
    }

    /// Vertical overlap divided by the smaller height.
    public func verticalOverlap(_ other: Box) -> Double {
        let h = min(maxY, other.maxY) - max(minY, other.minY)
        let m = min(height, other.height)
        return m > 0 ? max(0, h) / m : 0
    }

    public func insetBy(dx: Double, dy: Double) -> Box {
        Box(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy)
    }

    public static func enclosing(_ boxes: [Box]) -> Box? {
        guard var b = boxes.first else { return nil }
        for o in boxes.dropFirst() { b = b.union(o) }
        return b
    }
}

/// One recognized word with every reading the engine collected for it.
public struct Word: Sendable, Hashable {
    public var text: String
    public var box: Box
    /// 0...1. Agreement across passes, not Vision's own score (which is often 1.0 on wrong text).
    public var confidence: Double
    /// Readings from the passes that saw this word, best first.
    public var alternatives: [String]

    public init(text: String, box: Box, confidence: Double, alternatives: [String] = []) {
        self.text = text; self.box = box; self.confidence = confidence; self.alternatives = alternatives
    }
}

/// Words that sit on one visual line, left to right.
public struct TextLine: Sendable, Hashable {
    public var words: [Word]
    public var box: Box

    public init(words: [Word]) {
        self.words = words.sorted { $0.box.minX < $1.box.minX }
        self.box = Box.enclosing(words.map(\.box)) ?? Box(x: 0, y: 0, width: 0, height: 0)
    }

    public var text: String { words.map(\.text).joined(separator: " ") }
}

public enum CellFlag: String, Sendable, Hashable, Codable, CaseIterable {
    /// Passes disagreed or the re-read differed.
    case uncertain
    /// The value is cut off on screen (ends in an ellipsis).
    case truncated
    /// A truncated value was completed from another screenshot.
    case filledFromOtherImage
    /// The user edited the value.
    case edited
}

public struct Cell: Sendable, Hashable, Codable {
    public var text: String
    public var confidence: Double
    public var flags: Set<CellFlag>
    /// Where the value is in its source image, if it came from one.
    public var box: Box?
    /// Other readings worth showing in review.
    public var alternatives: [String]

    public init(text: String, confidence: Double = 1, flags: Set<CellFlag> = [], box: Box? = nil, alternatives: [String] = []) {
        self.text = text; self.confidence = confidence; self.flags = flags; self.box = box; self.alternatives = alternatives
    }

    public static let empty = Cell(text: "")
    public var needsReview: Bool { flags.contains(.uncertain) || flags.contains(.truncated) }
}

public enum LayoutKind: String, Sendable, Hashable, Codable, CaseIterable {
    case table, form, cards, receipt

    public var title: String {
        switch self {
        case .table: "Table"
        case .form: "Form"
        case .cards: "Cards and lists"
        case .receipt: "Receipt or invoice"
        }
    }
}

public struct ExtractedRow: Sendable, Hashable, Codable {
    public var cells: [Cell]
    /// Index of the image in the batch the row came from.
    public var sourceIndex: Int
    /// The row's place in that image's own table, so edits can find it again after another merge.
    public var sourceRow: Int

    public init(cells: [Cell], sourceIndex: Int, sourceRow: Int = 0) {
        self.cells = cells; self.sourceIndex = sourceIndex; self.sourceRow = sourceRow
    }
}

/// A recognized table (or form, card list, receipt turned into a table).
public struct ExtractedTable: Sendable, Hashable, Codable {
    public var kind: LayoutKind
    public var headers: [String]
    public var rows: [ExtractedRow]
    /// Text on the image that is not part of the table (toolbars, titles, filters).
    public var otherText: [String]

    public init(kind: LayoutKind, headers: [String], rows: [ExtractedRow], otherText: [String] = []) {
        self.kind = kind; self.headers = headers; self.rows = rows; self.otherText = otherText
    }

    public var columnCount: Int { headers.count }

    /// Normalized header names: the key used to group images with the same layout and to match templates.
    public var signature: String { headers.map(HeaderMatcher.normalize).joined(separator: "|") }

    public var reviewCount: Int { rows.reduce(0) { $0 + $1.cells.filter(\.needsReview).count } }
}

/// Result for one image.
public struct ImageExtraction: Sendable {
    public var sourceURL: URL
    public var pageIndex: Int
    public var pixelSize: CGSize
    public var table: ExtractedTable
    public var lines: [TextLine]
    public var duration: TimeInterval

    public init(sourceURL: URL, pageIndex: Int, pixelSize: CGSize, table: ExtractedTable, lines: [TextLine], duration: TimeInterval) {
        self.sourceURL = sourceURL; self.pageIndex = pageIndex; self.pixelSize = pixelSize
        self.table = table; self.lines = lines; self.duration = duration
    }
}

public enum MakeCSVError: LocalizedError, Sendable {
    case unreadableImage(URL)
    case imageTooLarge(URL)
    case unreadableFile(URL, String)
    case nothingRecognized(URL)
    case invalidCSV(String)
    case paddleUnavailable

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let url): "“\(url.lastPathComponent)” isn’t an image MakeCSV can read."
        case .imageTooLarge(let url): "“\(url.lastPathComponent)” is too large to read. Crop it or save it smaller."
        case .unreadableFile(let url, let why): "“\(url.lastPathComponent)” couldn’t be read: \(why)"
        case .nothingRecognized(let url): "No text was found in “\(url.lastPathComponent)”."
        case .invalidCSV(let why): "The CSV file couldn’t be read: \(why)"
        case .paddleUnavailable: "PaddleOCR couldn’t be loaded. Choose Apple Vision in Settings."
        }
    }
}

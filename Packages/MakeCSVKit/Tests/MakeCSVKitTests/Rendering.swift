import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import MakeCSVKit

/// Draws synthetic screenshots with known content, so recognition accuracy can be measured exactly.
enum Render {
    struct Style {
        var fontSize: CGFloat = 14
        var dark = false
        var scale: CGFloat = 1
        var rowHeight: CGFloat = 32
        var columnGap: CGFloat = 28
        var gridLines = false
    }

    static func font(_ size: CGFloat, bold: Bool = false) -> CTFont {
        CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
    }

    static func textWidth(_ s: String, size: CGFloat) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.init(kCTFontAttributeName as String): font(size)]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    /// A table image: header plus rows, columns sized to their widest value.
    static func table(headers: [String], rows: [[String]], style: Style = Style()) -> CGImage {
        let s = style.scale
        let fs = style.fontSize
        let widths = headers.indices.map { c in
            ([headers[c]] + rows.map { $0[c] }).map { textWidth($0, size: fs) }.max()! + style.columnGap
        }
        let margin: CGFloat = 40
        let width = Int((widths.reduce(0, +) + margin * 2) * s)
        let height = Int((CGFloat(rows.count + 1) * style.rowHeight + margin * 2) * s)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let bg: CGFloat = style.dark ? 0.12 : 1
        let fg: CGFloat = style.dark ? 0.92 : 0.1
        ctx.setFillColor(CGColor(gray: bg, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: s, y: s)
        let h = CGFloat(height) / s
        func draw(_ text: String, x: CGFloat, row: Int, bold: Bool) {
            let attrs: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font(fs, bold: bold),
                .init(kCTForegroundColorAttributeName as String): CGColor(gray: fg, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            let y = h - margin - CGFloat(row + 1) * style.rowHeight + (style.rowHeight - fs) / 2
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }
        for (r, row) in ([headers] + rows).enumerated() {
            var x = margin
            for (c, value) in row.enumerated() {
                draw(value, x: x, row: r, bold: r == 0)
                x += widths[c]
            }
            if style.gridLines {
                ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1))
                ctx.setLineWidth(1)
                let y = h - margin - CGFloat(r + 1) * style.rowHeight
                ctx.move(to: CGPoint(x: margin, y: y)); ctx.addLine(to: CGPoint(x: CGFloat(width) / s - margin, y: y)); ctx.strokePath()
            }
        }
        return ctx.makeImage()!
    }

    /// Free lines of text, one per entry, left-aligned with optional blank gaps (nil entries).
    static func lines(_ lines: [String?], fontSize: CGFloat = 15, width: Int = 900, lineHeight: CGFloat = 26) -> CGImage {
        let height = Int(CGFloat(lines.count) * lineHeight + 80)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (i, text) in lines.enumerated() {
            guard let text else { continue }
            let attrs: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font(fontSize),
                .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
            ]
            // A tab separates a value drawn at a fixed right-hand column.
            let parts = text.components(separatedBy: "\t")
            for (p, part) in parts.enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: part, attributes: attrs))
                ctx.textPosition = CGPoint(x: p == 0 ? 40 : CGFloat(width) * 0.55 + CGFloat(p - 1) * 140, y: CGFloat(height) - 40 - CGFloat(i + 1) * lineHeight)
                CTLineDraw(line, ctx)
            }
        }
        return ctx.makeImage()!
    }

    static func writePNG(_ image: CGImage, name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("makecsv-tests", isDirectory: true)
            .appendingPathComponent(name + ".png")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return url
    }
}

enum SampleData {
    static let first = ["Olivia", "Liam", "Emma", "Noah", "Ava", "Elijah", "Sophia", "Mateo", "Isabella", "Lucas", "Mia", "Levi", "Amelia", "Ezra", "Harper", "Kai"]
    static let last = ["Nguyen", "Okafor", "Schmidt", "García", "Kowalski", "O'Brien", "Tanaka", "Haddad", "Larsen", "Moreau", "Rossi", "Patel", "Chen", "Silva", "Novak", "Fischer"]
    static let companies = ["Northwind Traders", "Contoso Ltd", "Fabrikam", "Tailspin Toys", "Adventure Works", "Litware Inc", "Proseware", "Wide World Importers"]
    static let statuses = ["New", "Open", "In progress", "Qualified", "Closed won", "Closed lost"]

    /// Deterministic rows of contact data with emails, phones, dates and money.
    static func contacts(_ count: Int, seed: Int = 7) -> (headers: [String], rows: [[String]]) {
        var rng = seed
        func next(_ n: Int) -> Int { rng = (rng &* 1103515245 &+ 12345) & 0x7fffffff; return rng % n }
        let headers = ["Name", "Email", "Phone", "Company", "Status", "Deal value", "Created"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let rows = (0..<count).map { i -> [String] in
            let f = first[next(first.count)], l = last[next(last.count)]
            let company = companies[next(companies.count)]
            let domain = company.lowercased().filter(\.isLetter) + ".com"
            let local = (f.prefix(1) + l).lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter }
            let phone = String(format: "+1 %03d-%03d-%04d", 201 + next(700), 200 + next(700), next(10000))
            let value = String(format: "$%d,%03d.%02d", 1 + next(90), next(1000), next(100))
            let date = "\(months[next(12)]) \(1 + next(28)), 202\(next(6))"
            return ["\(f) \(l)", "\(local)\(i)@\(domain)", phone, company, statuses[next(statuses.count)], value, date]
        }
        return (headers, rows)
    }
}

enum Score {
    /// Exact-match rate of extracted cells against the truth, aligned by row and column order.
    static func exactRate(_ table: ExtractedTable, truth: [[String]]) -> (rate: Double, misses: [(String, String)]) {
        var total = 0, right = 0
        var misses: [(String, String)] = []
        for (r, expected) in truth.enumerated() {
            for (c, value) in expected.enumerated() {
                total += 1
                let got = r < table.rows.count && c < table.rows[r].cells.count ? table.rows[r].cells[c].text : "<missing>"
                if got == value { right += 1 } else { misses.append((value, got)) }
            }
        }
        return (Double(right) / Double(max(total, 1)), misses)
    }
}

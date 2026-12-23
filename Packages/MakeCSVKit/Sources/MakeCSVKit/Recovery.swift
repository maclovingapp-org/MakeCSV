import CoreGraphics
import Foundation

/// Finds visible marks the text passes didn't read, so nothing on screen is silently dropped.
enum Ink {
    struct Blob {
        var box: Box
        var isFlat: Bool
    }

    /// Ink blobs in `rect`, separated by vertical gaps. Empty when the area is blank.
    static func blobs(in image: CGImage, rect: Box, textHeight h: Double) -> [Blob] {
        let r = rect.cgRect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard r.width >= 2, r.height >= 2, let crop = image.cropping(to: r) else { return [] }
        let w = Int(r.width), ht = Int(r.height)
        var pixels = [UInt8](repeating: 0, count: w * ht)
        guard let ctx = CGContext(data: &pixels, width: w, height: ht, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return [] }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: ht))
        // Background: the most common grey level.
        var histogram = [Int](repeating: 0, count: 256)
        for p in pixels { histogram[Int(p)] += 1 }
        let bg = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        let threshold = 60
        var colInk = [Int](repeating: 0, count: w)
        var colTop = [Int](repeating: Int.max, count: w)
        var colBottom = [Int](repeating: -1, count: w)
        for y in 0..<ht {
            for x in 0..<w where abs(Int(pixels[y * w + x]) - bg) > threshold {
                colInk[x] += 1
                colTop[x] = min(colTop[x], y)
                colBottom[x] = max(colBottom[x], y)
            }
        }
        var result: [Blob] = []
        var x = 0
        while x < w {
            guard colInk[x] > 0 else { x += 1; continue }
            var end = x
            var top = Int.max, bottom = -1, ink = 0
            while end < w, colInk[end] > 0 {
                top = min(top, colTop[end]); bottom = max(bottom, colBottom[end]); ink += colInk[end]
                end += 1
            }
            let bw = Double(end - x), bh = Double(bottom - top + 1)
            // Ignore specks (anti-aliasing, borders a pixel wide).
            if ink >= 3, bw >= 1.5 || bh >= 3 {
                // Context y runs bottom-up.
                let box = Box(x: r.minX + Double(x), y: r.maxY - Double(bottom + 1), width: bw, height: bh)
                result.append(Blob(box: box, isFlat: bh <= max(3, h * 0.3) && bw >= h * 0.25))
            }
            x = end
        }
        return result
    }

    /// Square-ish marks about a line tall: avatars, logos, checkboxes.
    static func isIcon(_ blob: Blob, textHeight h: Double) -> Bool {
        let ratio = blob.box.width / max(1, blob.box.height)
        return blob.box.height >= h * 0.9 && ratio > 0.6 && ratio < 1.6
    }
}

enum Recovery {
    /// Reads an empty cell again when it has ink: placeholders like "--" that Vision skips, or text it missed.
    static func emptyCell(image: CGImage, column: ClosedRange<Double>, band: ClosedRange<Double>, textHeight h: Double,
                          options: RecognitionOptions) async throws -> Cell? {
        let mid = (band.lowerBound + band.upperBound) / 2
        let half = max((band.upperBound - band.lowerBound) / 2, h * 0.7)
        let rect = Box(x: column.lowerBound + 1, y: mid - half, width: column.upperBound - column.lowerBound - 2, height: half * 2)
        var blobs = Ink.blobs(in: image, rect: rect, textHeight: h)
        guard !blobs.isEmpty else { return nil }
        // Leading icons (avatars) are decoration, not content.
        while let first = blobs.first, Ink.isIcon(first, textHeight: h) { blobs.removeFirst() }
        guard !blobs.isEmpty else { return nil }
        let inkBox = Box.enclosing(blobs.map(\.box))!
        let crop = inkBox.insetBy(dx: -h * 1.0, dy: -h * 0.4)

        var readings: [String] = []
        for target in [64.0, 40.0] {
            let words = try await Recognizer.readCrop(image, crop: crop, textHeight: h, targetHeight: target, options: options)
                .sorted { $0.box.minX < $1.box.minX }
                .map { Word(text: $0.text, box: $0.box, confidence: 1) }
                .filter { !Layout.isGlyphNoise($0) }
            let text = words.map(\.text).joined(separator: " ")
            if !text.isEmpty { readings.append(text) }
        }
        if let first = readings.first {
            let agreed = readings.count == 2 && readings[0] == readings[1]
            return Cell(text: first, confidence: agreed ? 0.67 : 0.34, flags: [.uncertain], box: inkBox,
                        alternatives: Array(Set(readings.dropFirst()).subtracting([first])))
        }
        // Dashes: one or two flat marks.
        if blobs.allSatisfy(\.isFlat) {
            let width = blobs.reduce(0) { $0 + $1.box.width }
            let text = blobs.count >= 2 || width >= h * 0.9 ? "--" : "-"
            // Two separate, even marks are unmistakably "--".
            let clean = blobs.count == 2 && abs(blobs[0].box.width - blobs[1].box.width) <= max(2, h * 0.15)
            return Cell(text: text, confidence: clean ? 0.9 : 0.5, flags: clean ? [] : [.uncertain], box: inkBox, alternatives: [])
        }
        // Something is there that couldn't be read: show an empty, flagged cell so it gets looked at.
        return Cell(text: "", confidence: 0, flags: [.uncertain], box: inkBox)
    }

    /// Glued link icons ("888-756-3251Śš") and similar: trims characters until the value matches the column's type.
    static func fitType(_ text: String, type: FieldType) -> String? {
        guard [.email, .phone, .url].contains(type), FieldType.classify(text) != type else { return nil }
        var t = text
        for _ in 0..<4 {
            guard let last = t.last else { break }
            t.removeLast()
            if last.isWhitespace { continue }
            let trimmed = t.trimmingCharacters(in: .whitespaces)
            if FieldType.classify(trimmed) == type { return trimmed }
        }
        return nil
    }

    /// Sans-serif "I" and "l" look the same; an email written in lower case has no capital I.
    static func fixEmail(_ text: String) -> String {
        guard FieldType.classify(text) == .email, text.contains("I") else { return text }
        let others = text.filter { $0.isLetter && $0 != "I" }
        guard others == others.lowercased() else { return text }
        return text.replacingOccurrences(of: "I", with: "l")
    }

    /// Removes a stray leading glyph ("&H..", "ふH..") in text columns whose values otherwise start with a Latin letter or digit.
    static func stripLeadingJunk(_ cells: inout [[Cell]]) {
        guard let width = cells.first?.count else { return }
        let junk: Set<Character> = ["&", "\"", "'", "`", "~", "^", "*", "|", "\\", "/", "_", "=", "©", "®"]
        for c in 0..<width {
            let firsts = cells.compactMap { $0[c].text.first }
            guard firsts.count >= 3 else { continue }
            let latin = firsts.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.count
            guard Double(latin) >= Double(firsts.count) * 0.7 else { continue }
            for r in cells.indices {
                var t = cells[r][c].text
                guard t.count >= 2, let f = t.first, !(f.isASCII && (f.isLetter || f.isNumber)) else { continue }
                let next = t[t.index(after: t.startIndex)]
                let strayScript = !f.isASCII && f.isLetter
                guard (junk.contains(f) || strayScript), next.isASCII, next.isLetter || next.isNumber else { continue }
                cells[r][c].alternatives.insert(t, at: 0)
                t.removeFirst()
                cells[r][c].text = t
                cells[r][c].flags.insert(.uncertain)
            }
        }
    }

    /// Values that differ from a more common value in the same column only by letter case ("in progress" among
    /// many "In progress") take the common spelling: a status column has a fixed vocabulary.
    static func harmonizeVocabulary(_ cells: inout [[Cell]]) {
        guard let width = cells.first?.count else { return }
        for c in 0..<width {
            var counts: [String: Int] = [:]
            for row in cells where !row[c].text.isEmpty { counts[row[c].text, default: 0] += 1 }
            var byFolded: [String: [(String, Int)]] = [:]
            for (v, n) in counts.sorted(by: { $0.key < $1.key }) { byFolded[v.lowercased(), default: []].append((v, n)) }
            for r in cells.indices {
                let v = cells[r][c].text
                guard !v.isEmpty, let variants = byFolded[v.lowercased()], variants.count > 1 else { continue }
                let total = variants.reduce(0) { $0 + $1.1 }
                guard total >= 3 else { continue }
                // Labels are usually capitalized: when spellings differ only in the first letter's case, the
                // capitalized one wins; otherwise the most common spelling does.
                let capitalized = variants.filter { $0.0.first?.isUppercase == true }
                let onlyFirstLetter = Set(variants.map { String($0.0.dropFirst()) }).count == 1
                let chosen: (String, Int) = onlyFirstLetter && capitalized.count == 1
                    ? capitalized[0]
                    : variants.max(by: { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 > $1.0 })!
                guard chosen.0 != v else { continue }
                cells[r][c].alternatives.insert(v, at: 0)
                cells[r][c].text = chosen.0
                // A close call is worth a look.
                if Double(counts[v, default: 0]) >= Double(total) / 3 { cells[r][c].flags.insert(.uncertain) }
            }
        }
    }

    /// Exact shape: digits become 9, letters a, everything else stays. "+1 776-392-5845" → "+9 999-999-9999".
    static func shape(_ s: String) -> String {
        String(s.map { $0.isNumber ? "9" : ($0.isLetter ? "a" : $0) })
    }

    /// Runs collapsed: "Jun 15, 2025" → "a 9, 9".
    static func runShape(_ s: String) -> String {
        var out = ""
        for ch in shape(s) where out.last != ch || !(ch == "9" || ch == "a") { out.append(ch) }
        return out
    }

    /// Structured columns (phones, dates, amounts) share a format. A value that matches it except for a missing
    /// space gets the space back; a value that breaks the format is flagged for review.
    static func harmonizeShapes(_ cells: inout [[Cell]]) {
        guard let width = cells.first?.count else { return }
        let structured: Set<FieldType> = [.phone, .date, .dateTime, .money, .number, .percent]
        for c in 0..<width {
            let rows = cells.indices.filter { !cells[$0][c].text.isEmpty && !cells[$0][c].flags.contains(.truncated) }
            guard rows.count >= 4 else { continue }
            let type = FieldType.dominant(rows.map { cells[$0][c].text })
            guard structured.contains(type) else { continue }
            // Missing spaces.
            var groups: [String: [String: Int]] = [:]
            for r in rows {
                let sh = shape(cells[r][c].text)
                groups[sh.replacingOccurrences(of: " ", with: ""), default: [:]][sh, default: 0] += 1
            }
            for r in rows {
                let text = cells[r][c].text
                let sh = shape(text)
                let key = sh.replacingOccurrences(of: " ", with: "")
                guard let group = groups[key], let (best, n) = group.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }), best != sh,
                      n >= 2, Double(n) >= Double(group.values.reduce(0, +)) * 0.6,
                      best.filter({ $0 == " " }).count > sh.filter({ $0 == " " }).count else { continue }
                var chars = Array(text.filter { $0 != " " })
                var rebuilt = ""
                for ch in best {
                    if ch == " " { rebuilt.append(" ") } else if !chars.isEmpty { rebuilt.append(chars.removeFirst()) }
                }
                // Suggest, never rewrite: "+1(571)" really has no space on screen.
                cells[r][c].alternatives.removeAll { $0 == rebuilt }
                cells[r][c].alternatives.insert(rebuilt, at: 0)
                cells[r][c].flags.insert(.uncertain)
            }
            // Format outliers.
            var runs: [String: Int] = [:]
            for r in rows { runs[runShape(cells[r][c].text), default: 0] += 1 }
            guard let (dominant, n) = runs.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }), Double(n) >= Double(rows.count) * 0.8 else { continue }
            for r in rows where runShape(cells[r][c].text) != dominant {
                cells[r][c].flags.insert(.uncertain)
            }
        }
    }
}

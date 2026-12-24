import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MakeCSVKit

@Suite("Odd CSV files")
struct OddCSVTests {
    func file(_ bytes: [UInt8], _ name: String = "t.csv") throws -> URL {
        let url = tempDir("odd").appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func commaWithAnAccentAfterItIsStillQuoted() throws {
        // Swift sees "," + U+0301 as one Character that isn't ",".
        let rows = [["a,\u{301}b", "say \"\u{301}hi\"", "c"]]
        let url = try file([UInt8](CSVWriter().document(headers: ["A", "B", "C"], rows: rows)))
        let back = try CSVReader.readAll(url)
        #expect(back.count == 2 && back[1].count == 3)
        #expect(back[1].map { Array($0.utf8) } == rows[0].map { Array($0.utf8) })
    }

    @Test func utf16FilesAreRead() throws {
        let text = "Name\tCity\r\nZoë 😀\tKraków\r\n\"a\tb\"\t東京\r\n"
        for (bom, encoding) in [([0xFF, 0xFE] as [UInt8], String.Encoding.utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)] {
            let url = try file(bom + [UInt8](text.data(using: encoding)!), "unicode.txt")
            #expect(try CSVReader.readAll(url) == [["Name", "City"], ["Zoë 😀", "Kraków"], ["a\tb", "東京"]])
            let parts = try Splitter.split(url, rule: .rows(1), into: tempDir("utf16")).files
            #expect(try parts.map(CSVReader.readAll) == [[["Name", "City"], ["Zoë 😀", "Kraków"]], [["Name", "City"], ["a\tb", "東京"]]])
        }
    }

    @Test func utf16CharactersAcrossChunks() throws {
        // An odd number of units before the emoji puts a surrogate pair across the 4 MB chunk boundary.
        let filler = String(repeating: "x", count: (2 << 20) - 2)
        let text = "a\n" + filler + "😀😀\nend\n"
        let url = try file([0xFF, 0xFE] + [UInt8](text.data(using: .utf16LittleEndian)!))
        #expect(try CSVReader.readAll(url) == [["a"], [filler + "😀😀"], ["end"]])
    }

    @Test func oddButReadable() throws {
        #expect(try CSVReader.readAll(file([])) == [])
        #expect(try CSVReader.readAll(file([0xEF, 0xBB, 0xBF])) == [])
        #expect(try CSVReader.readAll(file(Array("a,b\r1,2\r".utf8))) == [["a", "b"], ["1", "2"]])
        #expect(try CSVReader.readAll(file(Array("a,\"\",\"x\"y,z\"q\"\n,".utf8))) == [["a", "", "xy", "z\"q\""], ["", ""]])
        #expect(try CSVReader.readAll(file(Array("a,b\0c\n\"\"\"\",\"\n\"".utf8))) == [["a", "b\0c"], ["\"", "\n"]])
        #expect(try CSVReader.readAll(file([0x63, 0x61, 0x66, 0xE9, 0x2C, 0x31])) == [["café", "1"]])
    }

    /// Random bytes: the reader never crashes, loses a byte, or disagrees with itself.
    @Test func randomBytesNeverCrash() throws {
        var random = SystemRandomNumberGenerator()
        let alphabet = Array("ab,;\t\"\"\r\n\n ".utf8) + [0, 0xC3, 0xA9, 0xFF]
        for _ in 0..<400 {
            let bytes = (0..<Int.random(in: 0...200, using: &random)).map { _ in alphabet.randomElement(using: &random)! }
            let url = try file(bytes)
            let reader = try CSVReader(url: url, delimiter: ",")
            guard !reader.hasBOM else { continue }
            var joined = Data()
            do {
                while let r = try reader.next() { joined.append(r.raw); #expect(!r.fields.isEmpty) }
                #expect(joined == Data(bytes))
            } catch is MakeCSVError {}
            try FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    @Test func aReadErrorIsNotTheEndOfTheFile() throws {
        // A folder opens but can't be read; the same path a failing disk takes.
        let folder = tempDir("folder.csv")
        #expect(throws: MakeCSVError.self) { try CSVReader.readAll(folder) }
    }
}

@Suite("Split and combine keep data")
struct ToolSafetyTests {
    func write(_ text: String, _ name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func splitNeverReplacesExistingParts() throws {
        let dir = tempDir("split-again")
        let input = try write("a\n1\n2\n", "data.csv", in: dir)
        let first = try Splitter.split(input, rule: .rows(1), into: dir)
        try Data("edited by hand".utf8).write(to: first.files[1])
        let second = try Splitter.split(input, rule: .rows(1), into: dir)
        #expect(second.files.map(\.lastPathComponent) == ["data 2-part-001.csv", "data 2-part-002.csv"])
        #expect(try String(contentsOf: first.files[1], encoding: .utf8) == "edited by hand")
    }

    @Test func aFailedSplitLeavesNoParts() throws {
        let dir = tempDir("split-fail"), out = tempDir("split-fail-out")
        let input = try write("a\n1\n2\n\"never closed\n", "bad.csv", in: dir)
        #expect(throws: MakeCSVError.self) { try Splitter.split(input, rule: .rows(1), into: out) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func combineReportsValuesWithoutAColumn() throws {
        let dir = tempDir("ragged")
        let a = try write("Name,City\nAva,Oslo,extra\nLiam,Rome,\n", "a.csv", in: dir)
        let b = try write("Name,City\nKai\n", "b.csv", in: dir)
        let r = try Combiner.combine(Combiner.plan(for: [a, b]), to: dir.appendingPathComponent("o.csv"))
        #expect(r.rowsWritten == 3)
        #expect(r.valuesWithoutColumn == 1)
    }

    @Test func anEmptyColumnDoesNotBlankTheOneItIsMergedWith() throws {
        let dir = tempDir("two-into-one")
        let a = try write("Email,Mail\nava@x.com,\n,liam@x.com\n", "a.csv", in: dir)
        let b = try write("Email\nkai@x.com\n", "b.csv", in: dir)
        var plan = try Combiner.plan(for: [a, b])
        plan.setTarget(.column(0), file: 0, column: 1)
        let out = dir.appendingPathComponent("o.csv")
        _ = try Combiner.combine(plan, to: out)
        #expect(try CSVReader.readAll(out) == [["Email"], ["ava@x.com"], ["liam@x.com"], ["kai@x.com"]])
    }

    @Test func columnChoicesSurviveAddingAndRemovingFiles() throws {
        let dir = tempDir("choices")
        let a = try write("Name,Mail,Old\n", "a.csv", in: dir), b = try write("Name,Email,Email\n", "b.csv", in: dir)
        let c = try write("City,Name\n", "c.csv", in: dir)
        var plan = try Combiner.plan(for: [a, b])
        plan.setTarget(.column(plan.outputHeaders.firstIndex(of: "Email")!), file: 0, column: 1)
        plan.setTarget(.leaveOut, file: 0, column: 2)
        plan.addSourceColumn = true
        for urls in [[a, b, c], [c, b, a]] {
            let next = try Combiner.plan(for: urls).keepingChoices(from: plan)
            let f = urls.firstIndex(of: a)!, g = urls.firstIndex(of: b)!
            #expect(next.inputs[f].mapping[1] == next.outputHeaders.firstIndex(of: "Email"))
            #expect(next.inputs[f].mapping[2] == nil)
            #expect(next.inputs[g].mapping[1] != next.inputs[g].mapping[2])
            #expect(next.addSourceColumn)
        }
    }

    @Test(.timeLimit(.minutes(1))) func planningManyWideFilesIsQuick() throws {
        let dir = tempDir("wide")
        let urls = try (0..<40).map { f in
            try write((0..<150).map { "Column \($0) of \($0 % 3 == 0 ? f : 0)" }.joined(separator: ",") + "\n", "\(f).csv", in: dir)
        }
        let plan = try Combiner.plan(for: urls)
        #expect(plan.unmatched.count == 40 * 50 - 0)
    }

    @Test func jsonKeysNeverRepeat() throws {
        let json = try Exporter.data(headers: ["A", "A", "A 2", ""], rows: [["1", "2", "3", "4"]], format: .json)
        let parsed = try JSONSerialization.jsonObject(with: json) as! [[String: String]]
        #expect(parsed[0].count == 4)
        #expect(parsed[0]["A 2"] == "3")
    }

    @Test func workbookLeavesOutCharactersXMLForbids() throws {
        let sheet = XLSXWriter.sheet(headers: ["a"], rows: [["x\u{FFFE}\u{FFFF}\u{0}\u{8}y"]])
        _ = try XMLDocument(data: Data(sheet.utf8))
        #expect(sheet.contains(">xy<"))
    }
}

@Suite("Odd images")
struct OddImageTests {
    @Test func veryLargeTextStillTiles() {
        for textHeight in [24.0, 355, 400, 900, 3_000] {
            for scale in [0.7, 1, 1.5] {
                let side = 3_200 / scale
                let tiles = Recognizer.tileRects(width: 6_000, height: 4_000, side: side, overlap: max(256, textHeight * 6))
                // The cores cover the image exactly once.
                #expect(abs(tiles.reduce(0) { $0 + $1.core.width * $1.core.height } - 24_000_000) < 1)
                #expect(tiles.allSatisfy { $0.rect.width <= side + 0.001 && $0.rect.height <= side + 0.001 })
            }
        }
    }

    func pdf(_ mediaBox: String, rotate: Int = 0) throws -> URL {
        // A black square in the page's lower left corner, as stored.
        let stream = "0 0 0 rg 0 0 20 20 re f"
        var out = "%PDF-1.4\n", offsets: [Int] = []
        for (i, body) in ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
                          "<</Type/Page/Parent 2 0 R/MediaBox[\(mediaBox)]/Rotate \(rotate)/Contents 4 0 R>>",
                          "<</Length \(stream.utf8.count)>>stream\n\(stream)\nendstream"].enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\(body)endobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 5\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        out += "trailer<</Size 5/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF"
        let url = tempDir("pdf").appendingPathComponent("p.pdf")
        try Data(out.utf8).write(to: url)
        return url
    }

    func isDark(_ image: CGImage, x: Int, y: Int) -> Bool {
        let p = RGBImage(image)!
        return p.rgba[(y * p.width + x) * 4] < 100
    }

    @Test func rotatedPDFPagesAreReadUpright() throws {
        let plain = try ImageLoader.load(ImageItem(url: pdf("0 0 200 100")))
        #expect(plain.width == 833 && plain.height == 417)
        #expect(isDark(plain, x: 10, y: 406))
        // Turned a quarter clockwise: the lower left corner is now the upper left one.
        let turned = try ImageLoader.load(ImageItem(url: pdf("0 0 200 100", rotate: 90)))
        #expect(turned.width == 417 && turned.height == 833)
        #expect(isDark(turned, x: 10, y: 10))
        #expect(!isDark(turned, x: 10, y: 822))
    }

    @Test func pagesOfAbsurdSizeDoNotCrash() throws {
        for box in ["0 0 1e30 1e30", "0 0 0 0", "0 0 99999999999 1", "0 0 14400 14400"] {
            let item = try ImageItem(url: pdf(box))
            if let size = ImageLoader.pixelSize(item) { #expect(size.width * size.height <= ImageLoader.maxPDFPixels * 1.01) }
            else { #expect(throws: MakeCSVError.self) { try ImageLoader.load(item) } }
        }
    }

    @Test func photosAreTurnedUpright() throws {
        let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 10, width: 10, height: 10))
        let url = tempDir("exif").appendingPathComponent("photo.png")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, ctx.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let image = try ImageLoader.load(ImageItem(url: url))
        #expect(image.width == 20 && image.height == 40)
        // Stored upper left becomes upper right.
        #expect(isDark(image, x: 17, y: 3))
        #expect(!isDark(image, x: 3, y: 3))
    }

    @Test func aTinyFileClaimingBillionsOfPixelsIsRefused() throws {
        // A PNG header for 100,000 × 100,000 pixels and nothing behind it.
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let content = Array(type.utf8) + body
            func be(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
            return be(UInt32(body.count)) + content + be(CRC32.checksum(Data(content)))
        }
        let side = withUnsafeBytes(of: UInt32(100_000).bigEndian, Array.init)
        let png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", side + side + [8, 6, 0, 0, 0])
            + chunk("IDAT", [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]) + chunk("IEND", [])
        let url = tempDir("bomb").appendingPathComponent("bomb.png")
        try Data(png).write(to: url)
        #expect(throws: MakeCSVError.self) { try ImageLoader.load(ImageItem(url: url)) }
    }
}

import Foundation
import Testing
@testable import MakeCSVKit

func tempDir(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("makecsv-tests/\(name)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("CSV reading and writing")
struct CSVTests {
    @Test func roundTripTrickyValues() throws {
        let rows = [
            ["plain", "with, comma", "with \"quotes\"", "multi\nline", " padded "],
            ["", "Ünïcödé 日本語", "=SUM(A1)", "a\r\nb", "last"],
        ]
        let url = tempDir("roundtrip").appendingPathComponent("t.csv")
        try CSVWriter().document(headers: ["A", "B", "C", "D", "E"], rows: rows, encoding: .utf8BOM).write(to: url)
        let back = try CSVReader.readAll(url)
        #expect(back[0] == ["A", "B", "C", "D", "E"])
        #expect(Array(back.dropFirst()) == rows)
    }

    @Test func sniffsSemicolonAndTab() throws {
        let dir = tempDir("sniff")
        try "a;b;c\n1;\"2;x\";3\n".write(to: dir.appendingPathComponent("s.csv"), atomically: true, encoding: .utf8)
        try "a\tb\n1\t2\n".write(to: dir.appendingPathComponent("t.csv"), atomically: true, encoding: .utf8)
        #expect(try CSVReader.readAll(dir.appendingPathComponent("s.csv")) == [["a", "b", "c"], ["1", "2;x", "3"]])
        #expect(try CSVReader.readAll(dir.appendingPathComponent("t.csv")) == [["a", "b"], ["1", "2"]])
    }

    @Test func readsAcrossChunkBoundaries() throws {
        // Values long enough that records straddle the reader's 4 MB chunks.
        let long = String(repeating: "x", count: 300_000)
        let rows = (0..<40).map { ["\($0)", long + "\"quoted\"\n" + long, "end"] }
        let url = tempDir("chunks").appendingPathComponent("big.csv")
        try CSVWriter().document(headers: ["i", "v", "e"], rows: rows).write(to: url)
        let back = try CSVReader.readAll(url)
        #expect(back.count == 41)
        #expect(Array(back.dropFirst()) == rows)
    }

    @Test func unterminatedQuoteIsAnError() throws {
        let url = tempDir("bad").appendingPathComponent("bad.csv")
        try "a,b\n1,\"open\n".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: MakeCSVError.self) { try CSVReader.readAll(url) }
    }
}

@Suite("Split and combine")
struct SplitCombineTests {
    func makeFile(rows: Int, name: String = "data") throws -> URL {
        let data = SampleData.contacts(rows)
        let url = tempDir("split").appendingPathComponent("\(name).csv")
        try CSVWriter().document(headers: data.headers, rows: data.rows).write(to: url)
        return url
    }

    @Test func splitByRowsKeepsEveryRowAndHeader() throws {
        let input = try makeFile(rows: 2_503)
        let out = tempDir("split-rows")
        let result = try Splitter.split(input, rule: .rows(1_000), into: out)
        #expect(result.files.count == 3)
        #expect(result.rows == 2_503)
        let parts = try result.files.map(CSVReader.readAll)
        #expect(parts.map { $0.count - 1 } == [1_000, 1_000, 503])
        #expect(parts.allSatisfy { $0[0] == parts[0][0] })
        // Joined back, the parts are the original file byte for byte.
        let original = try Data(contentsOf: input)
        var joined = Data()
        for (i, f) in result.files.enumerated() {
            let d = try Data(contentsOf: f)
            if i == 0 { joined.append(d) } else {
                let headerEnd = d.firstIndex(of: UInt8(ascii: "\n"))!
                joined.append(d[(headerEnd + 1)...])
            }
        }
        #expect(joined == original)
    }

    @Test func splitBySizeStaysUnderLimit() throws {
        let input = try makeFile(rows: 5_000)
        let out = tempDir("split-size")
        let limit = 100_000
        let result = try Splitter.split(input, rule: .bytes(limit), into: out)
        #expect(result.files.count > 1)
        for f in result.files {
            let size = try f.resourceValues(forKeys: [.fileSizeKey]).fileSize!
            #expect(size <= limit)
        }
        #expect(try result.files.map { try CSVReader.readAll($0).count - 1 }.reduce(0, +) == 5_000)
        let estimate = try Splitter.estimate(input, rule: .bytes(limit))
        #expect(estimate.parts == result.files.count)
    }

    @Test func combineMatchesHeadersByName() throws {
        let dir = tempDir("combine")
        let a = dir.appendingPathComponent("a.csv"), b = dir.appendingPathComponent("b.csv")
        try "Name,Email,Phone Number\nAva,ava@x.com,1\nLiam,liam@x.com,2\n".write(to: a, atomically: true, encoding: .utf8)
        try "email,NAME,City\nkai@x.com,Kai,Oslo\nava@x.com,Ava,\n".write(to: b, atomically: true, encoding: .utf8)
        var plan = try Combiner.plan(for: [a, b])
        #expect(plan.outputHeaders == ["Name", "Email", "Phone Number", "City"])
        #expect(plan.unmatched.count == 2)
        plan.addSourceColumn = true
        let out = dir.appendingPathComponent("out.csv")
        let result = try Combiner.combine(plan, to: out)
        #expect(result.rowsWritten == 4)
        let rows = try CSVReader.readAll(out)
        #expect(rows[0] == ["Name", "Email", "Phone Number", "City", "Source file"])
        #expect(rows[3] == ["Kai", "kai@x.com", "", "Oslo", "b.csv"])
        // Dropping a column and removing duplicate rows.
        plan.inputs[1].mapping[2] = nil
        plan.addSourceColumn = false
        plan.removeDuplicateRows = true
        let out2 = dir.appendingPathComponent("out2.csv")
        let r2 = try Combiner.combine(plan, to: out2)
        let rows2 = try CSVReader.readAll(out2)
        #expect(rows2[0] == ["Name", "Email", "Phone Number"])
        #expect(r2.rowsWritten == 4)
        #expect(r2.duplicatesRemoved == 0)
    }

    @Test func combineRemovesDuplicates() throws {
        let dir = tempDir("dupes")
        let a = dir.appendingPathComponent("a.csv"), b = dir.appendingPathComponent("b.csv")
        try "Name,Email\nAva,ava@x.com\nLiam,liam@x.com\n".write(to: a, atomically: true, encoding: .utf8)
        try "Name,Email\nLiam,liam@x.com\nKai,kai@x.com\n".write(to: b, atomically: true, encoding: .utf8)
        var plan = try Combiner.plan(for: [a, b])
        plan.removeDuplicateRows = true
        let r = try Combiner.combine(plan, to: dir.appendingPathComponent("o.csv"))
        #expect(r.rowsWritten == 3)
        #expect(r.duplicatesRemoved == 1)
    }

    @Test func combineCanReplaceOneOfItsInputs() throws {
        let dir = tempDir("overwrite")
        let a = dir.appendingPathComponent("a.csv"), b = dir.appendingPathComponent("b.csv")
        try "Name\nAva\nLiam\n".write(to: a, atomically: true, encoding: .utf8)
        try "Name\nKai\n".write(to: b, atomically: true, encoding: .utf8)
        let r = try Combiner.combine(try Combiner.plan(for: [a, b]), to: a)
        #expect(r.rowsWritten == 3)
        #expect(try CSVReader.readAll(a) == [["Name"], ["Ava"], ["Liam"], ["Kai"]])
    }

    @Test func aFailedCombineLeavesTheOutputAlone() throws {
        let dir = tempDir("failed")
        let a = dir.appendingPathComponent("a.csv"), b = dir.appendingPathComponent("b.csv")
        let out = dir.appendingPathComponent("out.csv")
        for url in [a, b] { try "Name\nAva\n".write(to: url, atomically: true, encoding: .utf8) }
        try "precious\n".write(to: out, atomically: true, encoding: .utf8)
        let plan = try Combiner.plan(for: [a, b])
        try FileManager.default.removeItem(at: b)
        #expect(throws: (any Error).self) { try Combiner.combine(plan, to: out) }
        #expect(try String(contentsOf: out, encoding: .utf8) == "precious\n")
    }
}

@Suite("Export formats")
struct ExportTests {
    @Test func xlsxIsAValidZipWithAllRows() throws {
        let data = SampleData.contacts(50)
        let xlsx = try Exporter.data(headers: data.headers, rows: data.rows, format: .xlsx)
        let dir = tempDir("xlsx")
        let url = dir.appendingPathComponent("t.xlsx")
        try xlsx.write(to: url)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-o", "-q", url.path, "-d", dir.appendingPathComponent("x").path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        let sheet = try String(contentsOf: dir.appendingPathComponent("x/xl/worksheets/sheet1.xml"), encoding: .utf8)
        #expect(sheet.contains(XLSXWriter.escape(data.rows[49][1])))
        #expect(sheet.components(separatedBy: "<row ").count - 1 == 51)
        // Well-formed XML.
        _ = try XMLDocument(data: Data(sheet.utf8))
    }

    @Test func jsonHasOneObjectPerRow() throws {
        let json = try Exporter.data(headers: ["A", "A", "B"], rows: [["1", "2", "x\"y"]], format: .json)
        let parsed = try JSONSerialization.jsonObject(with: json) as! [[String: String]]
        #expect(parsed == [["A": "1", "A 2": "2", "B": "x\"y"]])
    }

    @Test func excelCSVHasBOM() throws {
        let d = try Exporter.data(headers: ["a"], rows: [["é"]], format: .csvExcel)
        #expect(d.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
    }
}

@Suite("Values and merging")
struct ValueTests {
    @Test func classifiesTypes() {
        #expect(FieldType.classify("dana.whitfield@example.com") == .email)
        #expect(FieldType.classify("+1 844-555-0109 ext 209") == .phone)
        #expect(FieldType.classify("708.555.0135") == .phone)
        #expect(FieldType.classify("Aug 13, 2022 2:10 AM GMT+6") == .dateTime)
        #expect(FieldType.classify("$1,204.50") == .money)
        #expect(FieldType.classify("12.5%") == .percent)
        #expect(FieldType.classify("example.io") == .url)
        #expect(FieldType.classify("--") == .empty)
        #expect(FieldType.classify("Harbor & Finch") == .text)
    }

    @Test func cleanup() {
        #expect(Cleanup.phone.apply(to: "+1 (847) 287-6600") == "+18472876600")
        #expect(Cleanup.phone.apply(to: "708.555.0135") == "+17085550135")
        #expect(Cleanup.phone.apply(to: "+1 844-555-0109 ext 209") == "+18445550109;ext=209")
        #expect(Cleanup.isoDate.apply(to: "Aug 13, 2022 2:10 AM GMT+6") == "2022-08-13T02:10:00+06:00")
        #expect(Cleanup.isoDate.apply(to: "Mar 14, 2026") == "2026-03-14")
        #expect(Cleanup.emptyPlaceholders.apply(to: "--") == "")
        #expect(Cleanup.ellipsis.apply(to: "Nov 2…") == "Nov 2")
        #expect(Cleanup.plainNumber.apply(to: "$1,204.50") == "1204.50")
        #expect(Cleanup.plainNumber.apply(to: "1.204,50 €") == "1204.50")
        #expect(Cleanup([]).apply(to: "--") == "--")
    }

    @Test func truncation() {
        #expect(Truncation.normalize("Nov 2...") == "Nov 2…")
        #expect(Truncation.normalize("Non-.-") == "Non-…")
        #expect(Truncation.normalize("Apr 9,-") == "Apr 9,…")
        #expect(Truncation.normalize("Marketin_") == "Marketin…")
        #expect(Truncation.isClearlyTruncated("Aug 6,...^"))
        #expect(!Truncation.isClearlyTruncated("Harbor & Finch"))
    }

    @Test func headerMatching() {
        #expect(HeaderMatcher.matches("Phone Number", "phone_number"))
        #expect(HeaderMatcher.matches("Last Acti…", "Last Activity Date"))
        #expect(!HeaderMatcher.matches("Name", "Company name"))
    }

    func row(_ values: [String], truncated: Set<Int> = [], source: Int = 0) -> ExtractedRow {
        ExtractedRow(cells: values.enumerated().map { i, v in Cell(text: v, flags: truncated.contains(i) ? [.truncated] : []) }, sourceIndex: source)
    }

    @Test func mergeRemovesOverlapAndFillsTruncation() {
        let headers = ["Name", "Email", "Last activity"]
        let a = ExtractedTable(kind: .table, headers: headers, rows: [
            row(["Ava", "ava@x.com", "Nov 2…"], truncated: [2]),
            row(["Liam", "liam@x.com", "Oct 3, 2025"]),
            row(["Kai", "kai@x.com", "Jun 1…"], truncated: [2]),
        ])
        // Second screenshot scrolled down two rows, with a wider column.
        let b = ExtractedTable(kind: .table, headers: headers, rows: [
            row(["Liam", "liam@x.com", "Oct 3, 2025"]),
            row(["Kai", "kai@x.com", "Jun 1, 2025"]),
            row(["Emma", "emma@x.com", "May 9, 2025"]),
        ])
        let groups = BatchMerger.groups([a, b])
        #expect(groups.count == 1)
        let (merged, report) = BatchMerger.merge([a, b], sourceIndexes: [0, 1])
        #expect(merged.rows.map { $0.cells[0].text } == ["Ava", "Liam", "Kai", "Emma"])
        #expect(report.overlapRowsRemoved == 2)
        #expect(merged.rows[2].cells[2].text == "Jun 1, 2025")
        #expect(merged.rows[0].cells[2].flags.contains(.truncated))
    }

    @Test func groupsSeparateDifferentTables() {
        let a = ExtractedTable(kind: .table, headers: ["Name", "Email"], rows: [])
        let b = ExtractedTable(kind: .table, headers: ["Invoice", "Amount", "Due"], rows: [])
        let c = ExtractedTable(kind: .table, headers: ["name", "E-mail"], rows: [])
        let groups = BatchMerger.groups([a, b, c])
        #expect(groups.map(\.memberIndexes) == [[0, 2], [1]])
    }

    @Test func templatesPersistAndApply() throws {
        let store = TemplateStore(url: tempDir("tpl").appendingPathComponent("t.json"))
        let fields = [FieldChoice(index: 0, detectedName: "Name"), FieldChoice(index: 1, detectedName: "Marketin…", keep: false),
                      FieldChoice(index: 2, detectedName: "Phone", name: "Mobile", cleanup: .phone)]
        try store.save(FieldTemplate(signature: "name|marketin|phone", name: "CRM", fields: fields))
        let reloaded = TemplateStore(url: store.url)
        let t = try #require(reloaded.template(for: "name|marketin|phone"))
        let choices = t.choices(for: ["Name", "Marketing contact status", "Phone"])
        #expect(choices.map(\.keep) == [true, false, true])
        #expect(choices[2].name == "Mobile")
        let table = ExtractedTable(kind: .table, headers: ["Name", "Marketin…", "Phone"], rows: [row(["Ava", "Non-…", "(415) 555-0142"])])
        let out = table.exportRows(choices: choices)
        #expect(out.headers == ["Name", "Mobile"])
        #expect(out.rows == [["Ava", "+14155550142"]])
    }

    @Test func tabSeparatedAndHTMLForPasting() {
        let tsv = Exporter.tabSeparated(headers: ["Name", "Note"], rows: [["Ann", "a\tb"], ["Bo \"B\"", "x\ny"], ["Cy"]])
        #expect(tsv == "Name\tNote\nAnn\t\"a\tb\"\n\"Bo \"\"B\"\"\"\t\"x\ny\"\nCy\t\n")
        let html = Exporter.htmlTable(headers: ["A<B"], rows: [["1 & 2"], ["x\ny"]])
        #expect(html.contains("<th>A&lt;B</th>"))
        #expect(html.contains("<td>1 &amp; 2</td>"))
        #expect(html.contains("<td>x<br>y</td>"))
    }

    @Test func combineColumnTargetsRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("target-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.csv"), b = dir.appendingPathComponent("b.csv")
        try "Name,Email\nAnn,a@x.com\n".write(to: a, atomically: true, encoding: .utf8)
        try "Name,Email Phone\nBo,b@x.com\n".write(to: b, atomically: true, encoding: .utf8)
        var plan = try Combiner.plan(for: [a, b])
        #expect(plan.target(file: 1, column: 1) == .own)
        let email = try #require(plan.outputHeaders.firstIndex(of: "Email"))
        plan.setTarget(.column(email), file: 1, column: 1)
        #expect(plan.target(file: 1, column: 1) == .column(email))
        plan.setTarget(.leaveOut, file: 1, column: 1)
        #expect(plan.target(file: 1, column: 1) == .leaveOut)
        plan.setTarget(.own, file: 1, column: 1)
        #expect(plan.target(file: 1, column: 1) == .own)
        plan.setTarget(.column(email), file: 1, column: 1)
        let out = dir.appendingPathComponent("out.csv")
        _ = try Combiner.combine(plan, to: out)
        let rows = try CSVReader.readAll(out)
        #expect(rows[0] == ["Name", "Email"])
        #expect(rows.dropFirst().map { $0 } == [["Ann", "a@x.com"], ["Bo", "b@x.com"]])
    }
}

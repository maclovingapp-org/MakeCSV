import Foundation
import MakeCSVKit
import Testing
@testable import MakeCSV

@MainActor
@Suite("App model")
struct AppModelTests {
    @Test func settingsPersist() {
        let defaults = UserDefaults(suiteName: "makecsv-tests-\(UUID().uuidString)")!
        let a = ExtractSettings(defaults: defaults)
        #expect(a.output == .mergeSimilar)
        #expect(a.thoroughness == .maximum)
        a.output = .ask
        a.format = .xlsx
        let b = ExtractSettings(defaults: defaults)
        #expect(b.output == .ask)
        #expect(b.format == .xlsx)
        #expect(b.summary.contains("Excel"))
    }

    @Test func resultGroupCountsOnlyKeptColumns() {
        let table = ExtractedTable(kind: .table, headers: ["A", "B"], rows: [
            ExtractedRow(cells: [Cell(text: "x", flags: [.uncertain]), Cell(text: "y…", flags: [.truncated])], sourceIndex: 0),
        ])
        let group = TableGroup(signature: table.signature, kind: .table, headers: table.headers, memberIndexes: [0])
        let result = ResultGroup(group: group, members: [0], merge: true,
                                 choices: [FieldChoice(index: 0, detectedName: "A"), FieldChoice(index: 1, detectedName: "B", keep: false)],
                                 table: table, perImage: [table], name: "shot")
        #expect(result.uncertainCount == 1)
        #expect(result.truncatedCount == 0)
        #expect(result.keptCount == 1)
    }

    // MARK: Results

    func extraction(_ rows: [[String]], uncertain: Bool = false) -> ImageExtraction {
        let table = ExtractedTable(kind: .table, headers: ["Name", "City"], rows: rows.map {
            ExtractedRow(cells: $0.map { Cell(text: $0, flags: uncertain ? [.uncertain] : []) }, sourceIndex: 0)
        })
        return ImageExtraction(sourceURL: URL(fileURLWithPath: "/x.png"), pageIndex: 0, pixelSize: .zero, table: table, lines: [], duration: 0)
    }

    func item(_ name: String, page: Int = 0, _ rows: [[String]], uncertain: Bool = false) -> QueueItem {
        QueueItem(item: ImageItem(url: URL(fileURLWithPath: "/nowhere/\(name).png"), pageIndex: page), status: .done,
                  extraction: extraction(rows, uncertain: uncertain))
    }

    @Test func reviewEditsSurviveAddingScreenshots() throws {
        let model = AppModel()
        model.settings.output = .mergeSimilar
        model.queue = [item("a", [["Ava", "0slo"], ["Liam", "Rome"]], uncertain: true)]
        model.buildResults()
        let group = try #require(model.results.first)
        group.table.rows[0].cells[1].text = "Oslo"
        group.table.rows[0].cells[1].flags = [.edited]
        group.table.rows[1].cells[0].flags = []        // Looks Right
        group.choices[0].name = "Full name"
        group.choices[1].keep = false
        model.queue.append(item("b", [["Liam", "Rome"], ["Kai", "Bern"]]))
        model.buildResults()
        #expect(model.results.count == 1)
        #expect(model.results[0] === group)   // an open review sheet stays on the live result
        #expect(group.table.rows.map { $0.cells[0].text } == ["Ava", "Liam", "Kai"])
        #expect(group.table.rows[0].cells[1].text == "Oslo")
        #expect(!group.table.rows[1].cells[0].flags.contains(.uncertain))
        #expect(group.choices.map(\.name) == ["Full name", "City"])
        #expect(group.choices.map(\.keep) == [true, false])
        // And again, now that the edits are part of the updated table.
        model.queue.append(item("c", [["Emma", "Lima"]]))
        model.buildResults()
        #expect(group.table.rows.count == 4)
        #expect(group.table.rows[0].cells[1].text == "Oslo")
    }

    @Test func aStoppedRunCannotTouchANewList() async throws {
        let model = AppModel()
        model.add([SnapshotTests.fixture])
        #expect(model.isRunning)
        model.clear()
        model.queue = [item("other", [["Ava", "Oslo"]])]
        model.buildResults()
        // The stopped read reports back within a few seconds.
        try await Task.sleep(for: .seconds(4))
        #expect(model.queue[0].status == .done)
        #expect(model.queue[0].extraction?.table.rows.count == 1)
        #expect(model.results.first?.table.rows.count == 1)
    }

    @Test func exportingToAFolderKeepsEveryFileAndReportsFailures() throws {
        let model = AppModel()
        model.settings.format = .csv
        model.queue = [item("a", [["Ava", "Oslo"], ["Liam", "Rome"]]), item("a", page: 1, [["Liam", "Rome"], ["Kai", "Bern"]]), item("A", [["Emma", "Lima"]])]
        model.buildResults()
        let group = try #require(model.results.first)
        group.merge = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = model.export([group], to: folder)
        #expect(files.map(\.lastPathComponent) == ["a.csv", "a-page-2.csv", "A 2.csv"])
        #expect(try CSVReader.readAll(files[1]) == [["Name", "City"], ["Liam", "Rome"], ["Kai", "Bern"]])
        #expect(model.notice == nil)
        #expect(model.export([group], to: folder.appendingPathComponent("missing")).isEmpty)
        #expect(model.notice?.contains("Couldn’t save") == true)
    }

    @Test func absurdSplitSizesDoNotCrash() {
        let split = SplitModel()
        split.mode = .size
        for size in [1e40, -5, 0, .infinity] {
            split.megabytes = size
            if case .bytes(let n) = split.rule { #expect(n >= 0) }
        }
    }
}

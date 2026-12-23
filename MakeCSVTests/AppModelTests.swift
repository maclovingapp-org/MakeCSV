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
}

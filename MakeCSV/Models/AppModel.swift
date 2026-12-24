import AppKit
import MaclovingKit
import MakeCSVKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum Section: String, CaseIterable, Identifiable {
    case extract, combine, split
    var id: String { rawValue }
    var title: String {
        switch self {
        case .extract: "Extract"
        case .combine: "Combine"
        case .split: "Split"
        }
    }
    var symbol: String {
        switch self {
        case .extract: "text.viewfinder"
        case .combine: "arrow.triangle.merge"
        case .split: "square.split.2x1"
        }
    }
}

/// Settings chosen in the drop window, remembered between launches.
@MainActor
@Observable
final class ExtractSettings {
    var output: BatchOutput { didSet { save() } }
    var format: ExportFormat { didSet { save() } }
    var layout: LayoutChoice { didSet { save() } }
    var thoroughness: Thoroughness { didSet { save() } }
    var engine: RecognitionEngine { didSet { save() } }
    var removeAllDuplicates: Bool { didSet { save() } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        output = BatchOutput(rawValue: defaults.string(forKey: "output") ?? "") ?? .mergeSimilar
        format = ExportFormat(rawValue: defaults.string(forKey: "format") ?? "") ?? .csv
        layout = LayoutChoice(rawValue: defaults.string(forKey: "layout") ?? "") ?? .automatic
        thoroughness = Thoroughness(rawValue: defaults.string(forKey: "thoroughness") ?? "") ?? .maximum
        engine = RecognitionEngine(rawValue: defaults.string(forKey: "engine") ?? "") ?? .auto
        removeAllDuplicates = defaults.bool(forKey: "removeAllDuplicates")
    }

    private func save() {
        defaults.set(output.rawValue, forKey: "output")
        defaults.set(format.rawValue, forKey: "format")
        defaults.set(layout.rawValue, forKey: "layout")
        defaults.set(thoroughness.rawValue, forKey: "thoroughness")
        defaults.set(engine.rawValue, forKey: "engine")
        defaults.set(removeAllDuplicates, forKey: "removeAllDuplicates")
    }

    var summary: String {
        let what = output == .perImage ? "one file per screenshot" : output == .ask ? "you choose how to group the files" : "similar screenshots merged into one file"
        return "Exports \(format.shortTitle), \(what)."
    }

    var options: ExtractionOptions {
        ExtractionOptions(recognition: RecognitionOptions(thoroughness: thoroughness, engine: engine), layout: layout)
    }
}

extension ExportFormat {
    var shortTitle: String {
        switch self {
        case .csv: "CSV"
        case .csvExcel: "CSV for Excel"
        case .xlsx: "Excel workbooks"
        case .json: "JSON"
        }
    }
    /// Short names for the Export format menu.
    var menuTitle: String {
        switch self {
        case .csv: "CSV"
        case .csvExcel: "CSV for Excel"
        case .xlsx: "Excel (.xlsx)"
        case .json: "JSON"
        }
    }
    var contentType: UTType {
        switch self {
        case .csv, .csvExcel: .commaSeparatedText
        case .xlsx: UTType(filenameExtension: "xlsx") ?? .data
        case .json: .json
        }
    }
}

struct QueueItem: Identifiable {
    enum Status: Equatable {
        case waiting, reading, done, failed(String)
    }

    let id = UUID()
    var item: ImageItem
    var status: Status = .waiting
    var extraction: ImageExtraction?
}

/// One output: a group of images with the same table layout, with the user's field choices.
@MainActor
@Observable
final class ResultGroup: Identifiable {
    let id = UUID()
    var group: TableGroup
    /// Queue indexes in batch order.
    var members: [Int]
    var merge: Bool
    var choices: [FieldChoice]
    var templateName: String?
    var rememberChoices = true
    var reviewedFields = false
    /// The merged table (or the single image's table), editable in review.
    var table: ExtractedTable
    /// Per-image tables, for exporting one file per image.
    var perImage: [ExtractedTable]
    var report = MergeReport()
    var name: String
    /// The table before any review edits, to tell what the user changed.
    private(set) var unedited: ExtractedTable
    /// The user picked one file or a file per screenshot for this group.
    var mergeChosen = false

    init(group: TableGroup, members: [Int], merge: Bool, choices: [FieldChoice], table: ExtractedTable, perImage: [ExtractedTable], name: String) {
        self.group = group; self.members = members; self.merge = merge; self.choices = choices
        self.table = table; self.perImage = perImage; self.name = name; self.unedited = table
    }

    /// Takes over a newer reading of the same group (more screenshots, a retry) and keeps what the user did:
    /// edited cells, field choices and the output choice.
    func update(from new: ResultGroup) {
        struct Place: Hashable { var source: Int, row: Int, column: Int }
        var edits: [Place: (before: Cell, after: Cell)] = [:]
        for (row, old) in zip(table.rows, unedited.rows) where row != old {
            for (c, cell) in row.cells.enumerated() where c < old.cells.count && cell != old.cells[c] {
                edits[Place(source: row.sourceIndex, row: row.sourceRow, column: c)] = (old.cells[c], cell)
            }
        }
        unedited = new.table
        var merged = new.table
        if !edits.isEmpty {
            for r in merged.rows.indices {
                let row = merged.rows[r]
                for c in row.cells.indices {
                    guard let edit = edits[Place(source: row.sourceIndex, row: row.sourceRow, column: c)] else { continue }
                    // A screenshot read again may say something else now; an edit only applies to what it corrected.
                    if edit.after.flags.contains(.edited) || edit.before.text == row.cells[c].text { merged.rows[r].cells[c] = edit.after }
                }
            }
        }
        table = merged
        if choices.count == new.choices.count {
            choices = zip(choices, new.choices).map { mine, detected in
                var c = mine
                if mine.name == mine.detectedName { c.name = detected.detectedName }
                c.detectedName = detected.detectedName
                return c
            }
        } else {
            choices = new.choices
        }
        if !mergeChosen { merge = new.merge }
        group = new.group
        members = new.members
        perImage = new.perImage
        report = new.report
        templateName = templateName ?? new.templateName
        reviewedFields = reviewedFields || new.reviewedFields
    }

    var keptCount: Int { choices.filter(\.keep).count }
    var reviewCount: Int { table.rows.reduce(0) { $0 + $1.cells.enumerated().filter { i, c in c.needsReview && isKept(i) }.count } }
    var uncertainCount: Int { table.rows.reduce(0) { $0 + $1.cells.enumerated().filter { i, c in c.flags.contains(.uncertain) && isKept(i) }.count } }
    var truncatedCount: Int { table.rows.reduce(0) { $0 + $1.cells.enumerated().filter { i, c in c.flags.contains(.truncated) && isKept(i) }.count } }

    func isKept(_ column: Int) -> Bool { choices.first { $0.index == column }?.keep ?? true }
}

@MainActor
@Observable
final class AppModel {
    var section: Section = .extract
    let settings = ExtractSettings()
    let templates = TemplateStore(url: TemplateStore.defaultURL)
    let macloving = Macloving(appSlug: "makecsv")

    // Extract
    var queue: [QueueItem] = []
    var results: [ResultGroup] = []
    var isRunning = false
    var startedAt: Date?
    var finishedIn: TimeInterval?
    var notice: String?
    var reviewing: ResultGroup?
    var fieldReview: ResultGroup?
    private var runTask: Task<Void, Never>?
    private var startQueued = false
    /// Which run events belong to. A stopped run keeps going for a moment; what it still reports is ignored.
    private var runID = 0

    var doneCount: Int { queue.filter { $0.status == .done }.count }
    var failedCount: Int { queue.filter { if case .failed = $0.status { true } else { false } }.count }
    var progress: Double { queue.isEmpty ? 0 : Double(doneCount + failedCount) / Double(queue.count) }

    // MARK: Adding

    func add(_ urls: [URL]) {
        let items = ImageLoader.items(from: urls)
        let known = Set(queue.map(\.item.id))
        let fresh = items.filter { !known.contains($0.id) }
        let skipped = urls.count > 0 && items.isEmpty
        queue += fresh.map { QueueItem(item: $0) }
        if skipped {
            notice = "Nothing to add. MakeCSV reads \(ImageLoader.supportedSummary) files."
        } else if fresh.count < items.count {
            notice = "\(items.count - fresh.count) already in the list."
        } else {
            notice = nil
        }
        if !fresh.isEmpty { startWhenFree() }
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = ImageLoader.supportedTypes + [.folder]
        panel.message = "Choose screenshots or folders of screenshots."
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func clear() {
        cancel()
        queue = []
        results = []
        finishedIn = nil
        notice = nil
    }

    // MARK: Running

    func start() {
        let pending = queue.indices.filter { queue[$0].status == .waiting }
        guard !pending.isEmpty else { return }
        isRunning = true
        startedAt = Date()
        finishedIn = nil
        let items = pending.map { queue[$0].item }
        let options = settings.options
        let indexMap = pending
        runID += 1
        let run = runID
        runTask = Task { [weak self] in
            await BatchExtractor.run(items, options: options) { event in
                Task { @MainActor in
                    guard let self, self.runID == run else { return }
                    self.handle(event, indexMap: indexMap)
                }
            }
            await MainActor.run {
                guard let self, self.runID == run else { return }
                self.isRunning = false
                if let s = self.startedAt { self.finishedIn = Date().timeIntervalSince(s) }
                self.buildResults()
                // Screenshots added or retried while this run was busy start now.
                if self.startQueued {
                    self.startQueued = false
                    self.start()
                }
            }
        }
    }

    var failedItems: [QueueItem] {
        queue.filter { if case .failed = $0.status { true } else { false } }
    }

    /// Reads one failed screenshot again.
    func retry(_ id: QueueItem.ID) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[i].status = .waiting
        queue[i].extraction = nil
        startWhenFree()
    }

    /// Reads every failed screenshot again.
    func retryFailed() {
        for i in queue.indices {
            if case .failed = queue[i].status {
                queue[i].status = .waiting
                queue[i].extraction = nil
            }
        }
        startWhenFree()
    }

    private func startWhenFree() {
        if isRunning { startQueued = true } else { start() }
    }

    func cancel() {
        guard isRunning else { return }
        runTask?.cancel()
        runTask = nil
        runID += 1
        isRunning = false
        startQueued = false
        for i in queue.indices where queue[i].status == .reading { queue[i].status = .waiting }
        if let startedAt { finishedIn = Date().timeIntervalSince(startedAt) }
        buildResults()
    }

    func handle(_ event: BatchEvent, indexMap: [Int]) {
        switch event {
        case .started(let i):
            guard indexMap.indices.contains(i), queue.indices.contains(indexMap[i]) else { return }
            queue[indexMap[i]].status = .reading
        case .finished(let i, let extraction):
            guard indexMap.indices.contains(i), queue.indices.contains(indexMap[i]) else { return }
            queue[indexMap[i]].status = .done
            queue[indexMap[i]].extraction = extraction
        case .failed(let i, let message):
            guard indexMap.indices.contains(i), queue.indices.contains(indexMap[i]) else { return }
            queue[indexMap[i]].status = message == "Cancelled" ? .waiting : .failed(message)
        }
    }

    /// Groups finished images by table layout and builds each output. Results already on screen are updated in
    /// place, so review edits and field choices survive adding or retrying screenshots.
    func buildResults() {
        let done = queue.indices.filter { queue[$0].extraction != nil }
        let tables = done.map { queue[$0].extraction!.table }
        let groups = BatchMerger.groups(tables)
        var built: [ResultGroup] = []
        for g in groups {
            let members = g.memberIndexes.map { done[$0] }
            let memberTables = g.memberIndexes.map { i -> ExtractedTable in
                var t = tables[i]
                t.rows = t.rows.enumerated().map { var r = $1; r.sourceIndex = done[i]; r.sourceRow = $0; return r }
                return t
            }
            let merge = settings.output != .perImage
            let (merged, report) = BatchMerger.merge(memberTables, sourceIndexes: members, removeAllDuplicates: settings.removeAllDuplicates)
            let template = templates.template(for: g.signature)
            let choices = template?.choices(for: merged.headers) ?? merged.headers.enumerated().map { FieldChoice(index: $0, detectedName: $1) }
            let firstName = queue[members[0]].item.url.deletingPathExtension().lastPathComponent
            let result = ResultGroup(group: g, members: members, merge: merge, choices: choices, table: merged,
                                     perImage: memberTables, name: firstName)
            result.report = report
            result.templateName = template?.name
            result.reviewedFields = template != nil
            if let existing = results.first(where: { old in
                old.members.contains(where: members.contains) && !built.contains { $0 === old }
                    && old.table.headers.count == merged.headers.count && old.group.kind == g.kind
            }) {
                existing.update(from: result)
                built.append(existing)
            } else {
                built.append(result)
            }
        }
        results = built
    }

    func setMerge(_ group: ResultGroup, _ merge: Bool) {
        group.merge = merge
        group.mergeChosen = true
    }

    func saveTemplate(for group: ResultGroup) {
        guard group.rememberChoices else { return }
        let name = group.templateName ?? group.choices.filter(\.keep).prefix(3).map(\.name).joined(separator: ", ")
        do {
            try templates.save(FieldTemplate(signature: group.group.signature, name: name, fields: group.choices))
        } catch {
            notice = "Couldn’t save these field choices for next time: \(error.localizedDescription)"
        }
        group.templateName = name
    }

    // MARK: Exporting

    func export(_ group: ResultGroup) {
        let format = settings.format
        if group.merge || group.members.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.contentType]
            panel.nameFieldStringValue = group.name + "." + format.fileExtension
            panel.canCreateDirectories = true
            panel.message = "Save \(group.table.rows.count) rows as \(format.shortTitle)."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            reveal(write([(group.table, group.choices, url)], format: format))
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Save Here"
            panel.message = "Choose a folder for \(group.perImage.count) files, one per screenshot."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            reveal(export([group], to: folder))
        }
    }

    func exportAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose a folder for all results."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        reveal(export(results, to: folder))
    }

    private func reveal(_ files: [URL]) {
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    /// Writes groups into a folder, never over an existing file. Returns the files that were saved.
    func export(_ groups: [ResultGroup], to folder: URL) -> [URL] {
        let format = settings.format
        var files: [(ExtractedTable, [FieldChoice], URL)] = []
        var taken = Set<String>()
        func add(_ table: ExtractedTable, _ group: ResultGroup, name: String) {
            files.append((table, group.choices, uniqueURL(folder.appendingPathComponent(name + "." + format.fileExtension), taken: &taken)))
        }
        for group in groups {
            if group.merge || group.members.count == 1 {
                add(group.table, group, name: group.name)
            } else {
                for (k, table) in group.perImage.enumerated() {
                    // Apply the review's edits: rows from this image in the reviewed table.
                    var edited = table
                    let source = group.members[k]
                    var reviewed: [Int: ExtractedRow] = [:]
                    for row in group.table.rows where row.sourceIndex == source { reviewed[row.sourceRow] = row }
                    // Rows the merge dropped as overlap still belong to this screenshot's own file.
                    edited.rows = table.rows.map { reviewed[$0.sourceRow] ?? $0 }
                    let item = queue[source].item
                    add(edited, group, name: item.url.deletingPathExtension().lastPathComponent
                        + (item.pageIndex > 0 ? "-page-\(item.pageIndex + 1)" : ""))
                }
            }
        }
        return write(files, format: format)
    }

    // MARK: Pasting into spreadsheets

    /// Puts the group's kept columns on the pasteboard as a table (HTML and tab-separated text), which Google
    /// Sheets, Numbers and Excel paste as cells.
    @discardableResult
    func copyTable(_ group: ResultGroup) -> Int {
        let out = group.table.exportRows(choices: group.choices)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Exporter.htmlTable(headers: out.headers, rows: out.rows), forType: .html)
        pasteboard.setString(Exporter.tabSeparated(headers: out.headers, rows: out.rows), forType: .string)
        notice = "Copied \(out.rows.count) row\(out.rows.count == 1 ? "" : "s"). Paste into any spreadsheet."
        return out.rows.count
    }

    /// Copies the table and opens a new Google Sheet in the browser, where ⌘V pastes it. No Google sign-in in
    /// the app: the browser's own Google session is used.
    func openInGoogleSheets(_ group: ResultGroup) {
        let n = copyTable(group)
        NSWorkspace.shared.open(URL(string: "https://sheets.new")!)
        notice = "Copied \(n) row\(n == 1 ? "" : "s"). In the new Google Sheet, click cell A1 and press ⌘V."
    }

    /// Saves each table and returns the files that were written. Any failure stays on screen, however many
    /// files after it were fine.
    private func write(_ files: [(table: ExtractedTable, choices: [FieldChoice], url: URL)], format: ExportFormat) -> [URL] {
        var written: [URL] = []
        var failures: [String] = []
        for file in files {
            let out = file.table.exportRows(choices: file.choices)
            do {
                try Exporter.data(headers: out.headers, rows: out.rows, format: format).write(to: file.url, options: .atomic)
                written.append(file.url)
            } catch {
                failures.append("Couldn’t save “\(file.url.lastPathComponent)”: \(error.localizedDescription)")
            }
        }
        notice = failures.first.map { failures.count == 1 ? $0 : "\($0) \(failures.count - 1) more couldn’t be saved either." }
        return written
    }

    private func uniqueURL(_ url: URL, taken: inout Set<String>) -> URL {
        var candidate = url
        var n = 2
        while taken.contains(candidate.path.lowercased()) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n)")
                .appendingPathExtension(url.pathExtension)
            n += 1
        }
        taken.insert(candidate.path.lowercased())
        return candidate
    }

    // MARK: Review helpers

    func sourceImage(for row: ExtractedRow) -> QueueItem? {
        queue.indices.contains(row.sourceIndex) ? queue[row.sourceIndex] : nil
    }
}

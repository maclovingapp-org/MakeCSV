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

    init(group: TableGroup, members: [Int], merge: Bool, choices: [FieldChoice], table: ExtractedTable, perImage: [ExtractedTable], name: String) {
        self.group = group; self.members = members; self.merge = merge; self.choices = choices
        self.table = table; self.perImage = perImage; self.name = name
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
    private var retryQueued = false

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
        if !fresh.isEmpty, !isRunning { start() }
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
        runTask = Task { [weak self] in
            await BatchExtractor.run(items, options: options) { event in
                Task { @MainActor in self?.handle(event, indexMap: indexMap) }
            }
            await MainActor.run {
                guard let self else { return }
                self.isRunning = false
                if let s = self.startedAt { self.finishedIn = Date().timeIntervalSince(s) }
                self.buildResults()
                // Screenshots retried while this run was busy start now.
                if self.retryQueued {
                    self.retryQueued = false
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
        restartForRetry()
    }

    /// Reads every failed screenshot again.
    func retryFailed() {
        for i in queue.indices {
            if case .failed = queue[i].status {
                queue[i].status = .waiting
                queue[i].extraction = nil
            }
        }
        restartForRetry()
    }

    private func restartForRetry() {
        if isRunning { retryQueued = true } else { start() }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
        for i in queue.indices where queue[i].status == .reading { queue[i].status = .waiting }
    }

    private func handle(_ event: BatchEvent, indexMap: [Int]) {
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

    /// Groups finished images by table layout and builds each output.
    func buildResults() {
        let done = queue.indices.filter { queue[$0].extraction != nil }
        let tables = done.map { queue[$0].extraction!.table }
        let groups = BatchMerger.groups(tables)
        var built: [ResultGroup] = []
        for g in groups {
            let members = g.memberIndexes.map { done[$0] }
            let memberTables = g.memberIndexes.map { i -> ExtractedTable in
                var t = tables[i]
                t.rows = t.rows.map { var r = $0; r.sourceIndex = done[i]; return r }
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
            built.append(result)
        }
        results = built
    }

    func setMerge(_ group: ResultGroup, _ merge: Bool) {
        group.merge = merge
    }

    func saveTemplate(for group: ResultGroup) {
        guard group.rememberChoices else { return }
        let name = group.templateName ?? group.choices.filter(\.keep).prefix(3).map(\.name).joined(separator: ", ")
        try? templates.save(FieldTemplate(signature: group.group.signature, name: name, fields: group.choices))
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
            write(group.table, choices: group.choices, format: format, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Save Here"
            panel.message = "Choose a folder for \(group.perImage.count) files, one per screenshot."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            var written: [URL] = []
            for (k, table) in group.perImage.enumerated() {
                // Apply the review's edits: rows from this image in the reviewed table.
                var edited = table
                let source = group.members[k]
                let reviewedRows = group.table.rows.filter { $0.sourceIndex == source }
                if !reviewedRows.isEmpty { edited.rows = reviewedRows }
                let name = queue[source].item.url.deletingPathExtension().lastPathComponent
                    + (queue[source].item.pageIndex > 0 ? "-page-\(queue[source].item.pageIndex + 1)" : "")
                let url = uniqueURL(folder.appendingPathComponent(name).appendingPathExtension(format.fileExtension))
                write(edited, choices: group.choices, format: format, to: url)
                written.append(url)
            }
            NSWorkspace.shared.activateFileViewerSelecting(written)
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
        var written: [URL] = []
        for group in results {
            if group.merge || group.members.count == 1 {
                let url = uniqueURL(folder.appendingPathComponent(group.name).appendingPathExtension(settings.format.fileExtension))
                write(group.table, choices: group.choices, format: settings.format, to: url)
                written.append(url)
            } else {
                for (k, table) in group.perImage.enumerated() {
                    var edited = table
                    let source = group.members[k]
                    let reviewedRows = group.table.rows.filter { $0.sourceIndex == source }
                    if !reviewedRows.isEmpty { edited.rows = reviewedRows }
                    let url = uniqueURL(folder.appendingPathComponent(queue[source].item.url.deletingPathExtension().lastPathComponent)
                        .appendingPathExtension(settings.format.fileExtension))
                    write(edited, choices: group.choices, format: settings.format, to: url)
                    written.append(url)
                }
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting(written)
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

    private func write(_ table: ExtractedTable, choices: [FieldChoice], format: ExportFormat, to url: URL) {
        let out = table.exportRows(choices: choices)
        do {
            try Exporter.data(headers: out.headers, rows: out.rows, format: format).write(to: url, options: .atomic)
            notice = nil
        } catch {
            notice = "Couldn’t save “\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }

    private func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n)")
                .appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }

    // MARK: Review helpers

    func sourceImage(for row: ExtractedRow) -> QueueItem? {
        queue.indices.contains(row.sourceIndex) ? queue[row.sourceIndex] : nil
    }
}

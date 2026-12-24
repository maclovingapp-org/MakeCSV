import MakeCSVKit
import SwiftUI
import UniformTypeIdentifiers

private let csvTypes: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText, UTType(filenameExtension: "csv") ?? .commaSeparatedText]

private func isCSV(_ url: URL) -> Bool {
    ["csv", "tsv", "txt"].contains(url.pathExtension.lowercased())
}

// MARK: - Combine

@MainActor
@Observable
final class CombineModel {
    var plan: CombinePlan?
    var error: String?
    var result: String?
    var isWorking = false
    var progress = 0.0
    var encoding: CSVEncoding = .utf8

    func add(_ urls: [URL]) { add(urls, to: plan?.inputs.map(\.url) ?? []) }

    private func add(_ urls: [URL], to existing: [URL]) {
        let previous = plan
        let files = urls.flatMap { url -> [URL] in
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
                    .filter(isCSV).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }
            return isCSV(url) ? [url] : []
        }
        let all = existing + files.filter { !existing.contains($0) }
        guard !all.isEmpty else {
            error = "Choose CSV files (.csv, .tsv or .txt)."
            return
        }
        do {
            let fresh = try Combiner.plan(for: all)
            // Keep earlier mapping choices for files already in the list.
            plan = previous.map(fresh.keepingChoices(from:)) ?? fresh
            error = nil
            result = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func remove(_ url: URL) {
        let rest = (plan?.inputs.map(\.url) ?? []).filter { $0 != url }
        if rest.isEmpty { plan = nil } else { add([], to: rest) }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = csvTypes + [.folder]
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func combine() {
        guard let plan else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Combined.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isWorking = true
        progress = 0
        result = nil
        error = nil
        let encoding = self.encoding
        Task.detached(priority: .userInitiated) {
            do {
                let r = try Combiner.combine(plan, to: url, encoding: encoding) { p in
                    Task { @MainActor in self.progress = p }
                }
                await MainActor.run {
                    self.isWorking = false
                    self.result = "Saved \(r.rowsWritten.formatted()) rows to “\(url.lastPathComponent)”" + (r.duplicatesRemoved > 0 ? ", \(r.duplicatesRemoved.formatted()) repeated rows removed." : ".")
                    self.error = r.valuesWithoutColumn > 0
                        ? "Some rows have more values than their file has columns. \(r.valuesWithoutColumn.formatted()) values were left out." : nil
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                await MainActor.run {
                    self.isWorking = false
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

struct CombineView: View {
    @State private var model = CombineModel()
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar {
                BarTitle(title: "Combine", subtitle: model.plan.map { "\($0.inputs.count) file\($0.inputs.count == 1 ? "" : "s")" })
                Spacer(minLength: 8)
                if model.plan != nil {
                    BarGroup {
                        BarIconButton(title: "Add Files", symbol: "plus", help: "Add CSV files", identifier: "bar.combine.add") {
                            model.choose()
                        }
                    }
                }
            }
            if let plan = model.plan {
                CombinePlanView(model: model, plan: plan)
            } else {
                ToolDropZone(
                    symbol: "arrow.triangle.merge",
                    title: "Drop CSV files to combine them.",
                    message: "Columns are matched by name. You choose what happens to columns that only some files have.",
                    button: "Choose CSV Files",
                    error: model.error,
                    action: model.choose
                )
            }
        }
        .dropDestination(for: URL.self) { urls, _ in model.add(urls); return true } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { DropOverlay() } }
    }
}

struct CombinePlanView: View {
    @Bindable var model: CombineModel
    let plan: CombinePlan

    var body: some View {
        // Worked out once per update: with many files and columns this is too much to repeat for every row.
        let unmatched = unmatchedColumns
        VStack(spacing: 0) {
            Form {
                SwiftUI.Section("Files") {
                    ForEach(Array(plan.inputs.enumerated()), id: \.element.url) { f, input in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(input.url.lastPathComponent, systemImage: "doc.text")
                                Spacer()
                                Button("Remove", systemImage: "minus.circle") { model.remove(input.url) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Remove from the list")
                            }
                            ForEach(Array(input.headers.enumerated()), id: \.offset) { c, header in
                                if unmatched[f].contains(c) {
                                    let own = plan.ownColumn(file: f, column: c)
                                    Picker("“\(header)” goes to", selection: target(f, c)) {
                                        Text("Its own column").tag(ColumnTarget.own)
                                        Text("Leave out").tag(ColumnTarget.leaveOut)
                                        Divider()
                                        ForEach(Array(plan.outputHeaders.enumerated()).filter { $0.offset != own }, id: \.offset) { i, name in
                                            Text(name).tag(ColumnTarget.column(i))
                                        }
                                    }
                                    .accessibilityIdentifier("combine.mapping.\(f).\(c)")
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Button("Add Files…") { model.choose() }
                }
                SwiftUI.Section("Columns in the combined file") {
                    Text(outputColumns.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                SwiftUI.Section("Options") {
                    Toggle("Remove repeated rows", isOn: Binding(get: { model.plan?.removeDuplicateRows ?? false }, set: { model.plan?.removeDuplicateRows = $0 }))
                    Toggle("Add a “Source file” column", isOn: Binding(get: { model.plan?.addSourceColumn ?? false }, set: { model.plan?.addSourceColumn = $0 }))
                    Picker("Encoding", selection: $model.encoding) {
                        ForEach(CSVEncoding.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                if model.isWorking { ProgressView(value: model.progress).frame(width: 160) }
                if let r = model.result { Label(r, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                Spacer()
                Button("Combine…") { model.combine() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.inputs.count < 2 || model.isWorking)
            }
            .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 4)
        }
    }

    var outputColumns: [String] {
        let used = Set(plan.inputs.flatMap { $0.mapping.compactMap { $0 } })
        return plan.outputHeaders.enumerated().filter { used.contains($0.offset) }.map(\.element)
    }

    /// For each file, the columns that need a choice: only that file has them, or they go elsewhere than their name says.
    var unmatchedColumns: [Set<Int>] {
        let output = plan.outputHeaders.map(HeaderMatcher.normalize)
        var result = plan.inputs.map { input in
            Set(input.mapping.indices.filter { c in
                guard let target = input.mapping[c] else { return true }
                return output[target] != HeaderMatcher.normalize(input.headers[c])
            })
        }
        for (f, c) in plan.unmatched { result[f].insert(c) }
        return result
    }

    func target(_ f: Int, _ c: Int) -> Binding<ColumnTarget> {
        Binding(
            get: { model.plan?.target(file: f, column: c) ?? .leaveOut },
            set: { model.plan?.setTarget($0, file: f, column: c) }
        )
    }
}

// MARK: - Split

@MainActor
@Observable
final class SplitModel {
    enum Mode: String, CaseIterable, Identifiable {
        case rows, size
        var id: String { rawValue }
        var title: String { self == .rows ? "Rows per file" : "Size per file" }
    }

    var input: URL?
    var mode: Mode = .rows { didSet { estimate() } }
    var rowsPerFile = 1_000 { didSet { estimate() } }
    var megabytes = 5.0 { didSet { estimate() } }
    var preview: String?
    var result: String?
    var error: String?
    var isWorking = false
    var progress = 0.0

    private var counting: Task<Void, Never>?

    /// Sizes are held between nothing and a petabyte: a longer number typed in the field doesn't fit an Int.
    var rule: SplitRule {
        mode == .rows ? .rows(max(1, rowsPerFile)) : .bytes(Int(min(max(0, megabytes), 1e9) * 1_000_000))
    }

    func set(_ url: URL) {
        guard isCSV(url) else { error = "Choose a CSV file (.csv, .tsv or .txt)."; return }
        input = url
        error = nil
        result = nil
        estimate()
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = csvTypes
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { set(url) }
    }

    func estimate() {
        guard let input else { return }
        let rule = self.rule
        preview = "Counting rows…"
        // Counting reads the whole file: wait for typing to pause and stop the count it replaces.
        counting?.cancel()
        counting = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let text: String
            do {
                let e = try Splitter.estimate(input, rule: rule)
                text = "\(e.rows.formatted()) rows into \(e.parts.formatted()) file\(e.parts == 1 ? "" : "s"), each with the header row."
            } catch is CancellationError {
                return
            } catch {
                text = error.localizedDescription
            }
            await MainActor.run { if self.rule == rule, self.input == input { self.preview = text } }
        }
    }

    func split() {
        guard let input else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose a folder for the parts."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        isWorking = true
        progress = 0
        result = nil
        error = nil
        let rule = self.rule
        Task.detached(priority: .userInitiated) {
            do {
                let r = try Splitter.split(input, rule: rule, into: folder) { p in
                    Task { @MainActor in self.progress = p }
                }
                await MainActor.run {
                    self.isWorking = false
                    self.result = "Saved \(r.files.count) files with \(r.rows.formatted()) rows."
                    // Finder stalls when asked to select thousands of files.
                    NSWorkspace.shared.activateFileViewerSelecting(Array(r.files.prefix(200)))
                }
            } catch {
                await MainActor.run { self.isWorking = false; self.error = error.localizedDescription }
            }
        }
    }
}

struct SplitView: View {
    @State private var model = SplitModel()
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar {
                BarTitle(title: "Split", subtitle: model.input?.lastPathComponent)
                Spacer(minLength: 8)
            }
            if let input = model.input {
                VStack(spacing: 0) {
                    Form {
                        SwiftUI.Section {
                            HStack {
                                Label(input.lastPathComponent, systemImage: "doc.text")
                                Spacer()
                                Button("Choose Another…") { model.choose() }
                            }
                        }
                        SwiftUI.Section("Split by") {
                            Picker("Split by", selection: $model.mode) {
                                ForEach(SplitModel.Mode.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if model.mode == .rows {
                                TextField("Rows per file", value: $model.rowsPerFile, format: .number)
                            } else {
                                TextField("Megabytes per file", value: $model.megabytes, format: .number.precision(.fractionLength(0...2)))
                            }
                            if let p = model.preview { Text(p).foregroundStyle(.secondary) }
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    HStack {
                        if model.isWorking { ProgressView(value: model.progress).frame(width: 160) }
                        if let r = model.result { Label(r, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                        if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                        Spacer()
                        Button("Split…") { model.split() }
                            .buttonStyle(.glassProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.isWorking)
                    }
                    .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 4)
                }
            } else {
                ToolDropZone(
                    symbol: "square.split.2x1",
                    title: "Drop a CSV file to split it.",
                    message: "Split by number of rows or by file size. Every part keeps the header row, and rows are copied byte for byte.",
                    button: "Choose CSV File",
                    error: model.error,
                    action: model.choose
                )
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            if let first = urls.first { model.set(first) }
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { DropOverlay() } }
    }
}

struct ToolDropZone: View {
    let symbol: String
    let title: String
    let message: String
    let button: String
    let error: String?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            Button(action: action) { Text(button).padding(.horizontal, 6) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // The drop target lines up with the top bar's 14 pt side guide.
            RoundedRectangle(cornerRadius: DropZoneMetrics.radius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                .padding([.horizontal, .bottom], DropZoneMetrics.inset)
        }
    }
}

// MARK: - Settings

enum SettingsSection: String, CaseIterable, Identifiable {
    case extract, savedChoices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .extract: "Extract"
        case .savedChoices: "Saved Choices"
        }
    }

    var symbol: String {
        switch self {
        case .extract: "text.viewfinder"
        case .savedChoices: "bookmark"
        }
    }

    /// Words people might search for, matching the controls on each page.
    var keywords: [String] {
        switch self {
        case .extract: ["output", "merge", "screenshots", "grouping", "duplicates", "repeated", "rows", "format", "save as",
                        "csv", "excel", "xlsx", "json", "layout", "table", "form", "receipt", "recognition", "accuracy", "thoroughness",
                        "faster", "maximum", "text recognition", "engine", "ocr", "auto", "apple vision", "paddleocr"]
        case .savedChoices: ["fields", "columns", "templates", "saved", "delete", "remember"]
        }
    }

    /// Every typed word must match the title or a keyword.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        let title = title.lowercased()
        return needle.split(separator: " ").allSatisfy { word in
            title.contains(word) || keywords.contains { $0.contains(word) }
        }
    }
}

/// Settings: a persistent category list with search on the left, and the selected page on the right under a
/// compact, leading page title. Native window behavior and controls.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SettingsSection = .extract
    @State private var search = ""

    enum Layout {
        static let sidebarWidth: CGFloat = 200
        static let pageInset: CGFloat = 20
        static let readableWidth: CGFloat = 560
    }

    var body: some View {
        let sections = SettingsSection.allCases.filter { $0.matches(search) }
        HStack(spacing: 0) {
            sidebar(sections)
                .frame(width: Layout.sidebarWidth)
            Divider()
            page
        }
        .ignoresSafeArea()
        .background(TransparentTitleBar())
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: search) { _, _ in
            if !selection.matches(search), let first = sections.first { selection = first }
        }
        .frame(width: 780, height: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings")
    }

    private func sidebar(_ sections: [SettingsSection]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NativeSearchField(text: $search, prompt: "Search settings", identifier: "settings.search")
            ScrollView {
                VStack(alignment: .leading, spacing: NavigationMetrics.rowSpacing) {
                    ForEach(sections) { section in
                        NavigationRow(title: section.title, symbol: section.symbol, isSelected: selection == section) {
                            selection = section
                        }
                        .accessibilityIdentifier("settings.\(section.rawValue)")
                    }
                }
                .padding(.bottom, NavigationMetrics.outerInset)
            }
            .scrollIndicators(.never)
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .padding(.horizontal, NavigationMetrics.outerInset)
        .padding(.top, Metrics.trafficLightsInset)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WindowMaterial())
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard let index = sections.firstIndex(of: selection) else { return }
            switch direction {
            case .up where index > 0: selection = sections[index - 1]
            case .down where index < sections.count - 1: selection = sections[index + 1]
            default: break
            }
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(selection.title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Layout.pageInset)
                .padding(.top, Metrics.trafficLightsInset)
            ScrollView {
                Group {
                    switch selection {
                    case .extract: ExtractOptionsForm().environment(model)
                    case .savedChoices: SavedChoicesPane().environment(model)
                    }
                }
                .frame(maxWidth: Layout.readableWidth, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Field choices saved while choosing fields, with a way to forget each one.
struct SavedChoicesPane: View {
    @Environment(AppModel.self) private var model
    @State private var templates: [FieldTemplate] = []

    var body: some View {
        Form {
            if templates.isEmpty {
                Text("Field choices you save while choosing fields appear here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(templates) { t in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.name)
                        Text("\(t.fields.filter(\.keep).count) of \(t.fields.count) columns kept")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete", role: .destructive) {
                        try? model.templates.remove(t.signature)
                        templates = model.templates.all
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { templates = model.templates.all }
    }
}

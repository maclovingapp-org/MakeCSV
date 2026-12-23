import MakeCSVKit
import QuickLookThumbnailing
import SwiftUI

/// Progress, results grouped by table layout, and the list of screenshots.
struct BatchView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if model.isRunning || model.progress < 1 {
                    ProgressHeader()
                }
                if !model.isRunning, !model.failedItems.isEmpty {
                    FailedBanner()
                }
                if let notice = model.notice {
                    Label(notice, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if !model.results.isEmpty {
                    ResultsSection()
                }
                ScreenshotsSection()
            }
            // Content starts on the bar title's 20 pt guide, just below the bar.
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 20)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Shown when some screenshots couldn't be read, with one button to read them all again.
struct FailedBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let n = model.failedItems.count
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("\(n) screenshot\(n == 1 ? "" : "s") couldn’t be read.")
            Spacer()
            Button("Try Again") { model.retryFailed() }
                .accessibilityIdentifier("batch.retryFailed")
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Try Again") { model.retryFailed() }
    }
}

struct ProgressHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.isRunning ? "Reading screenshots" : "Waiting")
                    .font(.headline)
                Spacer()
                Text("\(model.doneCount + model.failedCount) of \(model.queue.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: model.progress)
                .accessibilityLabel("Recognition progress")
                .accessibilityValue("\(model.doneCount + model.failedCount) of \(model.queue.count) screenshots")
            if !model.isRunning, model.queue.contains(where: { $0.status == .waiting }) {
                Button("Continue") { model.start() }
            }
        }
    }
}

struct ResultsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.results.count == 1 ? "Result" : "Results")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let t = model.finishedIn {
                    Text("Read in \(Duration.seconds(t).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.results.count > 1 {
                    FormatPicker()
                    Button("Export All…") { model.exportAll() }
                }
            }
            ForEach(model.results) { group in
                ResultCard(group: group)
            }
        }
    }
}

struct ResultCard: View {
    @Environment(AppModel.self) private var model
    @Bindable var group: ResultGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                if group.members.count > 1 {
                    Picker("Output", selection: Binding(get: { group.merge }, set: { model.setMerge(group, $0) })) {
                        Text("One file").tag(true)
                        Text("File per screenshot").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Output for this group")
                }
            }

            ColumnChips(group: group)

            HStack(spacing: 14) {
                if group.uncertainCount > 0 {
                    Label("\(group.uncertainCount) to check", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if group.truncatedCount > 0 {
                    Label("\(group.truncatedCount) cut off on screen", systemImage: "ellipsis.rectangle")
                        .foregroundStyle(.secondary)
                }
                if group.report.truncatedFilled > 0 {
                    Label("\(group.report.truncatedFilled) completed from other screenshots", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if group.report.overlapRowsRemoved > 0 {
                    Label("\(group.report.overlapRowsRemoved) overlapping rows removed", systemImage: "square.on.square.dashed")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.subheadline)

            if let t = group.templateName {
                Label("Saved choices: \(t)", systemImage: "bookmark")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack {
                Button("Choose Fields…") { model.fieldReview = group }
                    .accessibilityHint("Keep, rename or drop the detected columns")
                Button("Review Cells…") { model.reviewing = group }
                Spacer()
                Menu {
                    Button("Copy Table", systemImage: "doc.on.doc") { model.copyTable(group) }
                    Button("Open in Google Sheets", systemImage: "tablecells") { model.openInGoogleSheets(group) }
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                } primaryAction: {
                    model.copyTable(group)
                }
                .fixedSize()
                .help("Copy the table to paste into Google Sheets, Numbers or Excel")
                .accessibilityIdentifier("result.copy")
                FormatPicker()
                Button("Export…") { model.export(group) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("result.export")
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        group.members.count == 1 ? group.name : "\(group.name) and \(group.members.count - 1) more"
    }

    private var detail: String {
        let rows = group.table.rows.count
        let kind = group.table.kind == .table ? "" : "\(group.table.kind.title), "
        return "\(kind)\(rows) row\(rows == 1 ? "" : "s"), \(group.keptCount) of \(group.choices.count) columns, \(group.members.count) screenshot\(group.members.count == 1 ? "" : "s")"
    }
}

/// The file format used by Export, remembered between launches.
struct FormatPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Picker("Save as", selection: $settings.format) {
            ForEach(ExportFormat.allCases) { Text($0.menuTitle).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help("File format for Export")
        .accessibilityLabel("Export format")
        .accessibilityIdentifier("result.format")
    }
}

/// The detected columns, dimmed when dropped.
struct ColumnChips: View {
    let group: ResultGroup
    /// Whether more chips lie beyond the leading or trailing edge; drives the edge fades.
    @State private var edges = OverflowEdges()

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(group.choices) { choice in
                    Text(choice.name.isEmpty ? choice.detectedName : choice.name)
                        .font(.body)
                        .strikethrough(!choice.keep)
                        .foregroundStyle(choice.keep ? .primary : .secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(choice.keep ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08)))
                        .accessibilityLabel("\(choice.name), \(choice.keep ? "kept" : "dropped")")
                }
            }
        }
        .scrollIndicators(.automatic)
        .onScrollGeometryChange(for: OverflowEdges.self) { geo in
            OverflowEdges(offset: geo.contentOffset.x, content: geo.contentSize.width, viewport: geo.containerSize.width)
        } action: { _, new in
            edges = new
        }
        .overflowFade(edges)
    }
}

struct ScreenshotsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Screenshots")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: 0) {
                ForEach(model.queue) { item in
                    ScreenshotRow(item: item)
                    Divider()
                }
            }
        }
    }
}

struct ScreenshotRow: View {
    @Environment(AppModel.self) private var model
    let item: QueueItem
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 44, height: 32)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.item.displayName).lineLimit(1).truncationMode(.middle)
                Text(statusText)
                    .font(.subheadline)
                    .foregroundStyle(statusIsError ? .red : .secondary)
                    .monospacedDigit()
            }
            Spacer()
            if statusIsError {
                Button("Try Again") { model.retry(item.id) }
                    .controlSize(.small)
                    .accessibilityIdentifier("row.retry")
            }
            statusIcon
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if statusIsError { Button("Try Again") { model.retry(item.id) } }
        }
        .task(id: item.item.id) {
            let request = QLThumbnailGenerator.Request(fileAt: item.item.url, size: CGSize(width: 88, height: 64), scale: 2, representationTypes: .thumbnail)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }

    private var statusText: String {
        switch item.status {
        case .waiting: return "Waiting"
        case .reading: return "Reading…"
        case .failed(let message): return message
        case .done:
            guard let e = item.extraction else { return "Done" }
            let rows = e.table.rows.count
            return "\(rows) row\(rows == 1 ? "" : "s"), \(e.table.columnCount) columns, \(Int(e.pixelSize.width))×\(Int(e.pixelSize.height))"
        }
    }

    private var statusIsError: Bool {
        if case .failed = item.status { return true }
        return false
    }

    @ViewBuilder private var statusIcon: some View {
        switch item.status {
        case .waiting: Image(systemName: "clock").foregroundStyle(.tertiary)
        case .reading: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}

/// Which edges of a horizontal scroll view have more content beyond them.
struct OverflowEdges: Equatable {
    var leading = false
    var trailing = false

    init() {}

    init(offset: CGFloat, content: CGFloat, viewport: CGFloat) {
        let maxOffset = max(0, content - viewport)
        let x = min(max(offset, 0), maxOffset)
        let tolerance: CGFloat = 1
        leading = x > tolerance
        trailing = x < maxOffset - tolerance
    }
}

extension View {
    /// A short fade at an edge only while more content continues past it. Anchored to the viewport, it never
    /// takes input or appears in the accessibility order.
    func overflowFade(_ edges: OverflowEdges, width: CGFloat = 20) -> some View {
        mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(edges.leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(edges.trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        }
    }
}

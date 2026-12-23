import MakeCSVKit
import SwiftUI

// MARK: - Fields

/// Keep, rename or drop each detected field, with cleanup options. Saved as a template for similar screenshots.
struct FieldReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var group: ResultGroup
    @State private var draft: [FieldChoice] = []

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose Fields").font(.title3.weight(.semibold))
                Text("Keep the columns you want, rename them, and choose optional cleanup. Values are kept exactly as shown unless you turn cleanup on.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            List {
                ForEach($draft) { $choice in
                    FieldRow(choice: $choice, samples: samples(for: choice.index), type: type(for: choice.index))
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 320)

            HStack {
                Button("Keep All") { for i in draft.indices { draft[i].keep = true } }
                Button("Drop Empty") {
                    for i in draft.indices where samples(for: draft[i].index).allSatisfy({ $0.isEmpty || $0 == "--" }) { draft[i].keep = false }
                }
                .help("Drop columns with no values")
                Toggle("Remember for screenshots with these columns", isOn: $group.rememberChoices)
                    .padding(.leading, 12)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    group.choices = draft
                    group.reviewedFields = true
                    model.saveTemplate(for: group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.contains(where: \.keep))
            }
            .padding(20)
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 520)
        .onAppear { draft = group.choices }
    }

    func samples(for column: Int) -> [String] {
        let values = group.table.rows.lazy.compactMap { $0.cells.indices.contains(column) ? $0.cells[column].text : nil }
        let nonEmpty = values.filter { !$0.isEmpty }
        return Array(nonEmpty.prefix(3))
    }

    func type(for column: Int) -> FieldType {
        FieldType.dominant(group.table.rows.map { $0.cells.indices.contains(column) ? $0.cells[column].text : "" })
    }
}

struct FieldRow: View {
    @Binding var choice: FieldChoice
    let samples: [String]
    let type: FieldType

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Keep \(choice.detectedName)", isOn: $choice.keep)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Column name", text: $choice.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .disabled(!choice.keep)
                    .accessibilityLabel("Name for \(choice.detectedName)")
                HStack(spacing: 6) {
                    Text(type.title)
                        .font(.subheadline)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    if choice.detectedName != choice.name {
                        Text("Detected as “\(choice.detectedName)”").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, value in
                    Text(choice.cleanup.apply(to: value))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(choice.keep ? .primary : .tertiary)
                }
                if samples.isEmpty { Text("No values").foregroundStyle(.tertiary) }
            }
            .font(.body.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(Cleanup.available(for: type), id: \.1) { option, title in
                    Toggle(title, isOn: Binding(
                        get: { choice.cleanup.contains(option) },
                        set: { on in if on { choice.cleanup.insert(option) } else { choice.cleanup.remove(option) } }
                    ))
                }
            } label: {
                Label(choice.cleanup.isEmpty ? "As shown" : "Cleanup on", systemImage: "wand.and.stars")
            }
            .fixedSize()
            .disabled(!choice.keep)
            .help("Values are exported exactly as shown unless you turn on cleanup")
        }
        .padding(.vertical, 4)
        .opacity(choice.keep ? 1 : 0.6)
    }
}

// MARK: - Cells

struct RowRef: Identifiable, Hashable {
    let id: Int
}

/// Every row, with cells to check highlighted. The inspector shows the selected row's cells next to the matching
/// part of the screenshot, with other readings to pick from.
struct CellReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var group: ResultGroup
    @State private var selection: RowRef.ID?
    @State private var onlyIssues = false

    private var columns: [FieldChoice] { group.choices.filter(\.keep) }

    private var rows: [RowRef] {
        group.table.rows.indices
            .filter { !onlyIssues || group.table.rows[$0].cells.enumerated().contains { i, c in c.flags.contains(.uncertain) && group.isKept(i) } }
            .map(RowRef.init)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Review Cells").font(.title3.weight(.semibold))
                Spacer()
                Toggle("Only rows to check", isOn: $onlyIssues)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Button("Previous", systemImage: "chevron.up") { jump(-1) }
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Previous row to check (⌘[)")
                Button("Next", systemImage: "chevron.down") { jump(1) }
                    .keyboardShortcut("]", modifiers: .command)
                    .help("Next row to check (⌘])")
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            HSplitView {
                Table(rows, selection: $selection) {
                    TableColumn("#") { ref in
                        Text("\(ref.id + 1)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(min: 30, ideal: 40, max: 60)
                    TableColumnForEach(columns) { choice in
                        TableColumn(choice.name) { ref in
                            CellText(cell: cell(ref.id, choice.index))
                        }
                        .width(min: 60, ideal: 140)
                    }
                }
                .frame(minWidth: 520)

                ReviewInspector(group: group, rowIndex: selection)
                    .frame(minWidth: 300, idealWidth: 360, maxWidth: 480)
            }
        }
        .frame(minWidth: 1000, idealWidth: 1200, minHeight: 640, idealHeight: 760)
        .onAppear { if selection == nil { jump(1) } }
    }

    func cell(_ row: Int, _ column: Int) -> Cell {
        guard group.table.rows.indices.contains(row), group.table.rows[row].cells.indices.contains(column) else { return .empty }
        return group.table.rows[row].cells[column]
    }

    func jump(_ direction: Int) {
        let issues = group.table.rows.indices.filter { r in
            // Cut-off values are informational; only uncertain readings need a look.
            group.table.rows[r].cells.enumerated().contains { i, c in c.flags.contains(.uncertain) && group.isKept(i) }
        }
        guard !issues.isEmpty else { return }
        let current = selection ?? (direction > 0 ? -1 : group.table.rows.count)
        let next = direction > 0 ? issues.first { $0 > current } ?? issues[0] : issues.last { $0 < current } ?? issues[issues.count - 1]
        selection = next
    }
}

struct CellText: View {
    let cell: Cell

    var body: some View {
        HStack(spacing: 4) {
            if cell.flags.contains(.uncertain) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).imageScale(.small)
                    .accessibilityLabel("Check this value")
            }
            Text(cell.text.isEmpty && cell.flags.contains(.uncertain) ? "(unread mark)" : cell.text)
                .foregroundStyle(cell.text.isEmpty ? .secondary : .primary)
                .lineLimit(1)
            if cell.flags.contains(.truncated) {
                Image(systemName: "ellipsis.rectangle").foregroundStyle(.secondary).imageScale(.small)
                    .accessibilityLabel("Cut off on screen")
            }
            if cell.flags.contains(.filledFromOtherImage) {
                Image(systemName: "checkmark.circle").foregroundStyle(.green).imageScale(.small)
                    .accessibilityLabel("Completed from another screenshot")
            }
        }
        .padding(.horizontal, 4)
        .background(cell.flags.contains(.uncertain) ? Color.orange.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
    }
}

struct ReviewInspector: View {
    @Environment(AppModel.self) private var model
    @Bindable var group: ResultGroup
    let rowIndex: Int?

    var body: some View {
        if let rowIndex, group.table.rows.indices.contains(rowIndex) {
            let row = group.table.rows[rowIndex]
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let source = model.sourceImage(for: row) {
                        Label(source.item.displayName, systemImage: "photo")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    ForEach(group.choices.filter(\.keep)) { choice in
                        if row.cells.indices.contains(choice.index) {
                            CellEditor(group: group, row: rowIndex, column: choice.index, title: choice.name)
                        }
                    }
                }
                .padding(16)
            }
        } else {
            ContentUnavailableView("No Row Selected", systemImage: "tablecells", description: Text("Select a row to see its cells next to the screenshot."))
        }
    }
}

struct CellEditor: View {
    @Environment(AppModel.self) private var model
    @Bindable var group: ResultGroup
    let row: Int
    let column: Int
    let title: String

    var body: some View {
        let cell = group.table.rows[row].cells[column]
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                if cell.flags.contains(.uncertain) {
                    Text("Check").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                }
                if cell.flags.contains(.truncated) {
                    Text("Cut off on screen").font(.subheadline).foregroundStyle(.secondary)
                }
                if cell.flags.contains(.filledFromOtherImage) {
                    Text("Completed from another screenshot").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let box = cell.box, let source = model.sourceImage(for: group.table.rows[row]) {
                CropView(item: source.item, box: box)
            }
            TextField(title, text: Binding(
                get: { group.table.rows[row].cells[column].text },
                set: { value in
                    group.table.rows[row].cells[column].text = value
                    group.table.rows[row].cells[column].flags.remove(.uncertain)
                    group.table.rows[row].cells[column].flags.insert(.edited)
                }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.body.monospaced())
            if !cell.alternatives.isEmpty || cell.flags.contains(.uncertain) {
                HStack(spacing: 6) {
                    ForEach(cell.alternatives.prefix(3), id: \.self) { alt in
                        Button(alt.isEmpty ? "(empty)" : alt) {
                            var c = group.table.rows[row].cells[column]
                            c.alternatives.removeAll { $0 == alt }
                            c.alternatives.insert(c.text, at: 0)
                            c.text = alt
                            c.flags.remove(.uncertain)
                            c.flags.insert(.edited)
                            group.table.rows[row].cells[column] = c
                        }
                        .controlSize(.small)
                        .help("Use this reading")
                    }
                    if cell.flags.contains(.uncertain) {
                        Button("Looks Right") { group.table.rows[row].cells[column].flags.remove(.uncertain) }
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}

/// The part of the screenshot a cell came from, enlarged.
struct CropView: View {
    let item: ImageItem
    let box: Box
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    // At most 3× enlarged: tiny marks like "--" turn to blur beyond that.
                    .frame(maxWidth: image.size.width * 3, maxHeight: min(70, image.size.height * 3))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
                    .accessibilityLabel("Screenshot detail")
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(height: 36)
            }
        }
        .task(id: "\(item.id)|\(box.x)|\(box.y)") {
            image = await SourceImages.shared.crop(item, box: box)
        }
    }
}

/// Decoded source images for crops, a few at a time.
actor SourceImages {
    static let shared = SourceImages()
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []

    func crop(_ item: ImageItem, box: Box) -> NSImage? {
        let image: CGImage
        if let cached = cache[item.id] {
            image = cached
        } else {
            guard let loaded = try? ImageLoader.load(item) else { return nil }
            cache[item.id] = loaded
            order.append(item.id)
            if order.count > 4 { cache[order.removeFirst()] = nil }
            image = loaded
        }
        let pad = max(6, box.height * 0.6)
        let rect = CGRect(x: box.minX - pad, y: box.minY - pad / 2, width: box.width + pad * 2, height: box.height + pad)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let cropped = image.cropping(to: rect) else { return nil }
        return NSImage(cgImage: cropped, size: CGSize(width: rect.width, height: rect.height))
    }
}

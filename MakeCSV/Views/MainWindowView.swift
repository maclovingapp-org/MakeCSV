import MakeCSVKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @Environment(AppModel.self) private var model

    /// The sidebar on the window's translucent material beside one rounded card that holds the screen and its
    /// top bar. Drawn directly (no split view or system toolbar): both would pin the bar to the window's edge and
    /// give the sidebar its own surface and divider.
    var body: some View {
        @Bindable var model = model
        let shape = RoundedRectangle(cornerRadius: Metrics.containerRadius, style: .continuous)
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: Metrics.sidebarWidth)
            Group {
                switch model.section {
                case .extract: ExtractView()
                case .combine: CombineView()
                case .split: SplitView()
                }
            }
            .frame(minWidth: Metrics.cardMinWidth, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.02), radius: 5, y: 1)
            .padding([.top, .trailing, .bottom], Metrics.containerMargin)
        }
        .ignoresSafeArea()
        .containerBackground(for: .window) { WindowMaterial() }
        .frame(minHeight: 540)
        .sheet(item: $model.fieldReview) { group in
            FieldReviewSheet(group: group)
                .environment(model)
        }
        .sheet(item: $model.reviewing) { group in
            CellReviewSheet(group: group)
                .environment(model)
        }
    }
}

/// Extract, Combine and Split, drawn straight on the window material: always visible, no surface of its own.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NavigationMetrics.rowSpacing) {
                ForEach(Section.allCases) { section in
                    NavigationRow(title: section.title, symbol: section.symbol, isSelected: model.section == section) {
                        model.section = section
                    }
                    .help("\(section.title) (⌘\((Section.allCases.firstIndex(of: section) ?? 0) + 1))")
                    .accessibilityIdentifier("sidebar.\(section.rawValue)")
                }
            }
            .padding(.horizontal, NavigationMetrics.outerInset)
            .padding(.top, Metrics.trafficLightsInset)
            .padding(.bottom, NavigationMetrics.outerInset)
        }
        .scrollIndicators(.never)
        // Up and Down move between sections, as in a native source list.
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in
            let all = Section.allCases
            guard let i = all.firstIndex(of: model.section) else { return }
            switch direction {
            case .up where i > 0: model.section = all[i - 1]
            case .down where i < all.count - 1: model.section = all[i + 1]
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

// MARK: - Extract

struct ExtractView: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar {
                BarTitle(title: "Extract", subtitle: model.queue.isEmpty ? nil : subtitle)
                Spacer(minLength: 8)
                if !model.queue.isEmpty {
                    BarGroup {
                        BarIconButton(title: "Add", symbol: "plus", help: "Add screenshots (⌘O)", identifier: "bar.add") {
                            model.presentOpenPanel()
                        }
                        if model.isRunning {
                            BarIconButton(title: "Stop", symbol: "stop.fill", help: "Stop recognizing", identifier: "bar.stop") {
                                model.cancel()
                            }
                        }
                        BarIconButton(title: "Clear", symbol: "trash", help: "Remove everything from the list (⌘⌫)", identifier: "bar.clear") {
                            model.clear()
                        }
                    }
                }
            }
            if model.queue.isEmpty {
                DropZoneView()
            } else {
                BatchView()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .overlay {
            if isTargeted { DropOverlay() }
        }
    }

    private var subtitle: String {
        let n = model.queue.count
        if model.isRunning { return "Reading \(model.doneCount + model.failedCount + 1) of \(n)" }
        return "\(n) screenshot\(n == 1 ? "" : "s")"
    }
}

enum DropZoneMetrics {
    static let inset: CGFloat = 14
    static let radius: CGFloat = 18
    /// The drag highlight hugs the card: 4 pt in from its 12 pt corners gives 8 pt corners.
    static let overlayInset: CGFloat = 4
    static let overlayRadius: CGFloat = max(0, Metrics.containerRadius - overlayInset)
}

struct DropOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: DropZoneMetrics.overlayRadius, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background(RoundedRectangle(cornerRadius: DropZoneMetrics.overlayRadius, style: .continuous).fill(Color.accentColor.opacity(0.06)))
            .padding(DropZoneMetrics.overlayInset)
            .overlay(alignment: .top) {
                Label("Drop to add screenshots and folders", systemImage: "arrow.down.to.line.compact")
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect()
                    .padding(.top, 24)
            }
            .allowsHitTesting(false)
    }
}

/// The first screen: a drop target that says what will happen before anything is added.
struct DropZoneView: View {
    @Environment(AppModel.self) private var model
    @State private var showOptions = false

    var body: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Drop screenshots or folders to begin.")
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.settings.summary)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("drop.summary")
            }
            .multilineTextAlignment(.center)

            Button {
                model.presentOpenPanel()
            } label: {
                Label("Choose Screenshots", systemImage: "photo.badge.plus")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("drop.choose")

            VStack(spacing: 6) {
                Label("Read entirely on this Mac.", systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
                Text("Reads \(ImageLoader.supportedSummary)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Change output and grouping…") { showOptions = true }
                    .buttonStyle(.link)
                    .font(.subheadline)
                    .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                        ExtractOptionsForm()
                            .environment(model)
                            .frame(width: 500)
                    }
                    .accessibilityIdentifier("drop.options")
            }
        }
        .padding(40)
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // The drop target lines up with the top bar's 14 pt side guide.
            RoundedRectangle(cornerRadius: DropZoneMetrics.radius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                .padding([.horizontal, .bottom], DropZoneMetrics.inset)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No screenshots yet. Drop screenshots or folders here, or choose them with the button.")
    }
}

/// Output and grouping choices, shown in the drop window's popover and in Settings.
struct ExtractOptionsForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            // Helpers sit under their setting's label, not in a row of their own.
            Picker(selection: $settings.output) {
                ForEach(BatchOutput.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Many screenshots")
                Text(settings.output.detail)
            }
            Toggle("Remove every repeated row", isOn: $settings.removeAllDuplicates)
                .help("Rows repeated where screenshots overlap are always removed. This also removes identical rows anywhere in a file.")
            Picker("Save as", selection: $settings.format) {
                ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
            }
            Picker("Layout", selection: $settings.layout) {
                ForEach(LayoutChoice.allCases) { Text($0.title).tag($0) }
            }
            Picker(selection: $settings.engine) {
                ForEach(RecognitionEngine.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Text recognition")
                Text(settings.engine.detail)
            }
            .accessibilityIdentifier("options.engine")
            Picker(selection: $settings.thoroughness) {
                ForEach(Thoroughness.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Accuracy")
                Text(settings.thoroughness == .maximum
                     ? "Reads every screenshot at three sizes and checks every cell again."
                     : "Reads at two sizes and checks only cells the passes disagree on.")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

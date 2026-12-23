import AppKit
import Foundation
import MakeCSVKit
import SwiftUI
import MaclovingOnboarding
import Testing
@testable import MakeCSV

/// Renders the app's screens offscreen (a window that is never shown) to PNGs for visual review.
/// Output: build/snapshots/<name>-<light|dark>.png
@MainActor
@Suite("Snapshots", .serialized)
struct SnapshotTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    // The test host is sandboxed: write into its container; Scripts/snapshots.sh copies them to build/snapshots.
    static let out = FileManager.default.temporaryDirectory.appendingPathComponent("snapshots", isDirectory: true)
    static let fixture = repo.appendingPathComponent("Packages/MakeCSVKit/Tests/MakeCSVKitTests/Fixtures/crm-contacts.png")

    func render<V: View>(_ view: V, name: String, size: CGSize) throws {
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = host
            host.appearance = appearance
            // Let SwiftUI lay out and run .task/.onAppear without ever ordering the window in.
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: Self.out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }

    func modelWithResults() async throws -> AppModel {
        let model = AppModel()
        model.queue = [QueueItem(item: ImageItem(url: Self.fixture))]
        let extraction = try await Extractor.extract(ImageItem(url: Self.fixture))
        model.queue[0].status = .done
        model.queue[0].extraction = extraction
        model.finishedIn = extraction.duration
        model.buildResults()
        return model
    }

    @Test func dropZone() throws {
        let model = AppModel()
        try render(DropZoneView().environment(model), name: "01-drop-zone", size: CGSize(width: 900, height: 620))
        // The drop window's popover is 500 pt wide; every choice must show in full there.
        try render(ExtractOptionsForm().environment(model).frame(width: 500), name: "02-options", size: CGSize(width: 500, height: 480))
    }

    @Test func results() async throws {
        let model = try await modelWithResults()
        try render(BatchView().environment(model), name: "03-results", size: CGSize(width: 900, height: 620))
        let group = try #require(model.results.first)
        try render(FieldReviewSheet(group: group).environment(model), name: "04-fields", size: CGSize(width: 820, height: 700))
        try render(CellReviewSheet(group: group).environment(model), name: "05-review", size: CGSize(width: 1200, height: 760))
        // The inspector's crops load in .task, which doesn't run in a window that is never shown; check them directly.
        let cell = try #require(group.table.rows[1].cells[2].box)
        let crop = try #require(await SourceImages.shared.crop(ImageItem(url: Self.fixture), box: cell))
        #expect(crop.size.width > cell.width)
        let rep = try #require(crop.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        try rep.representation(using: .png, properties: [:])?.write(to: Self.out.appendingPathComponent("05b-crop.png"))
    }

    @Test func failedScreenshots() throws {
        let model = AppModel()
        model.queue = (1...3).map { QueueItem(item: ImageItem(url: Self.fixture.deletingLastPathComponent().appendingPathComponent("page_000\($0).png"))) }
        model.queue[0].status = .failed("The operation couldn’t be completed. (TextRecognition.CRImageReaderError error 1.)")
        model.queue[1].status = .done
        model.queue[2].status = .failed("The operation couldn’t be completed. (TextRecognition.CRImageReaderError error 1.)")
        try render(BatchView().environment(model), name: "08-failed", size: CGSize(width: 900, height: 420))
    }

    @Test func tools() throws {
        try render(CombineView(), name: "06-combine", size: CGSize(width: 900, height: 600))
        try render(SplitView(), name: "07-split", size: CGSize(width: 900, height: 600))
    }

    /// The whole window profile: sidebar, card and top bar, for each section and with results.
    @Test func window() async throws {
        let empty = AppModel()
        try render(MainWindowView().environment(empty), name: "09-window-empty", size: CGSize(width: 1100, height: 720))
        let model = try await modelWithResults()
        try render(MainWindowView().environment(model), name: "10-window-results", size: CGSize(width: 1100, height: 720))
        // The narrowest window: the card's minimum beside the sidebar.
        try render(MainWindowView().environment(model), name: "11-window-narrow",
                   size: CGSize(width: Metrics.sidebarWidth + Metrics.cardMinWidth + Metrics.containerMargin, height: 600))
        for section in [Section.combine, .split] {
            let m = AppModel()
            m.section = section
            try render(MainWindowView().environment(m), name: "12-window-\(section.rawValue)", size: CGSize(width: 1100, height: 720))
        }
    }

    @Test func settings() throws {
        try render(SettingsView().environment(AppModel()), name: "13-settings", size: CGSize(width: 780, height: 520))
    }

    /// Every onboarding page in light and dark, for the owner's review before release. The test host can't become
    /// the active app, so this never takes focus.
    /// Opt-in (MAKECSV_ONBOARDING=1): MaclovingKit 0.8.0's writeSnapshots over-releases an object after writing,
    /// which crashes the test host once the files are saved.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAKECSV_ONBOARDING"] == "1"))
    func onboarding() throws {
        try MaclovingOnboarding.writeSnapshots(to: Self.out.appendingPathComponent("onboarding", isDirectory: true), pages: onboardingPages)
    }
}

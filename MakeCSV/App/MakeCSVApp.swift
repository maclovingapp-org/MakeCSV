import MaclovingKit
import MaclovingOnboarding
import MakeCSVKit
import SwiftUI

@main
struct MakeCSVApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private var model: AppModel { appDelegate.model }

    /// Unit tests launch the app as their host: keep it invisible so it never takes focus or opens a window.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        if Self.isTesting { NSApplication.shared.setActivationPolicy(.prohibited) }
        #if DEBUG
        // Listing screenshots: -MakeCSVAppearance dark|light, without touching the system setting.
        switch UserDefaults.standard.string(forKey: "MakeCSVAppearance") {
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
    }

    var body: some Scene {
        Window("MakeCSV", id: "main") {
            MainWindowView()
                .environment(model)
                .maclovingOnboarding(pages: onboardingPages)
        }
        // The window profile draws its own frame and bar; the traffic lights stay.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .defaultLaunchBehavior(Self.isTesting ? .suppressed : .automatic)
        .windowResizability(.contentMinSize)
        .commands {
            // About MakeCSV (the shared Macloving About window), Check for Updates…, Report a Problem…
            MaclovingCommands(macloving: model.macloving)
            MaclovingOnboardingCommand(pages: onboardingPages)
            MakeCSVCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Receives files opened with MakeCSV (Open With, or dropped on the Dock icon).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func application(_ application: NSApplication, open urls: [URL]) {
        model.section = .extract
        model.add(urls)
    }
}

struct MakeCSVCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Screenshots…") {
                model.section = .extract
                model.presentOpenPanel()
            }
            .keyboardShortcut("o")
        }
        // The sidebar is always visible, so there is no Show/Hide Sidebar item.
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(after: .newItem) {
            Button("Export All…") { model.exportAll() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.results.isEmpty)
            Divider()
            Button("Clear List") { model.clear() }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(model.queue.isEmpty)
        }
        CommandMenu("Go") {
            ForEach(Array(Section.allCases.enumerated()), id: \.element) { i, section in
                Button(section.title) { model.section = section }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
        }
    }
}

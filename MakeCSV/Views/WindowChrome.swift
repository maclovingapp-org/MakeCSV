import AppKit
import SwiftUI

// The Macloving main-window profile, shared with Diet Image: a translucent frame (sidebar and margins are one
// surface), one opaque rounded card holding each screen and its top bar, and Liquid Glass only on bar controls.

/// Sizes of the window's frame, shared by the sidebar, the card and the bar.
enum Metrics {
    static let barControlHeight: CGFloat = 36
    /// The translucent margin around the container card.
    static let containerMargin: CGFloat = 12
    static let containerRadius: CGFloat = 12
    static let sidebarWidth: CGFloat = 228
    /// Sidebar content starts below the window's traffic lights.
    static let trafficLightsInset: CGFloat = 46
    /// The card's narrowest width: the results header (title, format picker, Export All…) fits without truncating.
    static let cardMinWidth: CGFloat = 640
}

/// The compact Macloving navigation scale, shared by the main sidebar and the Settings category list: 13 pt
/// labels, 14 pt symbols in an 18 pt column, an 8 pt icon-to-label gap, 28 pt rows with 8 pt corners and a
/// 12 pt outer inset.
enum NavigationMetrics {
    static let rowHeight: CGFloat = 28
    static let rowCorner: CGFloat = 8
    static let iconSize: CGFloat = 14
    static let iconColumn: CGFloat = 18
    static let iconGap: CGFloat = 8
    static let rowPadding: CGFloat = 10
    static let outerInset: CGFloat = 12
    static let rowSpacing: CGFloat = 2
}

/// System colors only, so MakeCSV follows the user's appearance and accent color.
enum Theme {
    /// The wash behind a hovered row or bar button: one value for the sidebar and the bar, in light and dark.
    static let hoverFill = Color(nsColor: .quaternaryLabelColor)
}

/// The translucent material behind the whole window: the sidebar and the margins around the card.
struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Lets Settings run its content under a transparent title bar, keeping the real traffic lights. The Settings
/// scene can't take `.windowStyle(.hiddenTitleBar)`.
struct TransparentTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowHook: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
    }
}

/// The bar across the top of the card. Each screen draws it first, then its content.
struct TopBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) { content }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }
}

/// A screen's title and optional subtitle, at the leading end of the bar.
struct BarTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .padding(.leading, 6)
        .frame(minHeight: Metrics.barControlHeight)
        .accessibilityElement(children: .combine)
    }
}

/// A Liquid Glass capsule holding one or more bar buttons.
struct BarGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 3)
            .frame(height: Metrics.barControlHeight)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// A button inside a `BarGroup`: the label color on the glass and a soft wash on hover. The visible capsule is
/// 30 pt tall in a 36 pt group, so it keeps the group's 3 pt inset on every side.
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BarButtonBody(configuration: configuration)
    }
}

private struct BarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.body.weight(.medium))
            .padding(.horizontal, 8)
            .frame(minWidth: 32, minHeight: Metrics.barControlHeight - 6)
            .foregroundStyle(.primary)
            .opacity(isEnabled ? 1 : 0.35)
            .background(isEnabled && (configuration.isPressed || isHovered) ? Theme.hoverFill : .clear, in: Capsule())
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// An icon-only bar button with a tooltip and an accessibility label.
struct BarIconButton: View {
    var title: String
    var symbol: String
    var help: String
    var identifier: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 18, height: 18)
                .accessibilityLabel(title)
        }
        .buttonStyle(BarButtonStyle())
        .help(help)
        .accessibilityIdentifier(identifier)
    }
}

/// One navigation row: symbol and label. The selected row sits on regular (untinted) glass; hover shows the
/// shared hover fill. The whole row is the button.
struct NavigationRow: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NavigationMetrics.rowCorner, style: .continuous)
        Button(action: action) {
            HStack(spacing: NavigationMetrics.iconGap) {
                Image(systemName: symbol)
                    .font(.system(size: NavigationMetrics.iconSize))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: NavigationMetrics.iconColumn)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, NavigationMetrics.rowPadding)
            .frame(height: NavigationMetrics.rowHeight)
            .background {
                if isSelected {
                    shape.fill(.clear).glassEffect(.regular.interactive(), in: shape)
                } else if isHovered {
                    shape.fill(Theme.hoverFill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A native `NSSearchField` (magnifier, clear button, Escape to clear) for search that lives in a view.
struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    var prompt: String
    var identifier: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setAccessibilityIdentifier(identifier)
        field.controlSize = .regular
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

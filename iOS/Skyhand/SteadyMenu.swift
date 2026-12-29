import SwiftUI
import UIKit

/// A menu that stays as it was when it opened.
///
/// SwiftUI's `Menu` hands iOS a new list of rows every time a view around it is drawn again, even when nothing in
/// the menu changed (`Equatable` views don't stop it). iOS then replaces the open menu: it flickers and jumps back
/// to its top. The stream screen is drawn again all the time (link status, battery, agents, clipboard), so its
/// menus use this one. The rows are asked for once, at the moment the menu opens, and nothing touches them after that.
/// Check: scripts/check-menus.sh.
struct SteadyMenu<Label: View>: View {
    let title: String
    var value = ""
    /// Called each time the menu opens. Build the rows with `MenuRow`.
    let rows: () -> [UIMenuElement]
    @ViewBuilder let label: Label
    @State private var pressed = false

    var body: some View {
        label
            .opacity(pressed ? 0.5 : 1)
            .accessibilityHidden(true)
            .overlay { SteadyMenuButton(title: title, value: value, rows: rows, pressed: $pressed) }
    }
}

/// Rows for a `SteadyMenu`.
@MainActor
enum MenuRow {
    private static func icon(_ symbol: String) -> UIImage? {
        UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration.preferringMonochrome())
    }

    static func item(_ title: String, _ symbol: String? = nil, note: String? = nil, destructive: Bool = false, on: Bool = false,
                     _ action: @escaping () -> Void) -> UIMenuElement {
        UIAction(title: title, subtitle: note, image: symbol.flatMap(icon), attributes: destructive ? .destructive : [],
                 state: on ? .on : .off) { _ in action() }
    }

    /// Rows set apart from the others by a line, with a heading unless it is empty.
    static func section(_ title: String, _ rows: [UIMenuElement]) -> UIMenuElement {
        UIMenu(title: title, options: .displayInline, children: rows)
    }

    /// A row that opens more rows.
    static func submenu(_ title: String, _ symbol: String, _ rows: [UIMenuElement]) -> UIMenuElement {
        UIMenu(title: title, image: icon(symbol), children: rows)
    }
}

private struct SteadyMenuButton: UIViewRepresentable {
    let title: String
    let value: String
    let rows: () -> [UIMenuElement]
    @Binding var pressed: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeUIView(context: Context) -> MenuButton {
        let b = MenuButton(type: .custom)
        b.isContextMenuInteractionEnabled = true   // needed: the button has no `menu` of its own
        b.showsMenuAsPrimaryAction = true
        b.accessibilityHint = String(localized: "Opens a menu")
        return b
    }

    /// Only keeps the newest `rows` for the next opening. Doesn't set `menu`: that would replace an open one.
    func updateUIView(_ b: MenuButton, context: Context) {
        b.rows = rows
        if b.isEnabled != isEnabled { b.isEnabled = isEnabled }
        b.onPress = { pressed = $0 }
        if b.accessibilityLabel != title { b.accessibilityLabel = title }
        let value = value.isEmpty ? nil : value
        if b.accessibilityValue != value { b.accessibilityValue = value }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MenuButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    final class MenuButton: UIButton {
        var rows: () -> [UIMenuElement] = { [] }
        var onPress: (Bool) -> Void = { _ in }

        override var isHighlighted: Bool {
            didSet { if isHighlighted != oldValue { onPress(isHighlighted) } }
        }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            let children = rows()
            guard !children.isEmpty else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(children: children) }
        }
    }
}

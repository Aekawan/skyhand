import SwiftUI

/// One quiet visual language for the whole app: near-black surfaces, a single ivory accent,
/// muted status colours, hairline borders, no gradients, no emoji.
enum Theme {
    static let background = Color(red: 0.039, green: 0.039, blue: 0.043)      // #0A0A0B
    static let surface = Color(red: 0.086, green: 0.086, blue: 0.094)         // #161618
    static let raised = Color(red: 0.125, green: 0.125, blue: 0.137)          // #202023
    static let hairline = Color.white.opacity(0.09)
    static let accent = Color(red: 0.925, green: 0.906, blue: 0.867)          // ivory #ECE7DD
    static let onAccent = Color(red: 0.07, green: 0.07, blue: 0.075)
    /// Both text greys clear WCAG AA (4.5:1) on background, surface and raised:
    /// secondary ≈ 7:1, tertiary ≈ 5:1. Don't go lower for anything people need to read.
    static let secondaryText = Color.white.opacity(0.64)
    static let tertiaryText = Color.white.opacity(0.50)
    /// Status colours, desaturated so they read as signals rather than decoration.
    static let ok = Color(red: 0.42, green: 0.74, blue: 0.55)
    static let warn = Color(red: 0.86, green: 0.66, blue: 0.38)
    static let bad = Color(red: 0.89, green: 0.38, blue: 0.36)

    static let chrome = Color.black.opacity(0.55)

    /// Spacing scale. Use these instead of one-off numbers so screens share one rhythm.
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 20
        /// Between sections on a scrolling page.
        static let section: CGFloat = 28
        /// Horizontal page margin.
        static let page: CGFloat = 20
    }

    /// Corner radii, all continuous.
    enum Radius {
        /// Text fields, chips, small tiles.
        static let control: CGFloat = 12
        /// Icon tiles (power, select-area actions).
        static let tile: CGFloat = 14
        /// Cards and grouped sections.
        static let card: CGFloat = 20
        /// Floating panels over the Mac screen.
        static let panel: CGFloat = 24
    }

    /// Text styles. All are Dynamic Type styles, so they scale with the user's text size.
    enum TextStyle {
        /// The one big title on a page (home, welcome).
        static let display = Font.largeTitle.weight(.semibold)
        /// Card titles (a Mac's name, an empty state).
        static let title = Font.title3.weight(.semibold)
        /// A row's main line.
        static let rowTitle = Font.body.weight(.medium)
        /// Supporting text under a row or a title.
        static let detail = Font.footnote
        /// Section captions and footers.
        static let caption = Font.footnote.weight(.semibold)
        /// Numbers and stats over the remote screen.
        static let mono = Font.caption2.weight(.medium).monospaced()
    }

    /// The smallest comfortable touch target (Apple HIG).
    static let minTarget: CGFloat = 44
}

/// Ivory capsule with dark text: the one prominent action on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    var foreground: Color = Theme.onAccent
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 18)
            .frame(minHeight: Theme.minTarget)
            .background(tint.opacity(enabled ? 1 : 0.35), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Quiet secondary action: raised surface with a hairline.
struct QuietButtonStyle: ButtonStyle {
    var foreground: Color = .white
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.minTarget)
            .background(Theme.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : enabled ? 1 : 0.45)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

/// Small floating label over the remote screen (status, hints).
struct ChromePill: ViewModifier {
    var tint: Color? = nil
    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
            .background((tint ?? .black).opacity(tint == nil ? 0.35 : 0.55), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
    }
}

/// A grouped card: surface fill, rounded, hairline.
struct Card: ViewModifier {
    var padding: CGFloat = Theme.Space.m
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// A text field or editor on a raised fill (the same look in every sheet).
struct FieldBackground: ViewModifier {
    var padding: CGFloat = Theme.Space.s
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

/// Floating chrome over the Mac screen: material + dark wash + hairline, in any shape.
struct FloatingChrome<S: InsettableShape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial.opacity(0.9), in: shape)
            .background(Color.black.opacity(0.35), in: shape)
            .overlay(shape.strokeBorder(Theme.hairline))
    }
}

/// Sheet chrome used everywhere: inline title, "Close" at the top leading edge (the trailing edge
/// is left for the screen's own tools), so people always find the way out in the same place.
struct SheetChrome: ViewModifier {
    let title: SwiftUI.Text
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { if let close { close() } else { dismiss() } }
                }
            }
    }
}

/// One grouped block on a scrolling page: caption, card, optional footer. Same spacing everywhere.
struct ThemedSection<Content: View, Accessory: View>: View {
    let title: SwiftUI.Text?
    let footer: SwiftUI.Text?
    var padding: CGFloat = Theme.Space.m
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs + 2) {
            if title != nil || Accessory.self != EmptyView.self {
                HStack(alignment: .firstTextBaseline) {
                    title?.sectionCaption().accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Theme.Space.xs)
                    accessory()
                }
                .padding(.horizontal, Theme.Space.xxs)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: padding)
            if let footer {
                footer.sectionFooter().padding(.horizontal, Theme.Space.xxs)
            }
        }
    }
}

extension ThemedSection where Accessory == EmptyView {
    init(_ title: LocalizedStringKey? = nil, footer: LocalizedStringKey? = nil, padding: CGFloat = Theme.Space.m,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title.map { SwiftUI.Text($0) }
        self.footer = footer.map { SwiftUI.Text($0) }
        self.padding = padding
        self.accessory = { EmptyView() }
        self.content = content
    }

    init(verbatimTitle title: String?, footer: String? = nil, padding: CGFloat = Theme.Space.m,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title.map { SwiftUI.Text(verbatim: $0) }
        self.footer = footer.map { SwiftUI.Text(verbatim: $0) }
        self.padding = padding
        self.accessory = { EmptyView() }
        self.content = content
    }
}

/// A plain-language problem with a way forward: what happened, what to do, and the button that does it.
struct ProblemCard<Actions: View>: View {
    let title: SwiftUI.Text
    let message: String
    var symbol = "exclamationmark.triangle"
    var tint: Color = Theme.warn
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs + 2) {
                Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                title.font(Theme.TextStyle.rowTitle)
            }
            Text(message)
                .font(Theme.TextStyle.detail)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.xs + 2) { actions() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(tint.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }
}

/// Lists and forms on the app's own background instead of the system grey.
struct ThemedList: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Theme.background)
    }
}

extension View {
    func chromePill(tint: Color? = nil) -> some View { modifier(ChromePill(tint: tint)) }
    func card(padding: CGFloat = Theme.Space.m) -> some View { modifier(Card(padding: padding)) }
    func themedList() -> some View { modifier(ThemedList()) }
    func fieldBackground(padding: CGFloat = Theme.Space.s) -> some View { modifier(FieldBackground(padding: padding)) }
    func floatingChrome<S: InsettableShape>(_ shape: S) -> some View { modifier(FloatingChrome(shape: shape)) }

    func sheetChrome(_ title: LocalizedStringKey, close: (() -> Void)? = nil) -> some View {
        modifier(SheetChrome(title: SwiftUI.Text(title), close: close))
    }
    func sheetChrome(verbatim title: String, close: (() -> Void)? = nil) -> some View {
        modifier(SheetChrome(title: SwiftUI.Text(verbatim: title), close: close))
    }

    /// Small label above a group.
    func sectionCaption() -> some View {
        font(Theme.TextStyle.caption).foregroundStyle(Theme.tertiaryText).textCase(nil)
    }

    /// Explanation under a group.
    func sectionFooter() -> some View {
        font(Theme.TextStyle.detail).foregroundStyle(Theme.tertiaryText).fixedSize(horizontal: false, vertical: true)
    }

    /// At least 44 × 44 points to touch, whatever the glyph's size.
    func hitTarget() -> some View {
        frame(minWidth: Theme.minTarget, minHeight: Theme.minTarget).contentShape(Rectangle())
    }

    /// Chrome over the Mac screen stays usable at large text sizes without covering the Mac.
    func overlayTypeLimit() -> some View { dynamicTypeSize(...DynamicTypeSize.accessibility1) }
}

extension Animation {
    /// The app's standard motion, or none when Reduce Motion is on.
    static func calm(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .spring(duration: 0.3) }
}

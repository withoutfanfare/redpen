import SwiftUI
import AppKit
import RedpenBarCore

// One spacing scale for the whole menu, so every gap, inset and row height in
// the panel is a multiple of the same rhythm rather than a local guess.
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 6
    static let m: CGFloat = 8
    static let l: CGFloat = 12
    static let xl: CGFloat = 16
    static let xxl: CGFloat = 20
    /// Horizontal inset shared by rows, section titles and the header, so every
    /// label lines up down one edge whatever its nesting depth.
    static let rowInset: CGFloat = 8
    /// Indent of a review row under its project header — chevron width plus the
    /// gap after it, so a child row starts where its parent's name starts.
    static let childIndent: CGFloat = 16
}

// Shared row heights, the panel's size and a bounded inline preview.
enum Metrics {
    static let panelWidth: CGFloat = 400
    static let headerRow: CGFloat = 28
    static let reviewSummary: CGFloat = 26
    static let preview: CGFloat = 220
    static let rowGap: CGFloat = 2
    static let corner: CGFloat = 6
    /// Tallest the list may grow before it scrolls, leaving room below the menu bar.
    static var maxListHeight: CGFloat {
        min(560, max(200, (NSScreen.main?.visibleFrame.height ?? 800) - 200))
    }
}

// One type scale for the whole menu — four sizes, each with a single job:
//   .menuTitle                    (13, semibold) — the panel title
//   .menuRow / .menuRowEmphasis   (13) — project names, the top level
//   .menuSubrow / …Emphasis       (12) — review rows, subordinate to a project
//   .menuAction                   (12, medium) — buttons and menus
//   .menuSection                  (11, semibold) — section titles
//   .menuMeta                     (11) — times, status lines, preview text
extension Font {
    static let menuTitle = Font.system(size: 13, weight: .semibold)
    static let menuRow = Font.system(size: 13)
    static let menuRowEmphasis = Font.system(size: 13, weight: .medium)
    static let menuSubrow = Font.system(size: 12)
    static let menuSubrowEmphasis = Font.system(size: 12, weight: .medium)
    static let menuAction = Font.system(size: 12, weight: .medium)
    static let menuSection = Font.system(size: 11, weight: .semibold)
    static let menuMeta = Font.system(size: 11)
}

/// A colour that resolves per appearance. The panel sits on a very dark surface
/// in dark mode and a near-white one in light mode, so a single fixed tint can
/// only pass contrast on one of them.
private func appearanceColor(light: (Double, Double, Double),
                             dark: (Double, Double, Double)) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    })
}

// Muted semantic palette — desaturated so status reads as tone, not alarm, but
// light enough on dark and dark enough on light to clear 4.5:1 against the
// panel in both appearances.
extension Color {
    static let sevHigh = appearanceColor(light: (0.62, 0.18, 0.16),    // brick, not red
                                         dark: (0.87, 0.47, 0.44))
    static let sevMedium = appearanceColor(light: (0.55, 0.34, 0.04),  // ochre, not orange
                                           dark: (0.87, 0.66, 0.34))
    static let statusGood = appearanceColor(light: (0.16, 0.44, 0.24), // sage, not green
                                            dark: (0.48, 0.70, 0.53))
    static var statusWarn: Color { sevMedium }
}

/// How much weight a control carries. Quiet controls are chrome-free until
/// hovered; filled ones sit in a resting well; prominent ones carry the accent.
enum MenuControlKind {
    case quiet, filled, prominent

    func fill(hovering: Bool, pressed: Bool) -> Color {
        switch self {
        case .quiet:
            return .primary.opacity(pressed ? 0.16 : hovering ? 0.08 : 0)
        case .filled:
            return .primary.opacity(pressed ? 0.20 : hovering ? 0.13 : 0.07)
        case .prominent:
            return .accentColor.opacity(pressed ? 0.32 : hovering ? 0.26 : 0.20)
        }
    }

    func foreground(hovering: Bool, pressed: Bool) -> Color {
        switch self {
        case .quiet, .filled:
            return hovering || pressed ? .primary : .secondary
        case .prominent:
            return .primary
        }
    }
}

/// The panel's one interactive chrome: nothing at rest for quiet controls, a
/// soft fill the moment the pointer lands, a firmer fill and a slight press-in
/// while the mouse is down. Every control in the menu wears it, so a click
/// always answers even when its effect is invisible (a copy, a background run).
private struct MenuChrome: View {
    let label: AnyView
    let kind: MenuControlKind
    let pressed: Bool
    var keyboardTarget = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    // Arrow navigation keeps focus on the list while Return invokes the selected row’s primary button.
    private var showsFocus: Bool { isFocused || keyboardTarget }

    private var active: Bool { hovering && isEnabled }

    var body: some View {
        label
            .padding(.horizontal, Space.s)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                    .fill(kind.fill(hovering: active, pressed: pressed && isEnabled))
            )
            .foregroundStyle(kind.foreground(hovering: active, pressed: pressed && isEnabled))
            .overlay {
                if kind == .prominent && (showsFocus || contrast == .increased) {
                    RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                        .strokeBorder(Color.primary.opacity(showsFocus ? 1 : 0.65), lineWidth: showsFocus ? 2 : 1)
                        .allowsHitTesting(false)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(pressed && isEnabled ? 0.97 : 1)
            .contentShape(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: active)
            .animation(.easeOut(duration: 0.08), value: pressed)
    }
}

/// Button style carrying the shared chrome, including the pressed state.
struct MenuButtonStyle: ButtonStyle {
    var kind: MenuControlKind = .quiet
    var keyboardTarget = false

    func makeBody(configuration: Configuration) -> some View {
        MenuChrome(label: AnyView(configuration.label),
                   kind: kind,
                   pressed: configuration.isPressed, keyboardTarget: keyboardTarget)
    }
}

extension ButtonStyle where Self == MenuButtonStyle {
    static var menuQuiet: MenuButtonStyle { MenuButtonStyle(kind: .quiet) }
    static var menuFilled: MenuButtonStyle { MenuButtonStyle(kind: .filled) }
    static var menuProminent: MenuButtonStyle { MenuButtonStyle(kind: .prominent) }
}

/// The same chrome for a `Menu`, which routes its own press through opening the
/// popup rather than through a button style — hover still has to answer, or the
/// menu is the one dead control in the panel.
struct MenuChromeModifier: ViewModifier {
    let kind: MenuControlKind
    func body(content: Content) -> some View {
        MenuChrome(label: AnyView(content), kind: kind, pressed: false)
    }
}

extension View {
    func menuChrome(_ kind: MenuControlKind = .quiet) -> some View {
        modifier(MenuChromeModifier(kind: kind))
    }
}

/// Findings in words rather than codes. Only high severity carries colour, so
/// the eye lands on what needs fixing first; nothing shows when there is nothing.
struct SeveritySummary: View {
    let high: Int
    let medium: Int

    var body: some View {
        if high > 0 || medium > 0 {
            HStack(spacing: Space.xs) {
                if high > 0 {
                    Text("\(high) high").foregroundStyle(Color.sevHigh).fontWeight(.medium)
                }
                if high > 0 && medium > 0 {
                    Text("·").foregroundStyle(.tertiary)
                }
                if medium > 0 {
                    Text("\(medium) medium").foregroundStyle(.secondary)
                }
            }
            .font(.menuMeta).monospacedDigit()
            .lineLimit(1).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(high) high and \(medium) medium severity findings")
        }
    }
}

/// A quiet sentence-case section title with an optional count and trailing
/// control. Carries more space above than below, so it binds to the rows it
/// introduces rather than floating between two groups.
struct SectionTitle<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: Space.s) {
            Text(title).font(.menuSection).foregroundStyle(.secondary)
            if let count {
                Text("\(count)").font(.menuMeta).monospacedDigit().foregroundStyle(.tertiary)
            }
            Spacer(minLength: Space.m)
            trailing()
        }
        .padding(.horizontal, Space.rowInset)
        .padding(.top, Space.l)
        .padding(.bottom, Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

/// The one overflow control used everywhere: an ellipsis that opens a menu.
/// Secondary actions live here so rows stay calm until you need them.
struct OverflowMenu<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16, height: 16)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .menuChrome()
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A subtle hover background for list rows. Uses the shared row inset so a row's
/// highlight lines up with the section headers above it, and adds no vertical
/// padding — rows declare their own fixed heights.
private struct RowHoverHighlight: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Space.rowInset)
            .background(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.07 : 0)))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func rowHoverHighlight() -> some View { modifier(RowHoverHighlight()) }
}

func projectDisplayName(_ path: String) -> String {
    URL(fileURLWithPath: path).lastPathComponent
}

/// Compact time for list rows: the clock for today, then the day, then the date.
func shortTime(_ date: Date?) -> String {
    guard let date else { return "" }
    let calendar = Calendar.current
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    if calendar.isDateInToday(date) { f.dateFormat = "HH:mm" }
    else if calendar.isDateInYesterday(date) { return "Yesterday" }
    else if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 { f.dateFormat = "EEEE" }
    else { f.dateFormat = "d MMM" }
    return f.string(from: date)
}

/// Full date and time, for tooltips behind `shortTime`.
func fullTime(_ date: Date?) -> String {
    guard let date else { return "" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateStyle = .medium
    f.timeStyle = .short
    return f.string(from: date)
}

/// Compact relative time, e.g. "5 min ago".
func relativeTime(_ date: Date) -> String {
    let f = RelativeDateTimeFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.unitsStyle = .short
    return f.localizedString(for: date, relativeTo: Date())
}

import EiderCore
import SwiftUI

/// Liquid Glass on iOS 26 and later for the few controls that stay put (Get,
/// Install, Add); the nearest older style before it. Never glass inside list
/// rows: a glass layer per row is an offscreen pass per row while scrolling.
extension View {
    @ViewBuilder func primaryActionStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }

    /// A neutral action beside a primary one, outside scrolling content.
    @ViewBuilder func secondaryActionStyle() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// A button inside a row: plain bordered, never glass.
    func rowActionStyle() -> some View {
        buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
    }

    /// The call to action of a page that scrolls (Get on an app page): the App
    /// Store's filled capsule. Not glass, because it scrolls with the page.
    func contentActionStyle() -> some View {
        buttonStyle(.borderedProminent).buttonBorderShape(.capsule).fontWeight(.semibold)
    }

    /// Stops a narrow layout (an app page, the add bar) at a readable width
    /// where the window is wider than it needs. A wide pane takes the whole
    /// width in columns instead (`AdaptivePane`).
    func readableWidth(_ width: CGFloat = Layout.readableWidth) -> some View {
        frame(maxWidth: width).frame(maxWidth: .infinity)
    }

    /// A floating control that is not a button (the add bar's text field):
    /// interactive glass on 26, the bar material before it.
    @ViewBuilder func floatingSurface() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }

    /// Chrome pinned to the bottom of a screen: the system's scroll-edge bar
    /// on 26 (it blurs what scrolls under it), a plain inset before it.
    @ViewBuilder func bottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom) { bar() }
        } else {
            safeAreaInset(edge: .bottom) { bar().background(.bar) }
        }
    }

    /// Clusters of glass controls merge as one shape on 26.
    @ViewBuilder func glassCluster(spacing: CGFloat = 12) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

enum Layout {
    /// About the App Store's product page column on iPad.
    static let readableWidth: CGFloat = 720
    /// From this width a page is laid out in columns: two of about 320 pt and
    /// their gaps. An iPad mini in portrait (744) and an 11-inch iPad beside
    /// its sidebar (1128) are over it; an iPhone and a narrow split are not.
    static let wideWidth: CGFloat = 660
    /// A wide page's side margin: where the large title starts.
    static let pageMargin: CGFloat = 20
    /// The side margin of each of two forms in a sheet. Set on both sides:
    /// left to itself a form's inner edge had none on the owner's iPad and
    /// the two columns' boxes touched (iPadOS 27.3; the simulator kept it).
    static let formMargin: CGFloat = 12
    /// The narrowest card of a wide page's grid.
    static let cardMinimum: CGFloat = 340
    /// The iOS icon's continuous corner, about 22.37 percent of the side.
    static func iconCorner(_ side: CGFloat) -> CGFloat { side * 0.2237 }
}

/// An app icon through the shared image pipeline, with the App Store's hairline
/// so a white or transparent icon keeps its edge on a white row. A flat
/// stroke, so it costs nothing extra in a list.
struct AppIcon: View {
    let url: URL?
    let sourceURL: URL?
    let side: CGFloat
    var name: String = ""

    var body: some View {
        RemoteImage(url: url, sourceURL: sourceURL, size: CGSize(width: side, height: side),
                    corner: Layout.iconCorner(side), fallback: name)
            .overlay(
                RoundedRectangle(cornerRadius: Layout.iconCorner(side), style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

/// The dismiss button of a sheet with nothing to confirm (Settings, an import
/// summary): the system close button on 26, Done before it.
struct CloseToolbarItem: ToolbarContent {
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if #available(iOS 26, *) {
                Button(role: .close, action: action)
            } else {
                Button("Done", action: action)
            }
        }
    }
}

/// "1 app", "4,904 apps": the count a section header or a source row shows.
func countText(_ count: Int, _ singular: String, _ plural: String) -> String {
    count == 1 ? "1 \(singular)" : "\(count.formatted()) \(plural)"
}

/// A small capsule label ("Installed", "Development", "Default"); flat, so
/// cheap in a list row.
struct Pill: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

/// Progress for a download: determinate when the server gave a size.
struct TransferProgress: View {
    let transfer: Transfer

    var body: some View {
        if let fraction = transfer.fraction {
            ProgressView(value: fraction)
                .accessibilityLabel("Downloading, \(Int(fraction * 100)) percent")
        } else {
            ProgressView()
                .accessibilityLabel("Downloading")
        }
    }
}

enum Format {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}

/// The settings gear every tab's navigation bar carries; Settings is a sheet
/// rather than a sixth tab so the five sections fit the iPhone tab bar.
struct SettingsToolbar: ViewModifier {
    @Environment(MobileModel.self) private var model

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    model.showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
    }
}

extension View {
    func settingsToolbar() -> some View { modifier(SettingsToolbar()) }
}

/// "iPhone" or "iPad", for copy that names the device Eider runs on. Read from
/// the model identifier rather than UIDevice, which is main-actor only, because
/// install errors build their messages off the main actor too.
enum ThisDevice {
    static let model: String = {
        var identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        if identifier.isEmpty {
            var size = 0
            sysctlbyname("hw.machine", nil, &size, nil, 0)
            var bytes = [UInt8](repeating: 0, count: size)
            sysctlbyname("hw.machine", &bytes, &size, nil, 0)
            identifier = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return identifier.hasPrefix("iPad") ? "iPad" : "iPhone"
    }()

    /// "this iPhone", "this iPad".
    static let this = "this \(model)"
}

extension Layout {
    /// The width a list may take before it is padded. Only a list that is not
    /// laid out in columns reaches it: an iPhone on its side.
    static let readableListWidth: CGFloat = 900
}

/// Centres a list at a readable width on a wide window that keeps the list (an
/// iPhone on its side) by widening the safe area on both sides, so the list keeps
/// scrolling edge to edge and its rows keep their swipe actions. Measured from
/// the view's own width, which already excludes the iPad's floating sidebar:
/// scroll content margins instead counted from under the sidebar and left the
/// list against it with 156 pt spare on the right (owner's iPad, landscape,
/// 2026-11-29).
private struct ReadableScrollContent: ViewModifier {
    let width: CGFloat
    @State private var spare: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.horizontal, spare)
            .onGeometryChange(for: CGFloat.self) { proxy in
                let extra = (proxy.size.width - width) / 2
                // Only once there is real room: a few points would just shift the rows.
                return extra > 24 ? extra.rounded() : 0
            } action: { spare = $0 }
    }
}

extension View {
    /// Install and Settings are long forms: on iPad the default form sheet showed
    /// about four rows above the Install bar, so they take the taller page size
    /// (iOS 18). On iPhone a sheet is full height either way.
    @ViewBuilder func longFormSheet() -> some View {
        if #available(iOS 18, *) {
            presentationSizing(.page)
        } else {
            self
        }
    }

    /// `searchFocused` is iOS 18; before it Command-F only switches to Browse.
    @ViewBuilder func searchFocus(_ focused: FocusState<Bool>.Binding) -> some View {
        if #available(iOS 18, *) {
            searchFocused(focused)
        } else {
            self
        }
    }

    func readableScrollContent(_ width: CGFloat = Layout.readableListWidth) -> some View {
        modifier(ReadableScrollContent(width: width))
    }
}

/// Release notes and descriptions drawn as their Markdown means them: headings,
/// bullets and numbered items as blocks, bold, italics, code and links inline.
/// Sources write "## What's new" and "* Fixed" (iTorrent) as often as plain text.
struct MarkdownNotes: View {
    let blocks: [MarkdownBlock]
    let font: Font
    /// Shows only the first blocks (a collapsed page section, a list row).
    let maxBlocks: Int?
    let lineLimit: Int?

    init(_ text: String, font: Font = .callout, maxBlocks: Int? = nil, lineLimit: Int? = nil) {
        blocks = MarkdownBlocks.parse(DisplayText.sanitizedProse(text))
        self.font = font
        self.maxBlocks = maxBlocks
        self.lineLimit = lineLimit
    }

    var isTruncated: Bool { maxBlocks.map { blocks.count > $0 } ?? false }

    var body: some View {
        let shown = maxBlocks.map { Array(blocks.prefix($0)) } ?? blocks
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, block in
                row(block, first: index == 0)
            }
        }
        .font(font)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ block: MarkdownBlock, first: Bool) -> some View {
        switch block {
        case .heading(_, let text):
            Text(Self.inline(text)).fontWeight(.semibold).lineLimit(lineLimit)
                .padding(.top, first ? 0 : 4)
        case .bullet(let depth, let text):
            item(marker: depth == 0 ? "\u{2022}" : "\u{25E6}", depth: depth, text: text)
        case .numbered(let depth, let number, let text):
            item(marker: number, depth: depth, text: text)
        case .paragraph(let text):
            Text(Self.inline(text)).lineLimit(lineLimit)
        }
    }

    private func item(marker: String, depth: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(marker).foregroundStyle(.secondary).monospacedDigit()
            Text(Self.inline(text)).lineLimit(lineLimit)
        }
        .padding(.leading, CGFloat(depth) * 14)
    }

    /// Inline Markdown only; links keep working only for http and https, since
    /// a source's notes are not ours and another scheme could open another app.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard var styled = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in styled.runs {
            guard let link = run.link else { continue }
            if let scheme = link.scheme?.lowercased(), scheme == "https" || scheme == "http" { continue }
            styled[run.range].link = nil
        }
        return styled
    }
}

/// Lays a page out for a wide pane when there is one. Decided by the room the
/// page actually has, not the device, so an iPhone and a narrow iPad window
/// keep the list. Height must be regular too: an iPhone on its side is wide
/// but has no room for columns of cards.
struct AdaptivePane<Narrow: View, Wide: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// A sheet is judged by its width alone: it has no tab bar to keep
    /// tracking, and its size class is not the window's.
    var inSheet = false
    @ViewBuilder let narrow: () -> Narrow
    @ViewBuilder let wide: (_ width: CGFloat) -> Wide

    var body: some View {
        if verticalSizeClass == .compact || (!inSheet && horizontalSizeClass == .compact) {
            // The list itself, with nothing around it: inside a GeometryReader
            // the iPhone's tab bar stopped minimizing as Library scrolled.
            narrow()
        } else {
            GeometryReader { proxy in
                if proxy.size.width >= Layout.wideWidth {
                    wide(proxy.size.width)
                } else {
                    narrow()
                }
            }
        }
    }
}

/// A wide page's scrolling body: the pane's whole width, margins aligned with
/// the large title, on the grouped background the cards stand out from.
struct WidePage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content()
            }
            .padding(.horizontal, Layout.pageMargin)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.systemGroupedBackground))
    }
}

/// A titled group on a wide page, as a list section has a header and footer.
struct PageSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.headline).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Cards in as many columns as the page fits, never more than there are
/// items, so one card spans the page instead of a third of it. The width
/// passed in is the pane's, before the page margins.
struct CardGrid<Content: View>: View {
    let width: CGFloat
    let items: Int
    var minimum: CGFloat = Layout.cardMinimum
    @ViewBuilder let content: () -> Content

    var body: some View {
        let count = PaneColumns.count(width: Double(width - 2 * Layout.pageMargin), minimum: Double(minimum),
                                      spacing: 12, items: items)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count),
                  alignment: .leading, spacing: 12) {
            content()
        }
    }
}

extension View {
    /// The inset-grouped list's box around one item of a wide page, so cards
    /// and rows read the same. As tall as the tallest card of its row.
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: shape)
            .contentShape([.interaction, .contextMenuPreview, .hoverEffect], shape)
    }
}

/// Two forms side by side in a wide sheet, so it is not one long column.
struct TwoForms<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            Form(content: leading).contentMargins(.horizontal, Layout.formMargin, for: .scrollContent)
            Form(content: trailing).contentMargins(.horizontal, Layout.formMargin, for: .scrollContent)
        }
        .background(Color(.systemGroupedBackground))
    }
}

/// A label over its value, one cell of a card's grid of facts.
struct Fact<Value: View>: View {
    let title: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            value().font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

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

    /// Pages meant for reading (an app page, the add bar) stop at a readable
    /// width on iPad instead of running edge to edge.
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

import AppKit
import EiderAppStore
import EiderKit
import SwiftUI

/// An App Store product page, laid out like `AppDetailView`: the header with
/// Get stays put, and the info strip, description, What's New and Information
/// scroll beneath it. Only the current version: the history needs an account.
struct AppStoreDetailView: View {
    let model: AppModel
    let app: AppStoreApp

    private var store: AppStoreModel { model.appStore }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    InfoStrip(items: infoItems)
                    if let summary = app.summary, !summary.isEmpty { ExpandableText(text: summary, lineLimit: 5) }
                    whatsNew
                    information
                }
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: Design.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            CatalogIcon(url: app.artworkURL, sourceURL: nil, name: app.name, side: 108)
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                if let seller = app.sellerName {
                    Text(seller).font(.callout).foregroundStyle(Color.accentColor).lineLimit(1)
                }
                getRow.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
    }

    /// Beside the button: why it is off, how far it has got, or what came of it.
    @ViewBuilder private var getRow: some View {
        switch store.downloads[app.id] {
        case .downloading(let fraction):
            HStack(spacing: 12) {
                Button { store.cancelDownload(app) } label: {
                    ProgressRing(fraction: fraction, side: 30, indeterminate: fraction <= 0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop downloading \(app.name)")
                .help("Stop the download")
                Text(fraction <= 0 ? "Starting..." : "Downloading \(Int((fraction * 100).rounded()))%")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        case .finished(let download):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([download.ipa])
                    }
                    .primaryActionStyle().controlSize(.large)
                    Label("Downloaded \(download.displayVersion)", systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.secondary)
                }
                // Measured 2026-12-01 with a real download: macOS installs the
                // package but cannot decrypt it at launch. docs/APPSTORE.md.
                Text("Kept as downloaded. App Store copies are copy-protected and do not open on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).lineLimit(3)
                Button("Dismiss") { store.dismissDownload(app) }.rowActionStyle()
            }
        case nil:
            HStack(spacing: 12) {
                Button("Get") { store.requestGet(app) }
                    .primaryActionStyle().controlSize(.large)
                    .disabled(!store.canGet(app))
                    .accessibilityLabel("Get \(app.name)")
                note
            }
        }
    }

    /// The reason Get is off, or what it will do.
    @ViewBuilder private var note: some View {
        if !app.isFree {
            Text("\(AppStoreView.priceText(app)). Buy it in the App Store first, then download it here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            switch store.account {
            case .signedIn:
                Text("Free. Adds the app to your Apple Account's purchases.")
                    .font(.callout).foregroundStyle(.secondary)
            case .ipatoolMissing:
                Text("Downloading needs ipatool: \(IPATool.installHint)")
                    .font(.callout).foregroundStyle(.secondary)
            case .signedOut:
                HStack(spacing: 6) {
                    Text("Sign in to download.").font(.callout).foregroundStyle(.secondary)
                    Button("Sign In") { store.beginSignIn() }.buttonStyle(.link)
                }
            case .unknown, .failed:
                Text("Checking your account...").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Info strip

    private var infoItems: [InfoStrip.Item] {
        var items: [InfoStrip.Item] = []
        if let version = app.version {
            items.append(.init(title: "Version", value: .text(version), footer: "Current"))
        }
        if let bytes = app.fileSizeBytes {
            let parts = Design.sizeText(bytes).split(separator: " ", maxSplits: 1).map(String.init)
            items.append(.init(title: "Size", value: .text(parts.first ?? ""), footer: parts.count > 1 ? parts[1] : ""))
        }
        if let minimum = app.minimumOSVersion {
            items.append(.init(title: "Requires", value: .symbol("iphone"), footer: "iOS \(minimum)+"))
        }
        items.append(.init(title: "Price", value: .symbol(app.isFree ? "gift" : "creditcard"), footer: AppStoreView.priceText(app)))
        return items
    }

    // MARK: Sections

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "What's New")
            if let version = app.version {
                Text("Version \(version)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let notes = app.releaseNotes, !notes.isEmpty {
                ExpandableText(text: notes, lineLimit: 4)
            } else {
                Text("The App Store gives no notes for this version.").foregroundStyle(.tertiary)
            }
        }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Information")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 28, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1).textSelection(.enabled).lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 9)
                }
            }
            .font(.callout)
        }
    }

    private var rows: [(String, String)] {
        var rows: [(String, String)] = []
        if let seller = app.sellerName { rows.append(("Seller", seller)) }
        if let version = app.version { rows.append(("Version", version)) }
        if let bytes = app.fileSizeBytes { rows.append(("Size", Design.sizeText(bytes))) }
        if let minimum = app.minimumOSVersion { rows.append(("Compatibility", "iOS \(minimum) or later")) }
        rows.append(("Price", AppStoreView.priceText(app)))
        rows.append(("Identifier", app.bundleID))
        return rows
    }
}

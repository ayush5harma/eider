import AppKit
import EiderKit
import SwiftUI

/// An App Store listing, laid out like `AppDetailView`: the header with Get
/// stays put, and the info strip, description, What's New and Information
/// scroll beneath it.
struct AppStoreDetailView: View {
    let model: AppModel
    let listing: StoreListing

    private var store: AppStoreModel { model.appStore }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    InfoStrip(items: infoItems)
                    if let summary = listing.summary, !summary.isEmpty { ExpandableText(text: summary, lineLimit: 5) }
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
            CatalogIcon(url: listing.artworkURL, sourceURL: nil, name: listing.name, side: 108)
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(listing.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                if let seller = listing.sellerName {
                    Text(seller).font(.callout).foregroundStyle(Color.accentColor).lineLimit(1)
                }
                getRow.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
    }

    /// Beside the button: where the app stands on this Mac. An install runs
    /// in Activity, but it is shown here too, and an installed app gets Open:
    /// in 0.1.17 the page kept offering Install after the app was in place.
    @ViewBuilder private var getRow: some View {
        let asking = store.requests[listing.id]?.isRunning == true
        switch model.storeStatus(of: listing) {
        case .installing(let fraction, let message):
            HStack(spacing: 12) {
                ProgressRing(fraction: fraction, side: 30, indeterminate: fraction < 0.01)
                Text("Installing: \(message)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
        case .installFailed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label("Not installed: \(message)", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).lineLimit(4)
                requestRow
            }
        case .installed(let version) where !asking:
            HStack(spacing: 12) {
                openButton
                Label("Installed\(version.isEmpty ? "" : " · Version \(version)")", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .updateAvailable(let from, let to) where !asking:
            HStack(spacing: 12) {
                Button("Update") { model.updateFromStorePage(listing) }
                    .primaryActionStyle().controlSize(.large)
                    .disabled(!store.canRequest(listing))
                    .accessibilityLabel("Update \(listing.name)")
                openButton
                HStack(spacing: 6) {
                    UpdateBadge()
                    Text("Version \(from) installed · \(to) available").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        case .notInstalled, .installed, .updateAvailable:
            requestRow
        }
    }

    @ViewBuilder private var openButton: some View {
        if let app = model.installedApp(for: listing) {
            Button("Open") { NSWorkspace.shared.open(app.path) }
                .secondaryActionStyle().controlSize(.large)
                .accessibilityLabel("Open \(listing.name)")
        }
    }

    /// The request to the bot: why Get is off, how far it has got, or what came of it.
    @ViewBuilder private var requestRow: some View {
        switch store.requests[listing.id] {
        case .queued:
            running(fraction: nil, text: "Waiting for the app ahead of it.")
        case .sending:
            running(fraction: nil, text: "Asking @\(DecryptBot.username)...")
        case .waiting(let words):
            running(fraction: nil, text: words ?? "Waiting for the bot. This can take a few minutes.")
        case .downloading(let fraction):
            running(fraction: fraction, text: fraction <= 0 ? "Starting the download..." : "Downloading \(Int((fraction * 100).rounded()))%")
        case .finished(let fetched):
            HStack(spacing: 12) {
                Button("Install") { model.requestInstall(.storeIPA(fetched.ipa, listing: listing, replacing: nil)) }
                    .primaryActionStyle().controlSize(.large)
                    .accessibilityLabel("Install \(listing.name)")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fetched.ipa]) }
                    .secondaryActionStyle().controlSize(.large)
                Button("Get Again") { store.dismissRequest(listing) }
                    .buttonStyle(.link)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss") { store.dismissRequest(listing) }.rowActionStyle()
            }
        case nil:
            HStack(spacing: 12) {
                Button("Get") { store.request(listing) }
                    .primaryActionStyle().controlSize(.large)
                    .disabled(!store.canRequest(listing))
                    .accessibilityLabel("Get \(listing.name)")
                note
            }
        }
    }

    private func running(fraction: Double?, text: String) -> some View {
        HStack(spacing: 12) {
            Button { store.cancelRequest(listing) } label: {
                ProgressRing(fraction: fraction ?? 0, side: 30, indeterminate: (fraction ?? 0) <= 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop getting \(listing.name)")
            .help("Stop")
            Text(text).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The reason Get is off, or what it will do.
    @ViewBuilder private var note: some View {
        if !listing.isFree {
            Text("\(AppStoreView.priceText(listing)). Eider only gets free apps.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            switch store.account {
            case .signedIn:
                Text("Free. Asks @\(DecryptBot.username), a third-party Telegram bot, for a decrypted copy.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            case .toolMissing, .installingTool:
                Text("Getting apps needs tdl. Install it from the App Store page.")
                    .font(.callout).foregroundStyle(.secondary)
            case .signedOut:
                HStack(spacing: 6) {
                    Text("Sign in to Telegram to get this app.").font(.callout).foregroundStyle(.secondary)
                    Button("Sign In") { store.beginSignIn() }.buttonStyle(.link)
                }
            case .unknown:
                Text("Checking Telegram...").font(.callout).foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    // MARK: Info strip

    private var infoItems: [InfoStrip.Item] {
        var items: [InfoStrip.Item] = []
        if let version = listing.version {
            items.append(.init(title: "Version", value: .text(version), footer: "Current"))
        }
        if let bytes = listing.fileSizeBytes {
            let parts = Design.sizeText(bytes).split(separator: " ", maxSplits: 1).map(String.init)
            items.append(.init(title: "Size", value: .text(parts.first ?? ""), footer: parts.count > 1 ? parts[1] : ""))
        }
        if let minimum = listing.minimumOSVersion {
            items.append(.init(title: "Requires", value: .symbol("iphone"), footer: "iOS \(minimum)+"))
        }
        items.append(.init(title: "Price", value: .symbol(listing.isFree ? "gift" : "creditcard"), footer: AppStoreView.priceText(listing)))
        return items
    }

    // MARK: Sections

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "What's New")
            if let version = listing.version {
                Text("Version \(version)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let notes = listing.releaseNotes, !notes.isEmpty {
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
        if let seller = listing.sellerName { rows.append(("Seller", seller)) }
        if let version = listing.version { rows.append(("Version", version)) }
        if let bytes = listing.fileSizeBytes { rows.append(("Size", Design.sizeText(bytes))) }
        if let minimum = listing.minimumOSVersion { rows.append(("Compatibility", "iOS \(minimum) or later")) }
        rows.append(("Price", AppStoreView.priceText(listing)))
        rows.append(("Identifier", listing.bundleID))
        rows.append(("Listing", listing.requestURL.absoluteString))
        return rows
    }
}

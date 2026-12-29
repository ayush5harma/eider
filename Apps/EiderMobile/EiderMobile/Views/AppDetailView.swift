import EiderCore
import SwiftUI

struct AppDetailView: View {
    @Environment(MobileModel.self) private var model
    let entryID: String

    var body: some View {
        if let entry = model.entry(id: entryID) {
            Detail(entry: entry)
        } else {
            ContentUnavailableView("App Not Listed", systemImage: "app.dashed",
                                   description: Text("Its source no longer lists this app."))
        }
    }
}

private struct Detail: View {
    @Environment(MobileModel.self) private var model
    let entry: SourcedApp
    @State private var showsFullDescription = false
    @State private var showsFullNotes = false
    /// Screenshots that failed to load are dropped rather than left as empty
    /// cards (iTorrent's third one on the owner's iPad).
    @State private var failedScreenshots: Set<URL> = []

    private var app: CatalogApp { entry.app }
    private var latest: CatalogVersion? { UpdateChecker.newestVersion(of: app) ?? app.latest }

    var body: some View {
        AdaptivePane {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    header
                    infoStrip
                    if hasScreenshots { screenshots }
                    about
                    whatsNew
                    information
                    versionHistory
                }
                .padding()
                .readableWidth()
            }
        } wide: { _ in
            // The pane's whole width: the facts spread across it, then what
            // the app says beside what is known about it.
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    wideInfoStrip
                    if hasScreenshots { screenshots }
                    HStack(alignment: .top, spacing: 32) {
                        if hasProse {
                            VStack(alignment: .leading, spacing: 22) {
                                about
                                whatsNew
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        VStack(alignment: .leading, spacing: 22) {
                            information
                            versionHistory
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .padding(.horizontal, Layout.pageMargin)
                .padding(.vertical)
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
    }

    private var hasScreenshots: Bool { app.screenshots.contains { !failedScreenshots.contains($0) } }

    private var hasProse: Bool {
        !(app.description ?? "").isEmpty || !(latest?.notes ?? "").isEmpty
    }

    @ViewBuilder private var about: some View {
        if let description = app.description, !description.isEmpty {
            section("About") {
                let about = MarkdownNotes(description, maxBlocks: showsFullDescription ? nil : 3,
                                          lineLimit: showsFullDescription ? nil : 6)
                about
                Button(showsFullDescription ? "Less" : "More") { showsFullDescription.toggle() }
                    .font(.callout.weight(.semibold))
            }
        }
    }

    @ViewBuilder private var whatsNew: some View {
        if let latest, let notes = latest.notes, !notes.isEmpty {
            section("What's New") {
                Text("Version \(latest.version)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                let whatsNew = MarkdownNotes(notes, maxBlocks: showsFullNotes ? nil : 8)
                whatsNew
                if whatsNew.isTruncated || showsFullNotes {
                    Button(showsFullNotes ? "Less" : "More") { showsFullNotes.toggle() }
                        .font(.callout.weight(.semibold))
                }
            }
        }
    }

    /// Copying the ids, and dropping a stale "installed" record: iOS cannot tell
    /// Eider that the app was deleted from the Home Screen.
    private var moreMenu: some View {
        Menu {
            Button("Copy Bundle ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = app.bundleID }
            if let latest {
                Button("Copy Download Link", systemImage: "link") { UIPasteboard.general.string = latest.downloadURL.absoluteString }
            }
            if let record = model.installedRecord(for: entry) {
                Divider()
                Button("Remove from Installed List", systemImage: "minus", role: .destructive) {
                    Task { await model.forget(record) }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            AppIcon(url: app.iconURL, sourceURL: entry.sourceURL, side: 104, name: app.name)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.name).font(.title2.bold()).lineLimit(2)
                Text(app.developerName ?? entry.source.name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                status
                Spacer(minLength: 4)
                if let offer = model.offer(for: entry), offer.app.nameKey != app.nameKey {
                    updateButton(offer)
                } else {
                    getButton(for: latest, title: getTitle)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.status(of: entry) {
        case .notInstalled: EmptyView()
        // "with Eider": the record is what Eider installed, not proof the app is
        // still on this iPhone, which iOS does not let an app check.
        case .installed(let version):
            Label("Installed with Eider \u{00B7} \(version)", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.secondary)
        case .updateAvailable(let from, let to):
            Label("\(from) installed with Eider \u{00B7} \(to) available", systemImage: "arrow.down.circle.fill")
                .font(.caption).foregroundStyle(.blue)
        }
    }

    private var getTitle: String {
        if case .updateAvailable = model.status(of: entry) { return "Update" }
        return "Get"
    }

    /// The update is another entry (this app's next release under its own name):
    /// Get here would download this entry's own version again.
    @ViewBuilder private func updateButton(_ offer: UpdateOffer<InstalledApp>) -> some View {
        if let transfer = model.transfers[offer.id] {
            TransferProgress(transfer: transfer).frame(maxWidth: 140)
        } else {
            Button("Update") { Task { await model.update(offer) } }
                .contentActionStyle()
                .disabled(model.isUpdatingAll)
                .accessibilityLabel("Update to \(offer.app.name) \(offer.version.version)")
        }
    }

    @ViewBuilder private func getButton(for version: CatalogVersion?, title: String) -> some View {
        if let transfer = model.transfers[entry.id] {
            TransferProgress(transfer: transfer).frame(maxWidth: 140)
        } else if let version {
            Button(title) {
                Task { await model.get(entry, version: version) }
            }
            .contentActionStyle()
            .accessibilityLabel("\(title) \(app.name) \(version.version)")
        }
    }

    private var infoStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                infoCells(width: 110)
            }
        }
    }

    /// The same facts in equal shares of a wide page, so a long source name is
    /// not cut off beside empty space.
    private var wideInfoStrip: some View {
        HStack(spacing: 0) {
            infoCells(width: nil)
        }
    }

    @ViewBuilder private func infoCells(width: CGFloat?) -> some View {
        if let latest {
            info("Version", latest.version, footer: latest.date.map(Format.date) ?? "Latest", width: width)
            if let size = latest.size { info("Size", Format.size(size), footer: "Download", width: width) }
            if let minimum = latest.minOSVersion { info("Requires", "iOS \(minimum)", footer: "or later", width: width) }
        }
        info("Source", entry.source.name, footer: countText(app.versions.count, "version", "versions"), width: width)
        if let category = app.category { info("Category", category.capitalized, footer: " ", width: width) }
    }

    private func info(_ title: String, _ value: String, footer: String, width: CGFloat?) -> some View {
        VStack(spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            Text(footer).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: width, maxWidth: width ?? .infinity)
        .padding(.vertical, 6)
        .overlay(alignment: .trailing) { Divider().frame(height: 36) }
    }

    /// The App Store's Information block, as the Mac's page has it: the facts
    /// the strip above has no room for, one per line.
    private var information: some View {
        section("Information") {
            VStack(spacing: 0) {
                infoLine("Source", entry.source.name)
                if let developer = app.developerName { infoLine("Developer", developer) }
                infoLine("Bundle ID", app.bundleID, monospaced: true)
                if app.nameIsGenerated { infoLine("Name", "Made up from the file or bundle id") }
                if let size = latest?.size { infoLine("Size", Format.size(size)) }
                if let category = app.category { infoLine("Category", category.capitalized) }
                if let minimum = latest?.minOSVersion { infoLine("Compatibility", "Requires iOS \(minimum) or later") }
                infoLine("Versions", app.versions.count.formatted(), last: true)
            }
        }
    }

    private func infoLine(_ title: String, _ value: String, monospaced: Bool = false, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            // ViewThatFits: side by side when it fits, stacked at large Dynamic Type sizes.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).foregroundStyle(.secondary)
                    Spacer(minLength: 16)
                    infoValue(value, monospaced: monospaced).multilineTextAlignment(.trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.secondary)
                    infoValue(value, monospaced: monospaced)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            .padding(.vertical, 9)
            if !last { Divider() }
        }
    }

    private func infoValue(_ value: String, monospaced: Bool) -> some View {
        Text(value)
            .font(monospaced ? .callout.monospaced() : .callout)
            .textSelection(.enabled)
            .lineLimit(2)
    }

    private var screenshots: some View {
        section("Preview") {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(app.screenshots.filter { !failedScreenshots.contains($0) }, id: \.self) { url in
                        RemoteImage(url: url, sourceURL: entry.sourceURL, size: CGSize(width: 196, height: 424), corner: 18,
                                    contentMode: .fit, onFailure: { failedScreenshots.insert(url) })
                    }
                }
            }
        }
    }

    private var versionHistory: some View {
        section("Version History") {
            if app.versions.isEmpty {
                Text("The source lists no versions.").foregroundStyle(.secondary)
            }
            ForEach(Array(app.versions.enumerated()), id: \.offset) { index, version in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(version.version).font(.headline.monospacedDigit())
                            if version == latest { Pill(text: "Latest", tint: .blue) }
                        }
                        Text(versionDetail(version)).font(.caption).foregroundStyle(.secondary)
                        if let notes = version.notes, !notes.isEmpty {
                            MarkdownNotes(notes, font: .caption, maxBlocks: 3, lineLimit: 2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.transfers[entry.id] == nil {
                        Button("Get") { Task { await model.get(entry, version: version) } }
                            .rowActionStyle()
                            .accessibilityLabel("Get version \(version.version)")
                    }
                }
                if index < app.versions.count - 1 { Divider() }
            }
        }
    }

    private func versionDetail(_ version: CatalogVersion) -> String {
        var parts: [String] = []
        if let build = version.build, build != version.version { parts.append("Build \(build)") }
        if let date = version.date { parts.append(Format.date(date)) }
        if let size = version.size { parts.append(Format.size(size)) }
        return parts.isEmpty ? " " : parts.joined(separator: " \u{00B7} ")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold())
            content()
        }
    }
}

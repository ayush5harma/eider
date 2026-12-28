import EiderCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Info.plist (UTImportedTypeDeclarations), so it resolves.
    static let ipa = UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip
}

struct LibraryView: View {
    @Environment(MobileModel.self) private var model
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Group {
                if model.installed.isEmpty && model.ipas.isEmpty {
                    ContentUnavailableView {
                        Label("No Apps Yet", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Get an app from Browse, or import an IPA from Files. Apps you install with Eider are listed here and followed by Updates.")
                    } actions: {
                        Button("Browse Apps") { model.tab = .browse }
                            .primaryActionStyle()
                        Button("Import IPA") { importing = true }
                            .secondaryActionStyle()
                    }
                } else {
                    AdaptivePane {
                        list.readableScrollContent()
                    } wide: { width in
                        grid(width: width)
                    }
                }
            }
            .navigationTitle("Library")
            .settingsToolbar()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        Label("Import IPA", systemImage: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.ipa]) { outcome in
                switch outcome {
                case .success(let url): Task { await model.importIPA(from: url) }
                case .failure(let error): model.report(error)
                }
            }
        }
    }

    /// Two sections of cards. A card has no swipe, so removing is in its
    /// touch-and-hold menu, which the footer names.
    private func grid(width: CGFloat) -> some View {
        // One column count for both sections, so their cards line up.
        let items = max(model.installed.count, model.ipas.count)
        return WidePage {
            if !model.installed.isEmpty {
                PageSection(title: installedTitle,
                            footer: "Eider cannot see apps deleted from the Home Screen. Touch and hold an app to remove it from this list.") {
                    CardGrid(width: width, items: items) {
                        ForEach(model.installed) { app in
                            installedRow(app)
                                .card()
                                .contextMenu { forgetButton(app) }
                        }
                    }
                }
            }
            PageSection(title: ipasTitle, footer: Self.ipasFooter) {
                if model.ipas.isEmpty {
                    Text(Self.noIPAs).foregroundStyle(.secondary).card()
                }
                CardGrid(width: width, items: items) {
                    ForEach(model.ipas) { ipa in
                        Button {
                            model.installRequest = InstallRequest(ipa: ipa)
                        } label: {
                            IPARow(ipa: ipa, datedLine: true).card()
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .contextMenu { ipaMenu(ipa) }
                    }
                }
            }
        }
    }

    private var installedTitle: String { "Installed with Eider \u{00B7} \(model.installed.count.formatted())" }
    private var ipasTitle: String { model.ipas.isEmpty ? "IPAs" : "IPAs \u{00B7} \(model.ipas.count.formatted())" }
    private static let noIPAs = "Download an app from Browse, or import an IPA from Files."
    private static let ipasFooter = "Tap an IPA to sign and install it. IPAs shared to Eider from Files or another app land here too."

    private func installedRow(_ app: InstalledApp) -> InstalledRow {
        InstalledRow(app: app, sourceName: model.sourceName(for: app.origin?.sourceURL ?? app.sourceURL))
    }

    private func forgetButton(_ app: InstalledApp) -> some View {
        Button("Remove from List", systemImage: "minus", role: .destructive) {
            Task { await model.forget(app) }
        }
    }

    private func deleteButton(_ ipa: LibraryIPA) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.deleteIPA(ipa) } }
    }

    @ViewBuilder private func ipaMenu(_ ipa: LibraryIPA) -> some View {
        Button("Install", systemImage: "arrow.down.app") { model.installRequest = InstallRequest(ipa: ipa) }
        deleteButton(ipa)
    }

    private var list: some View {
        List {
            if !model.installed.isEmpty {
                Section {
                    ForEach(model.installed) { app in
                        installedRow(app)
                            .swipeActions { forgetButton(app) }
                            .contextMenu { forgetButton(app) }
                    }
                } header: {
                    Text(installedTitle)
                } footer: {
                    // iOS does not tell an app what else is installed, so a deletion
                    // from the Home Screen never reaches this list by itself.
                    Text("Eider cannot see apps deleted from the Home Screen. Swipe an app to remove it from this list.")
                }
            }

            Section {
                if model.ipas.isEmpty {
                    Text(Self.noIPAs)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.ipas) { ipa in
                    Button {
                        model.installRequest = InstallRequest(ipa: ipa)
                    } label: {
                        IPARow(ipa: ipa)
                    }
                    .foregroundStyle(.primary)
                    .swipeActions { deleteButton(ipa) }
                    .contextMenu { ipaMenu(ipa) }
                }
            } header: {
                Text(ipasTitle)
            } footer: {
                Text(Self.ipasFooter)
            }
        }
    }
}

private struct InstalledRow: View {
    let app: InstalledApp
    let sourceName: String?

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: app.iconURL, sourceURL: app.origin?.sourceURL ?? app.sourceURL, side: 48, name: app.name)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).lineLimit(1)
                Text("\(app.version) \u{00B7} \(app.bundleID)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text([sourceName, "Installed \(Format.date(app.installedAt))"].compactMap { $0 }.joined(separator: " \u{00B7} "))
                    .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct IPARow: View {
    let ipa: LibraryIPA
    /// A card gives the date a line of its own: three across have no room for it
    /// after the size, and it broke after the month. Its cards then stand as
    /// tall as the installed ones.
    var datedLine = false

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: ipa.iconURL, sourceURL: ipa.origin?.sourceURL, side: 48, name: ipa.name)
            VStack(alignment: .leading, spacing: 2) {
                Text(ipa.name).font(.headline).lineLimit(1)
                if datedLine {
                    detail([ipa.version, Format.size(ipa.size)])
                    detail([added])
                } else {
                    detail([ipa.version, Format.size(ipa.size), added])
                }
            }
            Spacer()
            // Install is what a tap does; the label says so rather than a bare glyph.
            Text("Install").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
        }
    }

    private var added: String { "Added \(Format.date(ipa.addedAt))" }

    private func detail(_ parts: [String?]) -> some View {
        Text(parts.compactMap { $0 }.joined(separator: " \u{00B7} "))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

import EiderCore
import SwiftUI

struct UpdatesView: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if model.updates.isEmpty {
                    ContentUnavailableView {
                        Label("No Updates", systemImage: "checkmark.circle")
                    } description: {
                        Text(model.installed.isEmpty
                             ? "Apps you install with Eider are checked against your sources here."
                             : "Every app Eider installed is up to date with your sources.")
                    } actions: {
                        // The empty state does not scroll, so pull to refresh cannot reach it.
                        if model.isRefreshing {
                            ProgressView("Checking...")
                        } else if !model.sources.isEmpty {
                            Button("Check Now") { Task { await model.refreshAllSources() } }
                                .secondaryActionStyle()
                        }
                        // Never added silently: the person taps it.
                        if model.selfUpdateStatus == .sourceNotAdded {
                            Button("Add Eider's Source") { Task { await model.addSelfSource() } }
                                .secondaryActionStyle()
                                .disabled(model.isAddingSource)
                                .accessibilityIdentifier("updates.addEiderSource")
                        }
                    }
                } else {
                    List {
                        Section(countText(model.updates.count, "Update Available", "Updates Available")) {
                            ForEach(model.updates) { offer in
                                UpdateRow(offer: offer)
                            }
                        }
                    }
                }
            }
            .readableScrollContent()
            .navigationTitle("Updates")
            .refreshable { await model.refreshAllSources() }
            .settingsToolbar()
            .toolbar {
                // Shown only with something to update: a disabled glass button on an
                // empty page read as broken.
                if model.isUpdatingAll {
                    ToolbarItem(placement: .topBarTrailing) { ProgressView() }
                } else if !model.updates.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Update All") { Task { await model.updateAll() } }
                            .primaryActionStyle()
                    }
                }
            }
        }
    }
}

private struct UpdateRow: View {
    @Environment(MobileModel.self) private var model
    let offer: UpdateOffer<InstalledApp>

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AppIcon(url: offer.app.iconURL, sourceURL: offer.sourceURL, side: 52, name: offer.app.name)
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.installed.name).font(.headline).lineLimit(1)
                    Text("\(offer.installed.version) \u{2192} \(offer.version.version)")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Text([offer.sourceName.isEmpty ? nil : offer.sourceName, offer.version.size.map(Format.size)]
                        .compactMap { $0 }.joined(separator: " \u{00B7} "))
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                if let transfer = model.transfers[offer.id] {
                    TransferProgress(transfer: transfer).frame(width: 64)
                } else {
                    Button("Update") { Task { await model.update(offer) } }
                        .rowActionStyle()
                        .disabled(model.isUpdatingAll)
                }
            }
            if let job = model.updateJobs[offer.id] {
                StepList(job: job).font(.caption)
            }
            if model.isOwn(offer) {
                Text("Eider closes while the new version installs. Open it again when the Home Screen icon is ready.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notes = offer.version.notes, !notes.isEmpty {
                MarkdownNotes(notes, font: .caption, maxBlocks: 3, lineLimit: 1).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

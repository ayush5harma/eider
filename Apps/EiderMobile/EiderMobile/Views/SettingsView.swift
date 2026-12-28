import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MobileModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    private static let repository = URL(string: "https://github.com/ayush5harma/eider")!

    private struct Licence: Identifiable {
        let name: String
        let licence: String
        let url: URL
        var id: String { name }
    }

    private static let licences: [Licence] = [
        Licence(name: "zsign", licence: "MIT", url: URL(string: "https://github.com/zhlynn/zsign")!),
        Licence(name: "OpenSSL", licence: "Apache-2.0", url: URL(string: "https://github.com/krzyzanowskim/OpenSSL")!),
        Licence(name: "swift-certificates", licence: "Apache-2.0", url: URL(string: "https://github.com/apple/swift-certificates")!),
        Licence(name: "ZIPFoundation", licence: "MIT", url: URL(string: "https://github.com/weichsel/ZIPFoundation")!),
        Licence(name: "idevice", licence: "MIT", url: URL(string: "https://github.com/jkcoxson/idevice")!),
    ]

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// Eider's own updates, one row under Version (see also the Updates tab and the
    /// "Get Eider Updates" card on Sources).
    @ViewBuilder private var selfUpdateRow: some View {
        switch model.selfUpdateStatus {
        case .sourceNotAdded:
            Button {
                Task { await model.addSelfSource() }
            } label: {
                if model.isAddingSource {
                    HStack { Text("Adding Eider's Source..."); Spacer(); ProgressView() }
                } else {
                    Text("Add Eider's Source")
                }
            }
            .disabled(model.isAddingSource)
            .accessibilityIdentifier("settings.addEiderSource")
        case .upToDate:
            LabeledContent("Updates", value: "Up to Date")
        case .available(let version):
            Button("Update to \(version)") {
                dismiss()
                model.tab = .updates
            }
            .accessibilityIdentifier("settings.updateEider")
        }
    }

    @ViewBuilder private var otherSections: some View {
        Section {
            NavigationLink {
                SigningDefaultsView()
            } label: {
                Label("Signing Defaults", systemImage: "signature")
            }
            .accessibilityIdentifier("settings.signingDefaults")
        }

        Section("About") {
            LabeledContent("Version", value: version)
            selfUpdateRow
            Link(destination: Self.repository) {
                Label("Eider on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
            }
        }
        .id("about")

        Section("Licences") {
            ForEach(Self.licences) { item in
                Link(destination: item.url) {
                    LabeledContent(item.name, value: item.licence)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            AdaptivePane(inSheet: true) {
                ScrollViewReader { proxy in
                    Form {
                        InstallSetupSections()
                        otherSections
                    }
                    #if DEBUG
                    // ScreenshotDriver: EIDER_SETTINGS_SCROLL=about shows the About section without a swipe.
                    .task {
                        guard ProcessInfo.processInfo.environment["EIDER_SETTINGS_SCROLL"] == "about" else { return }
                        try? await Task.sleep(for: .milliseconds(600))
                        proxy.scrollTo("about", anchor: .top)
                    }
                    #endif
                }
            } wide: { _ in
                // Installing on the left, everything else beside it, so a wide
                // sheet is not one long column.
                TwoForms {
                    InstallSetupSections()
                } trailing: {
                    otherSections
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .task { await model.checkInstallSetup() }
            // Back from Settings, where trust is turned on, or from the VPN app: ask again.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await model.checkInstallSetup() } }
            }
            // Nothing here waits to be confirmed, so the sheet closes rather than saves.
            .toolbar { CloseToolbarItem { dismiss() } }
        }
    }
}

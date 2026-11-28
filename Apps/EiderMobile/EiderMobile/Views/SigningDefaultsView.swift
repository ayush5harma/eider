import EiderSign
import SwiftUI

/// Settings > Signing Defaults: the options every Install sheet starts from,
/// which are the ones chosen last, plus what is remembered per app.
struct SigningDefaultsView: View {
    @Environment(MobileModel.self) private var model
    @State private var confirmingReset = false

    var body: some View {
        @Bindable var model = model
        let preferences = model.signingPreferences
        let certificate = model.preferredCertificate(preferences)
        Form {
            Section {
                SigningSectionRows(preferences: $model.signingPreferences, profile: certificate?.profile)
            } footer: {
                Text("Each install starts from the options chosen last. Changes here apply to the next one.")
            }

            Section("Certificate") {
                LabeledContent("Signs With", value: certificate?.title ?? "None")
                    .accessibilityIdentifier("signingDefaults.certificate")
            }

            if !preferences.appOverrides.isEmpty {
                Section {
                    ForEach(preferences.appOverrides.keys.sorted(), id: \.self) { bundleID in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bundleID).font(.callout)
                            Text(Self.describe(preferences.appOverrides[bundleID]))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("signingDefaults.app.\(bundleID)")
                    }
                    .onDelete { offsets in
                        let keys = preferences.appOverrides.keys.sorted()
                        for index in offsets { model.signingPreferences.appOverrides[keys[index]] = nil }
                    }
                } header: {
                    Text("Per-App Overrides")
                } footer: {
                    Text("The name, bundle id and version last used for each app. Swipe to forget one.")
                }
            }

            Section {
                Button("Reset to Defaults", role: .destructive) { confirmingReset = true }
                    .disabled(!preferences.hasCustomDefaults)
                    .accessibilityIdentifier("signingDefaults.reset")
            } footer: {
                Text("Turns every option back to how Eider ships. The certificate and per-app overrides are kept.")
            }
        }
        .navigationTitle("Signing Defaults")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset signing options to their defaults?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset to Defaults", role: .destructive) { model.resetSigningDefaults() }
                .accessibilityIdentifier("signingDefaults.confirmReset")
        }
        .onDisappear { model.pruneSigningFiles() }
    }

    private static func describe(_ overrides: SigningPreferences.AppOverrides?) -> String {
        guard let overrides else { return "" }
        return [
            overrides.displayName.map { "Name \($0)" },
            overrides.bundleIdentifier.map { "ID \($0)" },
            overrides.version.map { "Version \($0)" },
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

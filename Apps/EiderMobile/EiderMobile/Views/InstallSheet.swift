import EiderCore
import EiderSign
import SwiftUI

/// Sign and install one IPA: pick a certificate, adjust the signing options,
/// and watch Unpack, Sign, Package and Install run. Everything starts from
/// the options chosen last (Settings > Signing Defaults), and this app's name,
/// bundle id and version from the ones used for it last.
struct InstallSheet: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: InstallRequest

    @State private var job = InstallJob()
    @State private var certificateID: UUID?
    @State private var bundleID = ""
    @State private var displayName = ""
    @State private var version = ""
    /// A working copy: saved as the new defaults when Install is tapped.
    @State private var preferences = SigningPreferences()
    @State private var loaded = false
    @State private var addingCertificate = false
    @State private var settingUp = false
    @State private var validationMessage: String?

    private var ipa: LibraryIPA { request.ipa }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        AppIcon(url: ipa.iconURL, sourceURL: ipa.origin?.sourceURL, side: 56, name: ipa.name)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ipa.name).font(.headline)
                            Text([ipa.version, Format.size(ipa.size)].compactMap { $0 }.joined(separator: " \u{00B7} "))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let bundle = ipa.bundleID { Text(bundle).font(.caption).foregroundStyle(.tertiary) }
                        }
                    }
                }

                Section {
                    if model.certificates.isEmpty {
                        Button("Add a Certificate", systemImage: "plus.circle") { addingCertificate = true }
                            .accessibilityIdentifier("install.addCertificate")
                    } else {
                        Picker("Certificate", selection: $certificateID) {
                            ForEach(model.certificates) { certificate in
                                Text(certificate.title).tag(UUID?.some(certificate.id))
                            }
                        }
                        .accessibilityIdentifier("install.certificate")
                        if let certificate = selectedCertificate {
                            LabeledContent("Profile", value: certificate.profile.name)
                            LabeledContent("Expires") {
                                Text(Format.date(certificate.expires))
                                    .foregroundStyle(certificate.expires(within: MobileModel.expiryWarning) ? .red : .secondary)
                            }
                        }
                    }
                } header: {
                    Text("Certificate")
                } footer: {
                    if model.certificates.isEmpty {
                        Text("Eider signs apps with your own certificate: a .p12, its password and a provisioning profile.")
                    }
                }

                Section {
                    LabeledContent("Name") {
                        TextField(ipa.name, text: $displayName)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("install.displayName")
                    }
                    LabeledContent("Bundle ID") {
                        TextField(request.replacing?.bundleID ?? ipa.bundleID ?? "Keep the app's own", text: $bundleID)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("install.bundleID")
                    }
                    LabeledContent("Version") {
                        TextField(ipa.version ?? "Keep", text: $version)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                            .accessibilityIdentifier("install.version")
                    }
                } header: {
                    Text("This App")
                } footer: {
                    if ipa.bundleID != nil {
                        Text("Remembered for this app's next install.")
                    }
                }
                .disabled(job.isRunning)

                Section("Signing Options") {
                    SigningSectionRows(preferences: $preferences, profile: selectedCertificate?.profile)
                }
                .disabled(job.isRunning)

                Section("Progress") {
                    StepList(job: job)
                    if let fraction = job.installFraction, job.installed == nil {
                        ProgressView(value: fraction)
                            .accessibilityLabel("\(job.installProgressLabel), \(Int(fraction * 100)) percent")
                            .accessibilityIdentifier("installProgress")
                    }
                    if let detail = job.installDetail {
                        Label(detail, systemImage: job.installed == nil ? "info.circle" : "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(job.installed == nil ? Color.secondary : Color.green)
                            .accessibilityIdentifier("installDetail")
                    }
                    ForEach(job.signingNotes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("installSigningNote")
                    }
                    if let message = validationMessage ?? job.failure {
                        Text(message).font(.callout).foregroundStyle(.red)
                            .accessibilityIdentifier("installFailure")
                    }
                }
            }
            .navigationTitle("Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(job.installed == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(job.isRunning)
                        .accessibilityIdentifier("install.dismiss")
                }
            }
            // The one action of the sheet as a wide glass capsule in reach of a thumb.
            .bottomBar {
                if job.installed == nil {
                    Button {
                        start()
                    } label: {
                        HStack(spacing: 8) {
                            if job.isRunning { ProgressView().tint(.white) }
                            Text(job.isRunning ? "Installing..." : job.failure == nil ? "Install" : "Try Again")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .primaryActionStyle()
                    .controlSize(.large)
                    .disabled(selectedCertificate == nil || job.isRunning)
                    .accessibilityIdentifier("installButton")
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            }
            .interactiveDismissDisabled(job.isRunning)
            .sheet(isPresented: $addingCertificate) { AddCertificateView() }
            .sheet(isPresented: $settingUp) { InstallSetupView() }
            .onAppear(perform: load)
            .onChange(of: model.certificates) {
                if selectedCertificate == nil { certificateID = model.preferredCertificate(preferences)?.id }
            }
        }
    }

    private var selectedCertificate: CertificateRecord? {
        model.certificates.first { $0.id == certificateID }
    }

    /// The remembered choices, once: a sheet that reappears (after a pushed
    /// section closes) keeps what the person has changed since.
    private func load() {
        guard !loaded else { return }
        loaded = true
        preferences = model.signingPreferences
        certificateID = model.preferredCertificate(preferences)?.id
        if let original = ipa.bundleID, let remembered = preferences.appOverrides[original] {
            bundleID = remembered.bundleIdentifier ?? ""
            displayName = remembered.displayName ?? ""
            version = remembered.version ?? ""
        }
        // An update keeps the installed app's signing id.
        if let replacing = request.replacing, replacing.bundleID != ipa.bundleID {
            bundleID = replacing.bundleID
        }
    }

    private func start() {
        guard let certificate = selectedCertificate else { return }
        let overrides = SigningPreferences.AppOverrides(
            bundleIdentifier: bundleID, displayName: displayName, version: version
        ).normalized
        validationMessage = nil
        if let id = overrides.bundleIdentifier, !BundleIdentifier.isValid(id) {
            validationMessage = "\(id) is not a valid bundle id."
            return
        }
        // These choices are the next install's defaults.
        var chosen = preferences
        chosen.certificateID = certificate.id
        if let original = ipa.bundleID { chosen.remember(overrides, forApp: original) }
        model.signingPreferences = chosen
        model.pruneSigningFiles()

        let request = InstallJob.Request(
            ipa: ipa, ipaURL: model.library.fileURL(of: ipa), certificate: certificate,
            options: model.signOptions(chosen, overrides: overrides))
        let deleteAfterInstall = chosen.deleteIPAAfterInstall
        Task {
            // Not trusted yet: the one-time setup, not a failure at the last step.
            await model.checkInstallSetup()
            // No Wi-Fi is not something the setup can fix: say so here. Pairing goes through the
            // loopback VPN and needs no Wi-Fi.
            if model.installMethod == .manifestServer, model.installReadiness == .needsWiFi {
                validationMessage = InstallReadiness.wifiMessage
                return
            }
            guard model.isInstallSetupReady else {
                settingUp = true
                return
            }
            guard await job.run(request, model: model) != nil else { return }
            // An IPA imported without a catalog id learns it at install: remember under it now.
            if ipa.bundleID == nil, let learned = model.ipas.first(where: { $0.id == ipa.id })?.bundleID {
                model.signingPreferences.remember(overrides, forApp: learned)
            }
            if deleteAfterInstall { await model.deleteIPA(ipa) }
        }
    }
}

/// Unpack, Sign, Package, Install with each one's state.
struct StepList: View {
    let job: InstallJob

    var body: some View {
        ForEach(InstallJob.Step.allCases) { step in
            HStack(spacing: 10) {
                icon(for: job.phase(of: step)).frame(width: 20)
                Text(step.rawValue)
                    .foregroundStyle(job.phase(of: step) == .waiting ? .secondary : .primary)
                Spacer()
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(label(for: job.phase(of: step)))
        }
    }

    @ViewBuilder private func icon(for phase: InstallJob.Phase) -> some View {
        switch phase {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func label(for phase: InstallJob.Phase) -> String {
        switch phase {
        case .waiting: "Waiting"
        case .running: "In progress"
        case .done: "Done"
        case .failed(let message): "Failed: \(message)"
        }
    }
}

import AppKit
import EiderKit
import SwiftUI
import UniformTypeIdentifiers

struct InstallOptionsSheet: View {
    @Bindable var model: AppModel
    @State private var choosingDylibs = false
    @State private var choosingFolder = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let pending = model.pendingInstall {
            VStack(alignment: .leading, spacing: 12) {
                Text("Install \(pending.request.title)").font(.title3.bold())
                Form {
                    Section {
                        InterfaceSizePicker(selection: draft(\.interfaceScale))
                            .accessibilityIdentifier("installOptions.interfaceSize")
                        Toggle("Run in the Mac idiom", isOn: draft(\.macIdiom))
                            .accessibilityIdentifier("installOptions.macIdiom")
                        Toggle("Keychain shim", isOn: draft(\.keychainShim))
                            .accessibilityIdentifier("installOptions.keychainShim")
                        TextField("Display name", text: draft(\.displayName), prompt: Text("Keep the app's own"))
                            .accessibilityIdentifier("installOptions.displayName")
                        TextField("Bundle id", text: draft(\.bundleID), prompt: Text("Keep the app's own"))
                            .accessibilityIdentifier("installOptions.bundleID")
                        Toggle("Remove app extensions", isOn: draft(\.removeExtensions))
                            .accessibilityIdentifier("installOptions.removeExtensions")
                        Toggle("Reset the app's data before installing", isOn: draft(\.resetData))
                            .accessibilityIdentifier("installOptions.resetData")
                        dylibRow(pending.draft.extraDylibs)
                        LabeledContent("Install location") {
                            Text(pending.draft.destination.path).lineLimit(1).truncationMode(.middle)
                            Button("Choose...") { choosingFolder = true }
                                .accessibilityIdentifier("installOptions.chooseLocation")
                        }
                    } footer: {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Eider starts the next install from these choices, except the name, bundle id and resetting data.")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Use Defaults") { useDefaults() }
                                .controlSize(.small)
                                .accessibilityIdentifier("installOptions.useDefaults")
                        }
                    }
                }
                .formStyle(.grouped)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { model.cancelPendingInstall(); dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Install") { model.confirmPendingInstall(); dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .primaryActionStyle()
                }
            }
            .padding(20)
            .frame(width: 520)
            .fileImporter(isPresented: $choosingDylibs, allowedContentTypes: [UTType(filenameExtension: "dylib") ?? .data], allowsMultipleSelection: true) {
                if case .success(let urls) = $0 { model.pendingInstall?.draft.extraDylibs.append(contentsOf: urls) }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) {
                if case .success(let url) = $0 { model.pendingInstall?.draft.destination = url }
            }
        }
    }

    private func dylibRow(_ dylibs: [URL]) -> some View {
        LabeledContent("Extra dylibs") {
            VStack(alignment: .trailing) {
                ForEach(dylibs, id: \.self) { url in
                    HStack {
                        Text(url.lastPathComponent)
                        Button {
                            model.pendingInstall?.draft.extraDylibs.removeAll { $0 == url }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                }
                Button("Add...") { choosingDylibs = true }
            }
        }
    }

    /// Eider's own defaults for this sheet and the next; what was typed for
    /// this app (name, bundle id) and the install location stay.
    private func useDefaults() {
        guard let current = model.pendingInstall?.draft else { return }
        var fresh = InstallOptionsDraft(destination: current.destination)
        fresh.displayName = current.displayName
        fresh.bundleID = current.bundleID
        model.pendingInstall?.draft = fresh
        model.forgetInstallOptions()
    }

    private func draft<T>(_ keyPath: WritableKeyPath<InstallOptionsDraft, T>) -> Binding<T> {
        Binding(
            get: { model.pendingInstall?.draft[keyPath: keyPath] ?? InstallOptionsDraft(destination: model.settings.defaultInstallLocation)[keyPath: keyPath] },
            set: { model.pendingInstall?.draft[keyPath: keyPath] = $0 })
    }
}

/// A link from outside is untrusted: the whole address is shown, selectable,
/// before anything happens, and the default button is the safe one.
struct DeepLinkSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let link = model.pendingLink {
            VStack(alignment: .leading, spacing: 12) {
                Text("A link wants Eider to \(link.verb)").font(.title3.bold())
                Text("Only continue if you trust where this link came from. The full address is:")
                Text(link.url.absoluteString)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { model.dismissPendingLink(); dismiss() }
                        .keyboardShortcut(.defaultAction)
                    Button("Continue") { Task { await model.confirmPendingLink() } }
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }
}

struct DiagnosisSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.diagnosis {
            case .idle:
                EmptyView()
            case .running(let name):
                Text("Diagnosing \(name)").font(.title3.bold())
                ProgressView("Opening the app and watching it for several seconds...")
            case .finished(let name, .running(let pid)):
                Text("\(name) is running").font(.title3.bold())
                Text("It stayed up after opening (process \(pid)). Nothing to fix.")
            case .finished(let name, .failed(let diagnosis)):
                Text("\(name) did not stay open").font(.title3.bold())
                Text(diagnosis.summary)
                LabeledContent("Code") { Text(diagnosis.code.rawValue).font(.body.monospaced()).textSelection(.enabled) }
                if !diagnosis.evidence.isEmpty {
                    Text("Evidence").font(.headline)
                    ScrollView {
                        Text(diagnosis.evidence.joined(separator: "\n"))
                            .font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).primaryActionStyle() }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct ReleaseCheckSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.releaseCheck {
            case .idle: EmptyView()
            case .checking: ProgressView("Asking GitHub for the newest release...")
            case .upToDate(let current):
                Text("Eider is up to date").font(.title3.bold())
                Text("You have version \(current), the newest release.")
            case .newer(let version, let url, let download):
                Text("Eider \(version) is available").font(.title3.bold())
                Text("You have version \(EiderVersion.current).")
                Link("Read what changed", destination: url)
                if download != nil { updateProgress }
            case .failed(let message):
                Text("Could not check").font(.title3.bold())
                Text(message)
            }
            HStack {
                Spacer()
                if canUpdate {
                    Button("Later") { dismiss() }.secondaryActionStyle()
                    Button("Update and Relaunch") {
                        Task { if await model.installAppUpdate() { AppRelauncher.relaunch() } }
                    }
                    .keyboardShortcut(.defaultAction).primaryActionStyle()
                } else {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction).primaryActionStyle()
                        .disabled(model.appUpdate.isWorking)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(model.appUpdate.isWorking)
    }

    /// The button is offered while a checked download exists and nothing is running or done.
    private var canUpdate: Bool {
        guard case .newer(_, _, .some) = model.releaseCheck else { return false }
        switch model.appUpdate {
        case .idle, .failed: return true
        case .downloading, .verifying, .installing, .installed: return false
        }
    }

    @ViewBuilder private var updateProgress: some View {
        switch model.appUpdate {
        case .idle:
            Text("Eider downloads the new version from GitHub, checks it, moves this one to the Trash and opens the new one.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .downloading(let fraction):
            if let fraction {
                ProgressView("Downloading...", value: fraction)
            } else {
                ProgressView("Downloading...")
            }
        case .verifying: ProgressView("Checking the download...")
        case .installing: ProgressView("Installing...")
        case .installed(let version, _):
            ProgressView("Opening Eider \(version)...")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Opens the bundle now at this app's path (the new version, once an update
/// has replaced it) and ends this process, which still runs the old code from
/// the Trash.
@MainActor
enum AppRelauncher {
    /// `activates` is false only for the verification run, which must not take
    /// the keyboard from whoever is working.
    static func relaunch(_ bundle: URL = Bundle.main.bundleURL, activates: Bool = true) {
        let configuration = NSWorkspace.OpenConfiguration()
        // Without this LaunchServices only activates the process already running
        // under this bundle id: the old one.
        configuration.createsNewApplicationInstance = true
        configuration.activates = activates
        // A copy started with its own home (tests, a second library) reopens on it.
        if let home = ProcessInfo.processInfo.environment["EIDER_HOME"] {
            configuration.environment = ["EIDER_HOME": home]
        }
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    Shared.model.errorMessage = "Eider was updated but could not reopen itself: \(error.localizedDescription) Quit and open it again."
                } else {
                    for window in NSApp.windows {
                        if let sheet = window.attachedSheet { window.endSheet(sheet) }
                    }
                    NSApp.terminate(nil)
                    // Reached only when AppKit refuses to quit. Measured 1 Dec 2026:
                    // with the update sheet still attached, terminate: logged
                    // "Checking whether app should terminate" and returned, and the
                    // old copy stayed open beside the new one. The new copy is
                    // running and nothing is pending (installAppUpdate checked), so
                    // the old process has nothing left to save.
                    exit(0)
                }
            }
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @State private var choosing = false

    var body: some View {
        Form {
            LabeledContent("Default install location") {
                Text(model.settings.defaultInstallLocation.path).lineLimit(1).truncationMode(.middle)
                Button("Choose...") { choosing = true }
                Button("Use /Applications") { model.setDefaultInstallLocation(InstallOptions.defaultDestination) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { model.setDefaultInstallLocation(url) }
        }
    }
}

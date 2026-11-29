import EiderSign
import SwiftUI
import UniformTypeIdentifiers

/// The signing options, grouped the way the Install sheet and Settings >
/// Signing Defaults show them: one summary row per group, each opening its
/// own short form, so the sheet stays one screen tall.
enum SigningSection: String, CaseIterable, Identifiable {
    case general, appearance, compatibility, injection, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .compatibility: "Compatibility"
        case .injection: "Injection"
        case .advanced: "Advanced"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .compatibility: "iphone.gen3"
        case .injection: "puzzlepiece.extension"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    func summary(_ preferences: SigningPreferences, installMethod: InstallMethod) -> String {
        let parts: [String]
        switch self {
        case .general:
            parts = [installMethod.title, preferences.deleteIPAAfterInstall ? "Delete IPA" : nil].compactMap { $0 }
        case .appearance:
            parts = [Self.appearanceTitle(preferences.appearance),
                     preferences.removeLocalizedDisplayNames ? "One Name" : nil].compactMap { $0 }
        case .compatibility:
            parts = [
                preferences.minimumOSVersion.map { "iOS \($0)+" },
                preferences.enableFileSharing ? "File Sharing" : nil,
                preferences.enableProMotion ? "ProMotion" : nil,
                preferences.enableGameMode ? "Game Mode" : nil,
                preferences.requiresFullScreen ? "Full Screen" : nil,
                preferences.removeSupportedDevices ? "All Devices" : nil,
            ].compactMap { $0 }
        case .injection:
            let count = preferences.injectionFiles.count
            parts = [
                count == 0 ? nil : count == 1 ? "1 Library" : "\(count) Libraries",
                preferences.removeInjectedLibraries ? "Remove Old" : nil,
                preferences.redirectAppGroups ? "App Groups" : nil,
            ].compactMap { $0 }
        case .advanced:
            let count = Self.advancedChanges(preferences)
            parts = count == 0 ? [] : [count == 1 ? "1 Change" : "\(count) Changes"]
        }
        return parts.isEmpty ? "No Changes" : parts.joined(separator: ", ")
    }

    static func appearanceTitle(_ appearance: SigningOptions.Appearance?) -> String {
        switch appearance {
        case nil: "App Default"
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    private static func advancedChanges(_ preferences: SigningPreferences) -> Int {
        [preferences.removeURLSchemes, preferences.removeExtensions, preferences.removeWatchApp,
         preferences.customEntitlementsFile != nil].filter { $0 }.count
            + preferences.removeFiles.count
            + preferences.bundleIdentifierReplacements.count
            + preferences.displayNameReplacements.count
    }
}

/// One summary row per section, each a link to its form.
struct SigningSectionRows: View {
    @Environment(MobileModel.self) private var model
    @Binding var preferences: SigningPreferences
    /// The profile signing will use, to warn about entitlements it cannot grant.
    var profile: ProvisioningProfile?

    var body: some View {
        ForEach(SigningSection.allCases) { section in
            NavigationLink {
                SigningSectionEditor(section: section, preferences: $preferences, profile: profile)
            } label: {
                LabeledContent {
                    Text(section.summary(preferences, installMethod: model.installMethod)).lineLimit(1)
                } label: {
                    Label(section.title, systemImage: section.systemImage)
                }
            }
            .accessibilityIdentifier("signingSection.\(section.rawValue)")
        }
    }
}

/// One section's options.
struct SigningSectionEditor: View {
    @Environment(MobileModel.self) private var model
    let section: SigningSection
    @Binding var preferences: SigningPreferences
    var profile: ProvisioningProfile?

    @State private var choosingLibrary = false
    @State private var choosingEntitlements = false
    @State private var newPath = ""

    var body: some View {
        Form {
            switch section {
            case .general: general
            case .appearance: appearance
            case .compatibility: compatibility
            case .injection: injection
            case .advanced: advanced
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Sections

    @ViewBuilder private var general: some View {
        @Bindable var model = model
        Section {
            Picker("Install Method", selection: $model.installMethod) {
                ForEach(InstallMethod.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("signing.installMethod")
        } footer: {
            Text("How the signed app reaches iOS. Set it up in Settings > Install on \(ThisDevice.this).")
        }
        Section {
            Toggle("Delete IPA After Install", isOn: $preferences.deleteIPAAfterInstall)
                .accessibilityIdentifier("signing.deleteIPAAfterInstall")
        } footer: {
            Text("Removes the IPA from the library once iOS has the app, to save space.")
        }
    }

    @ViewBuilder private var appearance: some View {
        Section {
            Picker("Appearance", selection: $preferences.appearance) {
                Text("App Default").tag(SigningOptions.Appearance?.none)
                ForEach(SigningOptions.Appearance.allCases, id: \.self) { style in
                    Text(SigningSection.appearanceTitle(style)).tag(SigningOptions.Appearance?.some(style))
                }
            }
            .accessibilityIdentifier("signing.appearance")
        } footer: {
            Text("Light or Dark keeps the app in that style whatever the system uses.")
        }
        Section {
            Toggle("Remove Localized Names", isOn: $preferences.removeLocalizedDisplayNames)
                .accessibilityIdentifier("signing.removeLocalizedDisplayNames")
        } footer: {
            Text("The app shows one name in every language, including a name you set.")
        }
    }

    @ViewBuilder private var compatibility: some View {
        Section {
            LabeledContent("Minimum iOS") {
                TextField("Keep", text: text(\.minimumOSVersion))
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("signing.minimumOSVersion")
            }
        } footer: {
            Text("Lowering it lets an app install on an older iOS; it may still not run there.")
        }
        Section {
            Toggle("Enable File Sharing", isOn: $preferences.enableFileSharing)
                .accessibilityIdentifier("signing.enableFileSharing")
            Toggle("ProMotion", isOn: $preferences.enableProMotion)
                .accessibilityIdentifier("signing.enableProMotion")
            Toggle("Game Mode", isOn: $preferences.enableGameMode)
                .accessibilityIdentifier("signing.enableGameMode")
            Toggle("iPad Full Screen", isOn: $preferences.requiresFullScreen)
                .accessibilityIdentifier("signing.requiresFullScreen")
            Toggle("Remove Supported Devices", isOn: $preferences.removeSupportedDevices)
                .accessibilityIdentifier("signing.removeSupportedDevices")
        } footer: {
            Text("File Sharing shows the app's Documents in the Files app. ProMotion allows 120 Hz on iPhone. Remove Supported Devices lifts a list of allowed models.")
        }
    }

    @ViewBuilder private var injection: some View {
        Section {
            ForEach(preferences.injectionFiles, id: \.self) { name in
                Label(name, systemImage: name.hasSuffix(".framework") ? "shippingbox" : "doc")
                    .accessibilityIdentifier("signing.injection.\(name)")
            }
            .onDelete { preferences.injectionFiles.remove(atOffsets: $0) }
            Button("Add Library...", systemImage: "plus.circle") { choosingLibrary = true }
                .accessibilityIdentifier("signing.addInjection")
        } header: {
            Text("Libraries")
        } footer: {
            Text(".dylib files and .framework folders are copied into the app's Frameworks and loaded at launch.")
        }
        Section {
            Picker("Load Path", selection: $preferences.injectionPath) {
                Text("@executable_path").tag(SigningOptions.InjectionPath.executablePath)
                Text("@rpath").tag(SigningOptions.InjectionPath.rpath)
            }
            .accessibilityIdentifier("signing.injectionPath")
            Toggle("Inject into Extensions", isOn: $preferences.injectIntoExtensions)
                .accessibilityIdentifier("signing.injectIntoExtensions")
            Toggle("Remove Injected Dylibs", isOn: $preferences.removeInjectedLibraries)
                .accessibilityIdentifier("signing.removeInjectedLibraries")
        } footer: {
            Text("Remove Injected Dylibs drops every .dylib the app loads from inside itself, except the Swift runtime: tweaks added before, and rarely a library the app needs.")
        }
        Section {
            Toggle("Redirect App Groups", isOn: $preferences.redirectAppGroups)
                .accessibilityIdentifier("signing.redirectAppGroups")
        } footer: {
            if model.appGroupRedirectLibrary == nil {
                Text("This build of Eider has no redirect library, so the option does nothing.")
            } else {
                Text("Only acts when the app uses app groups your profile cannot grant: their data stays in the app's own storage, so it launches instead of crashing. Nothing is shared with other apps.")
            }
        }
        .fileImporter(isPresented: $choosingLibrary, allowedContentTypes: Self.libraryTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                if let name = model.importInjection(from: url), !preferences.injectionFiles.contains(name) {
                    preferences.injectionFiles.append(name)
                }
            }
        }
    }

    @ViewBuilder private var advanced: some View {
        Section {
            Toggle("Remove URL Schemes", isOn: $preferences.removeURLSchemes)
                .accessibilityIdentifier("signing.removeURLSchemes")
            Toggle("Remove App Extensions", isOn: $preferences.removeExtensions)
                .accessibilityIdentifier("signing.removeExtensions")
            Toggle("Remove Watch App", isOn: $preferences.removeWatchApp)
                .accessibilityIdentifier("signing.removeWatchApp")
        } footer: {
            Text("An app without extensions signs with a profile for its own bundle id alone.")
        }
        Section {
            ForEach(preferences.removeFiles, id: \.self) { path in
                Text(path).font(.callout.monospaced())
            }
            .onDelete { preferences.removeFiles.remove(atOffsets: $0) }
            HStack {
                TextField("Frameworks/Ads.framework", text: $newPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("signing.removeFilePath")
                Button("Add") {
                    let path = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !path.isEmpty, !preferences.removeFiles.contains(path) { preferences.removeFiles.append(path) }
                    newPath = ""
                }
                .disabled(newPath.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("signing.addRemoveFile")
            }
        } header: {
            Text("Remove Files")
        } footer: {
            Text("Paths inside the app, deleted before signing.")
        }
        ReplacementSection(
            title: "Bundle ID Replacements", from: "Old bundle id", to: "New bundle id",
            identifier: "signing.bundleIDReplacement", map: $preferences.bundleIdentifierReplacements)
        ReplacementSection(
            title: "Name Replacements", from: "Old name", to: "New name",
            identifier: "signing.nameReplacement", map: $preferences.displayNameReplacements)
        entitlements
    }

    @ViewBuilder private var entitlements: some View {
        Section {
            if let file = preferences.customEntitlementsFile {
                LabeledContent("File", value: file)
                    .accessibilityIdentifier("signing.entitlementsFile")
                if let profile {
                    let missing = model.entitlementKeysNotGranted(file: file, by: profile)
                    if !missing.isEmpty {
                        Label("The profile cannot grant \(missing.joined(separator: ", ")): signing leaves them out.",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("signing.entitlementsWarning")
                    }
                }
                Button("Remove Entitlements File", role: .destructive) { preferences.customEntitlementsFile = nil }
                    .accessibilityIdentifier("signing.removeEntitlements")
            }
            Button(preferences.customEntitlementsFile == nil ? "Choose Entitlements File..." : "Replace...", systemImage: "doc.badge.plus") {
                choosingEntitlements = true
            }
            .accessibilityIdentifier("signing.chooseEntitlements")
        } header: {
            Text("Entitlements")
        } footer: {
            Text("Signed over the profile's own. Only what the profile grants is kept.")
        }
        .fileImporter(isPresented: $choosingEntitlements, allowedContentTypes: Self.entitlementTypes) { result in
            guard case .success(let url) = result, let name = model.importEntitlements(from: url) else { return }
            preferences.customEntitlementsFile = name
        }
    }

    // MARK: Helpers

    private static let libraryTypes: [UTType] = [UTType(filenameExtension: "dylib") ?? .data, .framework, .folder]
    private static let entitlementTypes: [UTType] = [
        UTType(filenameExtension: "entitlements") ?? .xml, .propertyList, .xml,
    ]

    private func text(_ keyPath: WritableKeyPath<SigningPreferences, String?>) -> Binding<String> {
        Binding(
            get: { preferences[keyPath: keyPath] ?? "" },
            set: {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                preferences[keyPath: keyPath] = trimmed.isEmpty ? nil : trimmed
            })
    }
}

/// Old -> new pairs, added two fields at a time.
private struct ReplacementSection: View {
    let title: String
    let from: String
    let to: String
    let identifier: String
    @Binding var map: [String: String]
    @State private var old = ""
    @State private var new = ""

    var body: some View {
        Section(title) {
            ForEach(map.keys.sorted(), id: \.self) { key in
                LabeledContent(key, value: map[key] ?? "")
            }
            .onDelete { offsets in
                let keys = map.keys.sorted()
                for index in offsets { map[keys[index]] = nil }
            }
            TextField(from, text: $old)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("\(identifier).from")
            HStack {
                TextField(to, text: $new)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("\(identifier).to")
                Button("Add") {
                    map[old.trimmingCharacters(in: .whitespaces)] = new.trimmingCharacters(in: .whitespaces)
                    old = ""
                    new = ""
                }
                .disabled(old.trimmingCharacters(in: .whitespaces).isEmpty || new.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("\(identifier).add")
            }
        }
    }
}

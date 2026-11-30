import AppKit
import EiderAppStore
import EiderKit
import SwiftUI

/// The App Store section: search Apple's store (no account needed), open an
/// app's page, and download it once ipatool is installed and signed in. The
/// state lives in `AppStoreModel`; this file only draws it.
struct AppStoreView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var store = model.appStore
        VStack(spacing: 0) {
            if let app = store.selected {
                AppStoreDetailView(model: model, app: app)
                    .id(app.id)
            } else {
                AccountCard(store: store)
                    .padding(.horizontal, Design.pagePadding).padding(.vertical, 14)
                Divider()
                results(store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Top-aligned: without it the account card floated to the middle of an empty page.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle(store.selected?.name ?? "App Store")
        .navigationSubtitle(store.selected == nil ? subtitle(store) : "")
        .searchable(text: $store.query, prompt: "Search the App Store")
        .toolbar {
            if store.selected != nil {
                ToolbarItem(placement: .navigation) {
                    Button { store.selected = nil } label: { Label("Back", systemImage: "chevron.left") }
                        .help("Back to the results")
                }
            }
        }
        .task { await store.refreshAccountIfNeeded() }
        .sheet(isPresented: Binding(get: { store.signIn != nil }, set: { if !$0 { Task { await store.cancelSignIn() } } })) {
            SignInSheet(store: store)
        }
        .confirmationDialog(
            "Add \(store.pendingLicense?.name ?? "this app") to your purchases?",
            isPresented: Binding(get: { store.pendingLicense != nil }, set: { if !$0 { store.pendingLicense = nil } }),
            titleVisibility: .visible
        ) {
            Button("Get") { store.confirmGet() }
            Button("Cancel", role: .cancel) { store.pendingLicense = nil }
        } message: {
            Text("Getting a free app adds it to this Apple Account's purchases, as the App Store's Get button does. It will then show in the account's purchase history.")
        }
    }

    private func subtitle(_ store: AppStoreModel) -> String {
        guard case .results(let apps) = store.search else { return "" }
        return apps.count == 1 ? "1 app" : "\(apps.count) apps"
    }

    @ViewBuilder private func results(_ store: AppStoreModel) -> some View {
        switch store.search {
        case .idle:
            ContentUnavailableView {
                Label("Search the App Store", systemImage: "magnifyingglass")
            } description: {
                Text("Find an iPhone or iPad app by name. Searching needs no account.")
            }
        case .searching:
            VStack(spacing: 10) {
                ProgressView()
                Text("Searching...").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Search Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { let text = store.query; store.query = ""; store.query = text }
            }
        case .results(let apps):
            if apps.isEmpty {
                ContentUnavailableView.search(text: store.query)
            } else {
                grid(apps, store: store)
            }
        }
    }

    private func grid(_ apps: [AppStoreApp], store: AppStoreModel) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(apps) { app in
                    Button { store.selected = app } label: { AppStoreCard(app: app, state: store.downloads[app.id]) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(app.name), \(app.sellerName ?? ""), \(Self.priceText(app))")
                }
            }
            .padding(.horizontal, Design.pagePadding).padding(.vertical, 22)
            .frame(maxWidth: Design.pageWidth + 200)
            .frame(maxWidth: .infinity)
        }
    }

    static func priceText(_ app: AppStoreApp) -> String {
        if app.isFree { return "Free" }
        return app.formattedPrice ?? app.price.map { $0.formatted(.currency(code: "USD")) } ?? "Paid"
    }
}

/// An app in the results grid: flat, one opaque card per app, as the Browse
/// page keeps its rows (no glass inside scrolling content).
private struct AppStoreCard: View {
    let app: AppStoreApp
    let state: AppStoreDownloadState?

    var body: some View {
        HStack(spacing: 12) {
            CatalogIcon(url: app.artworkURL, sourceURL: nil, name: app.name, side: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(app.sellerName ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text(AppStoreView.priceText(app)).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 4)
            if case .finished = state { Pill(text: "Downloaded", systemImage: "checkmark") }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// What the account needs before Get works: ipatool missing, signed out, or
/// the signed-in account. One slim card above the results, so searching is
/// never hidden behind it.
struct AccountCard: View {
    let store: AppStoreModel
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var content: some View {
        switch store.account {
        case .unknown:
            ProgressView().controlSize(.small)
            Text("Checking your account...").foregroundStyle(.secondary)
            Spacer()
        case .ipatoolMissing:
            icon("wrench.and.screwdriver")
            VStack(alignment: .leading, spacing: 6) {
                Text("ipatool is needed to download").font(.headline)
                Text("Eider uses ipatool, installed by you, to sign in and download. Searching works without it.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(IPATool.installHint)
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Button(copied ? "Copied" : "Copy") { copyHint() }
                        .rowActionStyle()
                        .accessibilityLabel("Copy the install command")
                }
            }
            Spacer(minLength: 8)
            Button("Check Again") { Task { await store.refreshAccount() } }
                .secondaryActionStyle()
        case .signedOut:
            icon("person.crop.circle")
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign in to download").font(.headline)
                Text("Use your Apple Account. Searching works without signing in.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Sign In") { store.beginSignIn() }
                .primaryActionStyle()
        case .signedIn(let account):
            icon("person.crop.circle.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name.isEmpty ? account.email : account.name).font(.headline)
                if !account.name.isEmpty {
                    Text(account.email).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Sign Out") { Task { await store.signOut() } }
                .secondaryActionStyle()
        case .failed(let message):
            icon("exclamationmark.triangle")
            VStack(alignment: .leading, spacing: 2) {
                Text("Could not read the account").font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Try Again") { Task { await store.refreshAccount() } }
                .secondaryActionStyle()
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title).foregroundStyle(.secondary).frame(width: 34)
            .accessibilityHidden(true)
    }

    private func copyHint() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(IPATool.installHint, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// The Apple Account sign-in. The password lives in this view's own state for
/// as long as the sheet is open: it goes to `AppStoreModel.signIn` as an
/// argument and is cleared the moment the answer comes back, and nothing
/// saves, logs or prints it.
struct SignInSheet: View {
    let store: AppStoreModel
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var focus: Field?

    private enum Field { case email, password, code }

    private var state: AppStoreSignInState { store.signIn ?? AppStoreSignInState() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(state.step == .credentials ? "Sign In to the App Store" : "Enter the Code")
                .font(.title3.bold())
            switch state.step {
            case .credentials: credentials
            case .needsCode: codeStep
            }
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Signing in. The first sign-in can take a few minutes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if state.step == .credentials {
                Text("The first sign-in can take a few minutes. Your password goes to ipatool and is not saved by Eider.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { clear(); Task { await store.cancelSignIn() } }
                    .keyboardShortcut(.cancelAction)
                Button(state.step == .credentials ? "Sign In" : "Verify") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .primaryActionStyle()
                    .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { focus = state.step == .credentials ? .email : .code }
        .onChange(of: state.step) { _, step in focus = step == .credentials ? .email : .code }
        .onDisappear { clear() }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Apple Account", text: $email, prompt: Text("name@example.com"))
                .textContentType(.username)
                .focused($focus, equals: .email)
                .onSubmit { focus = .password }
                .accessibilityIdentifier("appStore.signIn.email")
            SecureField("Password", text: $password)
                .focused($focus, equals: .password)
                .onSubmit { submit() }
                .accessibilityIdentifier("appStore.signIn.password")
        }
        .textFieldStyle(.roundedBorder)
        .disabled(state.isWorking)
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Apple sent a six-digit code to your trusted devices.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Code", text: $code, prompt: Text("123456"))
                .textFieldStyle(.roundedBorder)
                .font(.system(.title3, design: .monospaced))
                .focused($focus, equals: .code)
                .onSubmit { submit() }
                .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)) }
                .disabled(state.isWorking)
                .accessibilityIdentifier("appStore.signIn.code")
        }
    }

    private var canSubmit: Bool {
        guard !state.isWorking else { return false }
        switch state.step {
        case .credentials: return !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
        case .needsCode: return code.count == 6
        }
    }

    private func submit() {
        guard canSubmit else { return }
        switch state.step {
        case .credentials:
            let (typedEmail, typedPassword) = (email, password)
            // Gone from this view before the network answers, whatever the outcome.
            password = ""
            Task { await store.signIn(email: typedEmail, password: typedPassword) }
        case .needsCode:
            let typed = code
            Task { await store.submit(code: typed) }
        }
    }

    private func clear() {
        password = ""
        code = ""
    }
}

import AppKit
import EiderKit
import SwiftUI

/// The App Store section: search Apple's listings (no account needed), open an
/// app's page, and get a free app's decrypted IPA from a Telegram bot through
/// the person's own Telegram account. The state lives in `AppStoreModel`; this
/// file only draws it.
struct AppStoreView: View {
    @Bindable var model: AppModel

    var body: some View {
        @Bindable var store = model.appStore
        VStack(spacing: 0) {
            if let listing = store.selected {
                AppStoreDetailView(model: model, listing: listing)
                    .id(listing.id)
            } else {
                TelegramCard(store: store)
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
            TelegramSignInSheet(store: store)
        }
    }

    private func subtitle(_ store: AppStoreModel) -> String {
        guard case .results(let listings) = store.search else { return "" }
        return listings.count == 1 ? "1 app" : "\(listings.count) apps"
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
                Button("Try Again") { store.retrySearch() }
            }
        case .results(let listings):
            if listings.isEmpty {
                ContentUnavailableView.search(text: store.query)
            } else {
                grid(listings, store: store)
            }
        }
    }

    private func grid(_ listings: [StoreListing], store: AppStoreModel) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(listings) { listing in
                    Button { store.selected = listing } label: {
                        AppStoreCard(listing: listing, state: store.requests[listing.id], status: model.storeStatus(of: listing))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(listing.name), \(listing.sellerName ?? ""), \(Self.priceText(listing))")
                }
            }
            .padding(.horizontal, Design.pagePadding).padding(.vertical, 22)
            .frame(maxWidth: Design.pageWidth + 200)
            .frame(maxWidth: .infinity)
        }
    }

    static func priceText(_ listing: StoreListing) -> String {
        if listing.isFree { return "Free" }
        return listing.formattedPrice ?? listing.price.map { $0.formatted(.currency(code: "USD")) } ?? "Paid"
    }
}

/// An app in the results grid: flat, one opaque card per app, as the Browse
/// page keeps its rows (no glass inside scrolling content).
private struct AppStoreCard: View {
    let listing: StoreListing
    let state: StoreRequestState?
    let status: StoreListingStatus

    var body: some View {
        HStack(spacing: 12) {
            CatalogIcon(url: listing.artworkURL, sourceURL: nil, name: listing.name, side: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(listing.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(listing.sellerName ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text(AppStoreView.priceText(listing)).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            Spacer(minLength: 4)
            switch (status, state) {
            case (.installing, _), (_, .queued), (_, .sending), (_, .waiting), (_, .downloading):
                ProgressView().controlSize(.small)
            case (.updateAvailable, _): UpdateBadge()
            case (.installed, _): Pill(text: "Installed", systemImage: "checkmark")
            case (_, .finished): Pill(text: "Fetched", systemImage: "arrow.down")
            case (.installFailed, _), (.notInstalled, .failed), (.notInstalled, nil): EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// What Get needs from Telegram: the tool, then a sign-in. One slim card above
/// the results, so searching is never hidden behind it.
struct TelegramCard: View {
    let store: AppStoreModel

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
            Text("Checking Telegram...").foregroundStyle(.secondary)
            Spacer()
        case .toolMissing:
            icon("wrench.and.screwdriver")
            words("tdl is needed to get apps",
                  "Eider talks to Telegram through tdl, an open-source command-line client. Searching works without it.")
            Spacer(minLength: 8)
            Button("Check Again") { Task { await store.refreshAccount() } }
                .secondaryActionStyle()
            Button("Install tdl") { Task { await store.installTool() } }
                .primaryActionStyle()
                .help("Downloads tdl \(TelegramTool.version) from its GitHub releases into Eider's own folder")
        case .installingTool:
            ProgressView().controlSize(.small)
            Text("Downloading tdl \(TelegramTool.version)...").foregroundStyle(.secondary)
            Spacer()
        case .signedOut:
            icon("paperplane")
            words("Sign in to Telegram to get apps",
                  "Apps come from @\(DecryptBot.username), asked from your own Telegram account. Searching works without signing in.")
            Spacer(minLength: 8)
            Button("Sign In") { store.beginSignIn() }
                .primaryActionStyle()
        case .signedIn:
            icon("paperplane.fill")
            words("Telegram is signed in", "Get asks @\(DecryptBot.username) for a free app's decrypted copy.")
            Spacer(minLength: 8)
            Button("Sign Out") { Task { await store.signOut() } }
                .secondaryActionStyle()
                .help("Forgets the sign-in on this Mac. End the session itself in Telegram, under Devices.")
        case .failed(let message):
            icon("exclamationmark.triangle")
            words("Could not reach Telegram", message)
            Spacer(minLength: 8)
            Button("Try Again") { Task { await store.refreshAccount() } }
                .secondaryActionStyle()
        }
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            // No fixedSize here: with it this row's layout never settled, and
            // the page (sidebar included) stayed undrawn. Measured 2026-12-01
            // in the snapshot run, by swapping this one modifier in and out.
            Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title).foregroundStyle(.secondary).frame(width: 34)
            .accessibilityHidden(true)
    }
}

/// The Telegram sign-in: phone number, then the login code, then the two-step
/// password if the account has one. What is typed lives in this view's own
/// state while the sheet is open and goes to `AppStoreModel` as an argument;
/// nothing saves, logs or prints it. tdl keeps the resulting sign-in.
struct TelegramSignInSheet: View {
    let store: AppStoreModel
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""
    @FocusState private var focus: TelegramSignInState.Step?

    private var state: TelegramSignInState { store.signIn ?? TelegramSignInState() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.bold())
            switch state.step {
            case .phone: phoneStep
            case .code: codeStep
            case .password: passwordStep
            }
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Talking to Telegram...").font(.callout).foregroundStyle(.secondary)
                }
            } else if state.step == .phone {
                Text("You sign in once. tdl keeps the sign-in on this Mac; Eider saves neither your number nor the code.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { clear(); Task { await store.cancelSignIn() } }
                    .keyboardShortcut(.cancelAction)
                Button(state.step == .phone ? "Send Code" : "Continue") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .primaryActionStyle()
                    .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { focus = state.step }
        .onChange(of: state.step) { _, step in focus = step }
        .onDisappear { clear() }
    }

    private var title: String {
        switch state.step {
        case .phone: return "Sign In to Telegram"
        case .code: return "Enter the Login Code"
        case .password: return "Enter Your Password"
        }
    }

    private var phoneStep: some View {
        TextField("Phone number", text: $phone, prompt: Text("+91 98765 43210"))
            .textFieldStyle(.roundedBorder)
            .textContentType(.telephoneNumber)
            .focused($focus, equals: .phone)
            .onSubmit { submit() }
            .disabled(state.isWorking)
            .accessibilityIdentifier("appStore.telegram.phone")
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Telegram sent a login code to your Telegram app, or by SMS.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Code", text: $code, prompt: Text("12345"))
                .textFieldStyle(.roundedBorder)
                .font(.system(.title3, design: .monospaced))
                .focused($focus, equals: .code)
                .onSubmit { submit() }
                .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(8)) }
                .disabled(state.isWorking)
                .accessibilityIdentifier("appStore.telegram.code")
        }
    }

    private var passwordStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("This account has two-step verification. Enter its password.")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .password)
                .onSubmit { submit() }
                .disabled(state.isWorking)
                .accessibilityIdentifier("appStore.telegram.password")
        }
    }

    private var canSubmit: Bool {
        guard !state.isWorking else { return false }
        switch state.step {
        case .phone: return phone.filter(\.isNumber).count >= 6
        case .code: return code.count >= 4
        case .password: return !password.isEmpty
        }
    }

    private func submit() {
        guard canSubmit else { return }
        switch state.step {
        case .phone:
            let typed = phone
            Task { await store.submit(phone: typed) }
        case .code:
            let typed = code
            code = ""
            Task { await store.submit(code: typed) }
        case .password:
            let typed = password
            // Gone from this view before Telegram answers, whatever the outcome.
            password = ""
            Task { await store.submit(password: typed) }
        }
    }

    private func clear() {
        code = ""
        password = ""
    }
}

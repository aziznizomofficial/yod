import SwiftUI
import YodCore

struct AccountView: View {
    var isSheet: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var usesServer = false
    @State private var server = ""
    @State private var isSigningIn = false
    @State private var problem: String?
    @State private var confirmsSignOut = false
    @FocusState private var focus: Field?
    private enum Field { case name, password, server }

    var body: some View {
        Form { if app.sync.account == nil { signIn } else { signedIn } }
            .navigationTitle(app.sync.account == nil ? "Sign in" : "Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if isSheet { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } } }
            .environment(\.openURL, OpenURLAction { Browser.open($0); return .handled })
    }

    // MARK: Signing in

    @ViewBuilder private var signIn: some View {
        Section {
            TextField(usesServer ? "User name" : "AnkiWeb email", text: $name)
                .textContentType(.username).keyboardType(.emailAddress).focused($focus, equals: .name).submitLabel(.next).onSubmit { focus = .password }
            SecureField("Password", text: $password)
                .textContentType(.password).focused($focus, equals: .password).submitLabel(.go).onSubmit { submit() }
            if usesServer {
                TextField("https://sync.example.com", text: $server).keyboardType(.URL).textContentType(.URL).focused($focus, equals: .server)
            }
        } footer: {
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        Section {
            Button { submit() } label: {
                HStack { Spacer(); if isSigningIn { ProgressView() } else { Text("Sign in").font(.headline) }; Spacer() }
            }
            .disabled(name.isEmpty || password.isEmpty || isSigningIn || (usesServer && address == nil))
        } footer: { Text("The password is used once to sign in and is not kept. Yod stores only the key AnkiWeb gives back, in the iPhone's keychain.") }
        Section {
            Toggle("Use my own sync server", isOn: $usesServer.animation())
            Link("Create a free AnkiWeb account", destination: URL(string: "https://ankiweb.net/account/signup")!)
        }
    }

    private var address: String? {
        var text = server.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        if !text.hasSuffix("/") { text += "/" }
        return URL(string: text)?.host() == nil ? nil : text
    }

    private func submit() {
        guard !name.isEmpty, !password.isEmpty, !isSigningIn else { return }
        focus = nil
        problem = nil
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await app.sync.signIn(username: name.trimmingCharacters(in: .whitespaces), password: password, server: usesServer ? address : nil)
                password = ""
                if isSheet { dismiss() }
            } catch { problem = error.localizedDescription }
        }
    }

    // MARK: Signed in

    @ViewBuilder private var signedIn: some View {
        @Bindable var settings = app.settings
        Section {
            LabeledContent("Account", value: app.sync.account?.username ?? "")
            if let server = app.sync.account?.customServer { LabeledContent("Server", value: server) }
            LabeledContent("Last sync", value: app.sync.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
            if app.sync.state != .idle || app.sync.mediaStatus != nil { SyncRow() }
        }
        Section {
            if case .conflict = app.sync.state {
                Button("Keep this phone's copy") { Task { await app.sync.resolve(upload: true) } }
                Button("Keep AnkiWeb's copy") { Task { await app.sync.resolve(upload: false) } }
            } else {
                Button("Sync now") { Task { await app.sync.sync(media: settings.syncMedia) } }.disabled(app.sync.isBusy)
            }
        }
        Section {
            Toggle("Sync by itself", isOn: $settings.autoSync)
            Toggle("Sync pictures and sound", isOn: $settings.syncMedia)
        } footer: { Text("When you open Yod, after studying, and when you leave.") }
        Section { Button("Sign out", role: .destructive) { confirmsSignOut = true } }
            .confirmationDialog("Sign out? Your cards stay on this phone.", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { app.sync.signOut() }
            }
    }
}

extension View {
    /// Shown when both sides changed in ways Anki cannot merge. Nothing is replaced without an answer.
    func conflictDialog(_ sync: SyncModel) -> some View { modifier(ConflictDialog(sync: sync)) }
}

private struct ConflictDialog: ViewModifier {
    var sync: SyncModel
    @Environment(AppModel.self) private var app
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .onChange(of: sync.state) { _, state in if case .conflict = state { isShown = true } else { isShown = false } }
            .alert("Which copy do you want to keep?", isPresented: $isShown) {
                Button("This phone (\(app.decks.reduce(0) { $0 + $1.cards }.formatted()) cards)") { Task { await sync.resolve(upload: true) } }
                Button("AnkiWeb") { Task { await sync.resolve(upload: false) } }
                Button("Decide later", role: .cancel) {}
            } message: {
                Text("This phone and AnkiWeb have changed in ways that cannot be joined, for example after a restore or a changed note type. The other copy will be replaced. If you keep AnkiWeb's, a backup of this phone is made first.")
            }
    }
}

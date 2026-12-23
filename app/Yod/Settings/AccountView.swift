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
            .unavailable(name.isEmpty || password.isEmpty || isSigningIn || (usesServer && address == nil))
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
                try await app.sync.signIn(username: name.trimmingCharacters(in: .whitespaces), password: password, server: usesServer ? address : nil, media: app.settings.syncMedia)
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
            if case .question(let question) = app.sync.state {
                ForEach(question.answers(cards: app.cards), id: \.title) { answer in
                    Button(answer.title) { Task { await app.sync.answer(upload: answer.upload) } }
                }
            } else {
                Button("Sync now") { Task { await app.sync.sync(media: settings.syncMedia) } }.unavailable(app.sync.isBusy)
            }
        }
        Section {
            Toggle("Sync by itself", isOn: $settings.autoSync)
            Toggle("Sync pictures and sound", isOn: $settings.syncMedia)
        } footer: { Text("When you open Yod, after studying, and when you leave.") }
        Section { Button("Sign out", role: .destructive) { confirmsSignOut = true } }
            .confirmationDialog("Sign out? Your cards stay on this phone.", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await app.sync.signOut() } }
            }
    }
}

extension SyncModel.Question {
    var title: String {
        switch reason {
        case .phoneHasNoCards: "Get your cards from AnkiWeb?"
        case .serverHasNoCards: "Send this phone's cards to AnkiWeb?"
        case .bothChanged: "Which copy do you want to keep?"
        }
    }
    var message: String {
        switch reason {
        case .phoneHasNoCards: "There are no cards on this phone yet. The decks and settings you made here will be replaced by those from AnkiWeb. A backup is made first."
        case .serverHasNoCards: "This AnkiWeb account has no cards. Whatever else is in it will be replaced by the collection on this phone."
        case .bothChanged: "This phone and AnkiWeb have changed in ways that cannot be joined, for example after a restore or a changed note type. The other copy will be replaced. If you keep AnkiWeb's, a backup of this phone is made first."
        }
    }
    /// Only the answers that make sense.
    func answers(cards: Int) -> [(title: String, upload: Bool)] {
        let count = "\(cards.formatted()) \(cards == 1 ? "card" : "cards")"
        return switch reason {
        case .phoneHasNoCards: [("Get them", false)]
        case .serverHasNoCards: [("Send \(count)", true)]
        case .bothChanged: [("Keep this phone's \(count)", true), ("Keep AnkiWeb's copy", false)]
        }
    }
}

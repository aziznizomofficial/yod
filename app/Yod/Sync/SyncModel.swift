import Foundation
import Observation
import YodCore

/// AnkiWeb sync. Works with ankiweb.net or any self-hosted Anki sync server.
@Observable
final class SyncModel {
    enum State: Equatable {
        case idle
        case syncing(String)
        /// Both sides changed in ways Anki cannot merge: one copy has to win.
        case conflict(mediaUSN: Int32)
        case failed(String)
    }

    private(set) var account: SyncAccount?
    private(set) var state = State.idle
    private(set) var mediaStatus: String?
    private(set) var lastSync: Date?

    private let engine: Engine
    private let backups: Backups
    private var current: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var isQuiet = false
    /// Called after a sync that may have changed the collection.
    var onChange: () async -> Void = {}

    init(engine: Engine, backups: Backups) {
        self.engine = engine
        self.backups = backups
        account = Keychain.load()
        lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    }

    var isBusy: Bool { if case .syncing = state { true } else { false } }

    // MARK: Account

    func signIn(username: String, password: String, server: String?) async throws {
        var request = Anki_Sync_SyncLoginRequest()
        request.username = username
        request.password = password
        if let server { request.endpoint = server }
        let auth = try await engine.performNow { [request] in try $0.syncLogin(request) }
        store(SyncAccount(username: username, key: auth.hkey, endpoint: server, customServer: server))
        state = .idle
        await sync()
    }

    func signOut() {
        pending?.cancel()
        store(nil)
        state = .idle
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: "lastSync")
    }

    private func store(_ account: SyncAccount?) {
        self.account = account
        Keychain.save(account)
    }

    // MARK: Syncing

    /// Sync now. A quiet sync was not asked for, so problems with the network stay silent.
    func sync(quiet: Bool = false, media: Bool = true) async {
        pending?.cancel()
        if let current { return await current.value }
        guard account != nil else { return }
        if case .conflict = state, quiet { return }
        isQuiet = quiet
        let task = Task { await run(media: media) }
        current = task
        await task.value
        current = nil
    }

    /// Sync shortly after the last of several edits.
    func syncSoon(after delay: Duration = .seconds(20), media: Bool = true) {
        guard account != nil else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled {
                pending = nil
                await sync(quiet: true, media: media)
            }
        }
    }

    /// Studying needs the collection. A sync nobody asked for gives way; it runs again after the session.
    func yieldToStudy() async {
        pending?.cancel()
        guard let current, isQuiet else { return }
        try? await engine.performNow { try $0.abortSync() }
        await current.value
    }

    func cancel() async {
        try? await engine.performNow { try $0.abortSync() }
        try? await engine.performNow { try $0.abortMediaSync() }
    }

    private var auth: Anki_Sync_SyncAuth? {
        account.map {
            var auth = Anki_Sync_SyncAuth()
            auth.hkey = $0.key
            if let endpoint = $0.endpoint { auth.endpoint = endpoint }
            return auth
        }
    }

    private func run(media: Bool) async {
        guard let auth else { return }
        state = .syncing("Checking for changes…")
        var request = Anki_Sync_SyncCollectionRequest()
        request.auth = auth
        request.syncMedia = media
        do {
            let response = try await withProgress { [engine, request] in
                try await engine.perform { try $0.syncCollection(request) }
            }
            if response.hasNewEndpoint, !response.newEndpoint.isEmpty, var account {
                account.endpoint = response.newEndpoint
                store(account)
            }
            switch response.required {
            case .noChanges, .normalSync, .UNRECOGNIZED:
                finish()
                await onChange()
                await followMedia()
            case .fullDownload:
                try await replaceOneSide(upload: false, mediaUSN: response.serverMediaUsn)
            case .fullUpload:
                try await replaceOneSide(upload: true, mediaUSN: response.serverMediaUsn)
            case .fullSync:
                state = .conflict(mediaUSN: response.serverMediaUsn)
            }
        } catch {
            fail(error)
        }
    }

    /// The person picked a side after a conflict.
    func resolve(upload: Bool) async {
        guard case .conflict(let usn) = state, current == nil else { return }
        isQuiet = false
        let task = Task {
            do { try await replaceOneSide(upload: upload, mediaUSN: usn) } catch { fail(error) }
        }
        current = task
        await task.value
        current = nil
    }

    private func replaceOneSide(upload: Bool, mediaUSN: Int32) async throws {
        guard let auth else { return }
        state = .syncing(upload ? "Uploading your collection…" : "Downloading your collection…")
        if !upload { _ = try? await backups.create(force: true) }
        var request = Anki_Sync_FullUploadOrDownloadRequest()
        request.auth = auth
        request.upload = upload
        request.serverUsn = mediaUSN
        try await withProgress { [engine, request] in
            try await engine.perform { try $0.fullUploadOrDownload(request) }
        }
        finish()
        await onChange()
        await followMedia()
    }

    private func finish() {
        state = .idle
        lastSync = .now
        UserDefaults.standard.set(lastSync, forKey: "lastSync")
    }

    private func fail(_ error: Error) {
        let error = error as? EngineError
        if error?.isInterrupted == true || (isQuiet && error?.isOffline == true) {
            state = .idle
        } else if error?.isSignInProblem == true {
            state = .failed("AnkiWeb no longer accepts this sign-in. Please sign in again.")
        } else {
            state = .failed(error?.localizedDescription ?? "The sync did not finish.")
        }
    }

    // MARK: Progress

    private func withProgress<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let progress = try? await engine.performNow { try $0.latestProgress() }
                if !Task.isCancelled, case .syncing = state, let text = progress.flatMap(Self.describe) {
                    state = .syncing(text)
                }
            }
        }
        defer { ticker.cancel() }
        return try await work()
    }

    private static func describe(_ progress: Anki_Collection_Progress) -> String? {
        switch progress.value {
        case .fullSync(let full) where full.total > 0:
            let done = Int64(full.transferred), total = Int64(full.total)
            return "\(done.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))"
        case .normalSync(let normal) where !normal.stage.isEmpty:
            return normal.stage.strippingIsolates
        default:
            return nil
        }
    }

    /// Media files keep arriving in the background after the collection itself is done.
    private func followMedia() async {
        while let status = try? await engine.performNow({ try $0.mediaSyncStatus() }), status.active {
            mediaStatus = [status.progress.checked, status.progress.added, status.progress.removed]
                .filter { !$0.isEmpty }.map(\.strippingIsolates).joined(separator: "  ")
            try? await Task.sleep(for: .milliseconds(400))
        }
        mediaStatus = nil
    }
}

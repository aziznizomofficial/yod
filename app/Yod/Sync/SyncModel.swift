import Foundation
import Observation
import YodCore

/// AnkiWeb sync. Works with ankiweb.net or any self-hosted Anki sync server.
@Observable
final class SyncModel {
    enum State: Equatable {
        case idle
        case syncing(String)
        /// One copy has to take the place of the other. That needs an answer.
        case question(Question)
        case failed(String)
    }

    struct Question: Equatable {
        enum Reason { case bothChanged, phoneHasNoCards, serverHasNoCards }
        var reason: Reason
        /// Where media sync goes on afterwards. Nil when media stays out of it.
        var mediaUSN: Int32?
    }

    private(set) var account: SyncAccount?
    private(set) var state = State.idle
    private(set) var mediaStatus: String?
    private(set) var lastSync: Date?

    private let engine: Engine
    private let files: CollectionFiles
    private let backups: Backups
    private var current: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var media: Task<Void, Never>?
    private var isQuiet = false
    private var hasMedia = false
    /// Called after a sync that may have changed the collection.
    @ObservationIgnored var onChange: () async -> Void = {}
    @ObservationIgnored var onQuestion: (Question) -> Void = { _ in }
    @ObservationIgnored var isStudying: () -> Bool = { false }

    init(engine: Engine, files: CollectionFiles, backups: Backups) {
        self.engine = engine
        self.files = files
        self.backups = backups
        account = Keychain.load()
        lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
    }

    var isBusy: Bool { if case .syncing = state { true } else { false } }

    // MARK: Account

    func signIn(username: String, password: String, server: String?, media: Bool) async throws {
        var request = Anki_Sync_SyncLoginRequest()
        request.username = username
        request.password = password
        if let server { request.endpoint = server }
        let auth = try await engine.performNow { [request] in try $0.syncLogin(request) }
        store(SyncAccount(username: username, key: auth.hkey, endpoint: server, customServer: server))
        state = .idle
        Task { await sync(media: media) }
    }

    func signOut() async {
        pending?.cancel()
        await cancel()
        await current?.value
        await media?.value
        store(nil)
        state = .idle
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: "lastSync")
        // Another account has none of the files that this list says are in sync.
        try? await engine.perform { [files] _ in files.forgetSyncedMedia() }
    }

    private func store(_ account: SyncAccount?) {
        self.account = account
        Keychain.save(account)
    }

    // MARK: Syncing

    /// Sync now. A quiet sync was not asked for: problems with the network stay silent, and it keeps out of a study
    /// session, because a merge takes away Undo.
    func sync(quiet: Bool = false, media: Bool = true, duringSession: Bool = false) async {
        if quiet, !duringSession, isStudying() { return }
        pending?.cancel()
        if let current {
            if !quiet { isQuiet = false }
            await current.value
            if quiet || hasMedia || !media { return }
        }
        guard account != nil else { return }
        if case .question = state, quiet { return }
        isQuiet = quiet
        hasMedia = media
        let task = Task { await run(media: media) }
        current = task
        await task.value
        if current == task { current = nil } // a later one may have begun in the meantime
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
            let mediaUSN = media ? response.serverMediaUsn : nil
            switch response.required {
            case .noChanges, .normalSync, .UNRECOGNIZED:
                finish()
                await onChange()
                followMedia()
            case .fullDownload:
                // A phone that is still as new has nothing to lose.
                if try await engine.perform({ try $0.isUntouched() }) {
                    try await replaceOneSide(upload: false, mediaUSN: mediaUSN)
                } else {
                    ask(.init(reason: .phoneHasNoCards, mediaUSN: mediaUSN))
                }
            case .fullUpload:
                ask(.init(reason: .serverHasNoCards, mediaUSN: mediaUSN))
            case .fullSync:
                ask(.init(reason: .bothChanged, mediaUSN: mediaUSN))
            }
        } catch {
            fail(error, quietly: isQuiet)
        }
    }

    private func ask(_ question: Question) {
        state = .question(question)
        onQuestion(question)
    }

    /// The person picked the copy that stays.
    func answer(upload: Bool) async {
        guard case .question(let question) = state, current == nil else { return }
        isQuiet = false
        let task = Task {
            do {
                if !upload { try await backups.create(force: true) }
                try await replaceOneSide(upload: upload, mediaUSN: question.mediaUSN)
            } catch { fail(error, quietly: false) }
        }
        current = task
        await task.value
        if current == task { current = nil } // a later one may have begun in the meantime
    }

    private func replaceOneSide(upload: Bool, mediaUSN: Int32?) async throws {
        guard let auth else { return }
        state = .syncing(upload ? "Uploading your collection…" : "Downloading your collection…")
        var request = Anki_Sync_FullUploadOrDownloadRequest()
        request.auth = auth
        request.upload = upload
        if let mediaUSN { request.serverUsn = mediaUSN }
        try await withProgress { [engine, request] in
            try await engine.perform { try $0.fullUploadOrDownload(request) }
        }
        finish()
        await onChange()
        followMedia()
    }

    private func finish() {
        state = .idle
        lastSync = .now
        UserDefaults.standard.set(lastSync, forKey: "lastSync")
    }

    private func fail(_ error: Error, quietly: Bool) {
        let problem = error as? EngineError
        if problem?.isInterrupted == true || (quietly && problem?.isOffline == true) {
            state = .idle
        } else if problem?.isSignInProblem == true {
            state = .failed("AnkiWeb no longer accepts this sign-in. Please sign in again.")
        } else {
            state = .failed(error.localizedDescription)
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

    /// Pictures and sounds keep arriving in the background. Studying, or syncing again, does not wait for them.
    private func followMedia() {
        guard hasMedia, media == nil, let auth else { return }
        let quietly = isQuiet
        media = Task {
            do {
                while case let status = try await engine.performNow({ try $0.mediaSyncStatus(startingAgainWith: auth) }), status.active {
                    mediaStatus = [status.progress.checked, status.progress.added, status.progress.removed]
                        .filter { !$0.isEmpty }.map(\.strippingIsolates).joined(separator: "  ")
                    try await Task.sleep(for: .milliseconds(400))
                }
            } catch {
                if state == .idle { fail(error, quietly: quietly) } // the engine reports it only once
            }
            mediaStatus = nil
            media = nil
        }
    }
}

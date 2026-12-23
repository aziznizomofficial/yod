import Foundation
import SwiftProtobuf
import YodEngine

/// An error reported by Anki's engine. `message` is already written for people to read.
public struct EngineError: LocalizedError, Sendable {
    public typealias Kind = Anki_Backend_BackendError.Kind
    public let kind: Kind
    public let message: String

    public var errorDescription: String? {
        message.isEmpty ? "Something went wrong (\(kind))." : message.strippingIsolates
    }
    public var isInterrupted: Bool { kind == .interrupted }
    public var isSignInProblem: Bool { kind == .syncAuthError }
    public var isOffline: Bool { kind == .networkError }
    public var isCollectionClosed: Bool { kind == .invalidInput && message.hasPrefix("CollectionNotOpen") }

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

/// Anki's own Rust engine: collection, scheduler, search, rendering, import and sync.
///
/// Calls block, so views go through `perform`, which runs them off the main thread and in order.
/// The engine locks the collection itself, so progress and abort calls may come from any thread.
public final class Engine: @unchecked Sendable {
    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "yod.collection", qos: .userInitiated)

    /// The language is that of Anki's messages, undo steps and new note types. Yod speaks English, whatever the phone is set to.
    public init(languages: [String] = ["en"]) throws {
        var config = Anki_Backend_BackendInit()
        config.preferredLangs = languages
        let bytes = try config.serializedBytes() as [UInt8]
        guard let handle = bytes.withUnsafeBufferPointer({ yod_backend_open($0.baseAddress, $0.count) }) else {
            throw EngineError(kind: .osError, message: "The Anki engine could not start.")
        }
        self.handle = handle
    }

    deinit { yod_backend_close(handle) }

    func call<Input: Message, Output: Message>(_ service: UInt32, _ method: UInt32, _ input: Input) throws -> Output {
        try run(service, method, input.serializedBytes() as [UInt8]) { try Output(serializedBytes: $0) }
    }

    private func run<T>(_ service: UInt32, _ method: UInt32, _ bytes: [UInt8], read: (Data) throws -> T) throws -> T {
        let buffer = bytes.withUnsafeBufferPointer {
            yod_backend_run(handle, service, method, $0.baseAddress, $0.count)
        }
        defer { yod_buffer_free(buffer) }
        // The buffer outlives the parse, so there is no need to copy it.
        let raw = buffer.len == 0 ? Data() : Data(bytesNoCopy: buffer.data, count: buffer.len, deallocator: .none)
        guard buffer.status == 0 else {
            let error = try Anki_Backend_BackendError(serializedBytes: raw)
            throw EngineError(kind: error.kind, message: error.message)
        }
        return try read(raw)
    }

    /// A call from one of Anki's own web pages, which speak protobuf themselves. Only the listed methods answer.
    public func callPageMethod(_ name: String, _ body: Data) throws -> Data {
        guard let target = Self.pageMethods[name] else {
            throw EngineError(kind: .invalidInput, message: "This page may not call \(name).")
        }
        return try run(target.service, target.method, [UInt8](body)) { Data([UInt8]($0)) }
    }

    /// Run engine work off the main thread, one job after another.
    public func perform<T: Sendable>(_ work: @escaping @Sendable (Engine) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work(self) }) }
        }
    }

    /// Run work that must not wait behind the queue: progress polling, aborting, media sync status.
    public func performNow<T: Sendable>(_ work: @escaping @Sendable (Engine) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work(self) }) }
        }
    }
}

// MARK: - Where a collection lives

public struct CollectionFiles: Sendable, Equatable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    public var collection: URL { folder.appending(path: "collection.anki2") }
    public var media: URL { folder.appending(path: "collection.media", directoryHint: .isDirectory) }
    public var mediaDB: URL { folder.appending(path: "collection.media.db2") }

    /// Forget which files are already in sync. The next media sync finds out by comparing them.
    public func forgetSyncedMedia() {
        for ending in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: folder.appending(path: mediaDB.lastPathComponent + ending))
        }
    }
}

extension Engine {
    public func open(_ files: CollectionFiles) throws {
        try FileManager.default.createDirectory(at: files.media, withIntermediateDirectories: true)
        var request = Anki_Collection_OpenCollectionRequest()
        request.collectionPath = files.collection.path(percentEncoded: false)
        request.mediaFolderPath = files.media.path(percentEncoded: false)
        request.mediaDbPath = files.mediaDB.path(percentEncoded: false)
        try openCollection(request)
    }

    public func close() throws {
        try closeCollection(Anki_Collection_CloseCollectionRequest())
    }

    /// Nobody has put anything in yet: no notes, and no decks, presets or note types apart from Anki's own.
    public func isUntouched() throws -> Bool {
        guard try searchNotes("").isEmpty else { return false }
        return try getDeckNames(.init()).entries.count <= 1 && getNotetypeNames().entries.count <= 6
            && getDeckConfigsForUpdate(.init(1)).allConfig.count == 1
    }
}

// MARK: - Small conveniences over the generated API

extension String {
    /// Anki wraps numbers in invisible direction marks for right-to-left languages. SwiftUI does not need them.
    public var strippingIsolates: String {
        String(unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) })
    }
}

extension Anki_Generic_String {
    public init(_ text: String) {
        self.init()
        val = text
    }
}

extension Anki_Decks_DeckId {
    public init(_ id: Int64) {
        self.init()
        did = id
    }
}

extension Anki_Cards_CardId {
    public init(_ id: Int64) {
        self.init()
        cid = id
    }
}

extension Anki_Notes_NoteId {
    public init(_ id: Int64) {
        self.init()
        nid = id
    }
}

extension Anki_Notetypes_NotetypeId {
    public init(_ id: Int64) {
        self.init()
        ntid = id
    }
}

extension Engine {
    public func deckTree() throws -> Anki_Decks_DeckTreeNode {
        var request = Anki_Decks_DeckTreeRequest()
        request.now = Int64(Date().timeIntervalSince1970)
        return try deckTree(request)
    }

    public func deckNames(skipEmptyDefault: Bool = false, includeFiltered: Bool = true) throws -> [Anki_Decks_DeckNameId] {
        var request = Anki_Decks_GetDeckNamesRequest()
        request.skipEmptyDefault = skipEmptyDefault
        request.includeFiltered = includeFiltered
        return try getDeckNames(request).entries
    }

    /// Create a normal deck, or return the existing one with that name. "Parent::Child" nests.
    public func deck(named name: String) throws -> Int64 {
        if let found = try? getDeckIdByName(.init(name)).did, found != 0 { return found }
        var deck = try newDeck()
        deck.name = name
        return try addDeck(deck).id
    }

    public func searchCards(_ search: String, column: String? = nil, reverse: Bool = false) throws -> [Int64] {
        try searchCards(Self.request(search, column, reverse)).ids
    }

    public func searchNotes(_ search: String, column: String? = nil, reverse: Bool = false) throws -> [Int64] {
        try searchNotes(Self.request(search, column, reverse)).ids
    }

    private static func request(_ search: String, _ column: String?, _ reverse: Bool) -> Anki_Search_SearchRequest {
        var request = Anki_Search_SearchRequest()
        request.search = search
        if let column {
            request.order.builtin.column = column
            request.order.builtin.reverse = reverse
        } else {
            request.order.none = Anki_Generic_Empty()
        }
        return request
    }

    /// Turn a structured filter into Anki search text, quoted and escaped by the engine itself.
    public func searchText(_ build: (inout Anki_Search_SearchNode) -> Void) throws -> String {
        var node = Anki_Search_SearchNode()
        build(&node)
        return try buildSearchString(node).val
    }

    public func config<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        guard let json = try? getConfigJson(.init(key)).json else { return nil }
        return try? JSONDecoder().decode(T.self, from: json)
    }

    public func setConfig(_ key: String, to value: some Encodable, undoable: Bool = false) throws {
        var request = Anki_Config_SetConfigJsonRequest()
        request.key = key
        request.valueJson = try JSONEncoder().encode(value)
        request.undoable = undoable
        if undoable { try setConfigJson(request) } else { try setConfigJsonNoUndo(request) }
    }

    public func addMedia(_ data: Data, name: String) throws -> String {
        var request = Anki_Media_AddMediaFileRequest()
        request.desiredName = name
        request.data = data
        return try addMediaFile(request).val
    }

    public func plainText(_ html: String) -> String {
        var request = Anki_CardRendering_HtmlToTextLineRequest()
        request.text = html
        request.preserveMediaFilenames = false
        return (try? htmlToTextLine(request).val) ?? html
    }

    public func backup(to folder: URL, force: Bool) throws -> Bool {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var request = Anki_Collection_CreateBackupRequest()
        request.backupFolder = folder.path(percentEncoded: false)
        request.force = force
        request.waitForCompletion = true
        return try createBackup(request).val
    }
}

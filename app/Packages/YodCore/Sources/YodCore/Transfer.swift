import Foundation

/// Takes over a whole collection that was copied onto this device, without going through a server.
///
/// As long as there are no cards yet, `folder` stands ready. Put `collection.anki2` and `collection.media` into it, and
/// they are used as they are the next time the app comes to the front, so sync carries on where the other copy left off.
public struct Transfer: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// The collection that was copied here does not open. The one in use is as it was.
    public struct Rejected: LocalizedError {
        var reason: String
        public var errorDescription: String? { "The collection in the Transfer folder does not open. \(reason)" }
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// A collection has arrived, and nothing has been written to the folder for some seconds. Copying a large one
    /// takes a while, and half of it is of no use.
    public var isReady: Bool {
        guard Self.exists(folder.appending(path: "collection.anki2")) else { return false }
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        while let file = files?.nextObject() as? URL {
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, abs(changed.timeIntervalSinceNow) < 4 { return false }
        }
        return true
    }

    /// Only an empty collection makes room. One with cards in it is never replaced here.
    public func adoptIfEmpty(_ engine: Engine, _ files: CollectionFiles) throws -> Bool {
        guard try engine.searchNotes("").isEmpty else {
            rmdir(folder.path(percentEncoded: false)) // does nothing unless the folder is empty
            return false
        }
        let manager = FileManager.default
        // The newcomer waits here until it has proved that it opens. If the app is stopped half-way, it goes on from here.
        let arriving = CollectionFiles(folder: files.folder.deletingLastPathComponent().appending(path: "Arriving", directoryHint: .isDirectory))
        guard isReady || Self.exists(arriving.collection) else {
            // Made by the app, because a folder made from the Mac would not let the app take anything out.
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            return false
        }
        try manager.createDirectory(at: arriving.folder, withIntermediateDirectories: true)
        // `collection.media.db2`, the list of files that are already in sync, stays behind. Sync would take every file on
        // it that did not come along for deleted, and delete it everywhere. Without the list it compares the files.
        for name in ["collection.media", "collection.anki2-wal", "collection.anki2"] {
            let source = folder.appending(path: name), target = arriving.folder.appending(path: name)
            guard Self.exists(source) else { continue }
            try? manager.removeItem(at: target)
            try manager.moveItem(at: source, to: target)
        }
        try engine.close()
        do {
            try engine.open(arriving)
            _ = try engine.decks() // a file can open and still have damage inside
            try engine.close()
            _ = try manager.replaceItemAt(files.folder, withItemAt: arriving.folder)
        } catch {
            try? engine.close()
            // Give the files back, under a name that is not tried again each time.
            let rejected = folder.appending(path: "Could not be opened", directoryHint: .isDirectory)
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try? manager.removeItem(at: rejected)
            try? manager.moveItem(at: arriving.folder, to: rejected)
            try engine.open(files)
            throw Rejected(reason: error.localizedDescription)
        }
        try engine.open(files)
        rmdir(folder.path(percentEncoded: false))
        return true
    }
}

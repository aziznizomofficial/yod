import Foundation
import YodCore

/// Moves a whole collection onto this phone without going through a server.
///
/// As long as Yod has no cards, the folder Files > On My iPhone > Yod > Transfer stands ready. Put
/// `collection.anki2` and `collection.media` into it, and they are used as they are the next time the app comes to
/// the front, so sync carries on where the other copy left off.
nonisolated enum Transfer {
    private static let folder = URL.documentsDirectory.appending(path: "Transfer", directoryHint: .isDirectory)

    /// A collection has arrived, and nothing has been written to the folder for some seconds. Copying a large one
    /// takes a while, and half of it is of no use.
    static var isReady: Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.appending(path: "collection.anki2").path(percentEncoded: false)) else { return false }
        let files = manager.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        while let file = files?.nextObject() as? URL {
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, abs(changed.timeIntervalSinceNow) < 4 { return false }
        }
        return true
    }

    /// Only an empty collection makes room. One with cards in it is never replaced without asking.
    static func adoptIfEmpty(_ engine: Engine, _ files: CollectionFiles) throws -> Bool {
        guard try engine.searchNotes("").isEmpty else {
            rmdir(folder.path(percentEncoded: false)) // does nothing unless the folder is empty
            return false
        }
        guard isReady else {
            // Made by the app, because a folder made from the Mac would not let the app take anything out.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return false
        }
        try engine.close()
        let result = Result { try adopt(into: files) }
        try engine.open(files)
        try result.get()
        return true
    }

    private static func adopt(into files: CollectionFiles) throws {
        let manager = FileManager.default
        for leftover in ["collection.anki2-wal", "collection.anki2-shm"] {
            try? manager.removeItem(at: files.folder.appending(path: leftover))
        }
        for name in ["collection.media", "collection.media.db2", "collection.anki2"] {
            let source = folder.appending(path: name), target = files.folder.appending(path: name)
            guard manager.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            try? manager.removeItem(at: target)
            try manager.moveItem(at: source, to: target)
        }
        try? manager.removeItem(at: folder)
    }
}

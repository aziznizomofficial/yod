import Foundation
import YodCore

/// Moves a whole collection onto this phone without going through a server.
///
/// Put `collection.anki2` and `collection.media` into Files > On My iPhone > Yod > Transfer before the first
/// start. The files are used as they are, so sync carries on where the other copy left off.
nonisolated enum Transfer {
    static let folder = URL.documentsDirectory.appending(path: "Transfer", directoryHint: .isDirectory)

    static var isWaiting: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: "collection.anki2").path(percentEncoded: false))
    }

    /// Only when there is no collection yet: an existing one is never replaced without asking.
    static func adoptIfFirstRun(into files: CollectionFiles) {
        guard isWaiting, !FileManager.default.fileExists(atPath: files.collection.path(percentEncoded: false)) else { return }
        try? adopt(into: files)
    }

    static func adopt(into files: CollectionFiles) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: files.folder, withIntermediateDirectories: true)
        for name in ["collection.anki2", "collection.media", "collection.media.db2"] {
            let source = folder.appending(path: name), target = files.folder.appending(path: name)
            guard manager.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            try? manager.removeItem(at: target)
            try manager.moveItem(at: source, to: target)
        }
        for leftover in ["collection.anki2-wal", "collection.anki2-shm"] {
            try? manager.removeItem(at: files.folder.appending(path: leftover))
        }
        try? manager.removeItem(at: folder)
    }
}

import Foundation
import YodCore

/// Copies of the collection in Files > On My iPhone > Yod > Backups. Anki's own rules thin out old ones.
final class Backups {
    struct Item: Identifiable, Equatable {
        var url: URL
        var date: Date
        var size: Int64
        var id: URL { url }
    }

    private let engine: Engine
    static let folder = URL.documentsDirectory.appending(path: "Backups", directoryHint: .isDirectory)

    init(engine: Engine) { self.engine = engine }

    @discardableResult
    func create(force: Bool) async throws -> Bool {
        let folder = Self.folder
        return try await engine.perform { try $0.backup(to: folder, force: force) }
    }

    func list() -> [Item] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: Array(keys))) ?? []
        return files.filter { $0.pathExtension == "colpkg" }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return Item(url: url, date: values.contentModificationDate ?? .distantPast, size: Int64(values.fileSize ?? 0))
        }.sorted { $0.date > $1.date }
    }

    func delete(_ item: Item) { try? FileManager.default.removeItem(at: item.url) }
}

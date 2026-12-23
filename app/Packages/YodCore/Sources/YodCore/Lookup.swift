import Foundation

/// Looks words up in open dictionaries: Wiktionary for meanings, Wikimedia Commons for recordings by native
/// speakers, Tatoeba for example sentences. Only the word itself is sent, and only when asked.
public struct Lookup: Sendable {
    public struct Meaning: Sendable, Identifiable, Equatable {
        public var id: String { "\(language)|\(partOfSpeech)|\(texts.joined())" }
        public var language: String
        public var partOfSpeech: String
        public var texts: [String]
    }

    public struct Recording: Sendable, Identifiable, Equatable {
        public var id: URL { url }
        public var title: String
        public var url: URL
    }

    public struct Sentence: Sendable, Identifiable, Equatable {
        public var id: Int
        public var text: String
        public var translation: String
    }

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": "Yod/1.0 (open-source flashcard app)", "Accept": "application/json"]
        session = URLSession(configuration: config)
    }

    /// The form dictionaries use as a headword: no Arabic vowel signs, no stretching, no surrounding punctuation.
    public static func headword(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let bare = first.unicodeScalars.filter { !(0x064B...0x065F).contains($0.value) && $0.value != 0x0670 && $0.value != 0x0640
            && !(0x06D6...0x06ED).contains($0.value) && !(0x0610...0x061A).contains($0.value) }
        return String(String.UnicodeScalarView(bare))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: "\u{0671}", with: "\u{0627}") // alif wasla, as printed in the Qur'an
    }

    private func get(_ base: String, _ query: [String: String] = [:]) async throws -> Data? {
        var parts = URLComponents(string: base)!
        if !query.isEmpty { parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        let (data, response) = try await session.data(from: parts.url!)
        return (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
    }

    // MARK: Meanings

    public func meanings(_ word: String) async throws -> [Meaning] {
        let path = word.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? word
        guard let data = try await get("https://en.wiktionary.org/api/rest_v1/page/definition/\(path)") else { return [] }
        return try Self.parseMeanings(data)
    }

    static func parseMeanings(_ data: Data) throws -> [Meaning] {
        struct Entry: Decodable {
            struct Definition: Decodable { var definition: String }
            var partOfSpeech: String
            var language: String
            var definitions: [Definition]
        }
        return try JSONDecoder().decode([String: [Entry]].self, from: data).values.joined().compactMap { entry in
            let texts = entry.definitions.map { plain($0.definition) }.filter { !$0.isEmpty }
            return texts.isEmpty ? nil : Meaning(language: entry.language, partOfSpeech: entry.partOfSpeech, texts: texts)
        }.sorted { ($0.language, $0.partOfSpeech) < ($1.language, $1.partOfSpeech) }
    }

    /// Wiktionary answers in HTML. Nested lists are left out: the first line is the meaning itself.
    static func plain(_ html: String) -> String {
        var text = html.replacing(#/<(ol|ul|dl|style)\b.*?<\/\1>/#.dotMatchesNewlines(), with: "").replacing(#/<[^>]+>/#, with: "")
        for (code, character) in ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"] {
            text = text.replacing(code, with: character)
        }
        return text.replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Recordings

    public func recordings(_ word: String) async throws -> [Recording] {
        guard let data = try await get("https://en.wiktionary.org/w/api.php", [
            "action": "query", "format": "json", "formatversion": "2", "titles": word,
            "generator": "images", "gimlimit": "50", "prop": "videoinfo", "viprop": "url|derivatives|mime",
        ]) else { return [] }
        return try Self.parseRecordings(data)
    }

    static func parseRecordings(_ data: Data) throws -> [Recording] {
        struct Answer: Decodable {
            struct Query: Decodable { var pages: [Page] }
            struct Page: Decodable { var title: String; var videoinfo: [Info]? }
            struct Info: Decodable { var mime: String?; var url: String?; var derivatives: [Derivative]? }
            struct Derivative: Decodable { var src: String; var type: String? }
            var query: Query?
        }
        return try JSONDecoder().decode(Answer.self, from: data).query?.pages.compactMap { page in
            guard let info = page.videoinfo?.first, let mime = info.mime,
                  mime.hasPrefix("audio/") || mime == "application/ogg" else { return nil }
            // MP3 plays in every Anki app; the originals are often Ogg.
            let address = info.derivatives?.first { $0.type?.hasPrefix("audio/mpeg") == true }?.src
                ?? (mime == "audio/mpeg" || mime == "audio/wav" ? info.url : nil)
            guard let url = address.flatMap(URL.init) else { return nil }
            let name = page.title.replacing(#/^File:/#, with: "").replacing(#/\.\w+$/#, with: "").replacing("_", with: " ")
            return Recording(title: name, url: url)
        } ?? []
    }

    public func download(_ recording: Recording) async throws -> Data {
        let (data, response) = try await session.data(from: recording.url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: Sentences

    /// `language` and `target` are three-letter codes, for example "ara" and "eng".
    public func sentences(_ word: String, in language: String, to target: String = "eng") async throws -> [Sentence] {
        guard let data = try await get("https://api.tatoeba.org/unstable/sentences", [
            "lang": language, "q": word, "trans:lang": target, "sort": "relevance", "limit": "12",
        ]) else { return [] }
        return try Self.parseSentences(data)
    }

    static func parseSentences(_ data: Data) throws -> [Sentence] {
        struct Answer: Decodable {
            struct Item: Decodable { var id: Int; var text: String; var translations: [Translation]? }
            struct Translation: Decodable { var text: String }
            var data: [Item]
        }
        return try JSONDecoder().decode(Answer.self, from: data).data.compactMap { item in
            item.translations?.first.map { Sentence(id: item.id, text: item.text, translation: $0.text) }
        }
    }
}

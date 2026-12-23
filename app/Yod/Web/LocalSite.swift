import Foundation
import UniformTypeIdentifiers
import WebKit
import YodCore

/// Serves the app's own pages, Anki's web assets and the collection's media to web views, all from this phone.
///
///     yodcard://local/_card.html          the app's pages, at the top level so that…
///     yodcard://local/picture.jpg         …a card's "picture.jpg" means the file in collection.media
///     yodcard://local/_yod/card.css       what the app's pages load
///     yodcard://local/_anki/js/…          Anki's assets
///
/// Cards may hold other people's scripts, so only Anki's own editor pages get to call the engine (`allowsEngine`). The
/// editor pages show other people's text too; their content security policy keeps scripts in it from running.
final class LocalSite: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "yodcard"
    nonisolated static func url(_ path: String) -> URL { URL(string: "\(scheme)://local\(path)")! }

    private let engine: Engine
    private let media: URL
    private let allowsEngine: Bool
    private var running: Set<ObjectIdentifier> = []
    /// Calls that change the collection, by name, and what the change is called in Undo.
    var steps: [String: String] = [:]
    /// Called after one of them, with whether there is something to take back.
    var onStep: (_ name: String, _ canUndo: Bool) -> Void = { _, _ in }
    /// Calls the app answers itself, by name.
    var answers: [String: (Data) -> Data] = [:]

    init(engine: Engine, media: URL, allowsEngine: Bool = false) {
        self.engine = engine
        self.media = media
        self.allowsEngine = allowsEngine
    }

    private struct Reply: Sendable {
        var status = 200
        var type = "application/octet-stream"
        var body = Data()
        var isMedia = false
        var canUndo = false
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running.insert(id)
        let request = task.request
        guard let url = request.url else { return }
        let path = url.absoluteString.dropFirst("\(Self.scheme)://local".count).prefix { $0 != "?" && $0 != "#" }
        let name = String(path).decodingPercentLeniently
        let call = request.httpMethod == "POST" && name.hasPrefix("/_anki/") ? String(name.dropFirst("/_anki/".count)) : nil
        let body = call == nil ? Data() : Self.body(of: request)
        let engine = engine, media = media, allowsEngine = allowsEngine, step = call.flatMap { steps[$0] }

        Task {
            let reply: Reply
            if let call, let answer = answers[call] {
                reply = Reply(type: "application/binary", body: answer(body))
            } else if let call {
                reply = allowsEngine ? await Self.run(call, body, as: step, engine) : Reply(status: 403, type: "text/plain")
            } else {
                reply = await Task.detached(priority: .userInitiated) { Self.file(name, media: media, pages: allowsEngine) }.value
            }
            // Answering a task the web view has already dropped raises an exception.
            guard running.remove(id) != nil else { return }
            var headers = [
                "Content-Type": reply.type, "Content-Length": String(reply.body.count),
                "Access-Control-Allow-Origin": "*", "Cache-Control": name.hasPrefix("/_") ? "max-age=86400" : "no-cache",
            ]
            if reply.isMedia { headers["Content-Security-Policy"] = Self.mediaPolicy }
            task.didReceive(HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!)
            task.didReceive(reply.body)
            task.didFinish()
            if let step, reply.status == 200 { onStep(step, reply.canUndo) }
        }
    }

    /// A page or drawing among the media files may be shown inside a card, but it runs nothing. The same rules as Anki's.
    private static let mediaPolicy = "default-src 'none'; style-src 'self' 'unsafe-inline'; img-src 'self'; font-src 'self'; media-src 'self'; sandbox allow-same-origin"

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    nonisolated private static func file(_ name: String, media: URL, pages: Bool) -> Reply {
        let web = Bundle.main.resourceURL!.appending(path: "Web", directoryHint: .isDirectory)
        let isAnkiPage = pages && name.hasPrefix("/image-occlusion/")
        let isAsset = ["/_yod/", "/_anki/", "/_app/"].contains(where: name.hasPrefix)
        let (root, path) = switch name {
        case "/_card.html": (web, "_yod/card.html")
        case "/_editor.html": (web, "_yod/editor.html")
        case _ where isAnkiPage: (web, "_anki/page.html")
        default: (isAsset ? web : media, String(name.dropFirst()))
        }
        let file = root.appending(path: path).standardized
        // Names come from cards: never leave the folder.
        guard file.path(percentEncoded: false).hasPrefix(root.standardized.path(percentEncoded: false)),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return Reply(status: 404, type: "text/plain")
        }
        let type = switch file.pathExtension.lowercased() {
        case "js", "mjs": "text/javascript"
        case "css": "text/css"
        case "html": "text/html; charset=utf-8"
        case "svg": "image/svg+xml"
        case let ext: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
        return Reply(type: type, body: data, isMedia: root == media)
    }

    /// Through the queue like everything else, so that a page never gets between two steps that belong together.
    private static func run(_ call: String, _ body: Data, as step: String?, _ engine: Engine) async -> Reply {
        do {
            return try await engine.perform { engine in
                var reply = Reply(type: "application/binary")
                if let step { reply.canUndo = try engine.asOneStep(step) { reply.body = try $0.callPageMethod(call, body) } } else {
                    reply.body = try engine.callPageMethod(call, body)
                }
                return reply
            }
        } catch {
            return Reply(status: 500, type: "text/plain", body: Data(error.localizedDescription.utf8))
        }
    }
}

/// A message handler that does not keep its owner alive, which `WKUserContentController` otherwise does.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?
    init(_ target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

extension WKWebView {
    /// Call `function(arguments…)` in the page with values passed safely as JSON.
    func run(_ function: String, _ arguments: any Encodable & Sendable...) async {
        let json = arguments.map { argument in
            (try? JSONEncoder().encode(argument)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        }.joined(separator: ",")
        _ = try? await evaluateJavaScript("\(function)(\(json))")
    }

    /// Call `function()` in the page and get the text it returns.
    func ask(_ function: String) async -> String? { try? await evaluateJavaScript("\(function)()") as? String }
}

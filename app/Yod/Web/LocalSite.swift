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
/// Cards may hold other people's scripts, so only Anki's own editor pages get to call the engine (`allowsEngine`).
final class LocalSite: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "yodcard"
    nonisolated static func url(_ path: String) -> URL { URL(string: "\(scheme)://local\(path)")! }

    private let engine: Engine
    private let media: URL
    private let allowsEngine: Bool
    private var running: Set<ObjectIdentifier> = []
    /// Called after a page changed the collection through the engine.
    var onEngineCall: (String) -> Void = { _ in }

    init(engine: Engine, media: URL, allowsEngine: Bool = false) {
        self.engine = engine
        self.media = media
        self.allowsEngine = allowsEngine
    }

    private struct Reply: Sendable {
        var status = 200
        var type = "application/octet-stream"
        var body = Data()
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running.insert(id)
        let request = task.request
        guard let url = request.url else { return }
        let path = url.absoluteString.dropFirst("\(Self.scheme)://local".count).prefix { $0 != "?" && $0 != "#" }
        let name = String(path).decodingPercentLeniently
        let isCall = request.httpMethod == "POST"
        let body = isCall ? Self.body(of: request) : nil
        let engine = engine, media = media, allowsEngine = allowsEngine

        Task {
            let reply = await Task.detached(priority: .userInitiated) {
                isCall
                    ? Self.call(name, body: body ?? Data(), engine: allowsEngine ? engine : nil)
                    : Self.file(name, media: media, pages: allowsEngine)
            }.value
            // Answering a task the web view has already dropped raises an exception.
            guard running.remove(id) != nil else { return }
            let headers = [
                "Content-Type": reply.type, "Content-Length": String(reply.body.count),
                "Access-Control-Allow-Origin": "*", "Cache-Control": name.hasPrefix("/_") ? "max-age=86400" : "no-cache",
            ]
            task.didReceive(HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!)
            task.didReceive(reply.body)
            task.didFinish()
            if isCall, reply.status == 200 { onEngineCall(String(name.dropFirst("/_anki/".count))) }
        }
    }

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
        return Reply(type: type, body: data)
    }

    nonisolated private static func call(_ name: String, body: Data, engine: Engine?) -> Reply {
        guard let engine, name.hasPrefix("/_anki/") else { return Reply(status: 403, type: "text/plain") }
        do {
            return Reply(type: "application/binary", body: try engine.callPageMethod(String(name.dropFirst("/_anki/".count)), body))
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

import UIKit
import WebKit

/// Shows what a web page says and asks. iOS drops it otherwise. AnkiWeb and Anki's own pages report errors this way, and
/// some cards ask their questions like that.
final class PageVoice: NSObject, WKUIDelegate {
    private let isQuiet: Bool
    private let openWindow: (URLRequest) -> Void

    /// Links that want a window of their own go to `openWindow`.
    init(isQuiet: Bool = false, openWindow: @escaping (URLRequest) -> Void = { _ in }) {
        self.isQuiet = isQuiet
        self.openWindow = openWindow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openWindow(action.request)
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await say(message, in: frame, canCancel: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await say(message, in: frame) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await say(prompt, in: frame, text: defaultText ?? "")
    }

    /// Nil when the answer is no. With `text` there is a field to write in, and the answer is what it holds.
    private func say(_ message: String, in frame: WKFrameInfo, text: String? = nil, canCancel: Bool = true) async -> String? {
        if isQuiet { return nil }
        let origin = frame.securityOrigin, site = origin.protocol == LocalSite.scheme ? nil : origin.host
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: site, message: message, preferredStyle: .alert)
            if let text { alert.addTextField { $0.text = text } }
            if canCancel { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) }) }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in done.resume(returning: alert?.textFields?.first?.text ?? "") })
            alert.showWhenPossible()
        }
    }
}

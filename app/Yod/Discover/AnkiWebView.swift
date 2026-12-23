import SwiftUI
import WebKit
import YodCore

struct AnkiWebRequest: Identifiable {
    var url: URL
    var id: URL { url }
    init(search: String) {
        var parts = URLComponents(string: "https://ankiweb.net/shared/decks")!
        let text = search.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { parts.queryItems = [URLQueryItem(name: "search", value: text), URLQueryItem(name: "sort", value: "rating")] }
        url = parts.url!
    }
}

/// AnkiWeb's own shared deck pages. Tapping Download there brings the deck straight into the collection.
struct AnkiWebView: View {
    var address: URL
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var made = Once<DownloadingPage>()
    private var page: DownloadingPage { made { DownloadingPage() } }

    var body: some View {
        NavigationStack {
            WebContainer(view: page.view)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) { if page.isLoading { ProgressView(value: page.progress).tint(Palette.accent) } }
                .overlay {
                    if let text = page.failure {
                        ContentUnavailableView { Label("AnkiWeb did not open", systemImage: "wifi.slash") } description: { Text(text) } actions: { Button("Try again") { page.open(address) } }
                            .background(Color(.systemBackground))
                    }
                }
                .navigationTitle("AnkiWeb")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Back", systemImage: "chevron.left") { page.view.goBack() }.disabled(!page.canGoBack)
                        Button("Open in Safari", systemImage: "safari") { if let url = page.view.url { UIApplication.shared.open(url) } }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let download = page.download {
                        HStack(spacing: 14) {
                            ProgressView(value: download.fraction).tint(Palette.accent)
                            Text(download.received.formatted(.byteCount(style: .file))).monospacedDigit().font(.footnote).foregroundStyle(.secondary)
                            Button("Stop") { page.cancelDownload() }.font(.subheadline)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .glassEffect(.regular, in: .capsule).padding(.horizontal, 20)
                    }
                }
        }
        .modifier(ToastHost())
        .onAppear {
            page.onFile = { file in
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(500)) // two sheets cannot change places at once
                    app.importing = .init(url: file)
                }
            }
            page.onFailure = { app.show($0) }
            page.open(address)
        }
    }
}

private struct WebContainer: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// A web view that keeps files offered for download.
@Observable
final class DownloadingPage: NSObject {
    struct Download: Equatable { var fraction: Double?; var received: Int64 }

    @ObservationIgnored let view = WKWebView()
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var canGoBack = false
    private(set) var failure: String?
    private(set) var download: Download?
    @ObservationIgnored var onFile: (URL) -> Void = { _ in }
    @ObservationIgnored var onFailure: (any Error) -> Void = { _ in }
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    @ObservationIgnored private var current: WKDownload?
    @ObservationIgnored private var target: URL?
    @ObservationIgnored private var suggested = "Deck.apkg"

    override init() {
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        watching = [
            view.observe(\.estimatedProgress) { [weak self] view, _ in MainActor.assumeIsolated { self?.progress = view.estimatedProgress } },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
        ]
    }

    func open(_ url: URL) {
        failure = nil
        view.load(URLRequest(url: url))
    }

    func cancelDownload() {
        current?.cancel()
        finish()
    }

    private func finish() {
        current = nil
        download = nil
    }
}

extension DownloadingPage: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let headers = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        return headers.lowercased().hasPrefix("attachment") || !response.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { begin(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { begin(download) }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // 102: the page turned into a download, which is what we want.
        let code = (error as NSError).code
        if code != 102, code != NSURLErrorCancelled { failure = error.localizedDescription }
    }

    private func begin(_ download: WKDownload) {
        current = download
        download.delegate = self
        self.download = Download(fraction: nil, received: 0)
        watching.append(download.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : nil, received = progress.completedUnitCount
            Task { @MainActor in if self?.download != nil { self?.download = Download(fraction: fraction, received: received) } }
        })
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        suggested = suggestedFilename
        target = FileManager.default.temporaryDirectory.appending(path: "Web-\(UUID().uuidString)")
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        finish()
        guard let target else { return }
        do { onFile(try Downloads.name(target, like: suggested)) } catch { onFailure(error) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let isOurs = current == nil
        finish()
        if !isOurs { onFailure(error) }
    }
}

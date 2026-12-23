import PhotosUI
import SwiftUI
import WebKit
import YodCore

/// Lets the person choose the picture for an image occlusion note.
struct OcclusionPicker: View {
    var choose: (String) -> Void
    @Environment(AppModel.self) private var app
    @State private var item: PhotosPickerItem?
    @State private var usesCamera = false

    var body: some View {
        VStack(spacing: 12) {
            PhotosPicker(selection: $item, matching: .images) { Label("Choose a picture", systemImage: "photo") }.prominent()
            Button("Take a photo", systemImage: "camera") { app.useCamera { usesCamera = true } }.buttonStyle(.glass)
        }
        .onChange(of: item) { _, new in
            guard let new else { return }
            item = nil
            Task { do { prepare(try await new.picture()) } catch { app.show(error) } }
        }
        .sheet(isPresented: $usesCamera) { CameraPicker { prepare($0) }.ignoresSafeArea() }
    }

    /// Anki's page reads the picture from a path, so it goes into a temporary file first.
    private func prepare(_ data: Data) {
        guard let image = MediaMaker.image(data, longestSide: 2200) else { return app.show(MediaMaker.unreadable) }
        let url = URL.temporaryDirectory.appending(path: image.name)
        do {
            try image.data.write(to: url)
            choose(url.path(percentEncoded: false))
        } catch { app.show(error) }
    }
}

/// Anki's own image occlusion editor, running on this phone.
struct OcclusionView: View {
    enum Mode: Hashable { case add(path: String), edit(note: Int64) }
    var mode: Mode
    var deck: Int64
    var onSaved: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var page: AnkiPage?

    var body: some View {
        NavigationStack {
            Group { if let page { PageView(page: page).ignoresSafeArea(edges: .bottom) } else { ProgressView() } }
                .navigationTitle("Hide parts of a picture")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { CancelButton { await page?.isChanged ?? false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", systemImage: "checkmark") { Task { await save() } }
                    }
                }
        }
        .interactiveDismissDisabled() // dragging a box must never close the sheet
        .task {
            let deck = deck
            do {
                try await app.engine.perform { engine in
                    try engine.addImageOcclusionNotetype()
                    try engine.select(deck: deck) // the page adds to the current deck
                }
            } catch { return app.show(error) }
            let target = switch mode {
            case .add(let path): path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? path
            case .edit(let id): String(id)
            }
            let page = AnkiPage(engine: app.engine, media: app.files.media, path: "/image-occlusion/\(target)", night: scheme == .dark)
            page.onStep = { name, canUndo in
                Task {
                    await app.refresh()
                    app.toast = Toast(text: name, undo: canUndo ? name : nil)
                    onSaved()
                    dismiss()
                }
            }
            self.page = page
        }
    }

    /// Without a box the page would do nothing, and not say so.
    private func save() async {
        let hidesSomething = "canvas.getObjects().some((shape) => shape.type !== 'i-text' && shape.fill !== 'transparent' && shape.width >= 5 && shape.height >= 5)"
        if (try? await page?.webView.evaluateJavaScript(hidesSomething)) as? Bool == true {
            await page?.webView.evaluate("anki.imageOcclusion.save()")
        } else {
            app.toast = Toast(text: "First draw a box over each part to hide.", symbol: "hand.draw.fill")
        }
    }
}

/// One of the pages that ship with Anki, allowed to call the engine because its code is Anki's, not a card's.
@Observable
final class AnkiPage: NSObject, WKNavigationDelegate {
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let voice = PageVoice()
    @ObservationIgnored var onStep: (_ name: String, _ canUndo: Bool) -> Void = { _, _ in }

    init(engine: Engine, media: URL, path: String, night: Bool) {
        let config = WKWebViewConfiguration()
        let site = LocalSite(engine: engine, media: media, allowsEngine: true)
        config.setURLSchemeHandler(site, forURLScheme: LocalSite.scheme)
        config.userContentController.addUserScript(WKUserScript(source: Self.watching, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        site.steps = ["addImageOcclusionNote": "Note added", "updateImageOcclusionNote": "Note saved"]
        site.onStep = { [weak self] in self?.onStep($0, $1) }
        site.answers["saveCustomColours"] = { _ in Data() } // colours picked before, which iOS remembers itself
        webView.navigationDelegate = self
        webView.uiDelegate = voice
        webView.isOpaque = false
        webView.backgroundColor = .clear
        #if DEBUG
        Demo.watch(webView)
        #endif
        webView.load(URLRequest(url: LocalSite.url(path + (night ? "#night" : ""))))
    }

    /// Remembers the boxes as they were before the first touch, and whether anything was written.
    private static let watching = """
        (() => {
            const boxes = () => JSON.stringify(canvas.toJSON().objects);
            let before, isWritten = false;
            addEventListener("pointerdown", () => { before ??= boxes(); }, true);
            addEventListener("input", () => { isWritten = true; }, true);
            globalThis.isChanged = () => isWritten || (before !== undefined && boxes() !== before);
        })();
        """
    var isChanged: Bool { get async { (try? await webView.evaluateJavaScript("isChanged()")) as? Bool ?? false } }

    /// The page itself loads once. After that it stays where it is, whatever the text of a note tries.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        webView.url == nil || webView.url == action.request.url ? .allow : .cancel
    }
}

struct PageView: UIViewRepresentable {
    let page: AnkiPage
    func makeUIView(context: Context) -> WKWebView { page.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

extension WKWebView {
    func evaluate(_ script: String) async { _ = try? await evaluateJavaScript(script) }
}

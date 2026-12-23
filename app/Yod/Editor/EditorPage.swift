import SwiftUI
import WebKit
import YodCore

/// The web view that holds a note's fields. The app draws the toolbar; `editor.js` does the typing.
@Observable
final class EditorPage: NSObject {
    struct Field: Encodable, Equatable, Sendable {
        var name: String
        var html: String
        var plain: Bool
        var rtl: Bool
        var size: UInt32
        var font: String
        var hint: String
        var sticky: Bool
        var canPin: Bool
    }

    @ObservationIgnored let webView: WKWebView
    private(set) var focused: Int?
    private(set) var isSource = false
    private(set) var formats: Set<String> = []

    @ObservationIgnored var onChange: (Int, String) -> Void = { _, _ in }
    @ObservationIgnored var onPin: (Int, Bool) -> Void = { _, _ in }
    @ObservationIgnored var onImage: (Int, String, Data) -> Void = { _, _, _ in }
    @ObservationIgnored var onRemoteImages: (Int) -> Void = { _ in }
    /// The other note with the same text is wanted.
    @ObservationIgnored var onTwin: () -> Void = {}
    /// The page is empty again, because iOS ended its process while memory was short.
    @ObservationIgnored var onReload: () -> Void = {}

    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var waiting: [() async -> Void] = []
    /// How often the page has told us of a change.
    @ObservationIgnored private var arrivals = 0

    init(engine: Engine, media: URL) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(LocalSite(engine: engine, media: media), forURLScheme: LocalSite.scheme)
        webView = BareWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakMessageHandler(self), name: "yod")
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #if DEBUG
        Demo.watch(webView)
        #endif
        webView.load(URLRequest(url: LocalSite.url("/_editor.html")))
    }

    private func whenReady(_ work: @escaping () async -> Void) {
        if isReady { Task { await work() } } else { waiting.append(work) }
    }

    func load(_ fields: [Field], night: Bool, plainPaste: Bool, focus: Int?) {
        focused = nil
        whenReady { [weak self] in
            guard let self else { return }
            await webView.run("editor.load", fields, night, plainPaste)
            if let focus { await self.focusNow(focus) }
        }
    }

    func focus(_ index: Int) { whenReady { [weak self] in await self?.focusNow(index) } }

    private func focusNow(_ index: Int) async {
        webView.becomeFirstResponder()
        await webView.run("editor.focus", index)
    }

    func theme(night: Bool) { whenReady { [webView] in await webView.run("editor.theme", night) } }
    func set(_ index: Int, _ html: String) { whenReady { [webView] in await webView.run("editor.set", index, html) } }
    func warn(_ index: Int, _ message: String, duplicate: Bool = false) {
        whenReady { [webView] in await webView.run("editor.warn", index, message, duplicate) }
    }

    func command(_ name: String, _ value: String? = nil) { Task { await webView.run("editor.command", name, value) } }
    func wrap(_ before: String, _ after: String) { Task { await webView.run("editor.wrap", before, after) } }
    func toggleSource() { Task { await webView.run("editor.source") } }
    func cloze(newGap: Bool) { Task { await webView.run("editor.cloze", newGap) } }
    func insert(_ html: String, into index: Int? = nil) {
        let index = index ?? focused ?? 0
        Task {
            webView.becomeFirstResponder()
            await webView.run("editor.insert", index, html)
        }
    }

    func append(_ html: String, to index: Int) { whenReady { [webView] in await webView.run("editor.append", index, html) } }

    /// Letters typed a moment ago may still be on their way: iOS hands them to the page one by one, and the page to us.
    /// Wait until no more arrive.
    func catchUp() async {
        var known: Int
        repeat {
            known = arrivals
            _ = try? await webView.evaluateJavaScript("0") // answers once it is done with the letter it has
            try? await Task.sleep(for: .milliseconds(60))
        } while arrivals != known
    }

    func keepCaret() async { await webView.run("editor.keepCaret") }
    func word() async -> String { await webView.ask("editor.word") ?? "" }
    func text() async -> String { await webView.ask("editor.text") ?? "" }
    func blur() { Task { await webView.run("editor.blur") } }
}

extension EditorPage: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let value = body["value"], info = value as? [String: Any], index = info?["index"] as? Int
        switch type {
        case "ready":
            if isReady { onReload() }
            isReady = true
            let work = waiting
            waiting = []
            Task { for job in work { await job() } }
        case "change":
            arrivals += 1
            if let index, let html = info?["html"] as? String { onChange(index, html) }
        case "focus":
            focused = index
            isSource = info?["source"] as? Bool ?? false
        case "formats":
            formats = Set(value as? [String] ?? [])
        case "pin":
            if let index, let on = info?["on"] as? Bool { onPin(index, on) }
        case "image":
            if let index, let type = info?["type"] as? String, let text = info?["data"] as? String, let data = Data(base64Encoded: text) {
                onImage(index, type, data)
            }
        case "twin": onTwin()
        case "remoteImages":
            if let index = value as? Int { onRemoteImages(index) }
        #if DEBUG
        case "log": print("editor:", value ?? "")
        #endif
        default: break
        }
    }
}

/// Without the grey bar iOS puts above the keyboard for web pages: the editor has its own toolbar.
final class BareWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        Self.letPagesOpenTheKeyboard()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// WebKit only opens the keyboard after a tap in the page. The first field of a new note should be ready to type in,
    /// so focus set by our own script counts as a tap. Does nothing if a future WebKit renames or changes the method.
    private static var isPatched = false
    private static func letPagesOpenTheKeyboard() {
        guard !isPatched else { return }
        isPatched = true
        let selector = sel_getUid("_elementDidFocus:userIsInteracting:blurPreviousNode:activityStateChanges:userObject:")
        guard let content = NSClassFromString("WKContentView"), let method = class_getInstanceMethod(content, selector) else { return }
        let kinds = (2..<method_getNumberOfArguments(method)).map { i in
            let kind = method_copyArgumentType(method, i)
            defer { free(kind) }
            return kind.map { String(cString: $0) } ?? ""
        }
        guard kinds.count == 5, kinds[0].contains("^"), kinds[1] == "B", kinds[2] == "B", kinds[3].contains("ActivityState"), kinds[4] == "@" else { return }
        // The fourth is a set of flags. As a plain number it goes through untouched.
        typealias Original = @convention(c) (AnyObject, Selector, UnsafeRawPointer, Bool, Bool, UInt, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let patched: @convention(block) (AnyObject, UnsafeRawPointer, Bool, Bool, UInt, AnyObject?) -> Void = { me, info, byUser, blur, changes, object in
            let isEditor = (me as? UIView)?.superview?.superview is BareWebView
            original(me, selector, info, byUser || isEditor, blur, changes, object)
        }
        method_setImplementation(method, imp_implementationWithBlock(patched))
    }
}

struct EditorWebView: UIViewRepresentable {
    let page: EditorPage
    func makeUIView(context: Context) -> WKWebView { page.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

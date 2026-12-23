import SafariServices
import SwiftUI
import WebKit
import YodCore

extension AppModel {
    /// What plain cards lie on (see card.js). A screen wears it until a card is there, so its colour doesn't change then.
    var paper: Color {
        guard settings.refineCards else { return Color(.systemBackground) }
        return isNight ? Color(red: 23 / 255, green: 22 / 255, blue: 28 / 255) : Color(red: 251 / 255, green: 250 / 255, blue: 247 / 255)
    }
}

/// Owns the web view that shows cards. One instance is kept for a whole study session, so cards appear at once.
@Observable
final class CardPage: NSObject {
    enum Side: String { case question, answer }

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let site: LocalSite
    /// The colour behind the card, taken from its template so the whole screen can match.
    private(set) var background: Color?
    private(set) var backgroundIsDark = false
    private(set) var shownSerial = 0

    @ObservationIgnored var onTap: (CGPoint) -> Void = { _ in }
    @ObservationIgnored var onPlay: (Side, Int) -> Void = { _, _ in }
    @ObservationIgnored var onSubmitTyped: () -> Void = {}
    @ObservationIgnored var onShown: (Side) -> Void = { _ in }
    @ObservationIgnored var onReload: () -> Void = {}

    // Starting the web process is the slow part. A page made in advance shows the first card of a session at once.
    private static var spare: CardPage?
    static func prepare(engine: Engine, media: URL) { if spare == nil { spare = CardPage(engine: engine, media: media) } }
    static func next(engine: Engine, media: URL) -> CardPage {
        defer { spare = nil }
        return spare ?? CardPage(engine: engine, media: media)
    }

    private struct Setup: Encodable, Equatable, Sendable {
        var night = false
        var centered = true
        var refined = true
        var scale = 1.0
        var top = 0.0
        var bottom = 0.0
    }

    @ObservationIgnored private var setup = Setup()
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var waiting: [() async -> Void] = []
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private let touches = TouchClock()
    @ObservationIgnored private var voice: PageVoice?

    /// A quiet page keeps to itself what scripts on its cards want to say.
    init(engine: Engine, media: URL, isQuiet: Bool = false) {
        let config = WKWebViewConfiguration()
        site = LocalSite(engine: engine, media: media)
        config.setURLSchemeHandler(site, forURLScheme: LocalSite.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // What a card stores stays, but away from the browser that is signed in to AnkiWeb.
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "CA4D5000-0000-4000-8000-000000000001")!)
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakMessageHandler(self), name: "yod")
        webView.navigationDelegate = self
        voice = PageVoice(isQuiet: isQuiet) { [weak self] request in
            if let self, let url = request.url { Browser.open(url, asks: !touches.isRecent) }
        }
        webView.uiDelegate = voice
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        webView.allowsLinkPreview = false
        webView.addGestureRecognizer(touches)
        #if DEBUG
        Demo.watch(webView)
        #endif
        load()
    }

    private func load() {
        isLoaded = false
        webView.load(URLRequest(url: LocalSite.url("/_card.html")))
    }

    private func whenLoaded(_ work: @escaping () async -> Void) {
        if isLoaded { Task { await work() } } else { waiting.append(work) }
    }

    /// Something lies on top of the card: a sheet, a question, a web page.
    var isCovered: Bool {
        let owner = sequence(first: webView as UIResponder, next: \.next).first { $0 is UIViewController } as? UIViewController
        return owner?.presentedViewController != nil
    }

    func configure(night: Bool, settings: Settings, scale: Double? = nil, top: Double = 0, bottom: Double = 0) {
        // The page zooms by itself, because pageZoom makes it wider than the screen. A CSS pixel is then no longer a point.
        let scale = scale ?? settings.cardScale
        let new = Setup(night: night, centered: settings.centerCards, refined: settings.refineCards, scale: scale, top: top / scale, bottom: bottom / scale)
        webView.scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        guard new != setup else { return }
        setup = new
        if isLoaded { Task { await webView.run("yodCard.setup", new) } }
    }

    func showQuestion(_ card: RenderedCard) {
        serial += 1
        let serial = serial, style = bodyClass(card)
        whenLoaded { [webView] in await webView.run("yodCard.question", card.question, card.answer, style, serial) }
    }

    func showAnswer(_ html: String, of card: RenderedCard) {
        serial += 1
        let serial = serial, style = bodyClass(card)
        whenLoaded { [webView] in
            await webView.run("yodCard.blur")
            await webView.run("yodCard.answer", html, style, serial)
        }
    }

    /// Let the collection's own scheduling script adjust what each answer does. Returns what it hands back.
    func runScheduling(_ script: String, statesWithContext: Data, key: String) async throws -> Data? {
        if !isLoaded { await withCheckedContinuation { done in waiting.append { done.resume() } } }
        var reply: Data?
        site.answers = ["getSchedulingStatesWithContext": { _ in statesWithContext },
                        "setSchedulingStates": { reply = $0; return Data() }]
        defer { site.answers = [:] }
        // On lines of its own, because a script may end with a comment.
        _ = try await webView.callAsyncJavaScript("""
            await anki.mutateNextCardStates("\(key)", async (states, customData, ctx) => {
            \(script)
            });
            """, contentWorld: .page)
        return reply
    }

    func typedAnswer() async -> String? { await webView.ask("yodCard.typed") }
    func markPlaying(_ side: Side, _ index: Int?) {
        guard isLoaded else { return }
        Task { await webView.run("yodCard.playing", side == .question ? "q" : "a", index ?? -1) }
    }

    private func bodyClass(_ card: RenderedCard) -> String {
        "card card\(card.ordinal + 1)" + (setup.night ? " nightMode night_mode" : "")
    }
}

extension CardPage: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let value = body["value"]
        switch type {
        case "tap":
            guard let point = value as? [String: Double] else { return }
            onTap(CGPoint(x: point["x"] ?? 0.5, y: point["y"] ?? 0.5))
        case "shown":
            guard let info = value as? [String: Any], let number = info["serial"] as? Int else { return }
            if let rgb = info["background"] as? [Double], rgb.count >= 3, rgb.count == 3 || rgb[3] > 0 {
                background = Color(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255)
                backgroundIsDark = 0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2] < 128
            }
            shownSerial = number
            if number == serial, let side = (info["side"] as? String).flatMap(Side.init) { onShown(side) }
        case "command":
            guard let command = value as? String else { return }
            if command == "ans" { onSubmitTyped() }
            let parts = command.split(separator: ":")
            if parts.count == 3, parts[0] == "play", let index = Int(parts[2]) {
                onPlay(parts[1] == "q" ? .question : .answer, index)
            }
        #if DEBUG
        case "log": print("card page:", value ?? "")
        #endif
        default: break
        }
    }
}

extension CardPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            await webView.run("yodCard.setup", setup)
            isLoaded = true
            let work = waiting
            waiting = []
            for job in work { await job() }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.targetFrame?.isMainFrame == false { return .allow } // an embedded video, for example
        if url.scheme == LocalSite.scheme {
            // Only the page itself, once, or a link to a place inside it such as href="#". No card may leave it.
            return url.path() == "/_card.html" && (!isLoaded || url.fragment() != nil) ? .allow : .cancel
        }
        if action.navigationType == .linkActivated { Browser.open(url, asks: !touches.isRecent) }
        return .cancel
    }

    /// iOS stops the web process when memory is short. Load the page again; the study screen redraws its card.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        load()
        onReload()
    }
}

/// Knows when the card was last touched, and takes no part in what the touch does.
private final class TouchClock: UIGestureRecognizer {
    private var last = ContinuousClock.Instant?.none
    var isRecent: Bool { last.map { $0.duration(to: .now) < .seconds(1) } ?? false }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { last = .now }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        last = .now
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
}

/// Links from cards open in a sheet over the app, so studying continues where it was.
enum Browser {
    /// Scripts can press links too. With `asks`, or for addresses that lead to other apps, people decide.
    static func open(_ url: URL, asks: Bool = false) {
        guard let scheme = url.scheme?.lowercased() else { return }
        let isWeb = ["http", "https"].contains(scheme)
        if isWeb, !asks { return showPage(url) }
        if isWeb {
            UIAlertController("Open this page?", String(url.absoluteString.prefix(200)), actions: [("Open", { showPage(url) })]).showWhenPossible()
        } else {
            UIAlertController("Open another app?", String(url.absoluteString.prefix(200)), actions: [("Open", {
                UIApplication.shared.open(url) { opened in
                    if !opened { AppModel.shared.toast = Toast(text: "No app opens “\(scheme)” links", symbol: "questionmark.app", isError: true) }
                }
            })]).showWhenPossible()
        }
    }

    private static func showPage(_ url: URL) { topController?.present(SFSafariViewController(url: url), animated: true) }

    static var topController: UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

struct CardWebView: UIViewRepresentable {
    let page: CardPage
    func makeUIView(context: Context) -> WKWebView { page.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

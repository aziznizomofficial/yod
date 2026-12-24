import SwiftUI
import UIKit

struct Toast: Identifiable, Equatable {
    var id = UUID()
    var text: String
    var symbol = "checkmark.circle.fill"
    /// The step that the Undo button takes back. Without one there is no button.
    var undo: String?
    var isError = false

    /// Seconds. VoiceOver has to read it first, and finding the Undo button takes a while.
    @MainActor var lasts: Double {
        #if DEBUG
        if Demo.isOn, undo == nil { return isError ? 5 : 4 } // a slow test machine needs time to see it
        #endif
        return UIAccessibility.isVoiceOverRunning ? 12 : isError ? 5 : undo != nil ? 6 : 2.4
    }
}

/// Shows short messages. It is a window of its own, so that no sheet can cover them.
final class ToastWindow: UIWindow {
    private var occupied = CGRect.zero

    init(over scene: UIWindowScene, model: AppModel) {
        super.init(windowScene: scene)
        windowLevel = .normal + 1
        let host = UIHostingController(rootView: ToastView { [weak self] in self?.occupied = $0 }.environment(model))
        host.view.backgroundColor = .clear
        rootViewController = host
        isHidden = false
    }

    required init?(coder: NSCoder) { nil }

    /// Everything beside the message belongs to the app underneath, and so does the keyboard.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { occupied.contains(point) }
    override var canBecomeKey: Bool { false }

    /// Opens the window as soon as the app has one.
    struct Anchor: UIViewRepresentable {
        var model: AppModel
        func makeUIView(context: Context) -> AnchorView { AnchorView(model) }
        func updateUIView(_ view: AnchorView, context: Context) {}
    }

    final class AnchorView: UIView {
        private let model: AppModel
        private var toasts: ToastWindow?

        init(_ model: AppModel) {
            self.model = model
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if toasts == nil, let scene = window?.windowScene { toasts = ToastWindow(over: scene, model: model) }
        }
    }
}

/// The message at the bottom, with Undo where it makes sense.
private struct ToastView: View {
    var occupies: (CGRect) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let toast = model.toast {
                HStack(spacing: 10) {
                    Image(systemName: toast.symbol).foregroundStyle(toast.isError ? .orange : Palette.accent)
                    Text(toast.text).font(.subheadline.weight(.medium)).lineLimit(3)
                    if let step = toast.undo {
                        Button("Undo") { Task { await model.undo(step) } }.font(.subheadline.bold()).padding(.leading, 4)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
                .onTapGesture { model.toast = nil }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { occupies($0) }
                .onDisappear { if model.toast == nil { occupies(.zero) } }
                .padding(.horizontal, 20).padding(.bottom, 74)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
                .task(id: toast.id) {
                    AccessibilityNotification.Announcement(toast.text).post()
                    try? await Task.sleep(for: .seconds(toast.lasts))
                    if !Task.isCancelled, model.toast?.id == toast.id { model.toast = nil }
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: model.toast)
        .tint(Palette.accent)
        .preferredColorScheme(model.settings.appearance.scheme)
    }
}

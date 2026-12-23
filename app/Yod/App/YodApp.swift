import SwiftUI
import YodCore

@main
struct YodApp: App {
    @Environment(\.scenePhase) private var phase
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(model.settings.appearance.scheme)
                .tint(Palette.accent)
                .onOpenURL { model.handle($0) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: Task { await model.becameActive() }
            case .background: Refresher.finishInBackground { await model.enteredBackground() }
            default: break
            }
        }
        .backgroundTask(.appRefresh(Refresher.id)) { await Refresher.run() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .opening:
                Color(.systemGroupedBackground).ignoresSafeArea()
            case .failed(let message):
                ContentUnavailableView {
                    Label("Your collection did not open", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await model.retryOpen() } }.buttonStyle(.glassProminent)
                    Text("Backups are in Files › On My iPhone › Yod › Backups.").font(.footnote).foregroundStyle(.secondary)
                }
            case .ready:
                MainTabs()
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .fullScreenCover(item: $model.study) { StudyView(app: model, deck: $0.deck).modifier(ToastHost()) }
        .sheet(item: $model.adding) { NoteEditorView(mode: .add(deck: $0.deck, fields: $0.fields)) }
        .sheet(item: $model.importing) { ImportView(request: $0) }
        .modifier(ToastHost())
        .task { await model.open() }
    }
}

struct MainTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Study", systemImage: "rectangle.on.rectangle.angled", value: AppModel.Tab.study) { HomeView() }
            Tab("Discover", systemImage: "square.and.arrow.down.on.square", value: AppModel.Tab.discover) { DiscoverView() }
            Tab("Stats", systemImage: "chart.bar.xaxis", value: AppModel.Tab.stats) { StatsView() }
            Tab("Browse", systemImage: "magnifyingglass", value: AppModel.Tab.browse, role: .search) { BrowseView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: Binding(get: { !model.settings.welcomed }, set: { model.settings.welcomed = !$0 })) { WelcomeView() }
        .conflictDialog(model.sync)
    }
}

/// Short messages at the bottom, with Undo where it makes sense.
struct ToastHost: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = model.toast {
                HStack(spacing: 10) {
                    Image(systemName: toast.symbol).foregroundStyle(toast.isError ? .orange : Palette.accent)
                    Text(toast.text).font(.subheadline.weight(.medium)).lineLimit(3)
                    if toast.canUndo {
                        Button("Undo") { Task { await model.undo() } }.font(.subheadline.bold()).padding(.leading, 4)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
                .padding(.horizontal, 20).padding(.bottom, 74)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture { model.toast = nil }
                .id(toast.id)
                .task {
                    AccessibilityNotification.Announcement(toast.text).post()
                    try? await Task.sleep(for: .seconds(toast.isError ? 5 : toast.canUndo ? 4 : 2.4))
                    if !Task.isCancelled, model.toast?.id == toast.id { model.toast = nil }
                }
            }
        }
        .animation(.snappy(duration: 0.3), value: model.toast)
    }
}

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
    @Environment(\.colorScheme) private var scheme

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
                    Button("Try again") { Task { await model.retryOpen() } }.prominent()
                    Text("Backups are in Files › On My iPhone › Yod › Backups.").font(.footnote).foregroundStyle(.secondary)
                }
            case .ready:
                MainTabs()
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .fullScreenCover(item: $model.study) { StudyView(deck: $0.deck) }
        .sheet(item: $model.adding) { NoteEditorView(mode: .add(deck: $0.deck, like: $0.like)) }
        .sheet(item: $model.importing) { ImportView(request: $0) }
        .background(ToastWindow.Anchor(model: model))
        .onChange(of: scheme, initial: true) { model.isNight = scheme == .dark }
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
    }
}

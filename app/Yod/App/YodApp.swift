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
            case .failed(let message): TroubleView(message: message)
            case .ready:
                MainTabs()
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .fullScreenCover(item: $model.study) { StudyView(deck: $0.deck) }
        .sheet(item: $model.adding) { NoteEditorView(mode: .add(deck: $0.deck, like: $0.like)) }
        .sheet(item: $model.importing) { ImportView(request: $0) }
        .background(ToastWindow.Anchor(model: model))
        // A tap on a number selects all of it, so that typing replaces it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard let field = note.object as? UITextField, [.numberPad, .decimalPad].contains(field.keyboardType) else { return }
            Task { field.selectAll(nil) }
        }
        .onChange(of: scheme, initial: true) { model.isNight = scheme == .dark }
        .task { await model.open() }
    }
}

/// The collection does not open. The way out is another copy of it.
private struct TroubleView: View {
    var message: String
    @Environment(AppModel.self) private var model
    @State private var choice: Choice?

    private enum Choice {
        case ankiWeb, backup(Backups.Item), empty

        var question: String {
            switch self {
            case .ankiWeb: "Get your cards from AnkiWeb?"
            case .backup(let item): "Go back to \(TroubleView.name(item))?"
            case .empty: "Start with an empty collection?"
            }
        }
        var answer: String {
            switch self {
            case .ankiWeb: "Get them"
            case .backup: "Restore this backup"
            case .empty: "Start empty"
            }
        }
        var consequence: String {
            switch self {
            case .ankiWeb: "Whatever was not synced yet will be missing. "
            case .backup: "Whatever you did after that will be missing. "
            case .empty: ""
            }
        }
    }

    var body: some View {
        ContentUnavailableView {
            Label("Your collection did not open", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            VStack(spacing: 12) {
                Button { Task { await model.retryOpen() } } label: { Text("Try again").font(.headline).frame(minWidth: 220, minHeight: 32) }.prominent()
                Menu {
                    if model.sync.account != nil {
                        Button("Get them from AnkiWeb", systemImage: "icloud.and.arrow.down") { choice = .ankiWeb }
                    }
                    Section("Go back to a backup") {
                        ForEach(model.backups.list().prefix(8)) { item in
                            Button(Self.name(item)) { choice = .backup(item) }
                        }
                    }
                    Button("Start with an empty collection") { choice = .empty }
                } label: { Text("Restore my cards").font(.headline).frame(minWidth: 220, minHeight: 32) }
                    .buttonStyle(.glass)
                    .menuOrder(.fixed)
            }
            .padding(.top, 8)
        }
        .confirmationDialog(choice?.question ?? "", isPresented: isSet($choice), titleVisibility: .visible, presenting: choice) { choice in
            Button(choice.answer, role: .destructive) {
                Task {
                    switch choice {
                    case .ankiWeb: await model.recover(from: nil, thenSync: true)
                    case .backup(let item): await model.recover(from: item.url)
                    case .empty: await model.recover(from: nil)
                    }
                }
            }
        } message: { Text($0.consequence + "The file that does not open is kept, in Files › On My iPhone › Yod › Backups.") }
    }

    fileprivate static func name(_ item: Backups.Item) -> String { item.date.formatted(date: .abbreviated, time: .shortened) }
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

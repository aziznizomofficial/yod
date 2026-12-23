import SwiftUI
import YodCore

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @State private var sheet: Sheet?
    @State private var renaming: DeckNode?
    @State private var deleting: DeckNode?
    @State private var creating: NewDeck?
    @State private var name = ""

    enum Sheet: Identifiable {
        case settings, options(Int64), customStudy(Int64), filtered(Int64), export(Int64?), account
        var id: String { "\(self)" }
    }
    struct NewDeck: Identifiable { var id = UUID(); var parent: String? }

    var body: some View {
        NavigationStack {
            List {
                if hasCards || app.activity.longestStreak > 0 {
                    Section { TodayCard() }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                if let end = Signature.expires, end.timeIntervalSinceNow < 36 * 3600 { Section { RenewRow(end: end) } }
                if app.sync.isBusy || app.sync.mediaStatus != nil || failure != nil { Section { SyncRow() } }
                decks
            }
            .listSectionSpacing(16)
            .navigationTitle("Study")
            .toolbar { toolbar }
            .refreshable { app.sync.account == nil ? await app.refresh() : await app.sync.sync(media: app.settings.syncMedia) }
        }
        .task(id: app.study == nil) {
            guard app.study == nil, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            CardPage.prepare(engine: app.engine, media: app.files.media)
        }
        .sheet(item: $sheet, content: sheetView)
        .onChange(of: app.tab) { if app.tab != .study { sheet = nil } } // a page in the sheet led to another tab
        .alert("Rename deck", isPresented: isSet($renaming)) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename() }
        } message: { Text("Use :: to put a deck inside another, like Arabic::Book 1.") }
        .alert(creating?.parent.map { "New deck in \($0)" } ?? "New deck", isPresented: isSet($creating)) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        }
        .confirmationDialog(deleting.map { "Delete “\($0.name)” with its \($0.cards.named("card"))?" } ?? "", isPresented: isSet($deleting), titleVisibility: .visible) {
            Button("Delete deck", role: .destructive) { if let deleting { delete(deleting) } }
        }
    }

    private var failure: String? { if case .failed(let text) = app.sync.state { text } else { nil } }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { sheet = .settings }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                if app.sync.account != nil {
                    Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { Task { await app.sync.sync(media: app.settings.syncMedia) } }
                } else {
                    Button("Sign in to sync", systemImage: "person.crop.circle") { sheet = .account }
                }
                Button("New deck", systemImage: "folder.badge.plus") { start(creating: nil) }
                Button("New filtered deck", systemImage: "line.3.horizontal.decrease.circle") { sheet = .filtered(0) }
                Button("Undo last change", systemImage: "arrow.uturn.backward") { Task { await app.undo() } }
                Button("Export…", systemImage: "square.and.arrow.up") { sheet = .export(nil) }
            }
            Button("Add note", systemImage: "plus") { app.adding = .init(deck: nil) }
        }
    }

    // MARK: Decks

    private var isTree: Bool { app.decks.contains { !$0.children.isEmpty } }
    private var hasCards: Bool { app.allDecks.contains { $0.cards > 0 } }

    @ViewBuilder private var decks: some View {
        if !hasCards {
            Section {
                ContentUnavailableView {
                    Label("No cards yet", systemImage: "rectangle.stack.badge.plus")
                } description: {
                    Text("Bring your collection over from AnkiWeb, get a ready-made deck, or write your first card.")
                } actions: {
                    VStack(spacing: 12) {
                        if app.sync.account == nil {
                            Button { sheet = .account } label: { Text("Sign in to AnkiWeb").font(.headline).frame(minWidth: 220, minHeight: 32) }.prominent()
                        }
                        Button { app.tab = .discover } label: { Text("Find a deck").font(.headline).frame(minWidth: 220, minHeight: 32) }.buttonStyle(.glass)
                        Button { app.adding = .init(deck: nil) } label: { Text("Write a card").font(.headline).frame(minWidth: 220, minHeight: 32) }.buttonStyle(.glass)
                    }
                    .padding(.top, 8)
                }
                .padding(.top, 60)
            }
            .listRowBackground(Color.clear)
        }
        // A new collection holds one empty deck, which says nothing.
        if hasCards || app.allDecks.count > 1 { Section {
            ForEach(app.decks.flatMap { $0.visible() }, id: \.deck.id) { row in
                Button { Task { await app.startStudying(row.deck.id) } } label: { DeckRow(deck: row.deck, depth: row.depth, isTree: isTree) }
                    .buttonStyle(.plain)
                    .contextMenu { menu(row.deck) }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button("Add", systemImage: "plus") { app.adding = .init(deck: row.deck.id) }.tint(Palette.accent)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = row.deck }.tint(.red)
                        if !row.deck.isFiltered { Button("Options", systemImage: "slider.horizontal.3") { sheet = .options(row.deck.id) }.tint(.gray) }
                    }
            }
        } header: {
            if !app.decks.isEmpty { Text("Decks") }
        } }
    }

    @ViewBuilder private func menu(_ deck: DeckNode) -> some View {
        Button("Add note", systemImage: "plus") { app.adding = .init(deck: deck.id) }
        Button("Browse cards", systemImage: "magnifyingglass") { browse(deck) }
        if deck.isFiltered {
            Button("Rebuild", systemImage: "arrow.clockwise") { Task { await app.change("Deck rebuilt") { try $0.rebuildFilteredDeck(.init(deck.id)) } } }
            Button("Send cards home", systemImage: "tray.and.arrow.up") { Task { await app.change("Cards went home") { try $0.emptyFilteredDeck(.init(deck.id)) } } }
            Button("Edit filter", systemImage: "line.3.horizontal.decrease.circle") { sheet = .filtered(deck.id) }
        } else {
            Button("Study more", systemImage: "plus.square.on.square") { sheet = .customStudy(deck.id) }
            Button("Options", systemImage: "slider.horizontal.3") { sheet = .options(deck.id) }
            Button("New deck inside", systemImage: "folder.badge.plus") { start(creating: deck.fullName) }
        }
        Button("Rename or move", systemImage: "pencil") { name = deck.fullName; renaming = deck }
        Button("Export", systemImage: "square.and.arrow.up") { sheet = .export(deck.id) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = deck }
    }

    @ViewBuilder private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .settings: SettingsView()
        case .options(let id): DeckOptionsView(deck: id)
        case .customStudy(let id): CustomStudyView(deck: id) { deck in Task { await app.startStudying(deck) } }
        case .filtered(let id): FilteredDeckView(deck: id)
        case .export(let id): ExportView(deck: id)
        case .account: NavigationStack { AccountView(isSheet: true) }
        }
    }

    // MARK: Actions

    private func browse(_ deck: DeckNode) {
        app.browseRequest = .deck(deck.fullName)
        app.tab = .browse
    }

    private func start(creating parent: String?) {
        name = ""
        creating = NewDeck(parent: parent)
    }

    private func create() {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return }
        let full = creating?.parent.map { "\($0)::\(clean)" } ?? clean
        Task { await app.change("Deck created") { _ = try $0.deck(named: full) } }
    }

    private func rename() {
        guard let deck = renaming, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        var request = Anki_Decks_RenameDeckRequest()
        request.deckID = deck.id
        request.newName = name
        Task { await app.change("Deck renamed") { [request] in try $0.renameDeck(request) } }
    }

    private func delete(_ deck: DeckNode) {
        var request = Anki_Decks_DeckIds()
        request.dids = [deck.id]
        Task { await app.change("Deck deleted", symbol: "trash.fill") { [request] in try $0.removeDecks(request) } }
    }
}

/// Lets an alert or dialog follow an optional value.
func isSet<T>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

struct DeckRow: View {
    var deck: DeckNode
    var depth: Int
    /// Some deck in the list has decks inside, so every name leaves room for the arrow and they all line up.
    var isTree: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 8) {
            if isTree, deck.children.isEmpty {
                Color.clear.frame(width: 22, height: 1)
            } else if isTree {
                Button {
                    Task { await app.toggleCollapsed(deck) }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold()).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(deck.isCollapsed ? 0 : 90))
                        .frame(width: 22, height: 36)
                        .contentShape(.rect.inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(deck.isCollapsed ? "Show decks inside" : "Hide decks inside")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(deck.name).font(.body.weight(depth == 0 ? .semibold : .regular)).lineLimit(2)
                    .foregroundStyle(deck.isFiltered ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
                if deck.counts.total == 0 {
                    Text(deck.cards == 0 ? "Empty" : "Done for today").font(.footnote).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        count(deck.counts.new, "new", Palette.new)
                        count(deck.counts.learning, "learning", Palette.learning)
                        count(deck.counts.review, "due", Palette.review)
                    }
                    .font(.footnote.monospacedDigit())
                }
            }
            Spacer(minLength: 8)
            if deck.counts.total == 0, deck.cards > 0 {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.review).accessibilityHidden(true)
            } else if deck.counts.total > 0 {
                Text(deck.counts.total, format: .number)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Palette.accent.opacity(0.13), in: .capsule)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, Double(depth) * 18 - (isTree ? 6 : 0))
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Starts studying")
    }

    @ViewBuilder private func count(_ value: Int, _ label: String, _ color: Color) -> some View {
        if value > 0 {
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text("\(value) \(label)").foregroundStyle(.secondary)
            }
        }
    }
}

/// Today at a glance: the goal ring, the week, and the button that continues where you left off.
struct TodayCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 20) {
                GoalRing(value: app.activity.answered, goal: app.settings.dailyGoal, lineWidth: 11).frame(width: 112, height: 112)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "flame.fill").foregroundStyle(app.activity.streak > 0 ? Palette.streak : .secondary)
                        Text(app.activity.streak.named("day")).font(.headline).contentTransition(.numericText())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Streak: \(app.activity.streak.named("day"))")
                    WeekStrip(week: app.activity.week, goal: app.settings.dailyGoal)
                    if app.activity.answered > 0 {
                        Text("\(minutes) today, \(accuracy) right").font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if let deck = app.suggestedDeck {
                Button { Task { await app.startStudying(deck.id) } } label: {
                    HStack {
                        Image(systemName: "play.fill")
                        Text("Continue \(deck.name)").lineLimit(2).multilineTextAlignment(.leading)
                        Spacer()
                        Text(deck.counts.total.named("card")).font(.subheadline.weight(.medium)).monospacedDigit().lineLimit(1).fixedSize()
                    }
                    .font(.headline)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .prominent()
                .controlSize(.large)
            }
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
    }

    private var minutes: String {
        Duration.seconds(app.activity.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
    }
    private var accuracy: String {
        (Double(app.activity.correct) / Double(max(1, app.activity.answered))).formatted(.percent.precision(.fractionLength(0)))
    }
}

struct WeekStrip: View {
    var week: [Int]
    var goal: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(week.enumerated()), id: \.offset) { i, answers in
                let day = Calendar.current.date(byAdding: .day, value: i - 6, to: .now) ?? .now
                VStack(spacing: 5) {
                    Text(day, format: .dateTime.weekday(.narrow)).font(.caption2.weight(i == 6 ? .bold : .regular))
                        .foregroundStyle(i == 6 ? .primary : .secondary)
                    DayMark(share: Double(answers) / Double(max(1, goal)))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Goal reached on \(week.filter { $0 >= goal }.count) of the last 7 days, studied on \(week.filter { $0 > 0 }.count)")
    }
}

/// One day as a small ring, which closes and gets a tick when the goal was reached.
struct DayMark: View {
    var share: Double
    private let line = StrokeStyle(lineWidth: 2.5, lineCap: .round)

    var body: some View {
        ZStack {
            if share >= 1 {
                Circle().fill(Palette.button)
                Image(systemName: "checkmark").font(.system(size: 8, weight: .black)).foregroundStyle(.white)
            } else {
                Circle().inset(by: 1.25).stroke(Color(.tertiarySystemFill), style: line)
                if share > 0 { Circle().inset(by: 1.25).trim(from: 0, to: max(0.06, share)).stroke(Palette.accent, style: line).rotationEffect(.degrees(-90)) }
            }
        }
        .frame(width: 17, height: 17)
    }
}

struct SyncRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.sync.state {
        case .syncing(let text): progress(text)
        case .failed(let text):
            Label { Text(text).font(.subheadline) } icon: { Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange) }
        default:
            if let media = app.sync.mediaStatus { progress(media.isEmpty ? "Syncing media…" : "Media: \(media)") }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Stop") { Task { await app.sync.cancel() } }.font(.subheadline)
        }
    }
}

/// The last day of a copy signed with a free Apple ID.
private struct RenewRow: View {
    var end: Date
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("Yod opens until \(end.formatted(.dateTime.weekday(.wide).hour().minute()))").font(.subheadline.weight(.semibold))
                Text("A free Apple ID signs an app for seven days. Connect this iPhone to your Mac and run deploy/install.sh again. Your cards stay.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange) }
    }
}

import SwiftUI
import YodCore

struct BackupsView: View {
    @Environment(AppModel.self) private var app
    @State private var items: [Backups.Item] = []
    @State private var isWorking = false
    @State private var restoring: Backups.Item?

    var body: some View {
        List {
            Section {
                Button { Task { await backUp() } } label: { HStack { Text("Back up now"); Spacer(); if isWorking { ProgressView() } } }.disabled(isWorking)
            } footer: { Text("Yod also makes one by itself after studying and before anything is replaced. They are in Files, On My iPhone, Yod, Backups. Pictures and sound are not in them.") }
            ForEach(days, id: \.date) { day in
                Section(Self.name(day.date)) { ForEach(day.items, content: row) }
            }
        }
        .navigationTitle("Backups")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: app.changes) { items = app.backups.list() }
        .confirmationDialog(restoring.map { "Go back to \($0.date.formatted(date: .abbreviated, time: .shortened))?" } ?? "", isPresented: isSet($restoring), titleVisibility: .visible) {
            Button("Restore this backup", role: .destructive) { if let restoring { Task { await restore(restoring) } } }
        } message: { Text("Everything changed since then is undone. The present state is backed up first, so you can come back to it.") }
    }

    private var days: [(date: Date, items: [Backups.Item])] {
        Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }.map { ($0.key, $0.value) }.sorted { $0.date > $1.date }
    }

    private static func name(_ day: Date) -> String {
        switch day.daysFromToday() {
        case 0: "Today"
        case -1: "Yesterday"
        case -6 ..< -1: day.formatted(.dateTime.weekday(.wide))
        default: day.dayText()
        }
    }

    private func row(_ item: Backups.Item) -> some View {
        Button { restoring = item } label: {
            HStack(spacing: 10) {
                Text(item.date, format: .dateTime.hour().minute()).foregroundStyle(Color.primary).monospacedDigit()
                Spacer()
                Text(item.size.formatted(.byteCount(style: .file))).font(.subheadline).foregroundStyle(Color.secondary)
                Image(systemName: "clock.arrow.circlepath")
            }
        }
        .accessibilityLabel("Backup from \(item.date.formatted(date: .abbreviated, time: .shortened))")
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { app.backups.delete(item); items = app.backups.list() }.tint(.red)
            Button("Share", systemImage: "square.and.arrow.up") { Share.present(item.url) }
        }
    }

    private func backUp() async {
        isWorking = true
        defer { isWorking = false }
        do { try await app.backups.create(force: true); items = app.backups.list(); app.toast = Toast(text: "Backed up") } catch { app.show(error) }
    }

    private func restore(_ item: Backups.Item) async {
        isWorking = true
        defer { isWorking = false }
        do { try await app.replaceCollection(with: item.url); app.toast = Toast(text: "Backup restored") } catch { app.show(error) }
    }
}

struct MaintenanceView: View {
    @Environment(AppModel.self) private var app
    @State private var working: Job?
    @State private var progress: String?
    @State private var database: String?
    @State private var media: Anki_Media_CheckMediaResponse?
    @State private var empty: Anki_CardRendering_EmptyCardsReport?
    @State private var twins: [Int64]?
    @State private var emptiesBin = false
    private enum Job { case database, media, twins, empty }

    var body: some View {
        List {
            Section {
                job(.database, "Check the database", "stethoscope") { await checkDatabase() }
                if let database { Text(database).font(.subheadline).foregroundStyle(.secondary) }
            } footer: { Text("Finds and repairs damage. Worth doing when something looks wrong.") }
            Section {
                job(.media, "Check pictures and sound", "photo.on.rectangle") { await checkMedia() }
                if let media {
                    if media.unused.isEmpty, media.missing.isEmpty { Text("Every file is used and none is missing.").font(.subheadline).foregroundStyle(.secondary) }
                    if !media.unused.isEmpty {
                        DisclosureGroup("\(media.unused.count.named("file")) no card uses") { ForEach(media.unused.prefix(200), id: \.self) { Text($0).font(.footnote) } }
                        Button("Move them to the bin", role: .destructive) { Task { await trash(media.unused) } }
                    }
                    if !media.missing.isEmpty {
                        DisclosureGroup(media.missing.count.named("missing file")) { ForEach(media.missing.prefix(200), id: \.self) { Text($0).font(.footnote) } }
                        if !media.missingMediaNotes.isEmpty {
                            Button("Tag their notes “missing-media”") {
                                var request = Anki_Tags_NoteIdsAndTagsRequest()
                                request.noteIds = media.missingMediaNotes
                                request.tags = "missing-media"
                                Task { await app.change("\(media.missingMediaNotes.count.named("note")) tagged") { [request] in _ = try $0.addNoteTags(request) } }
                            }
                        }
                    }
                    if media.haveTrash {
                        Button("Bring back files from the bin") { bin("Files are back") { try $0.restoreTrash() } }
                        Button("Empty the bin", role: .destructive) { emptiesBin = true }
                    }
                }
            }
            Section {
                job(.twins, "Find notes you have twice", "doc.on.doc") { await findTwins() }
                if let twins {
                    if twins.isEmpty { Text("There are none.").font(.subheadline).foregroundStyle(.secondary) } else {
                        Button("Show \(twins.count.named("note"))") { app.browse(.twins(twins)) }
                    }
                }
            } footer: { Text("Notes that begin with the same text, whatever deck they are in.") }
            Section {
                job(.empty, "Find empty cards", "rectangle.dashed") { await findEmpty() }
                if let empty {
                    let cards = empty.notes.flatMap(\.cardIds)
                    if cards.isEmpty { Text("There are none.").font(.subheadline).foregroundStyle(.secondary) } else {
                        Button("Delete \(cards.count.named("empty card"))", role: .destructive) { Task { await delete(empty) } }
                    }
                }
            } footer: { Text("Cards with nothing on the front, left over when a note or its type was changed. Notes themselves are kept.") }
        }
        .navigationTitle("Check and clean")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete the files in the bin for good?", isPresented: $emptiesBin, titleVisibility: .visible) {
            Button("Empty the bin", role: .destructive) { bin("Bin emptied") { try $0.emptyTrash() } }
        }
    }

    private func job(_ id: Job, _ title: String, _ symbol: String, _ work: @escaping () async -> Void) -> some View {
        Button {
            Task {
                working = id
                await withProgress(work)
                working = nil
            }
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if working == id { if let progress { Text(progress).font(.footnote).foregroundStyle(.secondary).monospacedDigit() }; ProgressView() }
            }
        }
        .disabled(working != nil)
    }

    private func withProgress(_ work: () async -> Void) async {
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let value = try? await app.engine.performNow { try $0.latestProgress() }.value
                guard !Task.isCancelled else { return }
                switch value {
                case .mediaCheck(let text): progress = text.strippingIsolates
                case .databaseCheck(let check) where check.stageTotal > 0: progress = "\(check.stageCurrent) of \(check.stageTotal)"
                default: progress = nil
                }
            }
        }
        await work()
        watch.cancel()
        progress = nil
    }

    private func checkDatabase() async {
        do {
            let problems = try await app.engine.perform { try $0.checkDatabase().problems.map(\.strippingIsolates) }
            database = problems.isEmpty ? "Everything is in order." : problems.joined(separator: "\n")
            await app.refresh()
        } catch { app.show(error) }
    }

    private func checkMedia() async { do { media = try await app.engine.perform { try $0.checkMedia() } } catch { app.show(error) } }

    private func trash(_ names: [String]) async {
        var request = Anki_Media_TrashMediaFilesRequest()
        request.fnames = names
        do {
            try await app.engine.perform { [request] in try $0.trashMediaFiles(request) }
            app.toast = Toast(text: "\(names.count.named("file")) moved to the bin", symbol: "trash.fill")
            await checkMedia()
        } catch { app.show(error) }
    }

    private func bin(_ message: String, _ work: @escaping @Sendable (Engine) throws -> Void) {
        Task {
            do { try await app.engine.perform(work); app.toast = Toast(text: message); await checkMedia() } catch { app.show(error) }
        }
    }

    private func findTwins() async { do { twins = try await app.engine.perform { try $0.twins() } } catch { app.show(error) } }
    private func findEmpty() async { do { empty = try await app.engine.perform { try $0.getEmptyCards() } } catch { app.show(error) } }

    /// Deleting the last card of a note would delete the note, so one card of such a note always stays.
    private func delete(_ report: Anki_CardRendering_EmptyCardsReport) async {
        var request = Anki_Cards_RemoveCardsRequest()
        request.cardIds = report.notes.flatMap { $0.willDeleteNote ? Array($0.cardIds.dropFirst()) : $0.cardIds }
        guard !request.cardIds.isEmpty else { return app.show(PlainError("Each of these notes has only this one card. Open them in Browse to fix or delete them.")) }
        if await app.change("\(request.cardIds.count.named("card")) deleted", symbol: "trash.fill", { [request] in _ = try $0.removeCards(request) }) { await findEmpty() }
    }
}

struct TagsView: View {
    @Environment(AppModel.self) private var app
    @State private var tags: [String] = []
    @State private var search = ""
    @State private var renaming: String?
    @State private var name = ""

    var body: some View {
        List {
            ForEach(tags.filter { search.isEmpty || $0.localizedStandardContains(search) }, id: \.self) { tag in
                Button(tag.replacing("::", with: " › ")) { app.browse(.tag(tag)) }
                    .foregroundStyle(Color.primary)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { remove(tag) }.tint(.red)
                        Button("Rename", systemImage: "pencil") { name = tag; renaming = tag }.tint(.gray)
                    }
            }
        }
        .overlay { if tags.isEmpty { ContentUnavailableView("No tags yet", systemImage: "tag", description: Text("Add tags to notes to find them again.")) } }
        .searchable(text: $search)
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Remove unused") { Task { await app.change("Unused tags removed") { _ = try $0.clearUnusedTags() } } } }
        .task(id: app.changes) { tags = (try? await app.engine.perform { try $0.allTags().vals }) ?? [] }
        .alert("Rename tag", isPresented: isSet($renaming)) {
            TextField("Name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                guard let old = renaming else { return }
                var request = Anki_Tags_RenameTagsRequest()
                request.currentPrefix = old
                request.newPrefix = name.trimmingCharacters(in: .whitespaces).replacing(" ", with: "_")
                guard !request.newPrefix.isEmpty else { return }
                Task { await app.change("Tag renamed") { [request] in _ = try $0.renameTags(request) } }
            }
        } message: { Text("Tags inside it move along.") }
    }

    private func remove(_ tag: String) {
        Task { await app.change("Tag removed", symbol: "trash.fill") { _ = try $0.removeTags(.init(tag)) } }
    }
}

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import YodCore

struct NoteEditorView: View {
    var onSaved: () -> Void = {}
    private let mode: NoteEditorModel.Mode
    @State private var model: NoteEditorModel?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(mode: NoteEditorModel.Mode, onSaved: @escaping () -> Void = {}) {
        self.mode = mode
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            if let model {
                EditorScreen(model: model, onSaved: onSaved)
            } else {
                Color(.systemGroupedBackground).ignoresSafeArea()
            }
        }
        .task {
            if model == nil { model = NoteEditorModel(app: app, mode: mode) }
            await model?.load(night: scheme == .dark)
        }
        .onChange(of: scheme) { model?.theme(night: scheme == .dark) }
    }
}

private struct EditorScreen: View {
    @Bindable var model: NoteEditorModel
    var onSaved: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var sheet: Sheet?
    @State private var photo: PhotosPickerItem?
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var confirmsDelete = false
    @State private var confirmsDiscard = false
    @State private var addedCount = 0
    @State private var hasKeyboard = false
    @Environment(\.verticalSizeClass) private var height

    enum Sheet: Identifiable {
        case deck, tags, preview, camera, recorder, drawing, speech(String), lookup(String), occlusion(OcclusionView.Mode), changeType, edit(Int64), info(Int64), bulk
        var id: String { "\(self)" }
    }

    var body: some View {
        VStack(spacing: 0) {
            if height == .regular || !hasKeyboard { header } // sideways, the keyboard leaves room for the text only
            EditorWebView(page: model.page)
                .overlay { if model.isOcclusion { occlusionPrompt } }
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { if model.isLoaded, !model.isOcclusion { EditorToolbar(model: model, open: open) } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in hasKeyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in hasKeyboard = false }
        .navigationTitle(model.isAdding ? "New note" : "Edit note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .interactiveDismissDisabled(!model.isAdding && model.isChanged)
        .sensoryFeedback(trigger: addedCount) { _, _ in app.settings.haptics ? .success : nil }
        .sheet(item: $sheet, content: sheetView)
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                await model.insertImage(data, type: item.supportedContentTypes.first)
            }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.image, .audio, .movie, .svg]) { result in
            guard case .success(let url) = result else { return }
            Task { await attach(url) }
        }
        .confirmationDialog("Delete this note and its \(model.cards.count == 1 ? "card" : "\(model.cards.count) cards")?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete note", role: .destructive) { Task { if await model.delete() { onSaved(); dismiss() } } }
        }
        .confirmationDialog("Leave without saving your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
            Button("Save") { save() }
        }
    }

    // MARK: Parts

    private var header: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if model.isAdding {
                    Menu {
                        ForEach(model.types, id: \.id) { type in
                            Button { Task { await model.setType(type.id) } } label: {
                                if type.id == model.type.id { Label(type.name, systemImage: "checkmark") } else { Text(type.name) }
                            }
                        }
                    } label: { chip(model.type.name, "doc.text") }
                } else {
                    Button { sheet = .changeType } label: { chip(model.type.name, "doc.text") }
                }
                Button { sheet = .deck } label: { chip(app.deck(model.deck)?.name ?? "Default", "rectangle.stack") }
                Button { sheet = .tags } label: {
                    chip(model.note.tags.isEmpty ? "Add tags" : model.note.tags.joined(separator: ", "), "tag")
                }
                if model.hasDuplicate {
                    Button {
                        Task {
                            guard let search = await model.duplicateSearch() else { return }
                            app.browseRequest = .search(search)
                            app.tab = .browse
                            dismiss()
                        }
                    } label: { chip("Show the other one", "doc.on.doc").foregroundStyle(.orange) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ text: String, _ symbol: String) -> some View {
        Label { Text(text).lineLimit(1).frame(maxWidth: 190).fixedSize() } icon: { Image(systemName: symbol).imageScale(.small) }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 13).padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: .capsule)
            .contentShape(.capsule)
    }

    private var occlusionPrompt: some View {
        ContentUnavailableView {
            Label("Hide parts of a picture", systemImage: "rectangle.dashed")
        } description: {
            Text(model.isAdding ? "Pick a diagram or a map, then draw boxes over what you want to remember." : "Change the boxes, the header or the notes of this picture.")
        } actions: {
            if model.isAdding {
                OcclusionPicker { path in sheet = .occlusion(.add(path: path)) }
            } else {
                Button("Edit the picture") { sheet = .occlusion(.edit(note: model.note.id)) }.prominent()
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") { !model.isAdding && model.isChanged ? confirmsDiscard = true : dismiss() }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Preview", systemImage: "eye") {
                model.page.blur()
                sheet = .preview
            }
            .disabled(!model.isLoaded || model.isOcclusion)
            Menu("More", systemImage: "ellipsis") { menu }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.isAdding {
                AddButton(isReady: model.hasContent && !model.isSaving && !model.isOcclusion) { if await model.add() { addedCount += 1 } }
            } else {
                Button("Save", systemImage: "checkmark", action: save).disabled(model.isSaving)
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if model.isAdding {
            Button("Add many at once", systemImage: "square.stack.3d.down.right") { sheet = .bulk }
            if !model.added.isEmpty {
                Menu("Added just now", systemImage: "clock") {
                    ForEach(model.added.prefix(12)) { note in Button(note.title.isEmpty ? "Note" : note.title) { sheet = .edit(note.id) } }
                }
            }
            Button("Clear", systemImage: "eraser") { Task { await model.clear() } }.disabled(!model.hasContent)
        } else {
            if let card = model.cards.first { Button("Card info", systemImage: "info.circle") { sheet = .info(card) } }
            Button("Change note type", systemImage: "arrow.triangle.swap") { sheet = .changeType }
            Button("Copy to a new note", systemImage: "plus.square.on.square") {
                let request = AppModel.AddRequest(deck: model.deck, like: model.note)
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(450)) // one sheet has to leave before the next can come
                    app.adding = request
                }
            }
            Divider()
            Button("Delete note", systemImage: "trash", role: .destructive) { confirmsDelete = true }
        }
    }

    @ViewBuilder private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .deck: DeckPicker(title: "Deck", selected: model.deck) { model.setDeck($0.id) }
        case .tags: TagPicker(title: "Tags", selected: model.note.tags) { model.setTags($0) }
        case .preview: NotePreview(note: model.note, type: model.type)
        case .camera: CameraPicker { data in Task { await model.insertImage(data) } }.ignoresSafeArea()
        case .recorder: RecorderView { file in Task { await model.insert(file) } }
        case .drawing: DrawingView { data in Task { await model.insertImage(data, type: .png) } }
        case .speech(let text): SpeechView(text: text) { file in Task { await model.insert(file) } }
        case .lookup(let text): LookupView(query: text) { found in Task { await model.add(found) } }
        case .occlusion(let mode): OcclusionView(mode: mode, deck: model.deck) {
            onSaved()
            if case .edit = mode { dismiss() } else { addedCount += 1 }
        }
        case .changeType: ChangeNotetypeView(notes: [model.note.id], from: model.type.id) { onSaved(); dismiss() }
        case .edit(let id): NoteEditorView(mode: .edit(note: id))
        case .info(let id): CardInfoView(card: id)
        case .bulk: BulkAddView(deck: model.deck, type: model.type.id)
        }
    }

    // MARK: Actions

    private func save() {
        Task {
            if await model.save() {
                onSaved()
                dismiss()
            }
        }
    }

    private func open(_ tool: EditorToolbar.Tool) {
        Task {
            await model.page.keepCaret()
            switch tool {
            case .photo: picksPhoto = true
            case .file: picksFile = true
            case .camera: sheet = .camera
            case .recorder: sheet = .recorder
            case .drawing: sheet = .drawing
            case .speech: sheet = .speech(await model.page.text())
            case .lookup:
                sheet = .lookup(await model.page.word())
                model.page.blur()
            }
        }
    }

    private func attach(_ url: URL) async {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true {
            await model.insertImage(data, type: type)
        } else {
            await model.insert(.init(name: url.lastPathComponent, data: data, isImage: false))
        }
    }
}

extension String {
    nonisolated var htmlEscaped: String {
        replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\n", with: "<br>")
    }
}

/// The row of tools above the keyboard.
struct EditorToolbar: View {
    enum Tool { case photo, file, camera, recorder, drawing, speech, lookup }
    var model: NoteEditorModel
    var open: (Tool) -> Void
    private var page: EditorPage { model.page }

    var body: some View {
        // Everything fits next to each other on most phones. If not, the row scrolls and fades out at its end.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { tools }.padding(.horizontal, 6).frame(maxWidth: .infinity)
            ScrollView(.horizontal) { HStack(spacing: 0) { tools }.padding(.leading, 6).padding(.trailing, 24) }
                .scrollIndicators(.hidden)
                .mask { HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28) } }
        }
        .frame(height: 50)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }

    @ViewBuilder private var tools: some View {
        if model.isCloze {
            tool("New gap", "rectangle.and.pencil.and.ellipsis") { page.cloze(newGap: true) }
            tool("Same gap", "ellipsis.rectangle") { page.cloze(newGap: false) }
            Divider().frame(height: 22).padding(.horizontal, 2)
        }
        tool("Look up", "character.book.closed") { open(.lookup) }
        tool("Photo", "photo") { open(.photo) }
        tool("Camera", "camera") { open(.camera) }
        tool("Record", "mic") { open(.recorder) }
        tool("Speak the text", "waveform.badge.plus") { open(.speech) }
        letters
        colors
        Menu {
            Button("Draw", systemImage: "scribble.variable") { open(.drawing) }
            Button("File", systemImage: "paperclip") { open(.file) }
            Divider()
            Button("Formula", systemImage: "function") { page.wrap("\\(", "\\)") }
            Button("Formula on its own line", systemImage: "sum") { page.wrap("\\[", "\\]") }
            Divider()
            Button(page.isSource ? "Back to normal editing" : "Edit this field as HTML", systemImage: "chevron.left.forwardslash.chevron.right") { page.toggleSource() }
        } label: { icon("ellipsis", isOn: page.isSource) }
        .accessibilityLabel("More tools")
    }

    /// How the text itself looks.
    private var letters: some View {
        Menu {
            ControlGroup {
                format("Bold", "bold", "bold")
                format("Italic", "italic", "italic")
                format("Underline", "underline", "underline")
            }
            format("Strike through", "strikethrough", "strikeThrough")
            format("Raised", "textformat.superscript", "superscript")
            format("Lowered", "textformat.subscript", "subscript")
            Divider()
            format("List", "list.bullet", "insertUnorderedList")
            format("Numbered list", "list.number", "insertOrderedList")
            Divider()
            Button("Remove formatting", systemImage: "eraser") { page.command("removeFormat") }
        } label: { icon("textformat", isOn: !page.formats.isEmpty) }
        .accessibilityLabel("Format")
    }

    private func format(_ title: String, _ symbol: String, _ command: String) -> some View {
        Toggle(title, systemImage: symbol, isOn: Binding(get: { page.formats.contains(command) }, set: { _ in page.command(command) }))
    }

    private var colors: some View {
        Menu {
            Section("Text") {
                ForEach(Self.palette, id: \.name) { color in
                    Button { page.command("foreColor", color.text) } label: { Label(color.name, systemImage: "circle.fill") }.tint(color.color)
                }
            }
            Section("Behind the text") {
                ForEach(Self.palette, id: \.name) { color in
                    Button { page.command("hiliteColor", color.back) } label: { Label(color.name, systemImage: "highlighter") }.tint(color.color)
                }
            }
        } label: { icon("paintpalette", isOn: false) }
        .accessibilityLabel("Colours")
    }

    private static let palette: [(name: String, text: String, back: String, color: Color)] = [
        ("Red", "#e5484d", "#ffd3d3", .red), ("Orange", "#e07a10", "#ffe0b8", .orange), ("Green", "#2f9e55", "#c9f0d4", .green),
        ("Blue", "#2f7ce0", "#cfe4ff", .blue), ("Violet", "#8e5cf5", "#e4d8ff", .purple),
    ]

    private func tool(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol, isOn: false) }.accessibilityLabel(title)
    }

    private func icon(_ symbol: String, isOn: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

/// Adds what was written, from the navigation bar.
struct AddButton: View {
    var title = "Add"
    var isReady: Bool
    var action: () async -> Void

    var body: some View {
        Button { Task { await action() } } label: {
            Text(title).foregroundStyle(isReady ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary)) // in a bar the system picks black on violet
        }
        .prominent()
        .disabled(!isReady)
    }
}

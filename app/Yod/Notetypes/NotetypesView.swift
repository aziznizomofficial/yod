import SwiftUI
import YodCore

/// The kinds of notes in the collection.
struct NotetypesView: View {
    @Environment(AppModel.self) private var app
    @State private var types: [Anki_Notetypes_NotetypeNameIdUseCount] = []
    @State private var deleting: Anki_Notetypes_NotetypeNameIdUseCount?
    @State private var copying: Anki_Notetypes_NotetypeNameIdUseCount?
    @State private var name = ""

    private static let stock: [(String, Anki_Notetypes_StockNotetype.Kind)] = [
        ("Basic", .basic), ("Basic and reversed", .basicAndReversed), ("Basic, reversed when asked", .basicOptionalReversed),
        ("Basic, type the answer", .basicTyping), ("Cloze (gaps)", .cloze), ("Image occlusion", .imageOcclusion),
    ]

    var body: some View {
        List {
            ForEach(types, id: \.id) { type in
                NavigationLink { NotetypeEditor(id: type.id) { await load() } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(type.name)
                        Text(Int(type.useCount).named("note")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash") { deleting = type }.tint(.red)
                    Button("Copy", systemImage: "plus.square.on.square") { name = type.name + " copy"; copying = type }.tint(.gray)
                }
            }
        }
        .navigationTitle("Note types")
        .toolbar {
            Menu("Add", systemImage: "plus") { ForEach(Self.stock, id: \.0) { title, kind in Button(title) { add(kind) } } }
        }
        .task(id: app.changes) { await load() }
        .confirmationDialog(deleting.map { "Delete “\($0.name)” and its \(Int($0.useCount).named("note"))?" } ?? "", isPresented: isSet($deleting), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let id = deleting?.id else { return }
                Task { await app.change("Note type deleted", symbol: "trash.fill") { try $0.removeNotetype(.init(id)) } }
            }
        } message: { Text("The next sync has to replace the whole collection on AnkiWeb once.") }
        .alert("Copy note type", isPresented: isSet($copying)) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Copy") {
                guard let id = copying?.id else { return }
                let name = name
                Task {
                    await app.change("Note type added") { engine in
                        var type = try engine.getNotetype(.init(id))
                        type.id = 0
                        type.name = name
                        type.config.clearOriginalID()
                        try engine.addNotetype(type)
                    }
                }
            }
        }
    }

    private func load() async { types = (try? await app.engine.perform { try $0.getNotetypeNamesAndCounts().entries }) ?? [] }

    private func add(_ kind: Anki_Notetypes_StockNotetype.Kind) {
        Task {
            await app.change("Note type added") { engine in
                if kind == .imageOcclusion { return _ = try engine.addImageOcclusionNotetype() }
                var stock = Anki_Notetypes_StockNotetype()
                stock.kind = kind
                try engine.addNotetypeLegacy(try engine.getStockNotetypeLegacy(stock))
            }
        }
    }
}

struct NotetypeEditor: View {
    var id: Int64
    var onSaved: () async -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var type = Anki_Notetypes_Notetype()
    @State private var original = Anki_Notetypes_Notetype()
    @State private var adding: Part?
    @State private var newName = ""
    @State private var confirmsSync = false

    enum Part: Identifiable { case field, card; var id: Self { self } }
    private var isCloze: Bool { type.config.kind == .cloze }

    var body: some View {
        Form {
            Section("Name") { TextField("Name", text: $type.name) }
            Section {
                ForEach(type.fields.indices, id: \.self) { i in
                    NavigationLink { FieldForm(field: $type.fields[i], isSortField: sortBinding(i)) } label: {
                        HStack {
                            Text(type.fields[i].name)
                            Spacer()
                            if Int(type.config.sortFieldIdx) == i { Image(systemName: "arrow.up.arrow.down").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Sorts the browser") }
                        }
                    }
                }
                .onMove(perform: moveFields)
                .onDelete(perform: deleteFields)
                Button("Add field", systemImage: "plus") { newName = ""; adding = .field }
            } header: { HStack { Text("Fields"); Spacer(); EditButton().font(.footnote).textCase(nil) } }
            Section {
                ForEach(type.templates.indices, id: \.self) { i in
                    NavigationLink(type.templates[i].name) { TemplateEditor(type: $type, index: i) }
                }
                .onMove { type.templates.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { if type.templates.count > $0.count { type.templates.remove(atOffsets: $0) } }
                .deleteDisabled(type.templates.count < 2)
                if !isCloze { Button("Add card", systemImage: "plus") { newName = "Card \(type.templates.count + 1)"; adding = .card } }
            } header: { Text("Cards") } footer: { Text(isCloze ? "Every gap in a note makes its own card." : "Each entry makes one card from every note.") }
        }
        .navigationTitle(original.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(type != original)
        .interactiveDismissDisabled(type != original)
        .toolbar {
            if type != original {
                ToolbarItem(placement: .cancellationAction) { Button("Undo changes") { type = original } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark") { Task { await check() } } }
            }
        }
        .task {
            let id = id
            guard original.id == 0, let loaded = try? await app.engine.perform({ try $0.getNotetype(.init(id)) }) else { return }
            type = loaded
            original = loaded
        }
        .alert(adding == .card ? "New card" : "New field", isPresented: isSet($adding), presenting: adding) { part in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Add") { part == .card ? addCard() : addField() }
        }
        .confirmationDialog("Adding, removing or reordering fields or cards means the next sync replaces the whole collection on AnkiWeb with this one. Sync your other devices first.",
                            isPresented: $confirmsSync, titleVisibility: .visible) { Button("Save anyway") { Task { await save() } } }
    }

    private func sortBinding(_ i: Int) -> Binding<Bool> {
        Binding(get: { Int(type.config.sortFieldIdx) == i }, set: { type.config.sortFieldIdx = $0 ? UInt32(i) : 0 })
    }

    private func moveFields(_ from: IndexSet, _ to: Int) {
        let sort = type.fields[safe: Int(type.config.sortFieldIdx)]?.name
        type.fields.move(fromOffsets: from, toOffset: to)
        type.config.sortFieldIdx = UInt32(type.fields.firstIndex { $0.name == sort } ?? 0)
    }

    private func deleteFields(_ at: IndexSet) {
        guard type.fields.count > at.count, !at.contains(where: { type.fields[$0].config.preventDeletion }) else {
            return app.show(PlainError("This field cannot be deleted."))
        }
        let sort = type.fields[safe: Int(type.config.sortFieldIdx)]?.name
        type.fields.remove(atOffsets: at)
        type.config.sortFieldIdx = UInt32(type.fields.firstIndex { $0.name == sort } ?? 0)
    }

    private func addField() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        guard !type.fields.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return app.show(PlainError("There is a field with this name already."))
        }
        var field = Anki_Notetypes_Notetype.Field()
        field.name = name
        field.config = type.fields.last?.config ?? .init()
        field.config.clearID()
        field.config.clearTag()
        field.config.preventDeletion = false
        field.config.sticky = false
        field.config.description_p = ""
        type.fields.append(field)
    }

    /// A new card starts as the reverse of the first one.
    private func addCard() {
        guard let first = type.fields.first, let second = type.fields[safe: 1] ?? type.fields.first else { return }
        var template = Anki_Notetypes_Notetype.Template()
        template.name = newName.isEmpty ? "Card \(type.templates.count + 1)" : newName
        template.config.qFormat = "{{\(second.name)}}"
        template.config.aFormat = "{{FrontSide}}\n\n<hr id=answer>\n\n{{\(first.name)}}"
        type.templates.append(template)
    }

    private var changesSchema: Bool {
        func order(_ ords: [(Bool, UInt32)]) -> [UInt32?] { ords.map { $0.0 ? $0.1 : nil } }
        return order(type.fields.map { ($0.hasOrd, $0.ord.val) }) != order(original.fields.map { ($0.hasOrd, $0.ord.val) })
            || order(type.templates.map { ($0.hasOrd, $0.ord.val) }) != order(original.templates.map { ($0.hasOrd, $0.ord.val) })
    }

    private func check() async {
        if changesSchema, await app.schemaChangeForcesFullSync() { confirmsSync = true } else { await save() }
    }

    private func save() async {
        let new = type
        guard await app.change("Note type saved", { try $0.updateNotetype(new) }) else { return }
        await onSaved()
        dismiss()
    }
}

private struct FieldForm: View {
    @Binding var field: Anki_Notetypes_Notetype.Field
    @Binding var isSortField: Bool

    var body: some View {
        Form {
            Section { TextField("Name", text: $field.name); TextField("Hint shown while it is empty", text: $field.config.description_p) }
            Section("While editing") {
                TextField("Font", text: $field.config.fontName)
                NumberRow("Size", value: $field.config.fontSize, in: 8...80)
                Toggle("Right to left", isOn: $field.config.rtl)
                Toggle("Keep the text for the next note", isOn: $field.config.sticky)
                Toggle("Plain text", isOn: $field.config.plainText)
            }
            Section {
                Toggle("Sort the browser by this field", isOn: $isSortField)
                Toggle("Leave out of ordinary searches", isOn: $field.config.excludeFromSearch)
            }
        }
        .navigationTitle(field.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// HTML and CSS of a card with a live preview made from a real note.
private struct TemplateEditor: View {
    @Binding var type: Anki_Notetypes_Notetype
    var index: Int
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var part = Part.front
    @State private var page: CardPage?
    @State private var sample: Anki_Notes_Note?
    @State private var problem: String?
    @State private var editor = CodeEditor.Handle()

    enum Part: String, CaseIterable, Identifiable { case front = "Front", back = "Back", style = "Style"; var id: Self { self } }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                (page?.background ?? app.paper)
                if let page { CardWebView(page: page) }
                if let problem { Text(problem).font(.footnote).padding().background(.regularMaterial, in: .rect(cornerRadius: 14)).padding() }
            }
            .frame(maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 20))
            .padding(.horizontal, 12)
            Picker("Part", selection: $part) { ForEach(Part.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).padding(12)
            CodeEditor(text: text, handle: editor).frame(maxHeight: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(type.templates[safe: index]?.name ?? "Card")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Insert", systemImage: "curlybraces") {
                Section("Fields") { ForEach(type.fields, id: \.name) { field in Button(field.name) { editor.insert("{{\(field.name)}}") } } }
                Section {
                    if part == .back { Button("Everything from the front") { editor.insert("{{FrontSide}}") } }
                    Menu("Read aloud") { ForEach(type.fields, id: \.name) { field in Button(field.name) { editor.insert("{{tts \(Locale.current.identifier.prefix(5)):\(field.name)}}") } } }
                    Menu("Type the answer") { ForEach(type.fields, id: \.name) { field in Button(field.name) { editor.insert("{{type:\(field.name)}}") } } }
                    Menu("Hint behind a button") { ForEach(type.fields, id: \.name) { field in Button(field.name) { editor.insert("{{hint:\(field.name)}}") } } }
                }
            }
            .disabled(part == .style)
        }
        .task {
            let page = CardPage(engine: app.engine, media: app.files.media, isQuiet: true) // it is drawn anew with every letter
            page.configure(night: scheme == .dark, settings: app.settings, scale: 1)
            self.page = page
            let id = type.id, blank = type.fields.map { "(\($0.name))" }, cloze = type.config.kind == .cloze
            sample = try? await app.engine.perform { engine in
                if let real = try engine.searchNotes("mid:\(id)").first { return try engine.getNote(.init(real)) }
                var note = try engine.newNote(.init(id))
                note.fields = blank
                if cloze { note.fields[0] = "{{c1::\(blank[0])}}" }
                return note
            }
        }
        .task(id: Preview(type: type, part: part, hasSample: sample != nil)) { await render() }
    }

    private struct Preview: Equatable { var type: Anki_Notetypes_Notetype; var part: Part; var hasSample: Bool }

    private var text: Binding<String> {
        switch part {
        case .front: $type.templates[index].config.qFormat
        case .back: $type.templates[index].config.aFormat
        case .style: $type.config.css
        }
    }

    private func render() async {
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, let sample, let page else { return }
        let type = type, index = index, part = part
        do {
            let (card, answer) = try await app.engine.perform { engine in
                var card = try CardRenderer.preview(engine, note: sample, notetype: type, ordinal: UInt32(index))
                card.restyle(css: type.config.css)
                return (card, CardRenderer.answerHTML(engine, card, typed: nil))
            }
            problem = nil
            page.showQuestion(card)
            if part != .front { page.showAnswer(answer, of: card) }
        } catch { problem = error.localizedDescription }
    }
}

/// A plain text view for code: no smart quotes, and template tags stand out.
struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    var handle: Handle

    final class Handle {
        weak var view: UITextView?
        func insert(_ text: String) {
            guard let view else { return }
            view.becomeFirstResponder()
            view.insertText(text)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.backgroundColor = .clear
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 8, left: 12, bottom: 24, right: 12)
        handle.view = view
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        guard view.text != text || view.attributedText.length == 0 else { return }
        view.text = text
        Self.color(view)
    }

    static func color(_ view: UITextView) {
        let storage = view.textStorage, all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: UIColor.label], range: all)
        let rules: [(String, UIColor)] = [("<[^>]*>", .secondaryLabel), ("\\{\\{[^}]*\\}\\}", UIColor(Palette.accent)), ("/\\*[\\s\\S]*?\\*/|<!--[\\s\\S]*?-->", .tertiaryLabel)]
        for (pattern, color) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: storage.string, range: all) { storage.addAttribute(.foregroundColor, value: color, range: match.range) }
        }
        storage.endEditing()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }
        func textViewDidChange(_ view: UITextView) {
            parent.text = view.text
            if view.markedTextRange == nil { CodeEditor.color(view) }
        }
    }
}

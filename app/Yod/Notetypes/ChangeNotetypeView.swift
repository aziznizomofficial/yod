import SwiftUI
import YodCore

/// Turn notes into another type, choosing where each field and card goes.
struct ChangeNotetypeView: View {
    var notes: [Int64]
    var from: Int64
    var onDone: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var types: [Anki_Notetypes_NotetypeNameId] = []
    @State private var target: Int64 = 0
    @State private var info: Anki_Notetypes_ChangeNotetypeInfo?
    @State private var needsFullSync = false
    @State private var confirms = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Now", value: info?.oldNotetypeName ?? types.first { $0.id == from }?.name ?? "")
                    Picker("Change to", selection: $target) { ForEach(types, id: \.id) { Text($0.name).tag($0.id) } }
                }
                if let info {
                    Section("Fields") {
                        ForEach(info.newFieldNames.indices, id: \.self) { i in
                            source(info.newFieldNames[i], names: info.oldFieldNames, value: Binding(
                                get: { info.input.newFields[safe: i] ?? -1 }, set: { self.info?.input.newFields[i] = $0 }))
                        }
                    }
                    if !info.input.newTemplates.isEmpty, !info.input.isCloze {
                        Section {
                            ForEach(info.newTemplateNames.indices, id: \.self) { i in
                                source(info.newTemplateNames[i], names: info.oldTemplateNames, value: Binding(
                                    get: { info.input.newTemplates[safe: i] ?? -1 }, set: { self.info?.input.newTemplates[i] = $0 }))
                            }
                        } header: { Text("Cards") } footer: { Text("A card keeps its schedule when it is matched. Unmatched old cards are deleted.") }
                    }
                }
            }
            .navigationTitle(notes.count == 1 ? "Change note type" : "Change \(notes.count) notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change", systemImage: "checkmark") { needsFullSync ? confirms = true : change() }.disabled(info == nil || target == from)
                }
            }
            .confirmationDialog("The next sync will replace the whole collection on AnkiWeb with this one. Changes made on other devices since the last sync would be lost.",
                                isPresented: $confirms, titleVisibility: .visible) { Button("Change anyway") { change() } }
        }
        .modifier(ToastHost())
        .task {
            types = (try? await app.engine.perform { try $0.getNotetypeNames().entries }) ?? []
            target = from
            needsFullSync = await app.schemaChangeForcesFullSync()
        }
        .task(id: target) {
            guard target != 0 else { return }
            var request = Anki_Notetypes_GetChangeNotetypeInfoRequest()
            request.oldNotetypeID = from
            request.newNotetypeID = target
            do { info = try await app.engine.perform { [request] in try $0.getChangeNotetypeInfo(request) } } catch { app.show(error) }
        }
    }

    private func source(_ title: String, names: [String], value: Binding<Int32>) -> some View {
        Picker(title, selection: value) {
            Text("Nothing").tag(Int32(-1))
            ForEach(names.indices, id: \.self) { Text(names[$0]).tag(Int32($0)) }
        }
    }

    private func change() {
        guard var request = info?.input else { return }
        request.noteIds = notes
        Task {
            if await app.change(notes.count == 1 ? "Note type changed" : "\(notes.count) notes changed", { [request] in _ = try $0.changeNotetype(request) }) {
                dismiss()
                onDone()
            }
        }
    }
}

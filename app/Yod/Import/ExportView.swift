import SwiftUI
import YodCore

struct ExportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var options: ExportOptions
    @State private var status: String?
    @State private var picksDeck = false

    /// Nil exports everything.
    init(deck: Int64?, notes: [Int64]? = nil) {
        var options = ExportOptions()
        options.deck = deck
        options.notes = notes
        options.format = deck == nil && notes == nil ? .collection : .package
        _options = State(initialValue: options)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Format", selection: $options.format) {
                        Text("Deck (.apkg)").tag(ExportOptions.Format.package)
                        if options.deck == nil, options.notes == nil { Text("Whole collection (.colpkg)").tag(ExportOptions.Format.collection) }
                        Text("Notes as text").tag(ExportOptions.Format.notes)
                        Text("Cards as text").tag(ExportOptions.Format.cards)
                    }
                    if let notes = options.notes {
                        LabeledContent("Notes", value: notes.count.formatted())
                    } else if options.format != .collection {
                        Button { picksDeck = true } label: {
                            LabeledContent("Deck") { Text(options.deck.flatMap(app.deck)?.fullName.replacing("::", with: " › ") ?? "All decks") }.foregroundStyle(Color.primary)
                        }
                    }
                } footer: { Text(explanation) }
                Section {
                    switch options.format {
                    case .package:
                        Toggle("My learning progress", isOn: $options.progress)
                        Toggle("Deck options", isOn: $options.presets)
                        Toggle("Pictures and sound", isOn: $options.media)
                        Toggle("For older versions of Anki", isOn: $options.legacy)
                    case .collection:
                        Toggle("Pictures and sound", isOn: $options.media)
                        Toggle("For older versions of Anki", isOn: $options.legacy)
                    case .notes:
                        Toggle("Tags", isOn: $options.tags)
                        Toggle("HTML and media links", isOn: $options.html)
                    case .cards:
                        Toggle("HTML and media links", isOn: $options.html)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                BigButton(status ?? "Export", symbol: status == nil ? "square.and.arrow.up" : nil) { Task { await export() } }.disabled(status != nil)
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .sheet(isPresented: $picksDeck) { DeckPicker(title: "Deck", selected: options.deck) { options.deck = $0.id } }
        }
        .modifier(ToastHost())
    }

    private var explanation: String {
        switch options.format {
        case .package: "Works in Yod and every version of Anki. Turn progress off when you share it with somebody."
        case .collection: "Everything in one file: decks, progress, options and media. Opening it replaces a whole collection."
        case .notes: "One note per line, for spreadsheets and other apps."
        case .cards: "The front and back of every card as text."
        }
    }

    private func export() async {
        let name = options.format == .collection ? "Collection" : options.deck.flatMap(app.deck)?.name ?? (options.notes == nil ? "All decks" : "Notes")
        let safe = name.replacing(#/[\/:*?"<>|]/#, with: "-")
        let folder = FileManager.default.temporaryDirectory.appending(path: "Export", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(safe) \(Date.now.formatted(.iso8601.year().month().day())).\(options.format.fileExtension)")
        let options = options, files = app.files
        status = "Exporting…"
        defer { status = nil }
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if case .exporting(let text)? = (try? await app.engine.performNow { try $0.latestProgress() })?.value, !text.isEmpty, !Task.isCancelled { status = text.strippingIsolates }
            }
        }
        defer { watch.cancel() }
        do {
            if options.format == .collection { await app.sync.cancel() }
            _ = try await app.engine.perform { try $0.export(options, to: file, collection: files) }
            Share.present(file)
        } catch { app.show(error) }
    }
}

enum Share {
    static func present(_ item: Any) {
        guard let top = Browser.topController else { return }
        let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
        top.present(sheet, animated: true)
    }
}

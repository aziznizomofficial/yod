import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sheet behind "Yod" in other apps' Share menu. It writes a note into the shared folder; Yod adds it when it next runs.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        isModalInPresentation = true // a swipe must not throw away what was written
        let form = UIHostingController(rootView: ShareForm(load: { [weak self] in await self?.read() ?? .init() }) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(form)
        form.view.frame = view.bounds
        form.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(form.view)
        form.didMove(toParent: self)
    }

    /// Text, a link and pictures from whatever was shared.
    private func read() async -> Shared {
        var shared = Shared()
        for item in (extensionContext?.inputItems as? [NSExtensionItem]) ?? [] {
            if let text = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { shared.text = text }
            for file in item.attachments ?? [] {
                if file.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let data = await Self.image(file) { shared.pictures.append(data) }
                } else if file.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = try? await file.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !url.isFileURL { shared.link = url }
                } else if file.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), shared.text.isEmpty {
                    if let text = try? await file.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String { shared.text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
            }
        }
        // Safari sends the page's title as the text when nothing is selected.
        return shared
    }

    /// Extensions get little memory, so a photo is made smaller while it is read, never loaded whole.
    private static func image(_ file: NSItemProvider) async -> Data? {
        await withCheckedContinuation { done in
            _ = file.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return done.resume(returning: nil) }
                let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1400] as CFDictionary
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
                done.resume(returning: image?.jpegData(compressionQuality: 0.82))
            }
        }
    }
}

struct Shared {
    var text = ""
    var link: URL?
    var pictures: [Data] = []
}

struct ShareForm: View {
    var load: () async -> Shared
    var close: () -> Void
    @State private var front = ""
    @State private var back = ""
    @State private var link: URL?
    @State private var keepsLink = true
    @State private var pictures: [Data] = []
    @State private var deck: Int64 = 0
    @State private var problem = false
    @FocusState private var focus: Side?
    private enum Side { case front, back }
    private let decks = SharedStore.load()?.decks ?? []

    var body: some View {
        NavigationStack {
            Form {
                if !pictures.isEmpty {
                    ScrollView(.horizontal) {
                        HStack { ForEach(pictures, id: \.self) { data in if let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit().frame(height: 120).clipShape(.rect(cornerRadius: 12)) } } }
                    }
                    .scrollIndicators(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section { TextField("Front", text: $front, axis: .vertical).lineLimit(1...6).focused($focus, equals: .front)
                    TextField("Back", text: $back, axis: .vertical).lineLimit(1...6).focused($focus, equals: .back) }
                Section {
                    if !decks.isEmpty {
                        Picker("Deck", selection: $deck) {
                            Text("The deck I studied last").tag(Int64(0))
                            ForEach(decks) { Text($0.name).tag($0.id) }
                        }
                    }
                    if let link { Toggle(isOn: $keepsLink) { Text("Add the link").badge(Text(link.host() ?? "")) } }
                } footer: { Text(problem ? "This could not be saved. Open Yod once and try again." : "The note is added the next time Yod runs.").foregroundStyle(problem ? .red : .secondary) }
            }
            .navigationTitle("New note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", action: close) }
                ToolbarItem(placement: .confirmationAction) { Button("Add", systemImage: "checkmark", action: save).disabled(front.isEmpty && pictures.isEmpty) }
            }
        }
        .tint(Palette.accent)
        .task {
            let shared = await load()
            front = shared.text
            link = shared.link
            pictures = shared.pictures
            focus = front.isEmpty && pictures.isEmpty ? .front : .back
        }
    }

    private func save() {
        var back = Self.html(back)
        if keepsLink, let link { back += (back.isEmpty ? "" : "<br>") + "<a href=\"\(Self.html(link.absoluteString))\">\(Self.html(link.host() ?? link.absoluteString))</a>" }
        do {
            try SharedNote(fields: [Self.html(front), back], deck: deck == 0 ? nil : deck).save(pictures: pictures)
            close()
        } catch { problem = true }
    }

    private static func html(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;").replacing("\n", with: "<br>")
    }
}

import SwiftUI
import Vision
import VisionKit
import YodCore

/// Reads printed or handwritten lists from the camera or a photo, all on the phone.
enum Scanner {
    /// Text of a page. Table rows come back as cells with tabs between them; two columns side by side are paired by height.
    static func text(in image: Data) async throws -> String {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = false // it "corrects" foreign words
        let pages = try await request.perform(on: image)
        return pages.map { read($0.document) }.joined(separator: "\n")
    }

    private static func read(_ page: DocumentObservation.Container) -> String {
        let tables = page.tables.map { table in
            table.rows.map { row in row.map { $0.content.text.transcript.replacing("\n", with: " ") }.joined(separator: "\t") }.joined(separator: "\n")
        }
        if !tables.isEmpty { return tables.joined(separator: "\n") }

        let lines = page.text.lines.map { line in (box: line.boundingRegion.boundingBox.cgRect, text: line.transcript) }
        var rows: [[(box: CGRect, text: String)]] = []
        for line in lines.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < min(last.box.height, line.box.height) * 0.55 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { row in
            // Arabic to the right of its meaning is still the word being learned: read right-to-left rows from the right.
            let sorted = row.sorted { $0.box.minX < $1.box.minX }
            let ordered = sorted.last?.text.looksRTL == true ? sorted.reversed() : sorted
            return ordered.map(\.text).joined(separator: "\t")
        }.joined(separator: "\n")
    }
}

/// The system's document camera: finds the page, straightens it, takes several pages in a row.
struct DocumentCamera: UIViewControllerRepresentable {
    var use: ([Data]) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ camera: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentCamera
        init(_ parent: DocumentCamera) { self.parent = parent }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.use((0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9) })
            parent.dismiss()
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) {
            parent.app.show(error)
            parent.dismiss()
        }
    }
}

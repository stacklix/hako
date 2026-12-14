import SwiftUI
import UIKit

// Isolate the shared sheet's diagnostic sink; use the real sheet and photo views.
enum HakoDiagnosticStore {
    static let shared = Sink()
    struct Sink { func breadcrumb(_ message: String, detail: String = "") { } }
}

@main struct WorkshopPhotoAnnotationTests {
    @MainActor static func main() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let original = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120), format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        }.jpegData(compressionQuality: 1)!
        let annotation = WorkshopImageAnnotation(strokes: [.init(points: [.init(x: 0.25, y: 0.5), .init(x: 0.75, y: 0.5)], ink: .red, width: 0.02)])
        let markup = WorkshopPhotoMarkup(original: original, annotation: annotation)
        let rendered = try WorkshopPhotoAnnotationRenderer.render(markup)
        let image = UIImage(data: rendered)!
        precondition(image.size == CGSize(width: 240, height: 120) && rendered != original && rendered.count <= 2_000_000)
        let cleared = try WorkshopPhotoAnnotationRenderer.render(.init(original: original, annotation: .init()))
        precondition(cleared == original, "Removing all strokes restores original pixels without recompression")
        let photo = WorkshopPhoto(id: UUID().uuidString, data: rendered)
        _ = WorkshopPhotoPreview(photo: photo, photos: [photo], loadMarkup: { _ in markup }, onAnnotate: { _, data, _ in .init(id: UUID().uuidString, data: data) })
        _ = WorkshopPhotoPreview(photo: photo) // Sent/remote image callers remain read-only.
        print("PASS: photo annotation rendering, cleared originals, editable draft preview and read-only message previews")
    }
}

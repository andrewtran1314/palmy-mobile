import SwiftUI
import VisionKit
import PalmyCore

// Document scanner (VisionKit). Save goes through the capture session.

// MARK: - Scan

struct DocumentScanner: UIViewControllerRepresentable {
    let onSave: ([Data]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onSave: onSave, onCancel: onCancel) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onSave: ([Data]) -> Void
        let onCancel: () -> Void
        init(onSave: @escaping ([Data]) -> Void, onCancel: @escaping () -> Void) {
            self.onSave = onSave; self.onCancel = onCancel
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            var images: [Data] = []
            for i in 0..<scan.pageCount {
                // Lossless bytes — CaptureService's ImageCompressor does the
                // downscale + re-encode; OCR sees the full-resolution page.
                if let d = scan.imageOfPage(at: i).pngData()
                    ?? scan.imageOfPage(at: i).jpegData(compressionQuality: 1) {
                    images.append(d)
                }
            }
            onSave(images)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onCancel() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) { onCancel() }
    }
}


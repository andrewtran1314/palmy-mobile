import SwiftUI
import VisionKit
import PhotosUI
import PalmyCore

// Dock capture flows: Scan (VisionKit), Photos, Paste preview, Type editor.
// Every save goes through CaptureService then drains the AI queue.

enum CaptureSheet: Identifiable {
    case scan, photos, paste, type, voice
    var id: Int { hashValue }
}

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
                if let d = scan.imageOfPage(at: i).jpegData(compressionQuality: 0.85) {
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

// MARK: - Photos

struct PhotosSheet: View {
    let onSave: ([Data]) -> Void
    let onCancel: () -> Void
    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                PhotosPicker(selection: $selection, maxSelectionCount: 5,
                             matching: .images, photoLibrary: .shared()) {
                    Text("Choose photos")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
            }
            .padding(PalmyTheme.Spacing.xl)
            .background(PalmyTheme.surface)
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", action: onCancel).foregroundStyle(PalmyTheme.fg)
                }
            }
            .onChange(of: selection) { _, items in
                guard !items.isEmpty else { return }
                Task {
                    var data: [Data] = []
                    for item in items {
                        if let d = try? await item.loadTransferable(type: Data.self) {
                            data.append(d)
                        }
                    }
                    onSave(data)
                }
            }
        }
    }
}

// MARK: - Paste

struct PasteSheet: View {
    let onSaveText: (String) -> Void
    let onSaveImage: (Data) -> Void
    let onCancel: () -> Void
    @State private var text: String? = UIPasteboard.general.string
    @State private var image: UIImage? = UIPasteboard.general.image

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                        .palmyCard()
                } else if let text, !text.isEmpty {
                    ScrollView {
                        Text(text)
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .palmyCard()
                    }
                    .frame(maxHeight: 260)
                } else {
                    PalmyMascot(state: .sleepy, size: 88)
                    Text("Nothing on the clipboard.")
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
                Spacer()
                Button {
                    if let image, let d = image.jpegData(compressionQuality: 0.85) {
                        onSaveImage(d)
                    } else if let text {
                        onSaveText(text)
                    }
                } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .disabled(image == nil && (text ?? "").isEmpty)
            }
            .padding(PalmyTheme.Spacing.xl)
            .background(PalmyTheme.surface)
            .navigationTitle("Paste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", action: onCancel).foregroundStyle(PalmyTheme.fg)
                }
            }
        }
    }
}

// MARK: - Type

struct TypeSheet: View {
    let onSave: (String) -> Void
    let onCancel: () -> Void
    var initialText: String = ""
    @State private var text: String
    @FocusState private var focused: Bool

    init(initialText: String = "", onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.initialText = initialText
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: PalmyTheme.Spacing.lg) {
                TextEditor(text: $text)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .palmyCard()
                Spacer()
                Button { onSave(text) } label: {
                    Text("Save")
                        .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 17))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(PalmyTheme.accent, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("typeSave")
            }
            .padding(PalmyTheme.Spacing.xl)
            .background(PalmyTheme.surface)
            .navigationTitle("Type a note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel", action: onCancel).foregroundStyle(PalmyTheme.fg)
                }
            }
            .onAppear { focused = true }
        }
    }
}

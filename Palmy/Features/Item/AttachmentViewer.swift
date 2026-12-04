import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PalmyCore

/// Full-screen file viewer: pages swipe with pinch/double-tap zoom, PDFs open
/// in a continuous PDFView. Toolbar: close, share, save to Files.
struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    let pages: [Attachment]
    let pdf: Attachment?
    let filesDir: URL?
    /// Scanned PDFs keep both the original file and rendered pages — this
    /// picks which the viewer opens on.
    let openPDF: Bool
    /// Lazy fetch for cloud-only files; nil when not signed in.
    let download: ((Attachment) async throws -> URL)?
    @State private var index: Int
    @State private var exporting = false
    @State private var exportDoc = BinaryDocument(data: Data())
    /// Fetched-on-demand URLs for files that were only in the cloud.
    @State private var fetched: [UUID: URL] = [:]
    @State private var fetching = false

    init(pages: [Attachment], pdf: Attachment?, filesDir: URL?,
         startIndex: Int = 0, openPDF: Bool = false,
         download: ((Attachment) async throws -> URL)? = nil) {
        self.pages = pages
        self.pdf = pdf
        self.filesDir = filesDir
        self.openPDF = openPDF
        self.download = download
        _index = State(initialValue: startIndex)
    }

    private var showingPDF: Bool { openPDF && pdf != nil }

    private var currentAttachment: Attachment? {
        if showingPDF { return pdf }
        return pages.indices.contains(index) ? pages[index] : nil
    }

    private var currentURL: URL? {
        guard let a = currentAttachment else { return nil }
        return resolve(a)
    }

    private func resolve(_ a: Attachment) -> URL? {
        if let fetched = fetched[a.id] { return fetched }
        guard let filesDir else { return nil }
        let url = a.fileURL(filesDir: filesDir)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloads the current attachment when it's cloud-only.
    private func ensureLocal(_ a: Attachment) {
        guard resolve(a) == nil, let download, !fetching else { return }
        fetching = true
        Task {
            if let url = try? await download(a) { fetched[a.id] = url }
            fetching = false
        }
    }

    private var currentContentType: UTType {
        currentAttachment?.mime == "application/pdf" ? .pdf : .jpeg
    }

    private var currentFilename: String {
        guard let a = currentAttachment else { return "palmy-file" }
        return URL(fileURLWithPath: a.localPath).lastPathComponent
    }

    var body: some View {
        ZStack(alignment: .top) {
            PalmyTheme.bg.ignoresSafeArea()
            content
            topBar
        }
        .overlay(alignment: .bottom) {
            if !showingPDF && pages.count > 1 {
                Text("\(index + 1) of \(pages.count)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(PalmyTheme.surfaceRaised.opacity(0.92), in: Capsule())
                    .overlay(Capsule().strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    .padding(.bottom, 24)
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDoc,
                      contentType: currentContentType,
                      defaultFilename: currentFilename) { _ in }
    }

    @ViewBuilder private var content: some View {
        if showingPDF, let pdf {
            if let url = resolve(pdf) {
                PDFKitView(url: url)
                    .ignoresSafeArea(edges: .bottom)
                    .padding(.top, 52)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { ensureLocal(pdf) }
            }
        } else {
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, a in
                    if let url = resolve(a) {
                        ZoomableImageView(url: url)
                            .tag(i)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .tag(i)
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .padding(.top, 52)
            .task(id: index) {
                if let a = currentAttachment { ensureLocal(a) }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button { dismiss() } label: {
                PalmyIcon(.close, size: 20)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
            Spacer()
            if let url = currentURL {
                ShareLink(item: url) {
                    PalmyIcon(.share, size: 20)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Share")
                Button {
                    if let data = try? Data(contentsOf: url) {
                        exportDoc = BinaryDocument(data: data)
                        exporting = true
                    }
                } label: {
                    PalmyIcon(.import, size: 20)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Save to Files")
            }
        }
        .foregroundStyle(PalmyTheme.fg)
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .background(PalmyTheme.bg.ignoresSafeArea(edges: .top))
    }
}

// MARK: - Zoomable image page

/// UIScrollView-backed zoom: pinch to 4x, double-tap toggles 1x/2.5x.
struct ZoomableImageView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.bouncesZoom = true
        scroll.delegate = context.coordinator

        let imageView = UIImageView(image: UIImage(contentsOfFile: url.path))
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        context.coordinator.imageView = imageView
        scroll.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator,
                                               action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        DispatchQueue.main.async { self.layout(imageView, in: scroll) }
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        layout(context.coordinator.imageView, in: scroll)
    }

    private func layout(_ imageView: UIImageView?, in scroll: UIScrollView) {
        guard let imageView, let image = imageView.image else { return }
        let bounds = scroll.bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        imageView.frame = CGRect(origin: .zero, size: size)
        scroll.contentSize = size
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            if scroll.zoomScale > scroll.minimumZoomScale + 0.01 {
                scroll.setZoomScale(scroll.minimumZoomScale, animated: true)
            } else {
                let point = g.location(in: imageView)
                let size = scroll.bounds.size
                let rect = CGRect(x: point.x - size.width / 5, y: point.y - size.height / 5,
                                  width: size.width / 2.5, height: size.height / 2.5)
                scroll.zoom(to: rect, animated: true)
            }
        }
    }
}

// MARK: - PDF page

struct PDFKitView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

// MARK: - Export document

struct BinaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data, .pdf, .jpeg] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

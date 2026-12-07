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
    /// Lazy fetch for cloud-only files; nil when downloads aren't available.
    /// The progress callback reports bytes received.
    let download: ((Attachment, (@Sendable (Int64) -> Void)?) async throws -> URL)?
    @State private var index: Int
    @State private var exporting = false
    @State private var exportDoc = BinaryDocument(data: Data())
    /// Fetched-on-demand URLs for files that were only in the cloud.
    @State private var fetched: [UUID: URL] = [:]
    @State private var downloadReceived: [UUID: Int64] = [:]
    @State private var failures: [UUID: String] = [:]
    /// Cloud copy expired (410) — informational only, nothing to retry.
    @State private var expired: Set<UUID> = []
    @State private var inFlight: Set<UUID> = []

    init(pages: [Attachment], pdf: Attachment?, filesDir: URL?,
         startIndex: Int = 0, openPDF: Bool = false,
         download: ((Attachment, (@Sendable (Int64) -> Void)?) async throws -> URL)? = nil) {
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
        if let url = fetched[a.id],
           FileManager.default.fileExists(atPath: url.path) { return url }
        guard let filesDir else { return nil }
        let url = a.fileURL(filesDir: filesDir)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloads a cloud-only attachment with progress + a 30s timeout.
    /// Failures land in `failures` so the UI can show a retry — never spins
    /// forever.
    private func ensureLocal(_ a: Attachment) {
        guard resolve(a) == nil, failures[a.id] == nil,
              !inFlight.contains(a.id) else { return }
        guard let download else {
            failures[a.id] = String(localized: "Sign in to download this file")
            return
        }
        inFlight.insert(a.id)
        downloadReceived[a.id] = 0
        Task {
            do {
                let url = try await Self.withTimeout(seconds: 30) {
                    try await download(a) { n in
                        Task { @MainActor in downloadReceived[a.id] = n }
                    }
                }
                fetched[a.id] = url
            } catch {
                if (error as? SyncError) == .http(410) {
                    expired.insert(a.id)
                    failures[a.id] = String(localized: "This file was kept in the cloud for 7 days on the Free plan. The text and summary are still here.")
                } else {
                    failures[a.id] = Self.describe(error)
                }
            }
            inFlight.remove(a.id)
        }
    }

    private func retry(_ a: Attachment) {
        failures[a.id] = nil
        ensureLocal(a)
    }

    /// Races the operation against a timeout.
    private static func withTimeout<T: Sendable>(seconds: Double,
        _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw URLError(.timedOut)
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    /// Short user-facing reason for a failed download.
    private static func describe(_ error: Error) -> String {
        if let sync = error as? SyncError {
            switch sync {
            case .sessionInvalid:
                return String(localized: "Sign in to download this file")
            case .http(let code):
                if code == 404 {
                    return String(localized: "This file isn't in the cloud")
                }
                return String(localized: "Couldn't download the file")
            case .storeOwnerMismatch:
                return String(localized: "Sign in to download this file")
            case .rateLimited:
                return String(localized: "Too many requests — try again later")
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost,
                 .dataNotAllowed, .internationalRoamingOff:
                return String(localized: "You're offline")
            case .timedOut:
                return String(localized: "Download timed out")
            default: break
            }
        }
        return String(localized: "Couldn't download the file")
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
        .accessibilityElement(children: .contain)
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
                PDFPageView(url: url)
                    .ignoresSafeArea(edges: .bottom)
                    .padding(.top, 52)
            } else {
                downloadPlaceholder(for: pdf)
                    .task { ensureLocal(pdf) }
            }
        } else {
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, a in
                    if let url = resolve(a) {
                        ZoomableImageView(url: url)
                            .tag(i)
                    } else {
                        downloadPlaceholder(for: a)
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

    /// Determinate download progress, or a reason + Retry on failure.
    @ViewBuilder private func downloadPlaceholder(for a: Attachment) -> some View {
        VStack(spacing: 14) {
            if let reason = failures[a.id] {
                PalmyIcon(.info, size: 28)
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text(reason)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(PalmyTheme.fg)
                    .multilineTextAlignment(.center)
                if !expired.contains(a.id) {
                    Button {
                        retry(a)
                    } label: {
                        Text("Retry")
                            .font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(PalmyTheme.accent, in: Capsule())
                            .foregroundStyle(PalmyTheme.onAccent)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                let received = downloadReceived[a.id] ?? 0
                if a.byteSize > 0 {
                    ProgressView(value: Double(received) / Double(a.byteSize))
                        .frame(width: 180)
                    Text("Downloading \(received.megabytes) of \(Int64(a.byteSize).megabytes)")
                        .font(.system(size: 13))
                        .foregroundStyle(PalmyTheme.fgMuted)
                } else {
                    ProgressView()
                    Text("Downloading…")
                        .font(.system(size: 13))
                        .foregroundStyle(PalmyTheme.fgMuted)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// Loads the PDFDocument off the main thread, then hands it to PDFView —
/// opening a large local PDF is instant instead of blocking the UI.
private struct PDFPageView: View {
    let url: URL
    @State private var document: PDFDocument?
    @State private var failed = false

    var body: some View {
        if let document {
            PDFKitView(document: document)
        } else if failed {
            Text("Couldn't open this PDF")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(PalmyTheme.fgMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    let doc = await Task.detached(priority: .userInitiated) {
                        PDFDocument(url: url)
                    }.value
                    if let doc { document = doc } else { failed = true }
                }
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private extension Int64 {
    var megabytes: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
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

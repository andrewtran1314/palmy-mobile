import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import PalmyCore

/// Full-screen file viewer: pages swipe with pinch/double-tap zoom, PDFs open
/// in a continuous PDFView. Toolbar: close, share, save to Files.
struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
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
        currentAttachment.flatMap { UTType(mimeType: $0.mime) } ?? .data
    }

    private var currentFilename: String {
        guard let a = currentAttachment else { return "palmy-file" }
        return URL(fileURLWithPath: a.localPath).lastPathComponent
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(PalmyTheme.border)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            Divider().overlay(PalmyTheme.border)
            fileActions
        }
        .background(PalmyTheme.bg.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .fileExporter(isPresented: $exporting, document: exportDoc,
                      contentType: currentContentType,
                      defaultFilename: currentFilename) { _ in }
    }

    @ViewBuilder private var content: some View {
        if showingPDF, let pdf {
            if let url = resolve(pdf) {
                PDFPageView(url: url)
            } else {
                downloadPlaceholder(for: pdf)
                    .task { ensureLocal(pdf) }
            }
        } else if pages.count > 1 {
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, a in
                    photoPage(a).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .task(id: index) {
                if let a = currentAttachment { ensureLocal(a) }
            }
        } else if let page = pages.first {
            photoPage(page)
                .task { ensureLocal(page) }
        }
    }

    @ViewBuilder private func photoPage(_ attachment: Attachment) -> some View {
        if let url = resolve(attachment) {
            AttachmentPhotoPage(url: url)
                .padding(PalmyTheme.Spacing.lg)
        } else {
            downloadPlaceholder(for: attachment)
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
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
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
        .padding(PalmyTheme.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        ZStack(alignment: .leading) {
            Group {
                if showingPDF { Text("PDF") }
                else if pages.count > 1 { Text("\(index + 1) of \(pages.count)") }
                else { Text("Photo") }
            }
            .font(PalmyFont.body.weight(.semibold))
            .foregroundStyle(PalmyTheme.fg)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 52)
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("attachmentTitle")

            Button { dismiss() } label: {
                PalmyIcon(.close, size: 20)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AttachmentActionStyle())
            .accessibilityLabel("Close")
            .accessibilityIdentifier("attachmentClose")
        }
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.vertical, PalmyTheme.Spacing.sm)
    }

    private var fileActions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PalmyTheme.Spacing.sm))
            : AnyLayout(HStackLayout(spacing: PalmyTheme.Spacing.sm))
        return layout {
            if let url = currentURL {
                ShareLink(item: url) { actionLabel("Share", icon: .share) }
                    .accessibilityIdentifier("attachmentShare")
            } else {
                Button {} label: { actionLabel("Share", icon: .share) }
                    .disabled(true)
            }
            Button {
                if let url = currentURL, let data = try? Data(contentsOf: url) {
                    exportDoc = BinaryDocument(data: data)
                    exporting = true
                }
            } label: {
                actionLabel("Save to Files", icon: .import)
            }
            .disabled(currentURL == nil)
            .accessibilityIdentifier("attachmentSave")
        }
        .buttonStyle(AttachmentActionStyle())
        .padding(.horizontal, PalmyTheme.Spacing.lg)
        .padding(.vertical, PalmyTheme.Spacing.sm)
        .background(PalmyTheme.surface.ignoresSafeArea(edges: .bottom))
    }

    private func actionLabel(_ title: LocalizedStringKey, icon: PalmyIconName) -> some View {
        HStack(spacing: PalmyTheme.Spacing.sm) {
            PalmyIcon(icon, size: 20)
                .accessibilityHidden(true)
            Text(title)
                .font(PalmyFont.body.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, PalmyTheme.Spacing.sm)
        .padding(.vertical, PalmyTheme.Spacing.sm)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct AttachmentActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? PalmyTheme.fg : PalmyTheme.fgMuted)
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: PalmyTheme.Radius.control)
                        .fill(PalmyTheme.surfaceRaised)
                }
            }
    }
}

private struct AttachmentPhotoPage: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ZoomableImageView(image: image)
            } else if failed {
                Text("Couldn't open this photo")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .multilineTextAlignment(.center)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let loaded = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)
            }.value
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

// MARK: - Zoomable image page

/// UIScrollView-backed zoom: pinch to 4x, double-tap toggles 1x/2.5x.
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> ZoomScrollView {
        ZoomScrollView()
    }

    func updateUIView(_ scroll: ZoomScrollView, context: Context) {
        scroll.reduceMotion = reduceMotion
        scroll.show(image)
    }

    final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
        private let imageView = UIImageView()
        private var fittedBounds = CGSize.zero
        var reduceMotion = false

        init() {
            super.init(frame: .zero)
            minimumZoomScale = 1
            maximumZoomScale = 4
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            delegate = self
            imageView.contentMode = .scaleAspectFit
            imageView.isAccessibilityElement = true
            imageView.accessibilityLabel = String(localized: "Photo")
            imageView.accessibilityIdentifier = "attachmentImage"
            addSubview(imageView)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
        }

        required init?(coder: NSCoder) { nil }

        func show(_ image: UIImage) {
            guard imageView.image !== image else { return }
            imageView.image = image
            fittedBounds = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let size = bounds.size
            guard fittedBounds != size, size.width > 0, size.height > 0,
                  let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
            fittedBounds = size
            setZoomScale(minimumZoomScale, animated: false)
            let fit = min(size.width / image.size.width, size.height / image.size.height)
            let fitted = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            contentSize = fitted
            centerImage()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }

        private func centerImage() {
            let x = max(0, (bounds.width - contentSize.width) / 2)
            let y = max(0, (bounds.height - contentSize.height) / 2)
            let insets = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != insets { contentInset = insets }
        }

        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale + 0.01 {
                setZoomScale(minimumZoomScale, animated: !reduceMotion)
            } else {
                let point = g.location(in: imageView)
                let size = bounds.size
                let rect = CGRect(x: point.x - size.width / 5, y: point.y - size.height / 5,
                                  width: size.width / 2.5, height: size.height / 2.5)
                zoom(to: rect, animated: !reduceMotion)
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
    static var readableContentTypes: [UTType] { [.data, .pdf, .jpeg, .png] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

import CWAClient
import LibraryStore
import LibrarySync
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// Replacing a cover: pick an image, frame it, compare, upload, verify.
@MainActor
@Observable
final class CoverEditorModel {
    enum Phase: Equatable {
        case choosing
        case loading
        case framing
        case uploading
    }

    /// An image chosen for the new cover.
    struct Candidate {
        var image: CGImage
        /// Bytes as received (sent unchanged when possible).
        var data: Data?
        /// The public URL it came from, if any (the server can fetch it itself).
        var sourceURL: URL?
    }

    let bookID: Int
    let title: String
    private(set) var phase: Phase = .choosing
    private(set) var candidate: Candidate?
    var framing = CoverImageProcessor.Framing()
    /// Upload the whole image (no crop).
    var keepOriginal = false
    var urlText = ""
    private(set) var error: String?

    private let replace: @Sendable (BookEditor.CoverSource) async throws -> BookEditor.CoverReplacement
    /// Typed or pasted addresses load through the provider-image gate (a deliberate request for
    /// that one address); without it nothing is loaded.
    private let images: ProviderImageGate?

    init(bookID: Int, title: String, images: ProviderImageGate?,
         replace: @escaping @Sendable (BookEditor.CoverSource) async throws -> BookEditor.CoverReplacement) {
        self.bookID = bookID
        self.title = title
        self.images = images
        self.replace = replace
    }

    // MARK: - Sources

    func use(data: Data, sourceURL: URL? = nil) {
        guard let image = CoverImageProcessor.decode(data) else {
            error = "That file is not an image this device can read."
            phase = .choosing
            return
        }
        use(Candidate(image: image, data: data, sourceURL: sourceURL))
    }

    func use(_ image: UIImage) {
        guard let upright = CoverImageProcessor.upright(image) else {
            error = "The image could not be read."
            return
        }
        use(Candidate(image: upright, data: nil, sourceURL: nil))
    }

    func use(_ candidate: Candidate) {
        self.candidate = candidate
        framing = CoverImageProcessor.Framing()
        keepOriginal = Self.hasCoverAspect(candidate.image)
        error = nil
        phase = .framing
    }

    func useTestImage() {
        if let image = CoverImageProcessor.testImage() { use(Candidate(image: image, data: nil, sourceURL: nil)) }
    }

    /// An image already close to 2:3 is kept whole by default.
    nonisolated static func hasCoverAspect(_ image: CGImage) -> Bool {
        guard image.height > 0 else { return false }
        return abs(CGFloat(image.width) / CGFloat(image.height) - CoverImageProcessor.aspect) < 0.02
    }

    func load(_ item: PhotosPickerItem) async {
        phase = .loading
        error = nil
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                error = "The photo could not be loaded."
                phase = .choosing
                return
            }
            use(data: data)
        } catch {
            self.error = "The photo could not be loaded. \(error.localizedDescription)"
            phase = .choosing
        }
    }

    /// Downloads an image from a typed or pasted `http(s)` URL to preview it.
    func loadURL() async {
        let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = ProviderImageFetcher.address(text) else {
            error = "Enter a web address starting with https://."
            return
        }
        guard let images else {
            error = "The image could not be downloaded."
            return
        }
        phase = .loading
        error = nil
        do {
            // The user typed (or pasted) this address and asked for it: allowed even with
            // provider previews off.
            let data = try await images.loadRequested(url)
            use(data: data, sourceURL: url)
        } catch ProviderImageFetcher.Refusal.status(let status) {
            error = "The address answered with status \(status)."
            phase = .choosing
        } catch {
            self.error = "The image could not be downloaded. \(error.localizedDescription)"
            phase = .choosing
        }
    }

    func pasteImage() {
        let pasteboard = UIPasteboard.general
        if let image = pasteboard.image {
            use(image)
        } else if let url = pasteboard.url {
            urlText = url.absoluteString
            Task { await loadURL() }
        } else if let string = pasteboard.string, string.hasPrefix("http") {
            urlText = string
            Task { await loadURL() }
        } else {
            error = "The clipboard has no image or image address."
        }
    }

    func startOver() {
        candidate = nil
        phase = .choosing
        error = nil
    }

    // MARK: - Result

    var cropRect: CGRect? {
        guard let candidate, !keepOriginal else { return nil }
        return CoverImageProcessor.cropRect(imageSize: CGSize(width: candidate.image.width, height: candidate.image.height), framing: framing)
    }

    /// The new cover as it will look.
    var preview: CGImage? {
        guard let candidate else { return nil }
        guard let rect = cropRect else { return candidate.image }
        return candidate.image.cropping(to: rect) ?? candidate.image
    }

    /// Uploads; returns the replacement (for cache invalidation) or `nil` after showing an error.
    func upload() async -> BookEditor.CoverReplacement? {
        guard let candidate, phase == .framing else { return nil }
        phase = .uploading
        error = nil
        do {
            let source: BookEditor.CoverSource
            if keepOriginal, let url = candidate.sourceURL {
                source = .url(url.absoluteString) // the server downloads the original itself
            } else {
                let data = try CoverImageProcessor.encode(candidate.image, crop: cropRect, original: keepOriginal ? candidate.data : nil)
                source = .image(CoverImage(data: data))
            }
            let result = try await replace(source)
            phase = .framing
            return result
        } catch {
            self.error = "The cover was not replaced. \(BookEditor.message(for: error))"
            phase = .framing
            return nil
        }
    }
}

struct CoverEditorView: View {
    @State var model: CoverEditorModel
    let current: BookListItem
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var dragStart: CGPoint?
    @State private var zoomStart: CGFloat?

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .choosing: sources
                case .loading: ProgressView("Loading image…")
                case .framing, .uploading: framing
                }
            }
            .navigationTitle("Replace Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.phase == .uploading)
                        .accessibilityIdentifier("cover.cancel")
                }
            }
            .interactiveDismissDisabled(model.phase == .uploading || model.candidate != nil)
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { await model.load(item) }
            }
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { image in
                    showsCamera = false
                    if let image { model.use(image) }
                }
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Choosing

    private var sources: some View {
        Form {
            Section {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("cover.photos")
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showsCamera = true
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                    .accessibilityIdentifier("cover.camera")
                } else {
                    Label("Camera not available on this device", systemImage: "camera")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("cover.cameraUnavailable")
                }
                Button {
                    model.pasteImage()
                } label: {
                    Label("Paste Image or Address", systemImage: "doc.on.clipboard")
                }
                .accessibilityIdentifier("cover.paste")
                if AppConfiguration.offersTestCoverImage {
                    Button {
                        model.useTestImage()
                    } label: {
                        Label("Use Test Image", systemImage: "testtube.2")
                    }
                    .accessibilityIdentifier("cover.testImage")
                }
            }
            Section {
                TextField("https://…", text: $model.urlText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { Task { await model.loadURL() } }
                    .accessibilityIdentifier("cover.url")
                Button("Load Image") { Task { await model.loadURL() } }
                    .disabled(model.urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("From a Web Address")
            }
            if let error = model.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        .accessibilityIdentifier("cover.error")
                }
            }
        }
    }

    // MARK: - Framing

    private var framing: some View {
        ScrollView {
            VStack(spacing: 20) {
                cropArea
                Toggle("Keep Whole Image", isOn: $model.keepOriginal)
                    .accessibilityHint("Uploads the image without cropping it to the book shape")
                    .accessibilityIdentifier("cover.keepOriginal")
                if !model.keepOriginal {
                    Text("Drag to move and pinch to zoom. Covers are cropped to the 2:3 book shape.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                comparison
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("cover.error")
                }
                HStack {
                    Button("Choose Another") { model.startOver() }
                        .buttonStyle(.bordered)
                        .disabled(model.phase == .uploading)
                    Spacer()
                    Button {
                        Task { await upload() }
                    } label: {
                        if model.phase == .uploading {
                            ProgressView()
                        } else {
                            Text("Replace Cover")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.phase == .uploading)
                    .accessibilityIdentifier("cover.replace")
                }
            }
            .padding()
        }
    }

    private var cropArea: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Color(.secondarySystemBackground)
                if let preview = model.preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: size.width, maxHeight: size.height)
                }
            }
            .gesture(model.keepOriginal ? nil : drag(in: size))
            .simultaneousGesture(model.keepOriginal ? nil : MagnifyGesture()
                .onChanged { value in
                    if zoomStart == nil { zoomStart = model.framing.zoom }
                    model.framing.zoom = min(4, max(1, (zoomStart ?? 1) * value.magnification))
                }
                .onEnded { _ in zoomStart = nil })
        }
        .aspectRatio(CoverImageProcessor.aspect, contentMode: .fit)
        .frame(maxHeight: 420)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New cover")
        .accessibilityIdentifier("cover.crop")
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStart == nil { dragStart = model.framing.offset }
                let start = dragStart ?? .zero
                // Dragging the picture right shows more of its left side.
                let scale: CGFloat = 2
                model.framing.offset = CGPoint(
                    x: min(1, max(-1, start.x - value.translation.width / max(size.width, 1) * scale)),
                    y: min(1, max(-1, start.y - value.translation.height / max(size.height, 1) * scale))
                )
            }
            .onEnded { _ in dragStart = nil }
    }

    private var comparison: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 6) {
                BookCoverView(book: current, width: 90, cornerRadius: 4)
                    .frame(width: 90)
                Text("Current").font(.caption).foregroundStyle(.secondary)
            }
            Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 50)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                if let preview = model.preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 90)
                        .clipShape(.rect(cornerRadius: 4))
                }
                Text("New").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Before and after")
    }

    private func upload() async {
        let previous = current.lastModified
        guard let result = await model.upload() else { return }
        app.invalidateCovers(bookID: model.bookID, lastModified: result.previousLastModified ?? previous)
        if result.discrepancies.isEmpty {
            app.actions?.show("Replaced the cover of “\(model.title)”.")
        } else {
            app.actions?.showError("Replaced the cover, but the server also changed: \(result.discrepancies.map(\.description).joined(separator: "; ")).")
        }
        dismiss()
    }
}

/// The system camera (only offered where a camera exists; not in the Simulator).
private struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onFinish(nil)
        }
    }
}

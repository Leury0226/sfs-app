import Foundation
import UIKit
import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

// Panel del boton flotante: elegir el video y activar o apagar la camara virtual
@MainActor
enum PiconPanel {
    static func present() {
        guard let presenter = self.topViewController(), !(presenter is PiconPanelController) else {
            return
        }
        let controller = PiconPanelController()
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .filter { !($0 is PiconFloatingWindow) && !$0.isHidden }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

final class PiconPanelController: UIHostingController<PiconPanelView> {
    init() {
        var dismissAction: (() -> Void)?
        super.init(rootView: PiconPanelView(model: PiconPanelModel(), onClose: {
            dismissAction?()
        }))
        dismissAction = { [weak self] in
            self?.dismiss(animated: true)
        }
    }

    @objc required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class PiconPanelModel: ObservableObject {
    @Published private(set) var hasVideo = PiconVideoSource.hasVideo
    @Published private(set) var isEnabled = PiconVideoSource.isEnabled
    @Published private(set) var thumbnail: UIImage?
    @Published private(set) var durationText: String?
    @Published private(set) var isImporting = false
    @Published var errorText: String?

    init() {
        self.reload()
    }

    func setEnabled(_ isEnabled: Bool) {
        PiconVideoSource.isEnabled = isEnabled
        self.isEnabled = isEnabled
    }

    func importVideo(from provider: NSItemProvider) {
        self.isImporting = true
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
            // El archivo de Fotos se borra al salir de este bloque: se copia aqui mismo
            let isCopied = url.map { (try? Self.replaceVideo(with: $0)) != nil } ?? false
            Task { @MainActor in
                self.finishImport(isCopied: isCopied)
            }
        }
    }

    func importVideo(from url: URL) {
        self.isImporting = true
        let isCopied = (try? Self.replaceVideo(with: url)) != nil
        self.finishImport(isCopied: isCopied)
    }

    func removeVideo() {
        try? FileManager.default.removeItem(at: PiconVideoSource.videoUrl)
        self.setEnabled(false)
        self.reload()
    }

    private func finishImport(isCopied: Bool) {
        self.isImporting = false
        if isCopied {
            self.errorText = nil
            self.setEnabled(true)
        } else {
            self.errorText = "No se pudo abrir ese video. Prueba con otro."
        }
        self.reload()
    }

    private func reload() {
        self.hasVideo = PiconVideoSource.hasVideo
        guard self.hasVideo else {
            self.thumbnail = nil
            self.durationText = nil
            return
        }
        let asset = AVURLAsset(url: PiconVideoSource.videoUrl)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        self.thumbnail = (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
        let seconds = Int(asset.duration.seconds.rounded())
        self.durationText = String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    nonisolated private static func replaceVideo(with source: URL) throws {
        let destination = PiconVideoSource.videoUrl
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent("importing.mov")
        try? fileManager.removeItem(at: temporary)
        let isScoped = source.startAccessingSecurityScopedResource()
        defer {
            if isScoped {
                source.stopAccessingSecurityScopedResource()
            }
        }
        try fileManager.copyItem(at: source, to: temporary)
        guard !AVURLAsset(url: temporary).tracks(withMediaType: .video).isEmpty else {
            try? fileManager.removeItem(at: temporary)
            throw CocoaError(.fileReadCorruptFile)
        }
        try? fileManager.removeItem(at: destination)
        try fileManager.moveItem(at: temporary, to: destination)
    }
}

struct PiconPanelView: View {
    @ObservedObject var model: PiconPanelModel
    let onClose: () -> Void

    @State private var isShowingPhotos = false
    @State private var isShowingFiles = false

    var body: some View {
        NavigationView {
            List {
                Section {
                    if let thumbnail = self.model.thumbnail {
                        HStack {
                            Spacer()
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        if let durationText = self.model.durationText {
                            HStack {
                                Text("Duración")
                                Spacer()
                                Text(durationText)
                                    .foregroundColor(.secondary)
                            }
                        }
                    } else {
                        Text("Todavía no has elegido un video")
                            .foregroundColor(.secondary)
                    }
                    if self.model.isImporting {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Copiando el video…")
                        }
                    } else {
                        Button {
                            self.isShowingPhotos = true
                        } label: {
                            Label("Elegir de Fotos", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            self.isShowingFiles = true
                        } label: {
                            Label("Elegir de Archivos", systemImage: "folder")
                        }
                    }
                    if let errorText = self.model.errorText {
                        Text(errorText)
                            .foregroundColor(.red)
                    }
                } header: {
                    Text("Video")
                }

                Section {
                    Toggle("Usar este video en las videollamadas", isOn: Binding(get: {
                        self.model.isEnabled && self.model.hasVideo
                    }, set: { isEnabled in
                        self.model.setEnabled(isEnabled)
                    }))
                    .tint(.green)
                    .disabled(!self.model.hasVideo)
                } footer: {
                    Text("Encendido: en tus videollamadas la otra persona ve este video y escucha su audio; la cámara no se abre y tu micrófono no se manda. El video arranca cuando la llamada conecta y, al terminar, la llamada se cuelga sola.\n\nApagado: la cámara y el micrófono funcionan normal.")
                }

                if self.model.hasVideo {
                    Section {
                        Button(role: .destructive) {
                            self.model.removeVideo()
                        } label: {
                            Text("Quitar video")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Video para llamadas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo", action: self.onClose)
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: self.$isShowingPhotos) {
            PiconPhotoPicker(onPick: { provider in
                self.isShowingPhotos = false
                if let provider = provider {
                    self.model.importVideo(from: provider)
                }
            })
            .ignoresSafeArea()
        }
        .sheet(isPresented: self.$isShowingFiles) {
            PiconFilePicker(onPick: { url in
                self.isShowingFiles = false
                if let url = url {
                    self.model.importVideo(from: url)
                }
            })
            .ignoresSafeArea()
        }
    }
}

private struct PiconPhotoPicker: UIViewControllerRepresentable {
    let onPick: (NSItemProvider?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .videos
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let controller = PHPickerViewController(configuration: configuration)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator(onPick: self.onPick)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (NSItemProvider?) -> Void

        init(onPick: @escaping (NSItemProvider?) -> Void) {
            self.onPick = onPick
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            self.onPick(results.first?.itemProvider)
        }
    }
}

private struct PiconFilePicker: UIViewControllerRepresentable {
    let onPick: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.movie], asCopy: true)
        controller.allowsMultipleSelection = false
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator(onPick: self.onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void

        init(onPick: @escaping (URL?) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            self.onPick(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            self.onPick(nil)
        }
    }
}

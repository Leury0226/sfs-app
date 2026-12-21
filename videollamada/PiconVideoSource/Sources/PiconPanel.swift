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
    @Published private(set) var settings = PiconSettings.shared.values
    @Published private(set) var isPaused = PiconSettings.shared.isPaused
    @Published private(set) var playback: PiconPlayback.Status?
    private(set) var duration: TimeInterval = 0

    private var timer: Timer?

    init() {
        self.reload()
        // Mientras el panel esta abierto, por donde va el video que esta sonando
        self.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPlayback()
            }
        }
        self.refreshPlayback()
    }

    deinit {
        self.timer?.invalidate()
    }

    func updateSettings(_ update: (inout PiconSettings.Values) -> Void) {
        var values = PiconSettings.shared.values
        update(&values)
        PiconSettings.shared.values = values
        self.settings = values
    }

    func togglePause() {
        PiconSettings.shared.isPaused = !PiconSettings.shared.isPaused
        self.refreshPlayback()
    }

    private func refreshPlayback() {
        self.playback = PiconPlayback.current
        self.isPaused = PiconSettings.shared.isPaused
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
        self.duration = asset.duration.seconds
        self.durationText = PiconPanelView.formatTime(self.duration)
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
                    Toggle("Usar este video en llamadas y lives", isOn: Binding(get: {
                        self.model.isEnabled && self.model.hasVideo
                    }, set: { isEnabled in
                        self.model.setEnabled(isEnabled)
                    }))
                    .tint(.green)
                    .disabled(!self.model.hasVideo)
                } footer: {
                    Text("Encendido: en tus videollamadas y lives la otra persona ve este video y escucha su audio; la cámara no se abre. El video arranca cuando la llamada conecta (en el live, al compartir video). En la llamada ves el video en el cuadrito y lo puedes poner grande tocándolo, como con la cámara.\n\nApagado: la cámara y el micrófono funcionan normal.")
                }

                if let playback = self.model.playback {
                    Section {
                        HStack {
                            Text(self.model.isPaused ? "En pausa" : "Sonando")
                            Spacer()
                            Text("\(Self.formatTime(playback.time)) / \(Self.formatTime(playback.duration))")
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: min(1, playback.time / max(playback.duration, 1)))
                        Button {
                            self.model.togglePause()
                        } label: {
                            Label(self.model.isPaused ? "Seguir" : "Pausar", systemImage: self.model.isPaused ? "play.fill" : "pause.fill")
                        }
                    } header: {
                        Text("En la llamada")
                    } footer: {
                        Text("En pausa la otra persona ve la imagen quieta y no oye el video.")
                    }
                }

                if self.model.hasVideo {
                    Section {
                        Picker("Al terminar", selection: Binding(get: {
                            self.model.settings.endAction
                        }, set: { endAction in
                            self.model.updateSettings { $0.endAction = endAction }
                        })) {
                            Text("Colgar").tag(PiconSettings.EndAction.hangUp)
                            Text("Repetir").tag(PiconSettings.EndAction.loop)
                        }
                        .pickerStyle(.segmented)
                    } header: {
                        Text("Al terminar el video")
                    } footer: {
                        Text("Colgar: termina la videollamada o finaliza el live. Repetir: el video vuelve a empezar hasta que cuelgues.")
                    }

                    Section {
                        Stepper(value: Binding(get: {
                            self.model.settings.startOffset
                        }, set: { startOffset in
                            self.model.updateSettings { $0.startOffset = startOffset }
                        }), in: 0 ... max(0, self.model.duration - 1), step: 1) {
                            HStack {
                                Text("Empezar en")
                                Spacer()
                                Text(Self.formatTime(self.model.settings.startOffset))
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                            }
                        }
                    } footer: {
                        Text("El video arranca desde ese segundo (también al repetir).")
                    }

                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Volumen del video")
                                Spacer()
                                Text("\(Int((self.model.settings.videoVolume * 100).rounded())) %")
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                            }
                            Slider(value: Binding(get: {
                                self.model.settings.videoVolume
                            }, set: { videoVolume in
                                self.model.updateSettings { $0.videoVolume = videoVolume }
                            }), in: 0 ... PiconSettings.maxVideoVolume, step: 0.05)
                        }
                        Toggle("Mezclar mi micrófono", isOn: Binding(get: {
                            self.model.settings.isMicrophoneMixed
                        }, set: { isMicrophoneMixed in
                            self.model.updateSettings { $0.isMicrophoneMixed = isMicrophoneMixed }
                        }))
                        .tint(.green)
                    } header: {
                        Text("Audio")
                    } footer: {
                        Text("Con el micrófono mezclado la otra persona te oye a ti y al video. Se puede cambiar en plena llamada.")
                    }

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

extension PiconPanelView {
    static func formatTime(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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

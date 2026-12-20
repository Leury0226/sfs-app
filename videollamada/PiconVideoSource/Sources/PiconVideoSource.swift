import Foundation
import UIKit
import TelegramVoip

// Punto de entrada de la camara virtual. Telegram (`PresentationCall`) le pide el capturador de video de cada
// videollamada: con un video elegido y activado, recibe uno que manda ese video (y su audio en lugar del
// microfono) y la camara no se abre.
// Todo se llama desde el hilo principal.
public final class PiconVideoSource {
    public static let shared = PiconVideoSource()

    static let didChangeNotification = Notification.Name("PiconVideoSourceDidChange")
    private static let isEnabledKey = "picon.videoSource.isEnabled"

    private var feeders: [PiconVideoFeeder] = []
    private var hangUpCall: (() -> Void)?
    @MainActor private var floatingWindow: PiconFloatingWindow?

    private init() {
        PiconAudioPlayer.installCallHook()
    }

    // Copia propia del video elegido (la de Fotos o Archivos es temporal)
    static var videoUrl: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("picon/video.mov")
    }

    static var hasVideo: Bool {
        return FileManager.default.fileExists(atPath: self.videoUrl.path)
    }

    static var isEnabled: Bool {
        get {
            return UserDefaults.standard.bool(forKey: self.isEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: self.isEnabledKey)
            NotificationCenter.default.post(name: self.didChangeNotification, object: nil)
        }
    }

    static var isActive: Bool {
        return self.isEnabled && self.hasVideo
    }

    public func showButton() {
        Task { @MainActor in
            if self.floatingWindow != nil {
                return
            }
            let window = PiconFloatingWindow(onTap: {
                PiconPanel.present()
            })
            window.show()
            self.floatingWindow = window
        }
    }

    // Capturador de una videollamada: el video si esta activado, si no la camara de siempre.
    // Cada capturador tiene su propio lector; termina solo cuando el capturador se libera
    public func makeCapturer(isCallConnected: Bool) -> OngoingCallVideoCapturer {
        guard Self.isActive else {
            return OngoingCallVideoCapturer()
        }
        let capturer = OngoingCallVideoCapturer(isCustom: true)
        let feeder = PiconVideoFeeder(url: Self.videoUrl, capturer: capturer, onFinished: { [weak self] in
            self?.hangUpCall?()
        })
        self.feeders = self.feeders.filter(\.isAlive)
        self.feeders.append(feeder)
        feeder.start(isPlaying: isCallConnected)
        return capturer
    }

    public func isVirtual(_ capturer: OngoingCallVideoCapturer?) -> Bool {
        guard let capturer = capturer else {
            return false
        }
        return self.feeders.contains(where: { $0.isFeeding(capturer) })
    }

    // La llamada conecto: el video de su capturador arranca desde el principio y, cuando termine, cuelga la
    // llamada. Se puede llamar varias veces por llamada
    public func callDidConnect(capturer: OngoingCallVideoCapturer?, hangUp: @escaping () -> Void) {
        self.hangUpCall = hangUp
        guard let capturer = capturer else {
            return
        }
        for feeder in self.feeders where feeder.isFeeding(capturer) {
            feeder.play()
        }
    }
}

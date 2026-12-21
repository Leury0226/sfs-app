import Foundation

// Ajustes de la camara virtual. Los lee el hilo de audio de la llamada en cada pedazo de audio, asi que se
// guardan en memoria con un candado y se copian a `UserDefaults` al cambiar.
final class PiconSettings {
    static let shared = PiconSettings()
    static let didChangeNotification = Notification.Name("PiconSettingsDidChange")

    static let maxVideoVolume: Double = 2

    enum EndAction: String, CaseIterable, Identifiable {
        // Cuelga la videollamada o finaliza el live
        case hangUp
        // Vuelve a empezar el video
        case loop

        var id: String {
            return self.rawValue
        }
    }

    struct Values: Equatable {
        var endAction: EndAction = .hangUp
        // 0 a 2 (0 % a 200 %)
        var videoVolume: Double = 1
        var isMicrophoneMixed = false
        var startOffset: TimeInterval = 0
    }

    private static let storageKey = "picon.settings"

    private let lock = NSLock()
    private var storedValues: Values
    private var isPausedValue = false

    private init() {
        var values = Values()
        if let stored = UserDefaults.standard.dictionary(forKey: Self.storageKey) {
            values.endAction = (stored["endAction"] as? String).flatMap(EndAction.init(rawValue:)) ?? values.endAction
            values.videoVolume = min(Self.maxVideoVolume, max(0, stored["videoVolume"] as? Double ?? values.videoVolume))
            values.isMicrophoneMixed = stored["isMicrophoneMixed"] as? Bool ?? values.isMicrophoneMixed
            values.startOffset = max(0, stored["startOffset"] as? Double ?? values.startOffset)
        }
        self.storedValues = values
    }

    var values: Values {
        get {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.storedValues
        }
        set {
            self.lock.lock()
            self.storedValues = newValue
            self.lock.unlock()
            UserDefaults.standard.set([
                "endAction": newValue.endAction.rawValue,
                "videoVolume": newValue.videoVolume,
                "isMicrophoneMixed": newValue.isMicrophoneMixed,
                "startOffset": newValue.startOffset,
            ] as [String: Any], forKey: Self.storageKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    // Pausa del video que esta sonando (no se guarda: cada video arranca sin pausa)
    var isPaused: Bool {
        get {
            self.lock.lock()
            defer {
                self.lock.unlock()
            }
            return self.isPausedValue
        }
        set {
            self.lock.lock()
            self.isPausedValue = newValue
            self.lock.unlock()
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }
}

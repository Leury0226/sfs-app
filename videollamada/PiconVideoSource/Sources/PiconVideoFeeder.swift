import Foundation
import AVFoundation
import QuartzCore
import ImageIO
import TelegramVoip

// Lee el video cuadro a cuadro y se lo pasa al capturador de la llamada; su audio va en lugar del microfono
// (`PiconAudioPlayer`) y es el reloj: cada cuadro sale cuando el audio llega a su tiempo. Sin audio, a la
// velocidad real. Antes de que la llamada conecte repite el primer cuadro (asi la vista previa no sale negra y
// el video no avanza mientras timbra). Al terminar repite o avisa (`PiconSettings.endAction`). Termina sola
// cuando el capturador se libera (la llamada se colgo).
final class PiconVideoFeeder {
    // Tamaño y ritmo que aguanta bien una videollamada
    private static let maxDimension: CGFloat = 1280
    private static let frameRate: Int32 = 30
    private static let waitingFrameInterval: TimeInterval = 0.25
    private static let injectTimeout: TimeInterval = 0.5
    private static let maxClockWait: TimeInterval = 0.02
    private static let audioEndCheckInterval: TimeInterval = 0.05

    private let url: URL
    private let onFinished: () -> Void
    private let queue = DispatchQueue(label: "picon.videoFeeder", qos: .userInteractive)
    private let lock = NSLock()
    private let playSignal = DispatchSemaphore(value: 0)
    private weak var capturer: OngoingCallVideoCapturer?
    private var isStopped = false
    private var isPlayRequested = false

    init(url: URL, capturer: OngoingCallVideoCapturer, onFinished: @escaping () -> Void) {
        self.url = url
        self.capturer = capturer
        self.onFinished = onFinished
    }

    func start(isPlaying: Bool) {
        if isPlaying {
            self.play()
        }
        self.queue.async {
            self.run()
        }
    }

    func play() {
        self.lock.lock()
        let wasPlaying = self.isPlayRequested
        self.isPlayRequested = true
        self.lock.unlock()
        if !wasPlaying {
            self.playSignal.signal()
        }
    }

    func stop() {
        self.lock.lock()
        self.isStopped = true
        self.lock.unlock()
        self.playSignal.signal()
    }

    func isFeeding(_ capturer: OngoingCallVideoCapturer) -> Bool {
        return self.capturer === capturer && !self.isStoppedValue
    }

    var isAlive: Bool {
        return self.capturer != nil && !self.isStoppedValue
    }

    private var isStoppedValue: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.isStopped
    }

    private enum RoundResult {
        case completed
        case stopped
    }

    private func run() {
        let asset = AVURLAsset(url: self.url)
        let duration = asset.duration.seconds
        let startOffset = min(PiconSettings.shared.values.startOffset, max(0, duration - 1))
        guard var made = self.makeReader(asset: asset, startOffset: startOffset), let firstFrame = made.output.copyNextSampleBuffer() else {
            return
        }
        defer {
            PiconPlayback.update(nil)
        }

        // Mientras timbra: el primer cuadro, repetido
        while self.playSignal.wait(timeout: .now() + Self.waitingFrameInterval) == .timedOut {
            if self.isStoppedValue || !self.inject(firstFrame) {
                made.reader.cancelReading()
                return
            }
        }

        var roundFirstFrame: CMSampleBuffer? = firstFrame
        while true {
            guard let first = roundFirstFrame else {
                return
            }
            PiconSettings.shared.isPaused = false
            let result = self.playRound(asset: asset, reader: made.reader, output: made.output, firstFrame: first, startOffset: startOffset, duration: duration)
            if result == .stopped {
                return
            }
            if PiconSettings.shared.values.endAction != .loop {
                break
            }
            // Repetir: lectores nuevos desde el mismo punto de inicio
            guard let next = self.makeReader(asset: asset, startOffset: startOffset) else {
                break
            }
            made = next
            roundFirstFrame = next.output.copyNextSampleBuffer()
        }

        if !self.isStoppedValue {
            DispatchQueue.main.async {
                self.onFinished()
            }
        }
    }

    // Una pasada del video con su audio; termina cuando acaban la imagen y el audio
    private func playRound(asset: AVAsset, reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput, firstFrame: CMSampleBuffer, startOffset: TimeInterval, duration: TimeInterval) -> RoundResult {
        let audio = PiconAudioPlayer(asset: asset, startOffset: startOffset)
        audio?.start()
        audio?.play()
        defer {
            audio?.stop()
        }

        let clock = PiconPlaybackClock(audio: audio)
        let firstTimestamp = CMSampleBufferGetPresentationTimeStamp(firstFrame).seconds
        var frame: CMSampleBuffer? = firstFrame
        while let current = frame {
            let target = CMSampleBufferGetPresentationTimeStamp(current).seconds - firstTimestamp
            while clock.now() < target {
                if self.isStoppedValue {
                    reader.cancelReading()
                    return .stopped
                }
                Thread.sleep(forTimeInterval: min(Self.maxClockWait, max(0.001, target - clock.now())))
            }
            if self.isStoppedValue || !self.inject(current) {
                reader.cancelReading()
                return .stopped
            }
            PiconPlayback.update(PiconPlayback.Status(time: startOffset + target, duration: duration))
            frame = output.copyNextSampleBuffer()
        }
        guard reader.status == .completed else {
            return .stopped
        }

        // Si el audio dura mas que la imagen, sigue hasta que termine
        while let audio = audio, !audio.isFinished {
            if self.isStoppedValue || self.capturer == nil {
                return .stopped
            }
            Thread.sleep(forTimeInterval: Self.audioEndCheckInterval)
        }
        return .completed
    }

    // Devuelve false cuando ya no hay llamada a la que mandarle cuadros
    private func inject(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let capturer = self.capturer else {
            return false
        }
        let done = DispatchSemaphore(value: 0)
        capturer.injectSampleBuffer(sampleBuffer, rotation: .up, completion: {
            done.signal()
        })
        _ = done.wait(timeout: .now() + Self.injectTimeout)
        return true
    }

    // El video ya derecho (segun como se grabo) y escalado a maximo 1280 px, a 30 cuadros por segundo
    private func makeReader(asset: AVAsset, startOffset: TimeInterval) -> (reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput)? {
        guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: startOffset, preferredTimescale: 600), duration: .positiveInfinity)

        let transform = track.preferredTransform
        let orientedSize = CGRect(origin: .zero, size: track.naturalSize).applying(transform).size
        let width = abs(orientedSize.width)
        let height = abs(orientedSize.height)
        let scale = min(1, Self.maxDimension / max(width, height, 1))
        let renderSize = CGSize(width: Self.even(width * scale), height: Self.even(height * scale))

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layerInstruction.setTransform(transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        instruction.layerInstructions = [layerInstruction]

        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize
        composition.frameDuration = CMTime(value: 1, timescale: Self.frameRate)
        composition.instructions = [instruction]

        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return nil
        }
        reader.add(output)
        guard reader.startReading() else {
            return nil
        }
        return (reader, output)
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        return max(2, (value / 2).rounded() * 2)
    }
}

// Tiempo de reproduccion: el audio entregado a la llamada; si no hay audio o ya termino, el reloj normal
// (que se detiene en pausa)
private final class PiconPlaybackClock {
    private let audio: PiconAudioPlayer?
    private var value: TimeInterval = 0
    private var lastTick = CACurrentMediaTime()

    init(audio: PiconAudioPlayer?) {
        self.audio = audio
    }

    func now() -> TimeInterval {
        let current = CACurrentMediaTime()
        let elapsed = current - self.lastTick
        self.lastTick = current
        if let audio = self.audio, !audio.isFinished {
            self.value = audio.clock
        } else if !PiconSettings.shared.isPaused {
            self.value += elapsed
        }
        return self.value
    }
}

// Por donde va el video que esta sonando, para el panel
enum PiconPlayback {
    struct Status {
        let time: TimeInterval
        let duration: TimeInterval
    }

    private static let lock = NSLock()
    private static var status: Status?

    static var current: Status? {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.status
    }

    static func update(_ status: Status?) {
        self.lock.lock()
        self.status = status
        self.lock.unlock()
    }
}

import Foundation
import AVFoundation
import QuartzCore
import ImageIO
import TelegramVoip

// Lee el video cuadro a cuadro y se lo pasa al capturador de la llamada; su audio va en lugar del microfono
// (`PiconAudioPlayer`) y es el reloj: cada cuadro sale cuando el audio llega a su tiempo. Sin audio, a la
// velocidad real. Antes de que la llamada conecte repite el primer cuadro (asi la vista previa no sale negra y
// el video no avanza mientras timbra). Termina sola cuando el capturador se libera (la llamada se colgo).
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

    private func run() {
        let asset = AVURLAsset(url: self.url)
        guard let made = self.makeReader(asset: asset), let firstFrame = made.output.copyNextSampleBuffer() else {
            return
        }
        let reader = made.reader
        let output = made.output
        let audio = PiconAudioPlayer(asset: asset)
        audio?.start()
        defer {
            audio?.stop()
        }

        // Mientras timbra: el primer cuadro, repetido
        while self.playSignal.wait(timeout: .now() + Self.waitingFrameInterval) == .timedOut {
            if self.isStoppedValue || !self.inject(firstFrame) {
                reader.cancelReading()
                return
            }
        }

        audio?.play()
        PiconPreview.show(duration: asset.duration.seconds)
        defer {
            PiconPreview.hide()
        }
        let clock = PiconPlaybackClock(audio: audio)
        let firstTimestamp = CMSampleBufferGetPresentationTimeStamp(firstFrame).seconds
        var frame: CMSampleBuffer? = firstFrame
        while let current = frame {
            let target = CMSampleBufferGetPresentationTimeStamp(current).seconds - firstTimestamp
            while clock.now() < target {
                if self.isStoppedValue {
                    reader.cancelReading()
                    return
                }
                Thread.sleep(forTimeInterval: min(Self.maxClockWait, max(0.001, target - clock.now())))
            }
            if self.isStoppedValue || !self.inject(current) {
                reader.cancelReading()
                return
            }
            PiconPreview.display(current, time: target)
            frame = output.copyNextSampleBuffer()
        }
        guard reader.status == .completed else {
            return
        }

        // Si el audio dura mas que la imagen, la llamada sigue hasta que termine
        while let audio = audio, !audio.isFinished {
            if self.isStoppedValue || self.capturer == nil {
                return
            }
            Thread.sleep(forTimeInterval: Self.audioEndCheckInterval)
        }

        if !self.isStoppedValue {
            DispatchQueue.main.async {
                self.onFinished()
            }
        }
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
    private func makeReader(asset: AVAsset) -> (reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput)? {
        guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }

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
private final class PiconPlaybackClock {
    private let audio: PiconAudioPlayer?
    private var lastAudioTime: TimeInterval = 0
    private var lastUpdate = CACurrentMediaTime()

    init(audio: PiconAudioPlayer?) {
        self.audio = audio
    }

    func now() -> TimeInterval {
        if let audio = self.audio, !audio.isFinished {
            self.lastAudioTime = audio.clock
            self.lastUpdate = CACurrentMediaTime()
            return self.lastAudioTime
        }
        return self.lastAudioTime + (CACurrentMediaTime() - self.lastUpdate)
    }
}

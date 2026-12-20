import Foundation
import AVFoundation
import QuartzCore
import ImageIO
import TelegramVoip

// Lee el video cuadro a cuadro y se lo pasa al capturador de la llamada a su velocidad real.
// Antes de que la llamada conecte repite el primer cuadro (asi la vista previa no sale negra y el video
// no avanza mientras timbra). Termina sola cuando el capturador se libera (la llamada se colgo).
final class PiconVideoFeeder {
    // Tamaño y ritmo que aguanta bien una videollamada
    private static let maxDimension: CGFloat = 1280
    private static let frameRate: Int32 = 30
    private static let waitingFrameInterval: TimeInterval = 0.25
    private static let injectTimeout: TimeInterval = 0.5

    private let url: URL
    private let onFinished: () -> Void
    private let queue = DispatchQueue(label: "picon.videoFeeder", qos: .userInteractive)
    private let lock = NSLock()
    private let playSignal = DispatchSemaphore(value: 0)
    private weak var capturer: OngoingCallVideoCapturer?
    private var isStopped = false

    init(url: URL, capturer: OngoingCallVideoCapturer, onFinished: @escaping () -> Void) {
        self.url = url
        self.capturer = capturer
        self.onFinished = onFinished
    }

    func start(isPlaying: Bool) {
        if isPlaying {
            self.playSignal.signal()
        }
        self.queue.async {
            self.run()
        }
    }

    func play() {
        self.playSignal.signal()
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

    private var isStoppedValue: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.isStopped
    }

    private func run() {
        guard let made = self.makeReader(), let firstFrame = made.output.copyNextSampleBuffer() else {
            return
        }
        let reader = made.reader
        let output = made.output

        // Mientras timbra: el primer cuadro, repetido
        while self.playSignal.wait(timeout: .now() + Self.waitingFrameInterval) == .timedOut {
            if self.isStoppedValue || !self.inject(firstFrame) {
                reader.cancelReading()
                return
            }
        }

        let startTime = CACurrentMediaTime()
        let firstTimestamp = CMSampleBufferGetPresentationTimeStamp(firstFrame).seconds
        var frame: CMSampleBuffer? = firstFrame
        while let current = frame {
            let delay = (CMSampleBufferGetPresentationTimeStamp(current).seconds - firstTimestamp) - (CACurrentMediaTime() - startTime)
            if delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            if self.isStoppedValue || !self.inject(current) {
                reader.cancelReading()
                return
            }
            frame = output.copyNextSampleBuffer()
        }

        if reader.status == .completed && !self.isStoppedValue {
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
    private func makeReader() -> (reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput)? {
        let asset = AVURLAsset(url: self.url)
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

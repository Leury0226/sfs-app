import Foundation
import AVFoundation
import TgVoipWebrtc

// Audio del video para la llamada: lo decodifica a PCM (48 kHz, mono, 16 bits) y se lo entrega al microfono de
// la llamada en lugar de la voz. No suena por la bocina del iPhone. Las muestras ya entregadas son el reloj
// del video: cada cuadro sale cuando el audio llega a su tiempo.
final class PiconAudioPlayer {
    static let sampleRate = 48000
    // Hasta dos segundos decodificados por adelantado
    private static let bufferCapacity = 2 * 48000
    private static let decodeWaitInterval: TimeInterval = 0.02

    // El que esta sonando ahora; lo lee el hilo de audio de la llamada
    private static let currentLock = NSLock()
    private static var currentPlayer: PiconAudioPlayer?

    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let lock = NSLock()
    private var buffer = [Int16](repeating: 0, count: PiconAudioPlayer.bufferCapacity)
    private var readIndex = 0
    private var availableCount = 0
    private var consumedCount: Int64 = 0
    private var isDecodeFinished = false
    private var isPlaying = false
    private var isStopped = false

    init?(asset: AVAsset) {
        guard let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return nil
        }
        reader.add(output)
        guard reader.startReading() else {
            return nil
        }
        self.reader = reader
        self.output = output
    }

    static func installCallHook() {
        PiconSetAudioFillFunction({ samples, frames, channels, sampleRate in
            PiconAudioPlayer.currentLock.lock()
            let player = PiconAudioPlayer.currentPlayer
            PiconAudioPlayer.currentLock.unlock()
            guard let player = player else {
                return false
            }
            player.fill(samples: samples, frames: frames, channels: channels, sampleRate: sampleRate)
            return true
        })
    }

    // Desde que se crea reemplaza el microfono (en silencio hasta `play`)
    func start() {
        Self.currentLock.lock()
        Self.currentPlayer = self
        Self.currentLock.unlock()
        let thread = Thread { [self] in
            self.decode()
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func play() {
        self.lock.lock()
        self.isPlaying = true
        self.lock.unlock()
    }

    func stop() {
        self.lock.lock()
        self.isStopped = true
        self.lock.unlock()
        Self.currentLock.lock()
        if Self.currentPlayer === self {
            Self.currentPlayer = nil
        }
        Self.currentLock.unlock()
    }

    // Segundos de audio ya entregados a la llamada
    var clock: TimeInterval {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return Double(self.consumedCount) / Double(Self.sampleRate)
    }

    var isFinished: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.isDecodeFinished && self.availableCount == 0
    }

    private func decode() {
        while true {
            self.lock.lock()
            let isStopped = self.isStopped
            let freeCount = Self.bufferCapacity - self.availableCount
            self.lock.unlock()
            if isStopped {
                self.reader.cancelReading()
                return
            }
            // Espera a que la llamada consuma lo que ya hay
            if freeCount < Self.sampleRate / 2 {
                Thread.sleep(forTimeInterval: Self.decodeWaitInterval)
                continue
            }
            guard let sampleBuffer = self.output.copyNextSampleBuffer() else {
                self.lock.lock()
                self.isDecodeFinished = true
                self.lock.unlock()
                return
            }
            self.append(sampleBuffer)
        }
    }

    private func append(_ sampleBuffer: CMSampleBuffer) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            return
        }
        let count = CMBlockBufferGetDataLength(blockBuffer) / MemoryLayout<Int16>.size
        guard count > 0 else {
            return
        }
        var samples = [Int16](repeating: 0, count: count)
        let status = samples.withUnsafeMutableBytes { bytes in
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else {
            return
        }
        var offset = 0
        while offset < count {
            self.lock.lock()
            let chunk = min(Self.bufferCapacity - self.availableCount, count - offset)
            var writeIndex = (self.readIndex + self.availableCount) % Self.bufferCapacity
            for i in 0 ..< chunk {
                self.buffer[writeIndex] = samples[offset + i]
                writeIndex = (writeIndex + 1) % Self.bufferCapacity
            }
            self.availableCount += chunk
            let isStopped = self.isStopped
            self.lock.unlock()
            offset += chunk
            if isStopped {
                return
            }
            if chunk == 0 {
                Thread.sleep(forTimeInterval: Self.decodeWaitInterval)
            }
        }
    }

    // Hilo de audio de la llamada: llena `frames` cuadros con el audio del video (silencio si aun no arranca).
    // Si la llamada pide otra frecuencia, se interpola desde 48 kHz
    private func fill(samples: UnsafeMutablePointer<Int16>, frames: Int, channels: Int, sampleRate: UInt32) {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        guard self.isPlaying, !self.isStopped, sampleRate > 0 else {
            samples.update(repeating: 0, count: frames * channels)
            return
        }

        let ratio = Double(Self.sampleRate) / Double(sampleRate)
        let sourceCount = min(self.availableCount, Int((Double(frames) * ratio).rounded()))
        for frame in 0 ..< frames {
            var value: Int16 = 0
            if sourceCount > 0 {
                let position = Double(frame) * ratio
                let index = min(Int(position), sourceCount - 1)
                let nextIndex = min(index + 1, sourceCount - 1)
                let fraction = position - Double(index)
                let first = Double(self.buffer[(self.readIndex + index) % Self.bufferCapacity])
                let second = Double(self.buffer[(self.readIndex + nextIndex) % Self.bufferCapacity])
                value = Int16(clamping: Int((first + (second - first) * fraction).rounded()))
            }
            for channel in 0 ..< channels {
                samples[frame * channels + channel] = value
            }
        }
        self.readIndex = (self.readIndex + sourceCount) % Self.bufferCapacity
        self.availableCount -= sourceCount
        self.consumedCount += Int64(sourceCount)
    }
}

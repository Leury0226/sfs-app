import Foundation
import UIKit
import AVFoundation

// Cuadrito flotante en tu propio iPhone con el video que se esta mandando, al mismo ritmo que lo ve la otra
// persona, y el tiempo que le queda. Se puede mover; desaparece cuando el video termina o la llamada se cuelga.
// `PiconVideoFeeder` lo maneja desde su hilo: todo pasa al hilo principal aqui.
enum PiconPreview {
    static func show(duration: TimeInterval) {
        DispatchQueue.main.async {
            PiconPreviewWindow.shared.present(duration: duration)
        }
    }

    static func display(_ sampleBuffer: CMSampleBuffer, time: TimeInterval) {
        Self.markDisplayImmediately(sampleBuffer)
        DispatchQueue.main.async {
            PiconPreviewWindow.shared.display(sampleBuffer, time: time)
        }
    }

    static func hide() {
        DispatchQueue.main.async {
            PiconPreviewWindow.shared.dismiss()
        }
    }

    // El cuadro se muestra en cuanto llega, sin esperar a su marca de tiempo
    private static func markDisplayImmediately(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true), CFArrayGetCount(attachments) > 0 else {
            return
        }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
}

final class PiconPreviewWindow: UIWindow {
    static let shared = PiconPreviewWindow()

    private static let size = CGSize(width: 108, height: 192)
    private static let margin: CGFloat = 12
    private static let topOffset: CGFloat = 96
    private static let cornerRadius: CGFloat = 14

    private let container = UIView()
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let timeLabel = UILabel()
    private var duration: TimeInterval = 0
    private var isPresented = false

    private init() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if let scene = scene {
            super.init(windowScene: scene)
        } else {
            super.init(frame: UIScreen.main.bounds)
        }
        self.windowLevel = UIWindow.Level.alert + 2
        self.backgroundColor = .clear
        self.isHidden = true

        self.container.backgroundColor = .black
        self.container.layer.cornerRadius = Self.cornerRadius
        self.container.layer.cornerCurve = .continuous
        self.container.clipsToBounds = true
        self.container.layer.borderWidth = 1
        self.container.layer.borderColor = UIColor(white: 1, alpha: 0.25).cgColor
        self.displayLayer.videoGravity = .resizeAspect
        self.container.layer.addSublayer(self.displayLayer)

        self.timeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        self.timeLabel.textColor = .white
        self.timeLabel.textAlignment = .center
        self.timeLabel.backgroundColor = UIColor(white: 0, alpha: 0.55)
        self.timeLabel.layer.cornerRadius = 8
        self.timeLabel.clipsToBounds = true
        self.container.addSubview(self.timeLabel)

        self.addSubview(self.container)
        self.container.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(self.handlePan(_:))))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Solo el cuadrito recibe toques; el resto pasa a la llamada
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return self.container.frame.contains(point)
    }

    func present(duration: TimeInterval) {
        self.duration = duration
        self.displayLayer.flushAndRemoveImage()
        self.updateTime(0)
        if !self.isPresented {
            self.isPresented = true
            let bounds = self.windowScene?.screen.bounds ?? UIScreen.main.bounds
            self.frame = bounds
            self.container.frame = CGRect(origin: CGPoint(x: Self.margin, y: Self.topOffset), size: Self.size)
            self.layoutContent()
        }
        self.isHidden = false
    }

    func display(_ sampleBuffer: CMSampleBuffer, time: TimeInterval) {
        guard self.isPresented else {
            return
        }
        if self.displayLayer.status == .failed {
            self.displayLayer.flush()
        }
        self.displayLayer.enqueue(sampleBuffer)
        self.updateTime(time)
    }

    func dismiss() {
        self.isPresented = false
        self.isHidden = true
        self.displayLayer.flushAndRemoveImage()
    }

    private func layoutContent() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.displayLayer.frame = self.container.bounds
        CATransaction.commit()
        let labelHeight: CGFloat = 18
        self.timeLabel.frame = CGRect(x: 6, y: self.container.bounds.height - labelHeight - 6, width: self.container.bounds.width - 12, height: labelHeight)
    }

    private func updateTime(_ time: TimeInterval) {
        let remaining = max(0, Int((self.duration - time).rounded(.up)))
        self.timeLabel.text = String(format: "-%d:%02d", remaining / 60, remaining % 60)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        var frame = self.container.frame
        frame.origin.x += translation.x
        frame.origin.y += translation.y
        let bounds = self.bounds.inset(by: self.safeAreaInsets)
        frame.origin.x = min(max(frame.origin.x, bounds.minX + Self.margin), bounds.maxX - frame.width - Self.margin)
        frame.origin.y = min(max(frame.origin.y, bounds.minY), bounds.maxY - frame.height)
        self.container.frame = frame
    }
}

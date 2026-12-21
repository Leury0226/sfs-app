"""Cambios minimos en el codigo de Telegram-iOS para Picon. Falla si algo no esta donde se espera."""
import json
import os
import sys

TG = sys.argv[1]
APP_NAME = 'Picon'


def patch(relative_path, old, new, count=1):
    path = os.path.join(TG, relative_path)
    with open(path, encoding='utf-8') as f:
        text = f.read()
    found = text.count(old)
    if found != count:
        sys.exit(f'ERROR: en {relative_path} esperaba {count} coincidencia(s) y encontre {found}:\n{old}')
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text.replace(old, new))
    print(f'  ok: {relative_path}')


# 1. Nombre de la app (Telegram pide que los clientes no oficiales no usen su nombre)
patch('Telegram/BUILD',
      '    <key>CFBundleDisplayName</key>\n    <string>Telegram</string>\n',
      f'    <key>CFBundleDisplayName</key>\n    <string>{APP_NAME}</string>\n',
      count=2)

for lang in ('ko', 'ar'):
    strings_path = f'Telegram/Telegram-iOS/{lang}.lproj/InfoPlist.strings'
    full = os.path.join(TG, strings_path)
    with open(full, encoding='utf-8') as f:
        lines = f.read().splitlines()
    kept = [line for line in lines if not line.strip().startswith('"CFBundleDisplayName"')]
    if len(kept) == len(lines):
        sys.exit(f'ERROR: no encontre CFBundleDisplayName en {strings_path}')
    with open(full, 'w', encoding='utf-8') as f:
        f.write('\n'.join(kept) + '\n')
    print(f'  ok: {strings_path}')

# 2. Colores del icono (degradado naranja -> rosado, para distinguirla del Telegram oficial)
icon_path = os.path.join(TG, 'Telegram/Telegram-iOS/Telegram.icon/icon.json')
with open(icon_path, encoding='utf-8') as f:
    icon_text = f.read()
replacements = [
    ('display-p3:0.21569,0.68627,0.89020,1.00000', 'srgb:1.00000,0.58431,0.00000,1.00000'),
    ('srgb:0.11373,0.57647,0.82353,1.00000', 'srgb:0.92549,0.16471,0.48235,1.00000'),
    ('srgb:0.00000,0.47843,1.00000,1.00000', 'srgb:0.92549,0.16471,0.48235,1.00000'),
]
for old, new in replacements:
    if icon_text.count(old) != 1:
        sys.exit(f'ERROR: color {old} no esta una sola vez en icon.json')
    icon_text = icon_text.replace(old, new)
json.loads(icon_text)
with open(icon_path, 'w', encoding='utf-8') as f:
    f.write(icon_text)
print('  ok: icon.json')

# 3. Modulo de la camara virtual: lo usan las llamadas (TelegramCallsUI) y el arranque de la app (TelegramUI)
patch('submodules/TelegramCallsUI/BUILD',
      '        "//submodules/TelegramVoip:TelegramVoip",\n',
      '        "//submodules/TelegramVoip:TelegramVoip",\n        "//submodules/PiconVideoSource:PiconVideoSource",\n')

patch('submodules/TelegramUI/BUILD',
      '        "//third-party/recaptcha:RecaptchaEnterprise",\n',
      '        "//third-party/recaptcha:RecaptchaEnterprise",\n        "//submodules/PiconVideoSource:PiconVideoSource",\n')

# 4. Boton flotante para elegir el video, desde que abre la app
APP_DELEGATE = 'submodules/TelegramUI/Sources/AppDelegate.swift'
patch(APP_DELEGATE,
      'import MTProtoRustEngine\n',
      'import MTProtoRustEngine\nimport PiconVideoSource\n')
patch(APP_DELEGATE,
      '''            let sharedApplicationContext = SharedApplicationContext(sharedContext: sharedContext, notificationManager: notificationManager, wakeupManager: wakeupManager)
''',
      '''            let sharedApplicationContext = SharedApplicationContext(sharedContext: sharedContext, notificationManager: notificationManager, wakeupManager: wakeupManager)
            PiconVideoSource.shared.showButton()
''')

# 5. Videollamadas 1 a 1: el capturador sale de la camara virtual (el video elegido, o la camara si esta apagada)
CALL = 'submodules/TelegramCallsUI/Sources/PresentationCall.swift'
patch(CALL,
      'import LiquidGlassShapes\n',
      'import LiquidGlassShapes\nimport PiconVideoSource\n')
patch(CALL,
      '            self.videoCapturer = OngoingCallVideoCapturer()\n',
      '            self.videoCapturer = PiconVideoSource.shared.makeCapturer(isCallConnected: false)\n')
patch(CALL,
      '            let videoCapturer = OngoingCallVideoCapturer()\n            self.videoCapturer = videoCapturer\n',
      '            let videoCapturer = PiconVideoSource.shared.makeCapturer(isCallConnected: self.activeTimestamp != nil)\n            self.videoCapturer = videoCapturer\n',
      count=2)

# Al conectar arranca el video; cuando el video termina, cuelga la llamada
patch(CALL,
      '''                    case .connected:
                        let timestamp: Double
                        if let activeTimestamp = self.activeTimestamp {
                            timestamp = activeTimestamp
                        } else {
                            timestamp = CFAbsoluteTimeGetCurrent()
                            self.activeTimestamp = timestamp
                        }
''',
      '''                    case .connected:
                        let timestamp: Double
                        if let activeTimestamp = self.activeTimestamp {
                            timestamp = activeTimestamp
                        } else {
                            timestamp = CFAbsoluteTimeGetCurrent()
                            self.activeTimestamp = timestamp
                            PiconVideoSource.shared.callDidConnect(capturer: self.videoCapturer, hangUp: { [weak self] in
                                let _ = self?.hangUp().start()
                            })
                        }
''')

# Respaldo: cada vez que la pantalla de la llamada pasa a "activa" tambien arranca el video
patch(CALL,
      '''            if let presentationState {
                self.statePromise.set(presentationState)
''',
      '''            if let presentationState {
                if case .active = presentationState.state {
                    PiconVideoSource.shared.callDidConnect(capturer: self.videoCapturer, hangUp: { [weak self] in
                        let _ = self?.hangUp().start()
                    })
                }
                self.statePromise.set(presentationState)
''')

# Con el video no hay camara que voltear
patch(CALL,
      '''    public func switchVideoCamera() {
        if self.isMovedToConference {
            return
        }
''',
      '''    public func switchVideoCamera() {
        if self.isMovedToConference || PiconVideoSource.shared.isVirtual(self.videoCapturer) {
            return
        }
''')

# 6. Audio del video: el microfono de la llamada pasa por `WrappedAudioDeviceModuleIOS`. Antes de mandarlo a
#    WebRTC le pregunta a la camara virtual (`PiconSetAudioFillFunction`) si lo reemplaza por el audio del video
HEADER = 'submodules/TgVoipWebrtc/PublicHeaders/TgVoipWebrtc/OngoingCallThreadLocalContext.h'
patch(HEADER,
      '#ifndef OngoingCallContext_h\n#define OngoingCallContext_h\n\n#import <Foundation/Foundation.h>\n',
      '''#ifndef OngoingCallContext_h
#define OngoingCallContext_h

#import <Foundation/Foundation.h>

// Picon: reemplaza el audio del microfono (PCM de 16 bits intercalado). Devuelve true si lo cambio
typedef bool (*PiconAudioFillFunction)(int16_t * _Nonnull samples, size_t frames, size_t channels, uint32_t sampleRate);
#ifdef __cplusplus
extern "C" {
#endif
void PiconSetAudioFillFunction(PiconAudioFillFunction _Nullable fill);
#ifdef __cplusplus
}
#endif
''')

WEBRTC = 'submodules/TgVoipWebrtc/Sources/OngoingCallThreadLocalContext.mm'
patch(WEBRTC,
      '''class WrappedAudioDeviceModuleIOS : public tgcalls::DefaultWrappedAudioDeviceModule, public webrtc::AudioTransport {
public:
    WrappedAudioDeviceModuleIOS(webrtc::scoped_refptr<webrtc::AudioDeviceModule> impl) :
    tgcalls::DefaultWrappedAudioDeviceModule(impl) {
    }
''',
      '''static std::atomic<PiconAudioFillFunction> piconAudioFill{nullptr};

void PiconSetAudioFillFunction(PiconAudioFillFunction _Nullable fill) {
    piconAudioFill.store(fill);
}

class WrappedAudioDeviceModuleIOS : public tgcalls::DefaultWrappedAudioDeviceModule, public webrtc::AudioTransport {
public:
    WrappedAudioDeviceModuleIOS(webrtc::scoped_refptr<webrtc::AudioDeviceModule> impl) :
    tgcalls::DefaultWrappedAudioDeviceModule(impl) {
    }

private:
    std::vector<int16_t> _piconSamples;

    // Con la camara virtual activa, el audio del video en lugar del microfono
    const void *piconCapturedSamples(const void *audioSamples, size_t nSamples, size_t nBytesPerSample, size_t nChannels, uint32_t samplesPerSec) {
        PiconAudioFillFunction fill = piconAudioFill.load();
        if (!fill || nChannels == 0 || nBytesPerSample != nChannels * sizeof(int16_t)) {
            return audioSamples;
        }
        size_t count = nSamples * nChannels;
        if (_piconSamples.size() < count) {
            _piconSamples.resize(count);
        }
        memcpy(_piconSamples.data(), audioSamples, count * sizeof(int16_t));
        if (!fill(_piconSamples.data(), nSamples, nChannels, samplesPerSec)) {
            return audioSamples;
        }
        return _piconSamples.data();
    }

public:
''')
patch(WEBRTC,
      '''        _mutex.Lock();
        if (!_audioTransports.empty()) {
            for (size_t i = 0; i < _audioTransports.size(); i++) {
                _audioTransports[i].first->RecordedDataIsAvailable(
                    audioSamples,
''',
      '''        _mutex.Lock();
        const void *capturedSamples = piconCapturedSamples(audioSamples, nSamples, nBytesPerSample, nChannels, samplesPerSec);
        if (!_audioTransports.empty()) {
            for (size_t i = 0; i < _audioTransports.size(); i++) {
                _audioTransports[i].first->RecordedDataIsAvailable(
                    capturedSamples,
''',
      count=2)

# 7. Lives y chats de video de grupos y canales: el mismo video en lugar de la camara
VIDEO_CHAT = 'submodules/TelegramCallsUI/Sources/VideoChatScreen.swift'
patch(VIDEO_CHAT,
      'import AlertComponent\n',
      'import AlertComponent\nimport PiconVideoSource\n')
# La vista previa muestra el primer cuadro; al compartir arranca el video y, cuando termina, finaliza el live
patch(VIDEO_CHAT,
      '''                    var isFrontCamera = true
                    let videoCapturer = OngoingCallVideoCapturer()
''',
      '''                    var isFrontCamera = true
                    let videoCapturer = PiconVideoSource.shared.makeCapturer(isCallConnected: false)
''')
patch(VIDEO_CHAT,
      '''                            currentCall.requestVideo(capturer: videoCapturer, useFrontCamera: isFrontCamera)
                        }, switchCamera: {
                            Queue.mainQueue().after(0.1) {
''',
      '''                            currentCall.requestVideo(capturer: videoCapturer, useFrontCamera: isFrontCamera)
                            PiconVideoSource.shared.callDidConnect(capturer: videoCapturer, hangUp: { [weak self] in
                                guard let self, let currentCall = self.currentCall else {
                                    return
                                }
                                // Al terminar el video se finaliza el live (si se puede; si no, se sale)
                                if case let .group(groupCall) = currentCall {
                                    let _ = groupCall.leave(terminateIfPossible: true).startStandalone()
                                    if let controller = self.environment?.controller() as? VideoChatScreenV2Impl {
                                        controller.dismiss(closing: true, manual: false)
                                    }
                                } else {
                                    currentCall.disableVideo()
                                }
                            })
                        }, switchCamera: {
                            if PiconVideoSource.shared.isVirtual(videoCapturer) {
                                return
                            }
                            Queue.mainQueue().after(0.1) {
''')

GROUP_CALL = 'submodules/TelegramCallsUI/Sources/PresentationGroupCall.swift'
patch(GROUP_CALL,
      'import LiquidGlassShapes\n',
      'import LiquidGlassShapes\nimport PiconVideoSource\n')
# Ya dentro del live: el video arranca de una vez
patch(GROUP_CALL,
      '''        if self.videoCapturer == nil {
            let videoCapturer = OngoingCallVideoCapturer()
            self.videoCapturer = videoCapturer
        }
''',
      '''        if self.videoCapturer == nil {
            let videoCapturer = PiconVideoSource.shared.makeCapturer(isCallConnected: true)
            self.videoCapturer = videoCapturer
        }
''',
      count=2)
patch(GROUP_CALL,
      '''    public func switchVideoCamera() {
        self.useFrontCamera = !self.useFrontCamera
''',
      '''    public func switchVideoCamera() {
        if PiconVideoSource.shared.isVirtual(self.videoCapturer) {
            return
        }
        self.useFrontCamera = !self.useFrontCamera
''')

# 8. Vista previa propia: el capturador "custom" de tgcalls no le pasaba sus cuadros a la vista local, asi que
#    en tu iPhone no se veia el video. Ahora los recibe (y Telegram deja cambiar grande/chiquito como con la camara)
CUSTOM_CAPTURER_H = 'submodules/TgVoipWebrtc/tgcalls/tgcalls/platform/darwin/CustomExternalCapturer.h'
patch(CUSTOM_CAPTURER_H,
      '''- (instancetype)initWithSource:(webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface>)source;
''',
      '''- (instancetype)initWithSource:(webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface>)source;

- (void)setUncroppedSink:(std::shared_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>>)sink;
''')

CUSTOM_CAPTURER = 'submodules/TgVoipWebrtc/tgcalls/tgcalls/platform/darwin/CustomExternalCapturer.mm'
patch(CUSTOM_CAPTURER,
      '''@interface CustomExternalCapturer () {
    webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> _source;
}
''',
      '''@interface CustomExternalCapturer () {
    webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> _source;
    std::shared_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>> _uncroppedSink;
}
''')
patch(CUSTOM_CAPTURER,
      '''- (void)dealloc {
}
''',
      '''- (void)dealloc {
    if (_uncroppedSink) {
        _source->RemoveSink(_uncroppedSink.get());
    }
}

- (void)setUncroppedSink:(std::shared_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>>)sink {
    if (_uncroppedSink) {
        _source->RemoveSink(_uncroppedSink.get());
    }
    _uncroppedSink = sink;
    if (_uncroppedSink) {
        _source->AddOrUpdateSink(_uncroppedSink.get(), rtc::VideoSinkWants());
    }
}
''')

CAPTURER_INTERFACE = 'submodules/TgVoipWebrtc/tgcalls/tgcalls/platform/darwin/VideoCapturerInterfaceImpl.mm'
patch(CAPTURER_INTERFACE,
      '''- (void)setUncroppedSink:(std::shared_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>>)sink {
#ifdef WEBRTC_IOS
    if (_videoCameraCapturer) {
        [_videoCameraCapturer setUncroppedSink:sink];
    }
''',
      '''- (void)setUncroppedSink:(std::shared_ptr<rtc::VideoSinkInterface<webrtc::VideoFrame>>)sink {
#ifdef WEBRTC_IOS
    if (_videoCameraCapturer) {
        [_videoCameraCapturer setUncroppedSink:sink];
    }
    if (_customExternalCapturer) {
        [_customExternalCapturer setUncroppedSink:sink];
    }
''')

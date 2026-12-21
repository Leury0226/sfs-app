# CHANGELOG - Picon para iPhone

## v0.5.0 - 2026-12-20
- Vista previa en tu iPhone (`PiconPreview`): mientras se manda el video, un cuadrito flotante lo muestra al
  mismo ritmo que lo ve la otra persona, con el tiempo que le queda. Se puede mover y se quita solo al terminar
  el video o colgar. Funciona en videollamadas y lives.

## v0.4.0 - 2026-12-20
- Lives y chats de video de grupos y canales: con el video activado, al compartir "camara" se manda el video y
  su audio (`VideoChatScreen`, `PresentationGroupCall`). La vista previa muestra el primer cuadro; arranca al
  compartir y, cuando termina, deja de compartir el video (no cierra el live).
- En el live, con el video activo, voltear camara no hace nada.

## v0.3.1 - 2026-12-20
- Arreglo: el video se quedaba en el primer cuadro (pausado) en la llamada. Ahora cada capturador tiene su
  propio lector y arranca con el capturador que usa la llamada, al conectar y tambien cuando la pantalla de la
  llamada pasa a "activa" (respaldo).
- El audio del video reemplaza el microfono solo desde que arranca el video.

## v0.3.0 - 2026-12-20
- Audio del video en la llamada (`PiconAudioPlayer`): se decodifica a 48 kHz y va en lugar del microfono
  (enganche en `WrappedAudioDeviceModuleIOS::RecordedDataIsAvailable` de TgVoipWebrtc). No suena por la bocina.
- Sincronizacion: el audio entregado a la llamada es el reloj; cada cuadro sale cuando el audio llega a su
  tiempo. Videos sin audio siguen a velocidad real.
- La llamada se cuelga cuando terminan la imagen y el audio.

## v0.2.0 - 2026-12-19
- Camara virtual, solo imagen (`PiconVideoSource`): boton flotante para elegir un video de Fotos o Archivos y
  activarlo. En las videollamadas 1 a 1 la otra persona ve ese video y la camara no se abre (capturador
  "custom" de Telegram, el mismo de compartir pantalla).
- El video sale derecho segun como se grabo, a maximo 1280 px y 30 cuadros por segundo. Mientras timbra se ve
  el primer cuadro; arranca cuando la llamada conecta y al terminar cuelga la llamada.
- Con el video activo, el boton de voltear camara no hace nada.
- Todavia sin el audio del video (paso 3).

## v0.1.0 - 2026-12-19
- Base: Telegram-iOS (commit `f1dd7a2`) con nombre Picon, icono naranja/rosado y bundle ID propio
  (`com.picon.videollamada`), asi se instala al lado del Telegram oficial.
- Compila en GitHub Actions (`.github/workflows/videollamada.yml`, rama `videollamada`) y sale el `.ipa`
  para instalar con Sideloadly.

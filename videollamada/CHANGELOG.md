# CHANGELOG - Picon para iPhone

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

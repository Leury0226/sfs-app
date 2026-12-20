#!/bin/bash
# Aplica los cambios de Picon sobre una copia de Telegram-iOS (ruta en $1).
# Cada cambio verifica que el codigo de Telegram sea el esperado; si no, se detiene con error.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TG="$1"

echo "==> Modulo de la camara virtual"
rm -rf "$TG/submodules/PiconVideoSource"
cp -R "$HERE/PiconVideoSource" "$TG/submodules/PiconVideoSource"

echo "==> Cambios en el codigo de Telegram"
python3 "$HERE/patch_telegram.py" "$TG"

echo "Listo: cambios de Picon aplicados"

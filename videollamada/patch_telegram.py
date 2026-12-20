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

#!/bin/bash
# Compila e empacota o Clipboard.app.
#   ./build.sh            → compila e empacota em build/Clipboard.app
#   ./build.sh --run      → também (re)inicia o app
#   ./build.sh --install  → copia para /Applications
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Clipboard"
EXECUTABLE="ClipboardManager"
BUNDLE="build/${APP_NAME}.app"

echo "→ compilando (release)…"
swift build -c release 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\]' || true
BINARY=$(swift build -c release --show-bin-path)/${EXECUTABLE}
[ -x "$BINARY" ] || { echo "✗ binário não encontrado"; exit 1; }

echo "→ montando o bundle…"
rm -rf "$BUNDLE"
mkdir -p "${BUNDLE}/Contents/MacOS" "${BUNDLE}/Contents/Resources"
cp "$BINARY" "${BUNDLE}/Contents/MacOS/${EXECUTABLE}"
cp Resources/Info.plist "${BUNDLE}/Contents/Info.plist"
printf 'APPL????' > "${BUNDLE}/Contents/PkgInfo"

if [ ! -f build/AppIcon.icns ]; then
    echo "→ gerando o ícone…"
    rm -rf build/AppIcon.iconset
    swift Tools/MakeIcon.swift build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
    rm -rf build/AppIcon.iconset
fi
cp build/AppIcon.icns "${BUNDLE}/Contents/Resources/AppIcon.icns"

# Assinar com uma identidade real (quando existir) importa mais do que parece:
# o TCC amarra a permissão de Acessibilidade à assinatura. Com ad-hoc, o cdhash
# muda a cada build e o macOS revoga a permissão — a colagem automática pararia
# de funcionar a cada recompilação.
# A escolha precisa ser estável entre builds: `security` não garante ordem, e
# trocar de certificado equivale a trocar de app aos olhos do TCC.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2}' | sort | head -1)}"
if [ -n "$IDENTITY" ]; then
    echo "→ assinando (${IDENTITY:0:12}…)"
    codesign --force --sign "$IDENTITY" --timestamp=none "$BUNDLE"
else
    echo "→ assinando (ad-hoc — a permissão de Acessibilidade cairá a cada build)"
    codesign --force --sign - --timestamp=none "$BUNDLE" 2>/dev/null
fi

echo "✓ ${BUNDLE}"

if [[ "${1:-}" == "--install" ]]; then
    osascript -e 'quit app "Clipboard"' 2>/dev/null || true
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$BUNDLE" /Applications/
    echo "✓ instalado em /Applications/${APP_NAME}.app"
    open "/Applications/${APP_NAME}.app"
elif [[ "${1:-}" == "--run" ]]; then
    pkill -x "$EXECUTABLE" 2>/dev/null || true
    sleep 0.3
    open "$BUNDLE"
    echo "✓ rodando — procure o ícone na barra de menus"
fi

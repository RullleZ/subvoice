#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

MODELS_SRC="${PROJECT_DIR}/Sources/SubVoice/Resources/models"
MODELS_ROOT="/tmp/subvoice-models-root"
PKG_OUT="${PROJECT_DIR}/SubVoice-Models.pkg"

if [ ! -d "${MODELS_SRC}" ]; then
    echo "❌ Models directory not found at ${MODELS_SRC}"
    exit 1
fi

echo "📦 Packaging Silero & Piper models into ${PKG_OUT}..."
rm -rf "${MODELS_ROOT}"
mkdir -p "${MODELS_ROOT}/SubVoice/models"
cp -R "${MODELS_SRC}/"* "${MODELS_ROOT}/SubVoice/models/"

pkgbuild \
    --root "${MODELS_ROOT}" \
    --install-location "/Library/Application Support" \
    --identifier "com.antigravity.subvoice.models.pkg" \
    --version "1.0" \
    "${PKG_OUT}"

rm -rf "${MODELS_ROOT}"
echo "🎉 SUCCESS: SubVoice-Models.pkg built at ${PKG_OUT}"

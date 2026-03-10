#!/usr/bin/env bash
# =============================================================================
# download-models-test.sh
# Télécharge un modèle léger pour tester la stack TOM
# Usage : ./scripts/download-models-test.sh
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'
NC='\033[0m'
log_info() { echo -e "${GREEN}[INFO]${NC}  $*"; }

MODELS_DIR="${MODELS_DIR:-/opt/tom/models}"
MODEL="${CHAT_MODEL:-Qwen/Qwen2.5-1.5B-Instruct}"

# Installer huggingface-cli si absent
if ! command -v huggingface-cli &>/dev/null; then
    log_info "Installation de huggingface-cli..."
    pip install -U huggingface_hub[cli]
fi

mkdir -p "$MODELS_DIR"

log_info "Téléchargement du modèle de test : ${MODEL}"
log_info "Destination : ${MODELS_DIR}/${MODEL}"

huggingface-cli download "$MODEL" \
    --local-dir "${MODELS_DIR}/${MODEL}" \
    --local-dir-use-symlinks False \
    --resume-download

log_info "✅ Modèle téléchargé : ${MODEL}"
du -sh "${MODELS_DIR}/${MODEL}"

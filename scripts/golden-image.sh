#!/usr/bin/env bash
# =============================================================================
# golden-image.sh
# Génère une image golden de la partition système après validation du benchmark
# Usage : sudo ./scripts/golden-image.sh [DEVICE] [OUTPUT_DIR]
# =============================================================================
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── Vérifications ───────────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    log_error "Ce script doit être exécuté en tant que root (sudo)."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT_FILE="${SCRIPT_DIR}/../benchmark-report.json"
SOURCE_DEVICE="${1:-/dev/sda}"
OUTPUT_DIR="${2:-/opt/tom/golden-images}"
DATE_TAG=$(date +%Y-%m-%d)
IMAGE_NAME="tom-golden-${DATE_TAG}.img"
IMAGE_PATH="${OUTPUT_DIR}/${IMAGE_NAME}"

# ─── Vérification du benchmark ──────────────────────────────────────────────
if [[ ! -f "$REPORT_FILE" ]]; then
    log_error "benchmark-report.json introuvable."
    log_error "Lancez d'abord : ./scripts/benchmark.sh"
    exit 1
fi

OVERALL=$(python3 -c "import json; print(json.load(open('${REPORT_FILE}'))['overall'])" 2>/dev/null || echo "unknown")
if [[ "$OVERALL" != "go" ]]; then
    log_error "Le benchmark indique '${OVERALL}'. Résultat 'go' requis pour créer l'image golden."
    log_error "Corrigez les problèmes et relancez benchmark.sh."
    exit 1
fi
log_info "✅ Benchmark : ${OVERALL}"

# ─── Vérification de l'espace disque ────────────────────────────────────────
mkdir -p "$OUTPUT_DIR"

DEVICE_SIZE_BYTES=$(blockdev --getsize64 "$SOURCE_DEVICE" 2>/dev/null || echo 0)
DEVICE_SIZE_GB=$((DEVICE_SIZE_BYTES / 1024 / 1024 / 1024))
AVAILABLE_GB=$(df -BG "$OUTPUT_DIR" | tail -1 | awk '{print $4}' | tr -d 'G')

log_info "Partition source : ${SOURCE_DEVICE} (${DEVICE_SIZE_GB} GB)"
log_info "Espace disponible : ${AVAILABLE_GB} GB dans ${OUTPUT_DIR}"

if [[ "$AVAILABLE_GB" -lt "$DEVICE_SIZE_GB" ]]; then
    log_error "Espace insuffisant. ${DEVICE_SIZE_GB} GB requis, ${AVAILABLE_GB} GB disponibles."
    exit 1
fi

# ─── Avertissement ───────────────────────────────────────────────────────────
log_warn "ATTENTION : cette opération va créer une image de ${DEVICE_SIZE_GB} GB."
log_warn "Device source : ${SOURCE_DEVICE}"
log_warn "Destination   : ${IMAGE_PATH}"
echo ""
read -r -p "Continuer ? (oui/non) : " CONFIRM
if [[ "$CONFIRM" != "oui" ]]; then
    log_info "Annulé."
    exit 0
fi

# ─── Snapshot dd ─────────────────────────────────────────────────────────────
log_info "Création de l'image golden... (cela peut prendre un certain temps)"
log_info "Commande : dd if=${SOURCE_DEVICE} of=${IMAGE_PATH} bs=4M status=progress"

dd if="$SOURCE_DEVICE" of="$IMAGE_PATH" bs=4M status=progress conv=fsync

if [[ $? -ne 0 ]]; then
    log_error "Échec de la création de l'image."
    rm -f "$IMAGE_PATH"
    exit 1
fi

# ─── Calcul SHA256 ───────────────────────────────────────────────────────────
log_info "Calcul du SHA256 de l'image..."
SHA256=$(sha256sum "$IMAGE_PATH" | awk '{print $1}')
echo "$SHA256  ${IMAGE_NAME}" > "${IMAGE_PATH}.sha256"

IMAGE_SIZE_GB=$(du -BG "$IMAGE_PATH" | awk '{print $1}')

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo ""
echo "================================================================="
log_info "✅ Image golden créée avec succès !"
echo "  Fichier : ${IMAGE_PATH}"
echo "  Taille  : ${IMAGE_SIZE_GB}"
echo "  SHA256  : ${SHA256}"
echo "  Checksum: ${IMAGE_PATH}.sha256"
echo "================================================================="

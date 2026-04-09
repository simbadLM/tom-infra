#!/usr/bin/env bash
# =============================================================================
# prepare-disk.sh
# EXÉCUTÉ SUR UNE MACHINE AVEC ACCÈS INTERNET
#
# Télécharge tout (images Docker, modèles HuggingFace, packages Python)
# et écrit directement sur un disque externe pour transfert via station blanche.
#
# Usage : ./scripts/prepare-disk.sh --output /media/disk
# =============================================================================
set -euo pipefail

# ─── Couleurs ────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }
log_step()  { echo -e "${CYAN}[STEP]${NC} $*"; }

# ─── Arguments ───────────────────────────────────────────────────────────────
OUTPUT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        *) log_error "Argument inconnu : $1"; exit 1 ;;
    esac
done

if [[ -z "$OUTPUT_DIR" ]]; then
    echo "Usage: $0 --output /media/disk"
    echo ""
    echo "Télécharge toutes les ressources TOM depuis internet"
    echo "et les écrit sur un disque externe pour la station blanche."
    echo ""
    echo "Variables d'environnement :"
    echo "  HF_TOKEN          Token HuggingFace (optionnel si modèles publics)"
    echo "  DRIVERS_SRC       Répertoire contenant les .deb NVIDIA (optionnel)"
    exit 1
fi

# ─── Configuration ───────────────────────────────────────────────────────────
HF_TOKEN="${HF_TOKEN:-}"
DRIVERS_SRC="${DRIVERS_SRC:-}"

IMAGES_DIR="${OUTPUT_DIR}/images"
MODELS_DIR="${OUTPUT_DIR}/models"
PACKAGES_DIR="${OUTPUT_DIR}/packages"
DRIVERS_DIR="${OUTPUT_DIR}/drivers"
MANIFEST_FILE="${OUTPUT_DIR}/manifest.json"
DISK_SHA_FILE="${OUTPUT_DIR}/disk-sha256.txt"

# Images Docker (source complète → nom local pour le .tar)
declare -A DOCKER_IMAGES=(
    ["vllm/vllm-openai:latest"]="vllm-openai"
    ["qdrant/qdrant:latest"]="qdrant"
    ["ghcr.io/open-webui/open-webui:main"]="open-webui"
    ["otel/opentelemetry-collector-contrib:latest"]="otel-collector"
    ["prom/prometheus:latest"]="prometheus"
    ["grafana/loki:latest"]="loki"
    ["grafana/grafana:latest"]="grafana"
)

# Modèles HuggingFace (id → chemin de destination)
declare -A HF_MODELS=(
    ["mistralai/Devstral-Small-2-24B-Instruct-2512"]="mistralai/Devstral-Small-2-24B-Instruct-2512"
    ["cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"]="cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    ["BAAI/bge-m3"]="BAAI/bge-m3"
)

ERRORS=0

# ─── Vérifications préalables ────────────────────────────────────────────────
log_info "═══════════════════════════════════════════════════════════════"
log_info "TOM — Préparation du disque externe (depuis internet)"
log_info "Destination : ${OUTPUT_DIR}"
log_info "═══════════════════════════════════════════════════════════════"
echo ""

if [[ ! -d "$OUTPUT_DIR" ]]; then
    log_error "Le répertoire ${OUTPUT_DIR} n'existe pas."
    log_error "Montez le disque externe puis réessayez."
    exit 1
fi

if ! command -v docker &>/dev/null; then
    log_error "Docker est requis."
    exit 1
fi

# Vérifier l'espace disponible (minimum 200 GB recommandé)
AVAILABLE_KB=$(df -k "$OUTPUT_DIR" 2>/dev/null | tail -1 | awk '{print $4}')
AVAILABLE_GB=$((AVAILABLE_KB / 1024 / 1024))
log_info "Espace disponible : ${AVAILABLE_GB} GB"
if [[ "$AVAILABLE_GB" -lt 200 ]]; then
    log_warn "⚠️ 200 GB recommandés minimum. Espace disponible : ${AVAILABLE_GB} GB."
    read -r -p "Continuer quand même ? (oui/non) : " CONFIRM
    [[ "$CONFIRM" != "oui" ]] && exit 0
fi

mkdir -p "$IMAGES_DIR" "$MODELS_DIR" "$PACKAGES_DIR" "$DRIVERS_DIR"

MANIFEST_ENTRIES=()

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 1 : Images Docker — pull + save
# ═══════════════════════════════════════════════════════════════════════════════
log_step "1/4 — Images Docker (docker pull → docker save → disque)"
echo ""

IMAGE_COUNT=0
IMAGE_TOTAL=${#DOCKER_IMAGES[@]}

for source_image in "${!DOCKER_IMAGES[@]}"; do
    local_name="${DOCKER_IMAGES[$source_image]}"
    tar_file="${IMAGES_DIR}/${local_name}.tar"
    ((IMAGE_COUNT++))

    log_info "[${IMAGE_COUNT}/${IMAGE_TOTAL}] ${source_image}"

    # Pull
    if ! docker pull "${source_image}"; then
        log_error "  Échec pull : ${source_image}"
        ((ERRORS++))
        continue
    fi

    # Save
    log_info "  docker save → ${local_name}.tar"
    if ! docker save "${source_image}" -o "$tar_file"; then
        log_error "  Échec save : ${tar_file}"
        ((ERRORS++))
        continue
    fi

    TAR_SHA=$(sha256sum "$tar_file" | awk '{print $1}')
    TAR_SIZE=$(stat -f%z "$tar_file" 2>/dev/null || stat -c%s "$tar_file" 2>/dev/null || echo "0")

    MANIFEST_ENTRIES+=("{\"type\":\"docker-image\",\"name\":\"${local_name}\",\"source\":\"${source_image}\",\"file\":\"images/${local_name}.tar\",\"sha256\":\"${TAR_SHA}\",\"size_bytes\":${TAR_SIZE}}")

    log_info "  ✅ $(numfmt --to=iec "${TAR_SIZE}" 2>/dev/null || echo "${TAR_SIZE} bytes") — sha256:${TAR_SHA:0:12}…"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 2 : Modèles HuggingFace
# ═══════════════════════════════════════════════════════════════════════════════
log_step "2/4 — Modèles HuggingFace (huggingface-cli download → disque)"
echo ""

# Installer huggingface-cli si absent
if ! command -v huggingface-cli &>/dev/null; then
    log_info "Installation de huggingface-cli..."
    pip install -U "huggingface_hub[cli]"
fi

if [[ -n "$HF_TOKEN" ]]; then
    log_info "Connexion à HuggingFace..."
    huggingface-cli login --token "$HF_TOKEN" --add-to-git-credential 2>/dev/null || true
fi

MODEL_COUNT=0
MODEL_TOTAL=${#HF_MODELS[@]}

for model_id in "${!HF_MODELS[@]}"; do
    dest_path="${HF_MODELS[$model_id]}"
    model_dir="${MODELS_DIR}/${dest_path}"
    ((MODEL_COUNT++))

    log_info "[${MODEL_COUNT}/${MODEL_TOTAL}] ${model_id}"
    log_info "  → ${model_dir}"

    mkdir -p "$(dirname "$model_dir")"

    if ! huggingface-cli download "$model_id" \
        --local-dir "$model_dir" \
        --local-dir-use-symlinks False \
        --resume-download; then
        log_error "  Échec téléchargement : ${model_id}"
        ((ERRORS++))
        continue
    fi

    # SHA256 composite des fichiers modèle
    MODEL_SHA=$(find "$model_dir" -type f \( -name "*.safetensors" -o -name "*.bin" -o -name "*.onnx" -o -name "*.model" \) \
        -exec sha256sum {} \; 2>/dev/null | sha256sum | awk '{print $1}')
    MODEL_SIZE=$(du -sb "$model_dir" 2>/dev/null | awk '{print $1}' || echo "0")

    MANIFEST_ENTRIES+=("{\"type\":\"model\",\"name\":\"${model_id}\",\"path\":\"models/${dest_path}\",\"sha256\":\"${MODEL_SHA}\",\"size_bytes\":${MODEL_SIZE}}")

    log_info "  ✅ $(numfmt --to=iec "${MODEL_SIZE}" 2>/dev/null || echo "${MODEL_SIZE} bytes")"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 3 : Packages Python
# ═══════════════════════════════════════════════════════════════════════════════
log_step "3/4 — Packages Python (pip download → disque)"
echo ""

log_info "Téléchargement des packages Python..."
if pip download huggingface_hub \
    -d "$PACKAGES_DIR" \
    --no-cache-dir 2>/dev/null; then
    PKG_COUNT=$(ls -1 "$PACKAGES_DIR" 2>/dev/null | wc -l | tr -d ' ')
    log_info "✅ ${PKG_COUNT} packages téléchargés"

    # SHA256 de chaque package
    for pkg_file in "$PACKAGES_DIR"/*; do
        [[ -f "$pkg_file" ]] || continue
        PKG_SHA=$(sha256sum "$pkg_file" | awk '{print $1}')
        PKG_SIZE=$(stat -f%z "$pkg_file" 2>/dev/null || stat -c%s "$pkg_file" 2>/dev/null || echo "0")
        PKG_NAME=$(basename "$pkg_file")
        MANIFEST_ENTRIES+=("{\"type\":\"python-package\",\"name\":\"${PKG_NAME}\",\"file\":\"packages/${PKG_NAME}\",\"sha256\":\"${PKG_SHA}\",\"size_bytes\":${PKG_SIZE}}")
    done
else
    log_error "Échec pip download"
    ((ERRORS++))
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 3b : Drivers NVIDIA (copie si source fournie)
# ═══════════════════════════════════════════════════════════════════════════════
if [[ -n "$DRIVERS_SRC" && -d "$DRIVERS_SRC" ]]; then
    log_step "3b — Copie des drivers NVIDIA depuis ${DRIVERS_SRC}"
    cp -r "${DRIVERS_SRC}/"* "$DRIVERS_DIR/" 2>/dev/null && \
        log_info "✅ Drivers copiés dans ${DRIVERS_DIR}/" || \
        log_warn "⚠️ Échec copie des drivers"
    echo ""
else
    log_warn "Pas de DRIVERS_SRC défini. Pensez à copier manuellement les drivers dans :"
    log_warn "  ${DRIVERS_DIR}/"
    echo ""
fi

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 4 : Manifest + disk-sha256.txt
# ═══════════════════════════════════════════════════════════════════════════════
log_step "4/4 — Génération du manifest et des checksums"
echo ""

# Génération du manifest.json
MANIFEST_JSON=$(printf '%s,' "${MANIFEST_ENTRIES[@]}")
MANIFEST_JSON="[${MANIFEST_JSON%,}]"

cat > "$MANIFEST_FILE" <<EOF
{
  "release_tag": "tom-release-$(date +%Y-%m-%d)",
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "resources": ${MANIFEST_JSON}
}
EOF

# Valider le JSON
if python3 -m json.tool "$MANIFEST_FILE" > /dev/null 2>&1; then
    log_info "✅ manifest.json valide"
else
    log_warn "⚠️ manifest.json peut contenir des erreurs de format"
fi

# Génération de disk-sha256.txt (checksums de tous les fichiers du disque)
log_info "Calcul des SHA256 de tous les fichiers..."
(
    cd "$OUTPUT_DIR"
    find . -type f ! -name "disk-sha256.txt" -print0 | sort -z | xargs -0 sha256sum
) > "$DISK_SHA_FILE"

TOTAL_FILES=$(wc -l < "$DISK_SHA_FILE" | tr -d ' ')
TOTAL_SIZE=$(du -sh "$OUTPUT_DIR" 2>/dev/null | awk '{print $1}')
DRIVERS_COUNT=$(find "$DRIVERS_DIR" -type f 2>/dev/null | wc -l | tr -d ' ')

echo ""

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════════════════"
echo ""
if [[ $ERRORS -gt 0 ]]; then
    log_error "🔴 NO-GO — ${ERRORS} erreur(s) rencontrée(s)"
    echo ""
    log_error "Corrigez les erreurs ci-dessus et relancez le script."
else
    log_info "🟢 GO — Disque prêt pour la station blanche"
fi
echo ""
echo "  Contenu du disque :"
echo "    Images Docker    : ${IMAGE_TOTAL} fichiers .tar"
echo "    Modèles IA       : ${MODEL_TOTAL}"
echo "    Packages Python  : ${PKG_COUNT:-0}"
echo "    Drivers NVIDIA   : ${DRIVERS_COUNT} fichiers"
echo "    Fichiers totaux  : ${TOTAL_FILES}"
echo "    Taille totale    : ${TOTAL_SIZE}"
echo ""
echo "  Checksums :"
echo "    manifest.json    : ${MANIFEST_FILE}"
echo "    disk-sha256.txt  : ${DISK_SHA_FILE}"
echo ""

if [[ "$DRIVERS_COUNT" -eq 0 ]]; then
    echo "  ┌─────────────────────────────────────────────────────────┐"
    echo "  │  ⚠️  DRIVERS NVIDIA MANQUANTS !                         │"
    echo "  │  Copiez les .deb dans : ${DRIVERS_DIR}/                 │"
    echo "  │  AVANT de passer en station blanche.                    │"
    echo "  └─────────────────────────────────────────────────────────┘"
    echo ""
fi

echo "  ┌─────────────────────────────────────────────────────────┐"
echo "  │  PROCHAINES ÉTAPES :                                    │"
echo "  │                                                         │"
echo "  │  1. Débrancher proprement :                             │"
echo "  │     sync && umount ${OUTPUT_DIR}                        │"
echo "  │                                                         │"
echo "  │  2. Station blanche :                                   │"
echo "  │     sha256sum -c disk-sha256.txt                        │"
echo "  │     + contrôle antiviral + validation SSI               │"
echo "  │                                                         │"
echo "  │  3. Sur la machine cible :                              │"
echo "  │     ./scripts/load-from-disk.sh --input /media/disk     │"
echo "  └─────────────────────────────────────────────────────────┘"
echo ""
echo "═══════════════════════════════════════════════════════════════"

[[ $ERRORS -eq 0 ]] && exit 0 || exit 1

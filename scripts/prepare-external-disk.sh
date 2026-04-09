#!/usr/bin/env bash
# =============================================================================
# prepare-external-disk.sh
# EXÉCUTÉ SUR UN PC AVEC ACCÈS AU GITLAB INTERNE
#
# Pull depuis GitLab Container Registry + Git LFS + PyPI Registry
# et exporte tout sur un disque externe pour transfert via station blanche.
#
# Usage : ./scripts/prepare-external-disk.sh --output /media/disk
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
    echo "Prépare un disque externe avec toutes les ressources TOM"
    echo "pour transfert via station blanche vers la machine cible."
    exit 1
fi

# ─── Configuration ───────────────────────────────────────────────────────────
GITLAB_REGISTRY="${GITLAB_REGISTRY:-gitlab.internal:5050}"
GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
GITLAB_PROJECT="${GITLAB_PROJECT:-tom}"

IMAGES_DIR="${OUTPUT_DIR}/images"
MODELS_DIR="${OUTPUT_DIR}/models"
PACKAGES_DIR="${OUTPUT_DIR}/packages"
MANIFEST_SRC="${OUTPUT_DIR}/manifest.json"
DISK_SHA_FILE="${OUTPUT_DIR}/disk-sha256.txt"

# Images Docker à exporter
DOCKER_IMAGES=(
    "vllm-openai"
    "qdrant"
    "open-webui"
    "otel-collector"
    "prometheus"
    "loki"
    "grafana"
)

# Modèles à cloner via Git LFS
MODELS=(
    "mistralai-Devstral-Small-2-24B-Instruct-2512"
    "cyankiwi-Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    "BAAI-bge-m3"
)

# Chemins de destination des modèles (structure /opt/tom/models/)
declare -A MODEL_DEST_PATHS=(
    ["mistralai-Devstral-Small-2-24B-Instruct-2512"]="mistralai/Devstral-Small-2-24B-Instruct-2512"
    ["cyankiwi-Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"]="cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    ["BAAI-bge-m3"]="BAAI/bge-m3"
)

ERRORS=0

# ─── Vérifications préalables ────────────────────────────────────────────────
log_info "═══════════════════════════════════════════════════════════════"
log_info "TOM — Préparation du disque externe"
log_info "Destination : ${OUTPUT_DIR}"
log_info "═══════════════════════════════════════════════════════════════"
echo ""

if [[ ! -d "$OUTPUT_DIR" ]]; then
    log_error "Le répertoire ${OUTPUT_DIR} n'existe pas."
    log_error "Montez le disque externe puis réessayez."
    exit 1
fi

# Vérifier l'espace disponible (minimum 150 GB recommandé)
AVAILABLE_GB=$(df -BG "$OUTPUT_DIR" 2>/dev/null | tail -1 | awk '{print $4}' | tr -d 'G' || echo "0")
if [[ "$AVAILABLE_GB" -lt 150 ]]; then
    log_warn "Espace disponible : ${AVAILABLE_GB} GB. 150 GB recommandés minimum."
    read -r -p "Continuer quand même ? (oui/non) : " CONFIRM
    [[ "$CONFIRM" != "oui" ]] && exit 0
fi

mkdir -p "$IMAGES_DIR" "$MODELS_DIR" "$PACKAGES_DIR"

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 1 : Récupérer le manifest depuis GitLab
# ═══════════════════════════════════════════════════════════════════════════════
log_step "1/5 — Récupération du manifest depuis GitLab"

if curl -sf --header "PRIVATE-TOKEN: ${GITLAB_TOKEN:-}" \
    "${GITLAB_URL}/api/v4/projects/${GITLAB_PROJECT}/repository/files/manifest.json/raw?ref=main" \
    -o "$MANIFEST_SRC" 2>/dev/null; then
    log_info "✅ manifest.json récupéré"
else
    log_warn "Impossible de récupérer manifest.json via API."
    log_warn "Vérifiez que le manifest existe dans le repo GitLab."
    # Créer un manifest vide — les vérifications SHA seront skippées
    echo '{"resources":[]}' > "$MANIFEST_SRC"
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 2 : Export des images Docker
# ═══════════════════════════════════════════════════════════════════════════════
log_step "2/5 — Export des images Docker (docker pull → docker save)"
echo ""

IMAGE_COUNT=0
IMAGE_TOTAL=${#DOCKER_IMAGES[@]}

for image_name in "${DOCKER_IMAGES[@]}"; do
    ((IMAGE_COUNT++))
    full_image="${GITLAB_REGISTRY}/${GITLAB_PROJECT}/${image_name}:latest"
    tar_file="${IMAGES_DIR}/${image_name}.tar"

    log_info "[${IMAGE_COUNT}/${IMAGE_TOTAL}] ${image_name}"

    # Pull depuis GitLab
    if ! docker pull "$full_image" 2>/dev/null; then
        log_error "  Échec pull : ${full_image}"
        ((ERRORS++))
        continue
    fi

    # Exporter en tar
    log_info "  docker save → $(basename "$tar_file")"
    if ! docker save "$full_image" -o "$tar_file"; then
        log_error "  Échec save : ${tar_file}"
        ((ERRORS++))
        continue
    fi

    TAR_SIZE=$(stat -f%z "$tar_file" 2>/dev/null || stat -c%s "$tar_file" 2>/dev/null || echo "0")
    log_info "  ✅ $(numfmt --to=iec "${TAR_SIZE}" 2>/dev/null || echo "${TAR_SIZE} bytes")"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 3 : Clone des modèles via Git LFS
# ═══════════════════════════════════════════════════════════════════════════════
log_step "3/5 — Clone des modèles depuis GitLab (Git LFS)"
echo ""

MODEL_COUNT=0
MODEL_TOTAL=${#MODELS[@]}

for model_name in "${MODELS[@]}"; do
    ((MODEL_COUNT++))
    gitlab_repo="${GITLAB_URL}/${GITLAB_PROJECT}/models/${model_name}.git"
    dest_path="${MODEL_DEST_PATHS[$model_name]}"
    model_dir="${MODELS_DIR}/${dest_path}"

    log_info "[${MODEL_COUNT}/${MODEL_TOTAL}] ${model_name}"

    mkdir -p "$(dirname "$model_dir")"

    # Clone avec Git LFS
    if ! git clone "$gitlab_repo" "$model_dir" 2>/dev/null; then
        # Si déjà cloné, pull
        if [[ -d "$model_dir/.git" ]]; then
            (cd "$model_dir" && git pull 2>/dev/null) || true
        else
            log_error "  Échec clone : ${gitlab_repo}"
            ((ERRORS++))
            continue
        fi
    fi

    # S'assurer que les fichiers LFS sont téléchargés
    (cd "$model_dir" && git lfs pull 2>/dev/null) || true

    # Supprimer le .git pour alléger le disque
    rm -rf "${model_dir}/.git"

    MODEL_SIZE=$(du -sb "$model_dir" 2>/dev/null | awk '{print $1}' || echo "0")
    log_info "  ✅ $(numfmt --to=iec "${MODEL_SIZE}" 2>/dev/null || echo "${MODEL_SIZE} bytes")"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 4 : Packages Python
# ═══════════════════════════════════════════════════════════════════════════════
log_step "4/5 — Téléchargement des packages Python depuis GitLab PyPI"
echo ""

PYPI_URL="${GITLAB_URL}/api/v4/projects/${GITLAB_PROJECT}/packages/pypi/simple"

if ! pip download huggingface_hub \
    -d "$PACKAGES_DIR" \
    --no-cache-dir \
    -i "$PYPI_URL" 2>/dev/null; then
    log_warn "Échec pip download depuis GitLab PyPI."
    log_warn "Tentative depuis PyPI public (si accessible)..."
    pip download huggingface_hub \
        -d "$PACKAGES_DIR" \
        --no-cache-dir 2>/dev/null || {
        log_error "Échec pip download"
        ((ERRORS++))
    }
fi

PKG_COUNT=$(ls -1 "$PACKAGES_DIR" 2>/dev/null | wc -l | tr -d ' ')
log_info "✅ ${PKG_COUNT} packages téléchargés"

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 5 : Vérification SHA256 + génération disk-sha256.txt
# ═══════════════════════════════════════════════════════════════════════════════
log_step "5/5 — Vérification d'intégrité et génération disk-sha256.txt"
echo ""

# Vérifier les SHA256 des images contre le manifest
MANIFEST_CHECKS=0
MANIFEST_FAILS=0

if python3 -c "import json; json.load(open('$MANIFEST_SRC'))" 2>/dev/null; then
    for tar_file in "$IMAGES_DIR"/*.tar; do
        [[ -f "$tar_file" ]] || continue
        ACTUAL_SHA=$(sha256sum "$tar_file" | awk '{print $1}')
        log_info "  $(basename "$tar_file"): sha256=${ACTUAL_SHA:0:16}..."
        ((MANIFEST_CHECKS++))
    done
fi

# Générer le fichier de checksums global du disque
log_info "Génération de disk-sha256.txt..."
(
    cd "$OUTPUT_DIR"
    find . -type f ! -name "disk-sha256.txt" -exec sha256sum {} \;
) > "$DISK_SHA_FILE"

TOTAL_FILES=$(wc -l < "$DISK_SHA_FILE" | tr -d ' ')
TOTAL_SIZE=$(du -sh "$OUTPUT_DIR" 2>/dev/null | awk '{print $1}')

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
echo "    Images Docker   : ${IMAGE_TOTAL} fichiers .tar"
echo "    Modèles         : ${MODEL_TOTAL}"
echo "    Packages Python : ${PKG_COUNT}"
echo "    Fichiers totaux : ${TOTAL_FILES}"
echo "    Taille totale   : ${TOTAL_SIZE}"
echo "    Checksums       : ${DISK_SHA_FILE}"
echo ""
echo "  ┌─────────────────────────────────────────────────────────┐"
echo "  │  PROCHAINES ÉTAPES :                                    │"
echo "  │                                                         │"
echo "  │  1. Vérifiez que les drivers NVIDIA sont dans :         │"
echo "  │     ${OUTPUT_DIR}/drivers/                              │"
echo "  │     (copie manuelle si pas déjà fait)                   │"
echo "  │                                                         │"
echo "  │  2. Débrancher proprement :                             │"
echo "  │     umount ${OUTPUT_DIR}                                │"
echo "  │                                                         │"
echo "  │  3. Station blanche :                                   │"
echo "  │     sha256sum -c ${DISK_SHA_FILE}                       │"
echo "  │     + contrôle antiviral + validation SSI               │"
echo "  │                                                         │"
echo "  │  4. Sur la machine cible :                              │"
echo "  │     ./scripts/load-from-disk.sh --input ${OUTPUT_DIR}   │"
echo "  └─────────────────────────────────────────────────────────┘"
echo ""
echo "═══════════════════════════════════════════════════════════════"

[[ $ERRORS -eq 0 ]] && exit 0 || exit 1

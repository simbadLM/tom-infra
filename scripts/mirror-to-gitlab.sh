#!/usr/bin/env bash
# =============================================================================
# mirror-to-gitlab.sh
# EXÉCUTÉ SUR LA MACHINE AVEC ACCÈS INTERNET
#
# 1. Pull les images Docker publiques → push vers GitLab Container Registry
# 2. Télécharge les modèles HuggingFace → push vers GitLab via Git LFS
# 3. Télécharge les packages Python → push vers GitLab PyPI Registry
# 4. Génère manifest.json avec SHA256 de chaque ressource
#
# Usage : ./scripts/mirror-to-gitlab.sh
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

# ─── Configuration ───────────────────────────────────────────────────────────
GITLAB_REGISTRY="${GITLAB_REGISTRY:-gitlab.internal:5050}"
GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
GITLAB_PROJECT="${GITLAB_PROJECT:-tom}"
HF_TOKEN="${HF_TOKEN:-}"
RELEASE_TAG="tom-release-$(date +%Y-%m-%d)"
MANIFEST_FILE="/tmp/tom-manifest-${RELEASE_TAG}.json"

# Images Docker à mirorer (source → nom local)
declare -A DOCKER_IMAGES=(
    ["vllm/vllm-openai:latest"]="vllm-openai"
    ["qdrant/qdrant:latest"]="qdrant"
    ["ghcr.io/open-webui/open-webui:main"]="open-webui"
    ["otel/opentelemetry-collector-contrib:latest"]="otel-collector"
    ["prom/prometheus:latest"]="prometheus"
    ["grafana/loki:latest"]="loki"
    ["grafana/grafana:latest"]="grafana"
)

# Modèles HuggingFace
MODELS=(
    "mistralai/Devstral-Small-2-24B-Instruct-2512"
    "cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    "BAAI/bge-m3"
)

# Packages Python nécessaires
PYTHON_PACKAGES="huggingface_hub"
PACKAGES_DIR="/tmp/tom-packages"

# ─── Vérifications préalables ────────────────────────────────────────────────
log_info "═══════════════════════════════════════════════════════════════"
log_info "TOM — Mirror vers GitLab interne"
log_info "Release : ${RELEASE_TAG}"
log_info "Registry : ${GITLAB_REGISTRY}"
log_info "═══════════════════════════════════════════════════════════════"
echo ""

if ! command -v docker &>/dev/null; then
    log_error "Docker est requis. Installez-le d'abord."
    exit 1
fi

if ! command -v git &>/dev/null; then
    log_error "Git est requis (avec Git LFS). Installez-le d'abord."
    exit 1
fi

if ! git lfs version &>/dev/null; then
    log_error "Git LFS est requis. Installez-le : git lfs install"
    exit 1
fi

# Vérifier la connexion au registry GitLab
if ! docker login "${GITLAB_REGISTRY}" 2>/dev/null; then
    log_error "Impossible de se connecter à ${GITLAB_REGISTRY}."
    log_error "Lancez d'abord : docker login ${GITLAB_REGISTRY}"
    exit 1
fi

# ─── Initialisation du manifest ──────────────────────────────────────────────
MANIFEST_ENTRIES=()
TOTAL_SIZE=0
ERRORS=0

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 1 : Images Docker
# ═══════════════════════════════════════════════════════════════════════════════
log_step "1/4 — Mirror des images Docker vers GitLab Container Registry"
echo ""

IMAGE_COUNT=0
IMAGE_TOTAL=${#DOCKER_IMAGES[@]}

for source_image in "${!DOCKER_IMAGES[@]}"; do
    local_name="${DOCKER_IMAGES[$source_image]}"
    target_image="${GITLAB_REGISTRY}/${GITLAB_PROJECT}/${local_name}:latest"
    ((IMAGE_COUNT++))

    log_info "[${IMAGE_COUNT}/${IMAGE_TOTAL}] ${source_image} → ${target_image}"

    # Pull depuis le registry public
    if ! docker pull "${source_image}"; then
        log_error "Échec pull : ${source_image}"
        ((ERRORS++))
        continue
    fi

    # Retagger pour GitLab
    docker tag "${source_image}" "${target_image}"

    # Push vers GitLab
    if ! docker push "${target_image}"; then
        log_error "Échec push : ${target_image}"
        ((ERRORS++))
        continue
    fi

    # Calculer le SHA256 de l'image
    IMAGE_DIGEST=$(docker inspect --format='{{index .RepoDigests 0}}' "${source_image}" 2>/dev/null | cut -d'@' -f2 || echo "unknown")
    IMAGE_SIZE=$(docker image inspect "${source_image}" --format='{{.Size}}' 2>/dev/null || echo "0")
    TOTAL_SIZE=$((TOTAL_SIZE + IMAGE_SIZE))

    MANIFEST_ENTRIES+=("{\"type\":\"docker-image\",\"source\":\"${source_image}\",\"target\":\"${target_image}\",\"sha256\":\"${IMAGE_DIGEST}\",\"size_bytes\":${IMAGE_SIZE}}")

    log_info "  ✅ Mirroré ($(numfmt --to=iec "${IMAGE_SIZE}" 2>/dev/null || echo "${IMAGE_SIZE} bytes"))"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 2 : Modèles HuggingFace → GitLab via Git LFS
# ═══════════════════════════════════════════════════════════════════════════════
log_step "2/4 — Téléchargement et push des modèles vers GitLab (Git LFS)"
echo ""

if ! command -v huggingface-cli &>/dev/null; then
    log_info "Installation de huggingface-cli..."
    pip install -U huggingface_hub[cli]
fi

if [[ -n "$HF_TOKEN" ]]; then
    log_info "Connexion à HuggingFace..."
    huggingface-cli login --token "$HF_TOKEN" --add-to-git-credential 2>/dev/null || true
fi

MODELS_STAGING="/tmp/tom-models-staging"
mkdir -p "$MODELS_STAGING"

MODEL_COUNT=0
MODEL_TOTAL=${#MODELS[@]}

for model_id in "${MODELS[@]}"; do
    ((MODEL_COUNT++))
    model_dir="${MODELS_STAGING}/${model_id}"
    gitlab_repo="${GITLAB_URL}/${GITLAB_PROJECT}/models/$(echo "$model_id" | tr '/' '-').git"

    log_info "[${MODEL_COUNT}/${MODEL_TOTAL}] ${model_id}"
    log_info "  Téléchargement..."

    # Télécharger le modèle
    if ! huggingface-cli download "$model_id" \
        --local-dir "$model_dir" \
        --local-dir-use-symlinks False \
        --resume-download; then
        log_error "Échec téléchargement : ${model_id}"
        ((ERRORS++))
        continue
    fi

    # Calculer SHA256 des fichiers principaux
    MODEL_SHA=$(find "$model_dir" -type f \( -name "*.safetensors" -o -name "*.bin" -o -name "*.onnx" \) \
        -exec sha256sum {} \; | sha256sum | awk '{print $1}')
    MODEL_SIZE=$(du -sb "$model_dir" 2>/dev/null | awk '{print $1}')
    TOTAL_SIZE=$((TOTAL_SIZE + MODEL_SIZE))

    # Initialiser un repo Git LFS et pusher
    log_info "  Push vers GitLab (Git LFS)..."
    (
        cd "$model_dir"
        git init -q
        git lfs install --local
        git lfs track "*.safetensors" "*.bin" "*.gguf" "*.onnx" "*.model"
        git add -A
        git commit -q -m "TOM: ${model_id} — ${RELEASE_TAG}"
        git remote add origin "$gitlab_repo" 2>/dev/null || git remote set-url origin "$gitlab_repo"
        if ! git push -u origin main --force 2>/dev/null; then
            git push -u origin master --force 2>/dev/null || true
        fi
    ) || {
        log_error "Échec push Git LFS : ${model_id}"
        ((ERRORS++))
        continue
    }

    MANIFEST_ENTRIES+=("{\"type\":\"model\",\"source\":\"huggingface:${model_id}\",\"target\":\"${gitlab_repo}\",\"sha256\":\"${MODEL_SHA}\",\"size_bytes\":${MODEL_SIZE}}")

    log_info "  ✅ Mirroré ($(numfmt --to=iec "${MODEL_SIZE}" 2>/dev/null || echo "${MODEL_SIZE} bytes"))"
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 3 : Packages Python → GitLab PyPI Registry
# ═══════════════════════════════════════════════════════════════════════════════
log_step "3/4 — Téléchargement des packages Python → GitLab PyPI Registry"
echo ""

mkdir -p "$PACKAGES_DIR"

# Télécharger les packages
log_info "pip download des packages nécessaires..."
if ! pip download $PYTHON_PACKAGES \
    -d "$PACKAGES_DIR" \
    --no-cache-dir; then
    log_error "Échec pip download"
    ((ERRORS++))
fi

# Pousser chaque package vers le GitLab PyPI Registry
PYPI_URL="${GITLAB_URL}/api/v4/projects/${GITLAB_PROJECT}/packages/pypi"
for pkg_file in "$PACKAGES_DIR"/*.whl "$PACKAGES_DIR"/*.tar.gz; do
    [[ -f "$pkg_file" ]] || continue
    pkg_name=$(basename "$pkg_file")
    PKG_SHA=$(sha256sum "$pkg_file" | awk '{print $1}')
    PKG_SIZE=$(stat -f%z "$pkg_file" 2>/dev/null || stat -c%s "$pkg_file" 2>/dev/null || echo "0")
    TOTAL_SIZE=$((TOTAL_SIZE + PKG_SIZE))

    log_info "  Push : ${pkg_name}"
    if ! twine upload --repository-url "$PYPI_URL" "$pkg_file" 2>/dev/null; then
        log_warn "  ⚠️ Échec push ${pkg_name} (twine). Upload manuel peut être nécessaire."
    fi

    MANIFEST_ENTRIES+=("{\"type\":\"python-package\",\"source\":\"pypi:${pkg_name}\",\"target\":\"${PYPI_URL}\",\"sha256\":\"${PKG_SHA}\",\"size_bytes\":${PKG_SIZE}}")
done

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 4 : Génération et push du manifest
# ═══════════════════════════════════════════════════════════════════════════════
log_step "4/4 — Génération du manifest.json"
echo ""

MANIFEST_JSON=$(printf '%s,' "${MANIFEST_ENTRIES[@]}")
MANIFEST_JSON="[${MANIFEST_JSON%,}]"

cat > "$MANIFEST_FILE" <<EOF
{
  "release_tag": "${RELEASE_TAG}",
  "timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "total_size_bytes": ${TOTAL_SIZE},
  "resources": ${MANIFEST_JSON}
}
EOF

# Valider le JSON
python3 -m json.tool "$MANIFEST_FILE" > /dev/null 2>&1 || {
    log_warn "Le manifest JSON peut contenir des erreurs de format."
}

# Pousser le manifest vers GitLab (via API ou repo dédié)
log_info "Push du manifest vers GitLab..."
curl -s --request POST \
    --header "PRIVATE-TOKEN: ${GITLAB_TOKEN:-}" \
    --header "Content-Type: application/json" \
    --data @"$MANIFEST_FILE" \
    "${GITLAB_URL}/api/v4/projects/${GITLAB_PROJECT}/repository/files/manifest.json" \
    -d "{\"branch\":\"main\",\"content\":\"$(base64 < "$MANIFEST_FILE")\",\"commit_message\":\"${RELEASE_TAG}: manifest.json\"}" \
    2>/dev/null || log_warn "Push manifest via API échoué — push manuel peut être nécessaire."

log_info "Manifest sauvegardé : ${MANIFEST_FILE}"

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════════════════════════"
echo ""
if [[ $ERRORS -gt 0 ]]; then
    log_error "⚠️  ${ERRORS} erreur(s) rencontrée(s) — vérifiez les messages ci-dessus"
else
    log_info "✅ Toutes les ressources ont été mirrorées avec succès"
fi
echo ""
echo "  Release tag      : ${RELEASE_TAG}"
echo "  Images Docker    : ${IMAGE_TOTAL}"
echo "  Modèles          : ${MODEL_TOTAL}"
echo "  Packages Python  : $(ls -1 "$PACKAGES_DIR" 2>/dev/null | wc -l | tr -d ' ')"
echo "  Taille totale    : $(numfmt --to=iec "${TOTAL_SIZE}" 2>/dev/null || echo "${TOTAL_SIZE} bytes")"
echo "  Manifest         : ${MANIFEST_FILE}"
echo ""
echo "  ┌─────────────────────────────────────────────────────────┐"
echo "  │  PROCHAINE ÉTAPE :                                      │"
echo "  │  Sur un PC avec accès GitLab + disque externe :         │"
echo "  │  ./scripts/prepare-external-disk.sh --output /media/disk│"
echo "  └─────────────────────────────────────────────────────────┘"
echo ""
echo "═══════════════════════════════════════════════════════════════"

[[ $ERRORS -eq 0 ]] && exit 0 || exit 1

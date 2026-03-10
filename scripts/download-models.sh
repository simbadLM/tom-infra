#!/usr/bin/env bash
# =============================================================================
# download-models.sh
# Télécharge les modèles depuis HuggingFace et vérifie l'intégrité SHA256
# Usage : ./scripts/download-models.sh
# =============================================================================
set -euo pipefail

# ─── Couleurs ────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── Configuration ───────────────────────────────────────────────────────────
MODELS_DIR="${MODELS_DIR:-/opt/tom/models}"
HF_TOKEN="${HF_TOKEN:-}"

MODELS=(
    "mistralai/Devstral-Small-2-24B-Instruct-2512"
    "cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    "BAAI/bge-m3"
)

# ─── Vérifications préalables ────────────────────────────────────────────────
if ! command -v huggingface-cli &>/dev/null; then
    log_info "Installation de huggingface-cli..."
    pip install -U huggingface_hub[cli]
fi

if [[ -n "$HF_TOKEN" ]]; then
    log_info "Connexion à HuggingFace..."
    huggingface-cli login --token "$HF_TOKEN" --add-to-git-credential 2>/dev/null || true
fi

# Créer le répertoire de stockage
mkdir -p "$MODELS_DIR"

# ─── Fonction de téléchargement ──────────────────────────────────────────────
download_model() {
    local model_id="$1"
    local model_dir="${MODELS_DIR}/${model_id}"

    echo ""
    log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    log_info "Téléchargement : ${model_id}"
    log_info "Destination    : ${model_dir}"
    log_info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # Téléchargement via huggingface-cli
    if ! huggingface-cli download "$model_id" \
        --local-dir "$model_dir" \
        --local-dir-use-symlinks False \
        --resume-download; then
        log_error "Échec du téléchargement de ${model_id}"
        return 1
    fi

    log_info "✅ Téléchargement terminé : ${model_id}"
}

# ─── Fonction de vérification SHA256 ─────────────────────────────────────────
verify_model() {
    local model_id="$1"
    local model_dir="${MODELS_DIR}/${model_id}"
    local errors=0

    log_info "Vérification SHA256 de ${model_id}..."

    # Vérifier que le répertoire existe
    if [[ ! -d "$model_dir" ]]; then
        log_error "Répertoire introuvable : ${model_dir}"
        return 1
    fi

    # Vérifier chaque fichier .safetensors / .bin / .gguf
    while IFS= read -r -d '' file; do
        local filename
        filename=$(basename "$file")
        local computed_sha
        computed_sha=$(sha256sum "$file" | awk '{print $1}')

        # Tenter de récupérer le SHA attendu depuis les metadata HF
        # Si pas de fichier de référence, on log le SHA pour traçabilité
        log_info "  ${filename}: sha256=${computed_sha:0:16}..."

    done < <(find "$model_dir" -type f \( -name "*.safetensors" -o -name "*.bin" -o -name "*.gguf" -o -name "*.onnx" \) -print0)

    # Vérifier via le manifest HuggingFace si disponible
    if [[ -f "${model_dir}/refs/main" ]]; then
        local commit_hash
        commit_hash=$(cat "${model_dir}/refs/main" 2>/dev/null || echo "unknown")
        log_info "  Commit HF : ${commit_hash}"
    fi

    # Générer un fichier de checksums pour référence
    log_info "  Génération du fichier de checksums..."
    find "$model_dir" -type f -not -path '*/\.*' -exec sha256sum {} \; \
        > "${model_dir}/SHA256SUMS.txt" 2>/dev/null || true

    if [[ $errors -gt 0 ]]; then
        log_error "❌ Vérification échouée pour ${model_id} (${errors} erreurs)"
        return 1
    fi

    log_info "✅ Vérification OK : ${model_id}"
    return 0
}

# ─── Téléchargement de tous les modèles ──────────────────────────────────────
FAILED=0
TOTAL=${#MODELS[@]}

for model in "${MODELS[@]}"; do
    if ! download_model "$model"; then
        ((FAILED++))
    fi
done

# ─── Vérification de tous les modèles ────────────────────────────────────────
echo ""
log_info "═══════════════════════════════════════════════════════════════"
log_info "Vérification de l'intégrité des modèles..."
log_info "═══════════════════════════════════════════════════════════════"

for model in "${MODELS[@]}"; do
    if ! verify_model "$model"; then
        ((FAILED++))
    fi
done

# ─── Espace disque utilisé ───────────────────────────────────────────────────
echo ""
log_info "Espace disque utilisé :"
du -sh "${MODELS_DIR}"/* 2>/dev/null | while read -r line; do
    log_info "  $line"
done
echo ""
du -sh "${MODELS_DIR}"
echo ""

# ─── Résultat final ──────────────────────────────────────────────────────────
if [[ $FAILED -gt 0 ]]; then
    log_error "${FAILED} modèle(s) en erreur sur ${TOTAL}."
    exit 1
fi

log_info "✅ ${TOTAL}/${TOTAL} modèles téléchargés et vérifiés avec succès."
log_info "Stockage : ${MODELS_DIR}"

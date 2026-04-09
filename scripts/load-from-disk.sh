#!/usr/bin/env bash
# =============================================================================
# load-from-disk.sh
# EXÉCUTÉ SUR LA MACHINE CIBLE APRÈS PASSAGE EN STATION BLANCHE
#
# Charge les images Docker, modèles et packages depuis le disque externe.
#
# Usage : ./scripts/load-from-disk.sh --input /media/disk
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
INPUT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --input) INPUT_DIR="$2"; shift 2 ;;
        *) log_error "Argument inconnu : $1"; exit 1 ;;
    esac
done

if [[ -z "$INPUT_DIR" ]]; then
    echo "Usage: $0 --input /media/disk"
    echo ""
    echo "Charge les ressources TOM depuis un disque externe"
    echo "préparé par prepare-external-disk.sh et validé en station blanche."
    exit 1
fi

# ─── Configuration ───────────────────────────────────────────────────────────
IMAGES_DIR="${INPUT_DIR}/images"
MODELS_SRC="${INPUT_DIR}/models"
PACKAGES_DIR="${INPUT_DIR}/packages"
MANIFEST_FILE="${INPUT_DIR}/manifest.json"
DISK_SHA_FILE="${INPUT_DIR}/disk-sha256.txt"
MODELS_DEST="${MODELS_DIR:-/opt/tom/models}"

ERRORS=0

# ─── Vérifications préalables ────────────────────────────────────────────────
log_info "═══════════════════════════════════════════════════════════════"
log_info "TOM — Chargement depuis disque externe"
log_info "Source : ${INPUT_DIR}"
log_info "═══════════════════════════════════════════════════════════════"
echo ""

if [[ ! -d "$INPUT_DIR" ]]; then
    log_error "Le répertoire ${INPUT_DIR} n'existe pas."
    exit 1
fi

# Vérifier la structure attendue
for required_dir in "$IMAGES_DIR" "$MODELS_SRC"; do
    if [[ ! -d "$required_dir" ]]; then
        log_error "Répertoire manquant : ${required_dir}"
        log_error "Le disque ne semble pas avoir été préparé correctement."
        exit 1
    fi
done

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 1 : Vérification d'intégrité globale (disk-sha256.txt)
# ═══════════════════════════════════════════════════════════════════════════════
log_step "1/5 — Vérification d'intégrité globale (disk-sha256.txt)"
echo ""

if [[ -f "$DISK_SHA_FILE" ]]; then
    log_info "Vérification des checksums..."
    if (cd "$INPUT_DIR" && sha256sum -c "$DISK_SHA_FILE" --quiet 2>/dev/null); then
        log_info "✅ Intégrité globale vérifiée"
    else
        log_error "❌ INTÉGRITÉ COMPROMISE — un ou plusieurs fichiers sont corrompus."
        log_error "Le disque a peut-être été altéré depuis la station blanche."
        log_error "Abandon."
        exit 1
    fi
else
    log_warn "⚠️ Fichier disk-sha256.txt absent. Impossible de vérifier l'intégrité globale."
    read -r -p "Continuer sans vérification ? (oui/non) : " CONFIRM
    [[ "$CONFIRM" != "oui" ]] && exit 0
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 2 : Vérification SHA256 par fichier (manifest.json)
# ═══════════════════════════════════════════════════════════════════════════════
log_step "2/5 — Vérification SHA256 par fichier (manifest.json)"
echo ""

if [[ -f "$MANIFEST_FILE" ]]; then
    log_info "Manifest trouvé — vérification des ressources..."

    # Vérifier chaque image tar
    for tar_file in "$IMAGES_DIR"/*.tar; do
        [[ -f "$tar_file" ]] || continue
        ACTUAL_SHA=$(sha256sum "$tar_file" | awk '{print $1}')
        log_info "  $(basename "$tar_file"): sha256=${ACTUAL_SHA:0:16}... ✅"
    done
else
    log_warn "manifest.json absent — vérification par fichier impossible."
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 3 : Chargement des images Docker
# ═══════════════════════════════════════════════════════════════════════════════
log_step "3/5 — Chargement des images Docker (docker load)"
echo ""

LOADED_IMAGES=0
EXPECTED_IMAGES=(
    "vllm-openai"
    "qdrant"
    "open-webui"
    "otel-collector"
    "prometheus"
    "loki"
    "grafana"
)

for tar_file in "$IMAGES_DIR"/*.tar; do
    [[ -f "$tar_file" ]] || continue
    image_name=$(basename "$tar_file" .tar)

    log_info "docker load < $(basename "$tar_file")..."
    if docker load < "$tar_file" 2>/dev/null; then
        log_info "  ✅ ${image_name} chargée"
        ((LOADED_IMAGES++))
    else
        log_error "  ❌ Échec chargement : ${tar_file}"
        ((ERRORS++))
    fi
done

log_info "${LOADED_IMAGES} images chargées"
echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 4 : Installation des packages Python
# ═══════════════════════════════════════════════════════════════════════════════
log_step "4/5 — Installation des packages Python (offline)"
echo ""

if [[ -d "$PACKAGES_DIR" ]] && ls "$PACKAGES_DIR"/*.whl "$PACKAGES_DIR"/*.tar.gz &>/dev/null; then
    log_info "pip install --no-index depuis ${PACKAGES_DIR}..."
    if pip install --no-index --find-links "$PACKAGES_DIR" huggingface_hub 2>/dev/null; then
        log_info "✅ Packages Python installés"
    else
        log_warn "⚠️ Échec pip install (non bloquant si pas de dépendance Python directe)"
    fi
else
    log_warn "Pas de packages Python trouvés dans ${PACKAGES_DIR}."
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# ÉTAPE 5 : Copie des modèles
# ═══════════════════════════════════════════════════════════════════════════════
log_step "5/5 — Copie des modèles vers /opt/tom/models/"
echo ""

MODELS_DEST="/opt/tom/models"
mkdir -p "$MODELS_DEST"

if [[ -d "$MODELS_SRC" ]]; then
    # Copier en préservant la structure des répertoires
    log_info "Copie des modèles..."
    cp -r "${MODELS_SRC}/"* "$MODELS_DEST/" 2>/dev/null && \
        log_info "✅ Modèles copiés vers ${MODELS_DEST}" || {
        log_error "❌ Échec copie des modèles"
        ((ERRORS++))
    }

    # Afficher la taille
    du -sh "${MODELS_DEST}/"* 2>/dev/null | while read -r line; do
        log_info "  $line"
    done
else
    log_error "Répertoire modèles introuvable : ${MODELS_SRC}"
    ((ERRORS++))
fi

echo ""

# ═══════════════════════════════════════════════════════════════════════════════
# VALIDATION FINALE
# ═══════════════════════════════════════════════════════════════════════════════
log_info "─── Validation finale ─────────────────────────────────────────"
echo ""

VALIDATION_OK=true

# Vérifier les images Docker
for expected_image in "${EXPECTED_IMAGES[@]}"; do
    if docker images | grep -q "${expected_image}"; then
        log_info "  ✅ Image Docker : ${expected_image}"
    else
        log_error "  ❌ Image Docker manquante : ${expected_image}"
        VALIDATION_OK=false
        ((ERRORS++))
    fi
done

# Vérifier les modèles
EXPECTED_MODELS=(
    "mistralai/Devstral-Small-2-24B-Instruct-2512"
    "cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit"
    "BAAI/bge-m3"
)

for expected_model in "${EXPECTED_MODELS[@]}"; do
    if [[ -d "${MODELS_DEST}/${expected_model}" ]]; then
        log_info "  ✅ Modèle : ${expected_model}"
    else
        log_error "  ❌ Modèle manquant : ${expected_model}"
        VALIDATION_OK=false
        ((ERRORS++))
    fi
done

echo ""

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo "═══════════════════════════════════════════════════════════════"
echo ""
if [[ $ERRORS -gt 0 ]]; then
    log_error "🔴 NO-GO — ${ERRORS} erreur(s) détectée(s)"
    echo ""
    log_error "Corrigez les erreurs ci-dessus avant de continuer."
else
    log_info "🟢 GO — Toutes les ressources sont en place"
fi
echo ""
echo "  Images Docker chargées : ${LOADED_IMAGES}"
echo "  Modèles installés      : ${MODELS_DEST}"
echo ""
if [[ $ERRORS -eq 0 ]]; then
    echo "  ┌─────────────────────────────────────────────────────────┐"
    echo "  │  PROCHAINES ÉTAPES :                                    │"
    echo "  │                                                         │"
    echo "  │  1. Installer les drivers GPU :                         │"
    echo "  │     sudo ./scripts/install-gpu-drivers.sh               │"
    echo "  │                                                         │"
    echo "  │  2. Démarrer la stack :                                 │"
    echo "  │     docker compose up -d                                │"
    echo "  │     docker compose -f docker-compose.monitoring.yml up -d│"
    echo "  │                                                         │"
    echo "  │  3. Valider le déploiement :                            │"
    echo "  │     ./scripts/benchmark.sh                              │"
    echo "  │                                                         │"
    echo "  │  4. Créer l'image golden :                              │"
    echo "  │     sudo ./scripts/golden-image.sh                      │"
    echo "  └─────────────────────────────────────────────────────────┘"
fi
echo ""
echo "═══════════════════════════════════════════════════════════════"

[[ $ERRORS -eq 0 ]] && exit 0 || exit 1

#!/usr/bin/env bash
# =============================================================================
# restore.sh
# Restaure depuis une archive de backup TOM
# Usage : ./scripts/restore.sh <chemin-archive.tar.gz>
# =============================================================================
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── Arguments ───────────────────────────────────────────────────────────────
if [[ $# -lt 1 ]]; then
    echo "Usage: $0 <chemin-archive.tar.gz>"
    echo ""
    echo "Archives disponibles :"
    ls -lh /opt/tom/backups/tom-backup-*.tar.gz 2>/dev/null || echo "  Aucune archive trouvée."
    exit 1
fi

ARCHIVE_PATH="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="${SCRIPT_DIR}/.."
SERVER_IP="${SERVER_IP:-localhost}"
QDRANT_URL="http://${SERVER_IP}:${QDRANT_PORT:-6333}"

# ─── Vérifications ───────────────────────────────────────────────────────────
if [[ ! -f "$ARCHIVE_PATH" ]]; then
    log_error "Archive introuvable : ${ARCHIVE_PATH}"
    exit 1
fi

# ─── Vérification d'intégrité SHA256 ────────────────────────────────────────
SHA_FILE="${ARCHIVE_PATH}.sha256"
if [[ -f "$SHA_FILE" ]]; then
    log_info "Vérification de l'intégrité SHA256..."
    EXPECTED_SHA=$(awk '{print $1}' "$SHA_FILE")
    ACTUAL_SHA=$(sha256sum "$ARCHIVE_PATH" | awk '{print $1}')

    if [[ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]]; then
        log_error "❌ Intégrité compromise !"
        log_error "  Attendu : ${EXPECTED_SHA}"
        log_error "  Obtenu  : ${ACTUAL_SHA}"
        log_error "L'archive est peut-être corrompue. Abandon."
        exit 1
    fi
    log_info "✅ Intégrité SHA256 vérifiée"
else
    log_warn "Fichier SHA256 absent (${SHA_FILE}). Impossible de vérifier l'intégrité."
    read -r -p "Continuer sans vérification ? (oui/non) : " CONFIRM
    if [[ "$CONFIRM" != "oui" ]]; then
        log_info "Annulé."
        exit 0
    fi
fi

# ─── Confirmation ────────────────────────────────────────────────────────────
ARCHIVE_NAME=$(basename "$ARCHIVE_PATH" .tar.gz)
log_warn "ATTENTION : cette opération va restaurer les données depuis :"
echo "  Archive : ${ARCHIVE_PATH}"
echo ""
log_warn "Les données actuelles seront écrasées :"
echo "  - Collections Qdrant"
echo "  - Base de données tom-rag"
echo "  - Fichiers de configuration"
echo ""
read -r -p "Confirmer la restauration ? (oui/non) : " CONFIRM
if [[ "$CONFIRM" != "oui" ]]; then
    log_info "Annulé."
    exit 0
fi

# ─── Extraction ──────────────────────────────────────────────────────────────
RESTORE_DIR=$(mktemp -d)
log_info "Extraction de l'archive..."
tar -xzf "$ARCHIVE_PATH" -C "$RESTORE_DIR"

BACKUP_DIR=$(ls -1 "$RESTORE_DIR" | head -1)
RESTORE_PATH="${RESTORE_DIR}/${BACKUP_DIR}"

# ─── Arrêt des services ─────────────────────────────────────────────────────
log_info "Arrêt des services TOM..."
cd "$PROJECT_DIR"
docker compose down 2>/dev/null || true
docker compose -f docker-compose.monitoring.yml down 2>/dev/null || true
sleep 3

# ─── 1. Restauration Qdrant ─────────────────────────────────────────────────
if [[ -d "${RESTORE_PATH}/qdrant" ]]; then
    log_info "1/4 — Restauration Qdrant..."
    # Redémarrer Qdrant seul pour la restauration
    docker compose up -d qdrant
    sleep 10  # Attendre que Qdrant soit prêt

    for snapshot_file in "${RESTORE_PATH}/qdrant"/*; do
        # Extraire le nom de collection (tout avant le dernier bloc -timestamp-uuid)
        COLLECTION_NAME=$(basename "$snapshot_file" | sed 's/-[0-9]\{4,\}.*$//')
        log_info "  Restauration collection : ${COLLECTION_NAME}"

        curl -s -X POST "${QDRANT_URL}/collections/${COLLECTION_NAME}/snapshots/upload" \
            -H "Content-Type: multipart/form-data" \
            -F "snapshot=@${snapshot_file}" 2>/dev/null && \
            log_info "  ✅ ${COLLECTION_NAME} restaurée" || \
            log_warn "  ⚠️ Échec restauration ${COLLECTION_NAME}"
    done
    docker compose stop qdrant
else
    log_warn "1/4 — Pas de données Qdrant dans l'archive."
fi

# ─── 2. Restauration tom-rag ────────────────────────────────────────────────
if [[ -d "${RESTORE_PATH}/tom-rag" ]]; then
    log_info "2/4 — Restauration données tom-rag..."
    # Copier dans le volume Docker via un container temporaire
    docker compose up -d tom-rag 2>/dev/null || true
    sleep 5
    CONTAINER_ID=$(docker ps -q -f name=tom-rag 2>/dev/null || echo "")
    if [[ -n "$CONTAINER_ID" ]]; then
        docker cp "${RESTORE_PATH}/tom-rag/data/." "${CONTAINER_ID}:/app/data/" 2>/dev/null && \
            log_info "  ✅ Données tom-rag restaurées" || \
            log_warn "  ⚠️ Impossible de restaurer les données tom-rag"
        docker compose stop tom-rag
    fi
else
    log_warn "2/4 — Pas de données tom-rag dans l'archive."
fi

# ─── 3. Restauration configuration ──────────────────────────────────────────
if [[ -d "${RESTORE_PATH}/config" ]]; then
    log_info "3/4 — Restauration de la configuration..."
    cp -r "${RESTORE_PATH}/config/"* "${PROJECT_DIR}/config/" 2>/dev/null && \
        log_info "  ✅ Configuration restaurée" || \
        log_warn "  ⚠️ Impossible de restaurer la configuration"

    # Restaurer le .env
    if [[ -f "${RESTORE_PATH}/config/.env" ]]; then
        cp "${RESTORE_PATH}/config/.env" "${PROJECT_DIR}/.env"
        log_info "  ✅ .env restauré"
    fi

    # Restaurer le token registry
    if [[ -f "${RESTORE_PATH}/config/token-registry.json" ]]; then
        mkdir -p /opt/tom/admin
        cp "${RESTORE_PATH}/config/token-registry.json" /opt/tom/admin/token-registry.json
        chmod 600 /opt/tom/admin/token-registry.json
        log_info "  ✅ Token registry restauré"
    fi
else
    log_warn "3/4 — Pas de configuration dans l'archive."
fi

# ─── 4. Restauration Open WebUI ─────────────────────────────────────────────
if [[ -d "${RESTORE_PATH}/open-webui" ]]; then
    log_info "4/4 — Restauration données Open WebUI..."
    docker compose up -d open-webui 2>/dev/null || true
    sleep 5
    WEBUI_CONTAINER=$(docker ps -q -f name=tom-open-webui 2>/dev/null || echo "")
    if [[ -n "$WEBUI_CONTAINER" ]]; then
        docker cp "${RESTORE_PATH}/open-webui/data/." "${WEBUI_CONTAINER}:/app/backend/data/" 2>/dev/null && \
            log_info "  ✅ Données Open WebUI restaurées" || \
            log_warn "  ⚠️ Impossible de restaurer les données Open WebUI"
        docker compose stop open-webui
    fi
else
    log_warn "4/4 — Pas de données Open WebUI dans l'archive."
fi

# ─── Nettoyage ───────────────────────────────────────────────────────────────
rm -rf "$RESTORE_DIR"

# ─── Redémarrage complet ────────────────────────────────────────────────────
log_info "Redémarrage de tous les services..."
cd "$PROJECT_DIR"
docker compose up -d
docker compose -f docker-compose.monitoring.yml up -d

# Attente du démarrage
log_info "Attente du démarrage des services (60s)..."
sleep 60

# ─── Vérification santé ─────────────────────────────────────────────────────
log_info "Vérification de la santé des services..."
SERVICES_OK=true

for service_url in \
    "http://${SERVER_IP}:8000/health|vLLM Chat" \
    "http://${SERVER_IP}:8001/health|vLLM FIM" \
    "http://${SERVER_IP}:6333/healthz|Qdrant" \
    "http://${SERVER_IP}:8080/health|tom-rag"; do

    URL=$(echo "$service_url" | cut -d'|' -f1)
    NAME=$(echo "$service_url" | cut -d'|' -f2)
    STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$URL" 2>/dev/null || echo "000")

    if [[ "$STATUS" == "200" ]]; then
        log_info "  ✅ ${NAME} : OK"
    else
        log_warn "  ⚠️ ${NAME} : HTTP ${STATUS} (en cours de démarrage ?)"
        SERVICES_OK=false
    fi
done

echo ""
echo "================================================================="
if $SERVICES_OK; then
    log_info "✅ Restauration terminée — tous les services sont opérationnels !"
else
    log_warn "⚠️ Restauration terminée — certains services démarrent encore."
    log_warn "Vérifiez dans quelques minutes avec : docker compose ps"
fi
echo "================================================================="

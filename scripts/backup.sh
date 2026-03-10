#!/usr/bin/env bash
# =============================================================================
# backup.sh
# Sauvegarde Qdrant, SQLite tom-rag, et configs
# Archive dans /opt/tom/backups/
# Usage : ./scripts/backup.sh
# =============================================================================
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $*"; }

# ─── Configuration ───────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="${SCRIPT_DIR}/.."
BACKUP_DIR="${BACKUP_DIR:-/opt/tom/backups}"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_NAME="tom-backup-${TIMESTAMP}"
WORK_DIR="${BACKUP_DIR}/${BACKUP_NAME}"

SERVER_IP="${SERVER_IP:-localhost}"
QDRANT_URL="http://${SERVER_IP}:${QDRANT_PORT:-6333}"

log_info "═══════════════════════════════════════════════════════════════"
log_info "Sauvegarde TOM — ${TIMESTAMP}"
log_info "Destination : ${WORK_DIR}"
log_info "═══════════════════════════════════════════════════════════════"

mkdir -p "${WORK_DIR}"

# ─── 1. Snapshot Qdrant ──────────────────────────────────────────────────────
log_info "1/4 — Snapshot Qdrant..."

# Lister les collections
COLLECTIONS=$(curl -s "${QDRANT_URL}/collections" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for c in data.get('result', {}).get('collections', []):
    print(c['name'])
" 2>/dev/null || echo "")

if [[ -z "$COLLECTIONS" ]]; then
    log_warn "Aucune collection Qdrant trouvée (ou Qdrant inaccessible)."
else
    mkdir -p "${WORK_DIR}/qdrant"
    while IFS= read -r collection; do
        log_info "  Snapshot de la collection : ${collection}"
        SNAPSHOT_RESPONSE=$(curl -s -X POST "${QDRANT_URL}/collections/${collection}/snapshots" 2>/dev/null)
        SNAPSHOT_NAME=$(echo "$SNAPSHOT_RESPONSE" | python3 -c "
import sys, json
data = json.load(sys.stdin)
print(data.get('result', {}).get('name', ''))
" 2>/dev/null || echo "")

        if [[ -n "$SNAPSHOT_NAME" ]]; then
            curl -s "${QDRANT_URL}/collections/${collection}/snapshots/${SNAPSHOT_NAME}" \
                -o "${WORK_DIR}/qdrant/${collection}-${SNAPSHOT_NAME}" 2>/dev/null
            log_info "  ✅ ${collection} → ${SNAPSHOT_NAME}"
        else
            log_warn "  ⚠️ Échec snapshot pour ${collection}"
        fi
    done <<< "$COLLECTIONS"
fi

# ─── 2. Dump SQLite (tom-rag) ────────────────────────────────────────────────
log_info "2/4 — Dump SQLite tom-rag..."
mkdir -p "${WORK_DIR}/tom-rag"

# Copie depuis le volume Docker
CONTAINER_ID=$(docker ps -q -f name=tom-rag 2>/dev/null || echo "")
if [[ -n "$CONTAINER_ID" ]]; then
    docker cp "${CONTAINER_ID}:/app/data/" "${WORK_DIR}/tom-rag/" 2>/dev/null && \
        log_info "  ✅ Données tom-rag exportées" || \
        log_warn "  ⚠️ Impossible de copier les données tom-rag"
else
    log_warn "  Container tom-rag non trouvé. Skipping."
fi

# ─── 3. Fichiers de configuration ────────────────────────────────────────────
log_info "3/4 — Copie des configurations..."
mkdir -p "${WORK_DIR}/config"

cp -r "${PROJECT_DIR}/config/" "${WORK_DIR}/config/" 2>/dev/null && \
    log_info "  ✅ Configurations copiées" || \
    log_warn "  ⚠️ Impossible de copier les configurations"

# Sauvegarder aussi le .env s'il existe
[[ -f "${PROJECT_DIR}/.env" ]] && cp "${PROJECT_DIR}/.env" "${WORK_DIR}/config/.env"

# Sauvegarder le registre des tokens
TOKEN_REGISTRY="/opt/tom/admin/token-registry.json"
if [[ -f "$TOKEN_REGISTRY" ]]; then
    cp "$TOKEN_REGISTRY" "${WORK_DIR}/config/token-registry.json"
    log_info "  ✅ Token registry sauvegardé"
fi

# ─── 4. Open WebUI data ─────────────────────────────────────────────────────
log_info "4/4 — Données Open WebUI..."
WEBUI_CONTAINER=$(docker ps -q -f name=tom-open-webui 2>/dev/null || echo "")
if [[ -n "$WEBUI_CONTAINER" ]]; then
    mkdir -p "${WORK_DIR}/open-webui"
    docker cp "${WEBUI_CONTAINER}:/app/backend/data/" "${WORK_DIR}/open-webui/" 2>/dev/null && \
        log_info "  ✅ Données Open WebUI exportées" || \
        log_warn "  ⚠️ Impossible de copier les données Open WebUI"
else
    log_warn "  Container Open WebUI non trouvé. Skipping."
fi

# ─── Archivage ───────────────────────────────────────────────────────────────
log_info "Archivage en cours..."
ARCHIVE_PATH="${BACKUP_DIR}/${BACKUP_NAME}.tar.gz"
tar -czf "$ARCHIVE_PATH" -C "$BACKUP_DIR" "$BACKUP_NAME"
rm -rf "$WORK_DIR"

# SHA256
SHA256=$(sha256sum "$ARCHIVE_PATH" | awk '{print $1}')
echo "$SHA256  ${BACKUP_NAME}.tar.gz" > "${ARCHIVE_PATH}.sha256"

ARCHIVE_SIZE=$(du -h "$ARCHIVE_PATH" | awk '{print $1}')

# ─── Nettoyage anciens backups (garder les 10 derniers) ──────────────────────
BACKUP_COUNT=$(ls -1 "${BACKUP_DIR}"/tom-backup-*.tar.gz 2>/dev/null | wc -l)
if [[ "$BACKUP_COUNT" -gt 10 ]]; then
    REMOVE_COUNT=$((BACKUP_COUNT - 10))
    ls -1t "${BACKUP_DIR}"/tom-backup-*.tar.gz | tail -n "$REMOVE_COUNT" | while read -r old_backup; do
        rm -f "$old_backup" "${old_backup}.sha256"
        log_info "  🗑️ Ancien backup supprimé : $(basename "$old_backup")"
    done
fi

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo ""
echo "================================================================="
log_info "✅ Sauvegarde terminée !"
echo "  Archive  : ${ARCHIVE_PATH}"
echo "  Taille   : ${ARCHIVE_SIZE}"
echo "  SHA256   : ${SHA256}"
echo "================================================================="

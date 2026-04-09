#!/usr/bin/env bash
# =============================================================================
# install-gpu-drivers.sh
# Installe les drivers NVIDIA 560+ et CUDA 12.x pour RTX Pro 6000 Blackwell
# DEPUIS LES FICHIERS LOCAUX (pas d'accès internet)
#
# Les packages doivent être dans /opt/tom/drivers/ :
#   - cuda-keyring_*.deb
#   - cuda-drivers_*.deb (ou cuda-drivers*.deb)
#   - cuda-toolkit-12-6*.deb
#   - nvidia-container-toolkit*.deb
#   - Tous les .deb de dépendances nécessaires
#
# Usage : sudo ./scripts/install-gpu-drivers.sh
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

# ─── Vérifications préalables ────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    log_error "Ce script doit être exécuté en tant que root (sudo)."
    exit 1
fi

if ! grep -q "Ubuntu 22.04" /etc/os-release 2>/dev/null; then
    log_warn "Ce script est conçu pour Ubuntu 22.04 LTS. Votre OS peut ne pas être compatible."
fi

DRIVERS_DIR="${DRIVERS_DIR:-/opt/tom/drivers}"
EXPECTED_VRAM_MB=98304  # 96 GB = 98304 MB

# ─── Vérification du répertoire drivers ──────────────────────────────────────
if [[ ! -d "$DRIVERS_DIR" ]]; then
    log_error "Répertoire de drivers introuvable : ${DRIVERS_DIR}"
    log_error "Les drivers NVIDIA doivent être copiés dans ${DRIVERS_DIR}/"
    log_error "depuis le disque externe avant de lancer ce script."
    exit 1
fi

DEB_COUNT=$(find "$DRIVERS_DIR" -name "*.deb" -o -name "*.run" | wc -l | tr -d ' ')
if [[ "$DEB_COUNT" -eq 0 ]]; then
    log_error "Aucun fichier .deb ou .run trouvé dans ${DRIVERS_DIR}/"
    log_error "Contenu actuel :"
    ls -la "$DRIVERS_DIR/" 2>/dev/null || echo "  (vide)"
    exit 1
fi

log_info "═══════════════════════════════════════════════════════════════"
log_info "TOM — Installation des drivers NVIDIA (mode hors-ligne)"
log_info "Source : ${DRIVERS_DIR} (${DEB_COUNT} fichiers)"
log_info "═══════════════════════════════════════════════════════════════"
echo ""

# ─── Suppression anciens drivers ─────────────────────────────────────────────
log_info "Suppression des anciens drivers NVIDIA (si présents)..."
apt-get purge -y 'nvidia-*' 'libnvidia-*' 2>/dev/null || true
apt-get autoremove -y 2>/dev/null || true

# ─── Installation des prérequis ──────────────────────────────────────────────
log_info "Installation des prérequis système..."
apt-get update -y 2>/dev/null || true
apt-get install -y \
    build-essential \
    dkms \
    linux-headers-"$(uname -r)" 2>/dev/null || {
    log_warn "Certains prérequis n'ont pas pu être installés."
    log_warn "Ils doivent être disponibles localement ou déjà installés."
}

# ─── Installation depuis les fichiers locaux ─────────────────────────────────
log_info "Installation des drivers depuis ${DRIVERS_DIR}..."

# Méthode 1 : fichiers .deb (méthode préférée)
if ls "$DRIVERS_DIR"/*.deb &>/dev/null; then
    log_info "Installation des packages .deb..."

    # Installer dans l'ordre : keyring d'abord, puis drivers, puis toolkit
    for pattern in "cuda-keyring" "cuda-drivers" "cuda-toolkit" "nvidia-container-toolkit" "libnvidia" "nvidia"; do
        for deb_file in "$DRIVERS_DIR"/${pattern}*.deb; do
            [[ -f "$deb_file" ]] || continue
            log_info "  dpkg -i $(basename "$deb_file")"
            dpkg -i "$deb_file" 2>/dev/null || true
        done
    done

    # Résoudre les dépendances manquantes
    apt-get install -f -y 2>/dev/null || {
        log_warn "Certaines dépendances manquent. Tentative avec dpkg forcé..."
        dpkg --configure -a 2>/dev/null || true
    }
fi

# Méthode 2 : fichier .run (fallback)
if ls "$DRIVERS_DIR"/*.run &>/dev/null; then
    for run_file in "$DRIVERS_DIR"/*.run; do
        log_info "Installation via .run : $(basename "$run_file")"
        chmod +x "$run_file"
        "$run_file" --silent --dkms 2>/dev/null || {
            log_error "Échec installation : $(basename "$run_file")"
        }
    done
fi

# ─── Chargement des modules ──────────────────────────────────────────────────
log_info "Chargement des modules NVIDIA..."
modprobe nvidia || true
sleep 2

# ─── Vérification nvidia-smi ─────────────────────────────────────────────────
log_info "Vérification de nvidia-smi..."
if ! command -v nvidia-smi &>/dev/null; then
    log_error "nvidia-smi introuvable. L'installation du driver a échoué."
    log_error "Vérifiez les logs : dmesg | grep -i nvidia"
    log_error "Un redémarrage est peut-être nécessaire : sudo reboot"
    exit 1
fi

NVIDIA_SMI_OUTPUT=$(nvidia-smi 2>&1)
if [[ $? -ne 0 ]]; then
    log_error "nvidia-smi a retourné une erreur :"
    echo "$NVIDIA_SMI_OUTPUT"
    exit 1
fi

echo "$NVIDIA_SMI_OUTPUT"

# ─── Vérification version driver ─────────────────────────────────────────────
DRIVER_VERSION=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1)
DRIVER_MAJOR=$(echo "$DRIVER_VERSION" | cut -d. -f1)
log_info "Version driver détectée : ${DRIVER_VERSION}"

if [[ "$DRIVER_MAJOR" -lt 560 ]]; then
    log_error "Driver version ${DRIVER_VERSION} détecté. Version 560+ requise pour Blackwell."
    exit 1
fi
log_info "✅ Driver version ${DRIVER_VERSION} OK (≥ 560)"

# ─── Vérification VRAM ───────────────────────────────────────────────────────
VRAM_MB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -1 | tr -d ' ')
log_info "VRAM détectée : ${VRAM_MB} MB"

if [[ "$VRAM_MB" -lt "$EXPECTED_VRAM_MB" ]]; then
    log_error "VRAM insuffisante : ${VRAM_MB} MB détecté, ${EXPECTED_VRAM_MB} MB attendu (96 GB)."
    log_error "Vérifiez que la carte RTX Pro 6000 Blackwell est correctement installée."
    exit 1
fi
log_info "✅ VRAM ${VRAM_MB} MB OK (≥ 96 GB)"

# ─── Configuration NVIDIA Container Toolkit ──────────────────────────────────
log_info "Configuration du runtime NVIDIA pour Docker..."
if command -v nvidia-ctk &>/dev/null; then
    nvidia-ctk runtime configure --runtime=docker
    systemctl restart docker
else
    log_warn "nvidia-ctk non trouvé. Le NVIDIA Container Toolkit n'est peut-être pas installé."
    log_warn "Vérifiez que nvidia-container-toolkit est dans ${DRIVERS_DIR}/"
fi

# ─── Vérification Docker + GPU ───────────────────────────────────────────────
log_info "Test Docker + GPU..."
if docker run --rm --gpus all nvidia/cuda:12.6.0-base-ubuntu22.04 nvidia-smi &>/dev/null; then
    log_info "✅ Docker peut accéder au GPU"
else
    log_warn "⚠️ Test Docker+GPU échoué. L'image nvidia/cuda peut ne pas être disponible hors-ligne."
    log_warn "Le GPU devrait tout de même être accessible via les images TOM."
fi

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo ""
echo "================================================================="
log_info "Installation terminée avec succès !"
echo "  Driver   : ${DRIVER_VERSION}"
echo "  VRAM     : ${VRAM_MB} MB"
echo "  CUDA     : $(nvcc --version 2>/dev/null | grep release | awk '{print $6}' | tr -d ',' || echo 'non vérifié')"
echo "  Docker   : $(command -v nvidia-ctk &>/dev/null && echo 'runtime NVIDIA configuré ✅' || echo 'nvidia-ctk absent ⚠️')"
echo "================================================================="

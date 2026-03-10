#!/usr/bin/env bash
# =============================================================================
# install-gpu-drivers.sh
# Installe les drivers NVIDIA 560+ et CUDA 12.x pour RTX Pro 6000 Blackwell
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

EXPECTED_VRAM_MB=98304  # 96 GB = 98304 MB

# ─── Suppression anciens drivers ─────────────────────────────────────────────
log_info "Suppression des anciens drivers NVIDIA (si présents)..."
apt-get purge -y 'nvidia-*' 'libnvidia-*' 2>/dev/null || true
apt-get autoremove -y 2>/dev/null || true

# ─── Installation des prérequis ──────────────────────────────────────────────
log_info "Installation des prérequis..."
apt-get update -y
apt-get install -y \
    build-essential \
    dkms \
    linux-headers-"$(uname -r)" \
    wget \
    gnupg \
    software-properties-common

# ─── Ajout du repo NVIDIA CUDA ───────────────────────────────────────────────
log_info "Ajout du dépôt NVIDIA CUDA..."
CUDA_KEYRING_PKG="cuda-keyring_1.1-1_all.deb"
CUDA_KEYRING_URL="https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2204/x86_64/${CUDA_KEYRING_PKG}"

wget -q "${CUDA_KEYRING_URL}" -O "/tmp/${CUDA_KEYRING_PKG}"
dpkg -i "/tmp/${CUDA_KEYRING_PKG}"
rm -f "/tmp/${CUDA_KEYRING_PKG}"
apt-get update -y

# ─── Installation driver + CUDA ──────────────────────────────────────────────
log_info "Installation du driver NVIDIA et CUDA 12.x..."
apt-get install -y cuda-drivers cuda-toolkit-12-6

# ─── Chargement des modules ──────────────────────────────────────────────────
log_info "Chargement des modules NVIDIA..."
modprobe nvidia || true
sleep 2

# ─── Vérification nvidia-smi ─────────────────────────────────────────────────
log_info "Vérification de nvidia-smi..."
if ! command -v nvidia-smi &>/dev/null; then
    log_error "nvidia-smi introuvable. L'installation du driver a échoué."
    log_error "Vérifiez les logs : dmesg | grep -i nvidia"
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

# ─── Installation NVIDIA Container Toolkit ───────────────────────────────────
log_info "Installation de NVIDIA Container Toolkit..."
distribution=$(. /etc/os-release; echo "${ID}${VERSION_ID}")
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | \
    gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -s -L "https://nvidia.github.io/libnvidia-container/${distribution}/libnvidia-container.list" | \
    sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' | \
    tee /etc/apt/sources.list.d/nvidia-container-toolkit.list > /dev/null
apt-get update -y
apt-get install -y nvidia-container-toolkit

# ─── Configuration Docker ────────────────────────────────────────────────────
log_info "Configuration du runtime NVIDIA pour Docker..."
nvidia-ctk runtime configure --runtime=docker
systemctl restart docker

# ─── Vérification Docker + GPU ───────────────────────────────────────────────
log_info "Test Docker + GPU..."
if docker run --rm --gpus all nvidia/cuda:12.6.0-base-ubuntu22.04 nvidia-smi &>/dev/null; then
    log_info "✅ Docker peut accéder au GPU"
else
    log_error "Docker ne peut pas accéder au GPU. Vérifiez la configuration du runtime NVIDIA."
    exit 1
fi

# ─── Résumé ──────────────────────────────────────────────────────────────────
echo ""
echo "================================================================="
log_info "Installation terminée avec succès !"
echo "  Driver   : ${DRIVER_VERSION}"
echo "  VRAM     : ${VRAM_MB} MB"
echo "  CUDA     : $(nvcc --version 2>/dev/null | grep release | awk '{print $6}' | tr -d ',')"
echo "  Docker   : GPU accessible ✅"
echo "================================================================="

# TOM — Guide d'installation

> **Objectif** : déployer la stack TOM complète sur une machine sans accès internet.
> **Cible** : Ubuntu 22.04 LTS, NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)

---

## Contrainte de déploiement

La machine cible n'a **aucun accès internet**. Le déploiement suit ce flux :

```
Machine avec internet  →  disque externe (prepare-disk.sh)
                              ↓
Station blanche        →  contrôle SSI + antiviral
                              ↓
Machine cible          →  installation depuis disque (load-from-disk.sh)
```

> Pour la réplicabilité future, le script `mirror-to-gitlab.sh` permet de
> pousser les ressources vers un GitLab interne. Ce n'est pas requis pour
> le premier déploiement.

---

## Table des matières

1. [Prérequis](#1-prérequis)
2. [Étape 1 — Préparer le disque (machine avec internet)](#étape-1--préparer-le-disque)
3. [Étape 2 — Station blanche](#étape-2--station-blanche)
4. [Étape 3 — Installer la machine cible](#étape-3--installer-la-machine-cible)
5. [Étape 4 — Ouverture aux utilisateurs](#étape-4--ouverture-aux-utilisateurs)
6. [Maintenance](#maintenance)

---

## 1. Prérequis

### Machine cible (la bête)
- **GPU** : NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)
- **RAM** : 64 GB minimum
- **Stockage** : 200 GB libres minimum
  - ~80 GB pour les modèles (`/opt/tom/models/`)
  - ~50 GB pour Docker (images + volumes)
  - ~50 GB marge + backups
- **OS** : Ubuntu 22.04 LTS
- Docker Engine 24+ avec Docker Compose v2
- **Aucun accès internet**

### Machine de préparation (avec internet)
- Docker installé
- Python 3.10+ avec pip
- Accès internet (Docker Hub, GHCR, HuggingFace, PyPI)

### Disque externe
- **Capacité** : 200 GB minimum
- Format : ext4 ou exFAT

### Drivers NVIDIA
Les packages `.deb` des drivers NVIDIA doivent être récupérés séparément :
- `cuda-keyring_*.deb`
- `cuda-drivers_*.deb`
- `cuda-toolkit-12-6*.deb`
- `nvidia-container-toolkit*.deb`
- Toutes les dépendances `.deb` nécessaires

### HuggingFace
- Créer un compte sur [huggingface.co](https://huggingface.co)
- Accepter la licence du modèle Devstral si nécessaire
- Générer un token d'accès (Settings → Access Tokens)

---

## Étape 1 — Préparer le disque

**Machine** : poste avec accès internet + disque externe branché

### 1a. Télécharger tout et écrire sur le disque

```bash
cd tom-infra

# Token HuggingFace (requis pour certains modèles)
export HF_TOKEN="hf_votre_token_ici"

# Optionnel : copier automatiquement les drivers NVIDIA
export DRIVERS_SRC="/chemin/vers/drivers-nvidia"

# Préparer le disque (~1-3h selon la connexion)
./scripts/prepare-disk.sh --output /media/disk
```

Le script télécharge et écrit sur le disque :
- 7 images Docker (`docker pull` → `docker save` → `.tar`)
- 3 modèles HuggingFace (~80 GB)
- Packages Python nécessaires
- Drivers NVIDIA (si `DRIVERS_SRC` est défini)

Et génère :
- `manifest.json` — SHA256 de chaque ressource
- `disk-sha256.txt` — SHA256 de tous les fichiers du disque

**Vérifier** : le résumé affiche `🟢 GO`

### 1b. Drivers NVIDIA (si pas copiés automatiquement)

```bash
cp /chemin/vers/drivers/*.deb /media/disk/drivers/
```

### 1c. Démonter proprement

```bash
sync && umount /media/disk
```

---

## Étape 2 — Station blanche

1. Brancher le disque externe
2. Vérifier l'intégrité :
   ```bash
   cd /media/disk
   sha256sum -c disk-sha256.txt
   ```
3. Contrôle antiviral
4. Validation SSI
5. Débrancher le disque

---

## Étape 3 — Installer la machine cible

**Machine** : la bête (Ubuntu 22.04, RTX Pro 6000, **aucun accès internet**)

### 3a. Charger les ressources depuis le disque

```bash
# Brancher le disque externe
cd /chemin/vers/tom-infra
./scripts/load-from-disk.sh --input /media/disk
```

**Vérifier** : le résumé affiche `🟢 GO`

### 3b. Installer les drivers GPU

```bash
sudo mkdir -p /opt/tom/drivers
sudo cp /media/disk/drivers/* /opt/tom/drivers/
sudo ./scripts/install-gpu-drivers.sh
```

> ⚠️ Un redémarrage peut être nécessaire après l'installation du driver.

### 3c. Configurer l'environnement

```bash
cp config/.env.template .env
nano .env
```

Variables à modifier :
- `SERVER_IP` — adresse IP du serveur
- `VLLM_API_KEY` — clé API vLLM (générer : `openssl rand -hex 16`)
- `WEBUI_SECRET_KEY` — clé secrète Open WebUI (générer : `openssl rand -hex 32`)
- `GRAFANA_ADMIN_PASSWORD` — mot de passe Grafana

### 3d. Démarrer les services

```bash
# Services principaux
docker compose up -d

# Attendre le chargement des modèles (2-5 min)
docker compose ps --format "table {{.Name}}\t{{.Status}}"

# Monitoring
docker compose -f docker-compose.monitoring.yml up -d
```

### 3e. Valider le déploiement

```bash
./scripts/benchmark.sh
```

| Test | Critère | Seuil |
|------|---------|-------|
| VRAM | Consommation totale | < 96 GB |
| TTFT p95 | 20 requêtes séquentielles | < 5 secondes |
| Concurrence | 3 requêtes Chat simultanées | 0 erreur |
| Qdrant | Endpoint `/health` | HTTP 200 |
| tom-rag | Endpoint `/health` | HTTP 200 |

`"overall": "go"` → ✅ | `"overall": "nogo"` → voir [troubleshooting.md](docs/troubleshooting.md)

### 3f. Image golden

```bash
sudo ./scripts/golden-image.sh /dev/sda /opt/tom/golden-images
```

---

## Étape 4 — Ouverture aux utilisateurs

### 4a. Comptes Open WebUI

Accéder à `http://[IP_SERVEUR]:3001`

> 🔑 Le premier compte créé = administrateur automatiquement.

Créer les comptes via l'interface admin ou en batch :

```bash
curl -X POST http://[IP_SERVEUR]:3001/api/v1/auths/signup \
  -H "Content-Type: application/json" \
  -d '{"name":"Dupont","email":"dupont@thales.com","password":"motdepasse-temporaire"}'
```

### 4b. Tokens API Continue.dev

Format : `tom-dev-[nom]-[id]` (ex: `tom-dev-dupont-001`)

```bash
# Personnaliser la config pour chaque développeur
cp config/continue-config.json /tmp/config-dupont.json
sed -i "s/\[IP_SERVEUR\]/192.168.1.100/g" /tmp/config-dupont.json
sed -i "s/REMPLACER_PAR_TOKEN_DEV/tom-dev-dupont-001/g" /tmp/config-dupont.json
```

Distribuer : le `continue-config.json` personnalisé + le `.vsix` depuis `dist/`

### 4c. Registre des tokens

```bash
sudo mkdir -p /opt/tom/admin && sudo chmod 700 /opt/tom/admin
```

Fichier `/opt/tom/admin/token-registry.json` :

```json
{
  "tokens": [
    {"token":"tom-dev-dupont-001","name":"Dupont","email":"dupont@thales.com","created":"2026-04-09","active":true}
  ]
}
```

```bash
sudo chmod 600 /opt/tom/admin/token-registry.json
```

### 4d. Grafana

`http://[IP_SERVEUR]:3000` — login `admin` / mot de passe du `.env`

---

## Maintenance

### Sauvegardes

```bash
./scripts/backup.sh
# Conserve les 10 derniers dans /opt/tom/backups/
```

### Restauration

```bash
./scripts/restore.sh /opt/tom/backups/tom-backup-YYYYMMDD-HHMMSS.tar.gz
```

### Mise à jour

Reprendre le flux : `prepare-disk.sh` → station blanche → `load-from-disk.sh` → `docker compose up -d`

### Crontab recommandée

```bash
0 2 * * * /opt/tom/tom-infra/scripts/backup.sh >> /var/log/tom-backup.log 2>&1
```

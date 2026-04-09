# TOM — Guide d'installation

> **Objectif** : déployer la stack TOM complète sur une machine sans accès internet.
> **Cible** : Ubuntu 22.04 LTS, NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)

---

## Contrainte de déploiement

La machine cible n'a **aucun accès internet**. Le déploiement suit ce flux obligatoire :

```
Machine internet  →  GitLab interne (mirror)
                          ↓
PC avec accès GitLab  →  disque externe
                          ↓
Station blanche  →  contrôle SSI + antiviral
                          ↓
Machine cible  →  installation depuis disque
```

---

## Table des matières

1. [Étape 1 — Machine avec internet (mirror)](#étape-1--machine-avec-internet)
2. [Étape 2 — PC GitLab + disque externe](#étape-2--pc-avec-accès-gitlab--disque-externe)
3. [Étape 3 — Station blanche](#étape-3--station-blanche)
4. [Étape 4 — Machine cible (la bête)](#étape-4--machine-cible)
5. [Étape 5 — Ouverture aux utilisateurs](#étape-5--ouverture-aux-utilisateurs)
6. [Maintenance](#maintenance)

---

## Prérequis

### Matériel (machine cible)
- **GPU** : NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)
- **RAM** : 64 GB minimum recommandé
- **Stockage** : 200 GB libres minimum
  - ~80 GB pour les modèles (`/opt/tom/models/`)
  - ~50 GB pour Docker (images + volumes)
  - ~50 GB marge + backups

### Logiciels (machine cible)
- Ubuntu 22.04 LTS (durci, déjà en place)
- Docker Engine 24+ avec Docker Compose v2

### Disque externe
- **Capacité** : 200 GB minimum
- Format : ext4 ou exFAT

### Machine internet
- Docker installé
- Git + Git LFS
- Python 3.10+ avec pip
- Accès internet (registries Docker, HuggingFace, PyPI)
- Accès au GitLab interne

### GitLab interne
- Container Registry activé
- Git LFS activé
- PyPI Registry activé (optionnel)

---

## Étape 1 — Machine avec internet

**Machine** : poste avec accès internet + accès GitLab interne

```bash
cd tom-infra

# Configurer les accès
export HF_TOKEN="hf_votre_token_ici"
export GITLAB_REGISTRY="gitlab.internal:5050"
export GITLAB_URL="https://gitlab.internal"
export GITLAB_TOKEN="glpat-xxxx"

# Lancer le mirror
./scripts/mirror-to-gitlab.sh
```

Le script :
1. Pull les 7 images Docker publiques → push vers GitLab Container Registry
2. Télécharge les 3 modèles HuggingFace (~80 GB) → push via Git LFS
3. Télécharge les packages Python → push vers GitLab PyPI Registry
4. Génère `manifest.json` avec SHA256 de chaque ressource

**Vérifier** :
- Le résumé affiché indique le statut de chaque ressource
- Noter le tag de release (ex: `tom-release-2026-04-09`)

> ⏱️ **Durée estimée** : 1-3h selon la bande passante.

---

## Étape 2 — PC avec accès GitLab + disque externe

**Machine** : poste avec accès GitLab interne (pas besoin d'internet)

### 2a. Préparer les drivers NVIDIA

Copier manuellement les packages des drivers NVIDIA dans le disque externe :

```bash
mkdir -p /media/disk/drivers

# Copier les .deb des drivers NVIDIA depuis le dépôt interne ou le partage réseau :
# - cuda-keyring_*.deb
# - cuda-drivers_*.deb
# - cuda-toolkit-12-6*.deb
# - nvidia-container-toolkit*.deb
# - Toutes les dépendances .deb nécessaires
cp /chemin/vers/drivers/*.deb /media/disk/drivers/
```

### 2b. Préparer le disque

```bash
cd tom-infra
./scripts/prepare-external-disk.sh --output /media/disk
```

Le script :
1. Pull les images Docker depuis GitLab → `docker save` → `/media/disk/images/*.tar`
2. Clone les modèles via Git LFS → `/media/disk/models/`
3. Télécharge les packages Python → `/media/disk/packages/`
4. Copie `manifest.json` depuis GitLab
5. Vérifie les SHA256 de chaque fichier
6. Génère `/media/disk/disk-sha256.txt`

**Vérifier** : le résumé affiche `🟢 GO`

### 2c. Démonter proprement

```bash
umount /media/disk
```

---

## Étape 3 — Station blanche

**Procédure SSI obligatoire** :

1. Brancher le disque externe
2. Vérifier l'intégrité :
   ```bash
   cd /media/disk
   sha256sum -c disk-sha256.txt
   ```
3. Lancer le contrôle antiviral
4. Validation SSI
5. Débrancher le disque

---

## Étape 4 — Machine cible

**Machine** : la bête (Ubuntu 22.04, RTX Pro 6000, **aucun accès internet**)

### 4a. Charger les ressources depuis le disque

```bash
# Brancher le disque externe

cd /chemin/vers/tom-infra
./scripts/load-from-disk.sh --input /media/disk
```

Le script :
1. Vérifie `disk-sha256.txt` (intégrité globale)
2. Vérifie le SHA256 de chaque fichier contre `manifest.json`
3. Charge les images Docker (`docker load`)
4. Installe les packages Python (offline)
5. Copie les modèles vers `/opt/tom/models/`
6. Valide que tout est en place

**Vérifier** : le résumé affiche `🟢 GO`

### 4b. Installer les drivers GPU

```bash
# Copier les drivers du disque vers /opt/tom/drivers/
sudo mkdir -p /opt/tom/drivers
sudo cp /media/disk/drivers/* /opt/tom/drivers/

# Installer
sudo ./scripts/install-gpu-drivers.sh
```

> ⚠️ Un redémarrage peut être nécessaire après l'installation du driver.

### 4c. Configuration de l'environnement

```bash
cp config/.env.template .env
nano .env
```

Variables importantes à modifier :
- `SERVER_IP` : adresse IP du serveur sur le réseau interne
- `VLLM_API_KEY` : clé API pour sécuriser l'accès vLLM
- `WEBUI_SECRET_KEY` : clé secrète pour Open WebUI (générer aléatoirement)
- `GRAFANA_ADMIN_PASSWORD` : mot de passe admin Grafana

```bash
# Générer une clé secrète aléatoire
openssl rand -hex 32
```

### 4d. Démarrage des services

```bash
# Services principaux
docker compose up -d

# Attendre le chargement des modèles (2-5 min)
docker compose ps --format "table {{.Name}}\t{{.Status}}"

# Monitoring
docker compose -f docker-compose.monitoring.yml up -d
```

### 4e. Validation du déploiement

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

Résultat dans `benchmark-report.json` :
- `"overall": "go"` → ✅ prêt
- `"overall": "nogo"` → ❌ voir [troubleshooting.md](docs/troubleshooting.md)

### 4f. Image golden

```bash
sudo ./scripts/golden-image.sh /dev/sda /opt/tom/golden-images
```

---

## Étape 5 — Ouverture aux utilisateurs

### 5a. Créer les comptes Open WebUI

Accéder à `http://[IP_SERVEUR]:3001`

> 🔑 **Le premier compte créé devient automatiquement administrateur.**

Créer un compte par développeur, soit via l'interface admin, soit en batch via l'API :

```bash
curl -X POST http://[IP_SERVEUR]:3001/api/v1/auths/signup \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Dupont",
    "email": "dupont@thales.com",
    "password": "motdepasse-temporaire"
  }'
```

### 5b. Générer les tokens API pour Continue.dev

Format : `tom-dev-[nom]-[id]` (ex: `tom-dev-dupont-001`)

Pour chaque développeur :

```bash
# Depuis le template
cp config/continue-config.json /tmp/config-dupont.json

# Remplacer les valeurs
sed -i "s/\[IP_SERVEUR\]/192.168.1.100/g" /tmp/config-dupont.json
sed -i "s/REMPLACER_PAR_TOKEN_DEV/tom-dev-dupont-001/g" /tmp/config-dupont.json
```

Distribuer au développeur :
- Le fichier `continue-config.json` personnalisé
- Le fichier `.vsix` Continue.dev depuis `dist/`

### 5c. Registre des tokens

Créer et maintenir la table de correspondance token → identité :

```bash
sudo mkdir -p /opt/tom/admin
sudo chmod 700 /opt/tom/admin
```

Fichier `/opt/tom/admin/token-registry.json` :

```json
{
  "tokens": [
    {
      "token": "tom-dev-dupont-001",
      "name": "Dupont",
      "email": "dupont@thales.com",
      "created": "2026-04-09",
      "active": true
    }
  ]
}
```

```bash
sudo chmod 600 /opt/tom/admin/token-registry.json
```

### 5d. Accès Grafana

Accéder à `http://[IP_SERVEUR]:3000`

- **Login** : `admin` / mot de passe défini dans `.env`
- **Dashboard Ops** : monitoring temps réel (VRAM, TTFT, queues, erreurs)
- **Dashboard Usage** : métriques d'adoption et consommation par utilisateur

---

## Maintenance

### Sauvegardes

```bash
# Sauvegarde manuelle
./scripts/backup.sh

# Les 10 derniers backups sont conservés dans /opt/tom/backups/
```

### Restauration

```bash
./scripts/restore.sh /opt/tom/backups/tom-backup-YYYYMMDD-HHMMSS.tar.gz
```

### Mise à jour

Pour mettre à jour TOM, reprendre le flux complet :
1. `mirror-to-gitlab.sh` sur la machine internet (nouveau tag de release)
2. `prepare-external-disk.sh` sur le PC GitLab
3. Passage en station blanche
4. `load-from-disk.sh` sur la machine cible
5. `docker compose up -d` pour redémarrer avec les nouvelles images

### Crontab recommandée

```bash
# Sauvegarde quotidienne à 2h du matin
0 2 * * * /opt/tom/tom-infra/scripts/backup.sh >> /var/log/tom-backup.log 2>&1
```

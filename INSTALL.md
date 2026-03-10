# TOM — Guide d'installation

> **Objectif** : déployer la stack TOM complète en une journée.
> **Cible** : Ubuntu 22.04 LTS, NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)

---

## Table des matières

1. [Prérequis](#1-prérequis)
2. [Installation des drivers NVIDIA](#2-installation-des-drivers-nvidia)
3. [Téléchargement des modèles](#3-téléchargement-des-modèles)
4. [Démarrage de la stack](#4-démarrage-de-la-stack)
5. [Validation du déploiement](#5-validation-du-déploiement)
6. [Génération de l'image golden](#6-génération-de-limage-golden)
7. [Ouverture aux utilisateurs](#7-ouverture-aux-utilisateurs)
8. [Accès aux dashboards Grafana](#8-accès-aux-dashboards-grafana)
9. [Maintenance](#9-maintenance)

---

## 1. Prérequis

### Matériel
- **GPU** : NVIDIA RTX Pro 6000 Blackwell (96 GB VRAM)
- **RAM** : 64 GB minimum recommandé
- **Stockage** : 200 GB libres minimum
  - ~80 GB pour les modèles (`/opt/tom/models/`)
  - ~50 GB pour Docker (images + volumes)
  - ~50 GB marge + backups

### Logiciels
- Ubuntu 22.04 LTS (durci, déjà en place)
- Docker Engine 24+ avec Docker Compose v2
- Python 3.10+ (pour `huggingface-cli`)
- Accès internet depuis le serveur (téléchargement modèles uniquement)
- Le code source **tom-rag** cloné dans le répertoire `./tom-rag/` :
  ```bash
  git clone <URL_DU_REPO_TOM_RAG> tom-rag
  ```

### Réseau
- Le serveur doit être accessible sur le réseau interne
- Ports à ouvrir/vérifier :

| Port | Service        | Usage                     |
|------|----------------|---------------------------|
| 8000 | vLLM Chat      | API LLM (Chat + tools)    |
| 8001 | vLLM FIM       | API LLM (autocomplétion)  |
| 8080 | tom-rag        | Backend RAG               |
| 3001 | Open WebUI     | Interface web             |
| 3000 | Grafana        | Dashboards observabilité  |
| 6333 | Qdrant         | Base vectorielle (interne)|
| 9090 | Prometheus     | Métriques (interne)       |

### HuggingFace
- Créer un compte sur [huggingface.co](https://huggingface.co)
- Accepter la licence du modèle Devstral si nécessaire
- Générer un token d'accès (Settings → Access Tokens)

### Vérifications préalables

```bash
# Docker installé ?
docker --version
docker compose version

# GPU détecté (avant installation drivers) ?
lspci | grep -i nvidia

# Espace disque
df -h /opt
```

---

## 2. Installation des drivers NVIDIA

```bash
cd /chemin/vers/tom-infra
sudo ./scripts/install-gpu-drivers.sh
```

Le script :
1. Supprime les anciens drivers NVIDIA
2. Installe les prérequis (build-essential, dkms, headers)
3. Ajoute le dépôt NVIDIA CUDA
4. Installe le driver 560+ et CUDA 12.x
5. Installe NVIDIA Container Toolkit
6. Configure Docker pour utiliser le GPU
7. Vérifie que `nvidia-smi` détecte 96 GB VRAM

**En cas d'erreur** → voir [troubleshooting.md](docs/troubleshooting.md#driver-nvidia-non-détecté)

> ⚠️ Un redémarrage peut être nécessaire après l'installation du driver.

---

## 3. Téléchargement des modèles

```bash
# Définir le token HuggingFace
export HF_TOKEN="hf_votre_token_ici"

# Lancer le téléchargement (~80 GB au total)
./scripts/download-models.sh
```

Modèles téléchargés dans `/opt/tom/models/` :

| Modèle | Usage | Taille approx |
|--------|-------|---------------|
| `mistralai/Devstral-Small-2-24B-Instruct-2512` | Chat (FP8) | ~48 GB |
| `cyankiwi/Devstral-Small-2-24B-Instruct-2512-AWQ-4bit` | FIM (AWQ) | ~14 GB |
| `BAAI/bge-m3` | Embeddings RAG | ~2 GB |

Le script vérifie les checksums SHA256 de chaque fichier téléchargé.

> ⏱️ **Durée estimée** : 30-90 min selon la bande passante.

---

## 4. Démarrage de la stack

### 4.1 Configuration de l'environnement

```bash
# Copier le template et adapter les valeurs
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

### 4.2 Démarrage des services principaux

```bash
docker compose up -d
```

Vérifier que tous les services démarrent :

```bash
docker compose ps
docker compose logs -f  # Ctrl+C pour quitter
```

> ⏱️ **Le chargement des modèles vLLM prend 2-5 minutes.**
> Attendez que les healthchecks passent au vert.

```bash
# Vérifier la santé des services
docker compose ps --format "table {{.Name}}\t{{.Status}}"
```

### 4.3 Démarrage du monitoring

```bash
docker compose -f docker-compose.monitoring.yml up -d
```

---

## 5. Validation du déploiement

```bash
./scripts/benchmark.sh
```

Le benchmark exécute 5 tests :

| Test | Critère | Seuil |
|------|---------|-------|
| VRAM | Consommation totale | < 96 GB |
| TTFT p95 | 20 requêtes séquentielles | < 5 secondes |
| Concurrence | 3 requêtes Chat simultanées | 0 erreur |
| Qdrant | Endpoint `/health` | HTTP 200 |
| tom-rag | Endpoint `/health` | HTTP 200 |

Résultat dans `benchmark-report.json` :
- `"overall": "go"` → ✅ prêt pour la production
- `"overall": "nogo"` → ❌ corriger les problèmes identifiés

```bash
# Lire le rapport
cat benchmark-report.json | python3 -m json.tool
```

**En cas d'échec** → voir [troubleshooting.md](docs/troubleshooting.md)

---

## 6. Génération de l'image golden

Une fois le benchmark validé (`go`), créer une image de recovery :

```bash
sudo ./scripts/golden-image.sh /dev/sda /opt/tom/golden-images
```

Le script :
1. Vérifie que `benchmark-report.json` indique `go`
2. Crée un snapshot `dd` de la partition système
3. Nomme l'image : `tom-golden-YYYY-MM-DD.img`
4. Calcule et stocke le SHA256

> ⚠️ **Espace requis** : la taille de l'image = taille de la partition source.
> Prévoir un stockage externe si nécessaire.

---

## 7. Ouverture aux utilisateurs

### 7a. Créer les comptes Open WebUI

Accéder à `http://[IP_SERVEUR]:3001`.

> 🔑 **Le premier compte créé devient automatiquement administrateur.**

Créer un compte par développeur, soit via l'interface admin, soit en batch via l'API :

```bash
# Créer un compte utilisateur
curl -X POST http://[IP_SERVEUR]:3001/api/v1/auths/signup \
  -H "Content-Type: application/json" \
  -d '{
    "name": "Dupont",
    "email": "dupont@thales.com",
    "password": "motdepasse-temporaire"
  }'
```

### 7b. Générer les tokens API pour Continue.dev

Format recommandé : `tom-dev-[nom]-[id]`
Exemple : `tom-dev-dupont-001`

Pour chaque développeur :

1. **Générer un token unique** :
```bash
echo "tom-dev-$(echo $NOM | tr '[:upper:]' '[:lower:]')-$(printf '%03d' $NUM)"
```

2. **Créer un `continue-config.json` personnalisé** :
```bash
# Depuis le template
cp config/continue-config.json /tmp/config-dupont.json

# Remplacer les valeurs
sed -i "s/\[IP_SERVEUR\]/192.168.1.100/g" /tmp/config-dupont.json
sed -i "s/REMPLACER_PAR_TOKEN_DEV/tom-dev-dupont-001/g" /tmp/config-dupont.json
```

3. **Distribuer au développeur** :
   - Le fichier `continue-config.json` personnalisé
   - Le fichier `.vsix` Continue.dev depuis `dist/`

### 7c. Registre des tokens

Créer et maintenir la table de correspondance :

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
      "created": "2024-01-15",
      "active": true
    }
  ]
}
```

```bash
# Restreindre l'accès
sudo chmod 600 /opt/tom/admin/token-registry.json
```

---

## 8. Accès aux dashboards Grafana

Accéder à `http://[IP_SERVEUR]:3000`

- **Login** : `admin` / mot de passe défini dans `.env`
- **Dashboard Ops** : monitoring temps réel (VRAM, TTFT, queues, erreurs)
- **Dashboard Usage** : métriques d'adoption et consommation par utilisateur

Les dashboards sont auto-provisionnés au démarrage.

---

## 9. Maintenance

### Sauvegardes

```bash
# Sauvegarde manuelle
./scripts/backup.sh

# Les 10 derniers backups sont conservés dans /opt/tom/backups/
ls -lh /opt/tom/backups/
```

### Restauration

```bash
# Lister les backups disponibles
./scripts/restore.sh

# Restaurer depuis un backup
./scripts/restore.sh /opt/tom/backups/tom-backup-YYYYMMDD-HHMMSS.tar.gz
```

### Mises à jour des services

```bash
# Mettre à jour les images Docker
docker compose pull
docker compose up -d

# Mettre à jour le monitoring
docker compose -f docker-compose.monitoring.yml pull
docker compose -f docker-compose.monitoring.yml up -d
```

### Crontab recommandée

```bash
# Sauvegarde quotidienne à 2h du matin
0 2 * * * /opt/tom/tom-infra/scripts/backup.sh >> /var/log/tom-backup.log 2>&1
```

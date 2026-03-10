# TOM — Guide de test (VM sans GPU)

> Tester la stack TOM sur une machine **sans GPU NVIDIA** :
> Mac Apple Silicon, VM Ubuntu, poste développeur…
> Ollama remplace vLLM et tourne en natif (Metal sur Mac, CPU sur Linux).

---

## 1. Installer Ollama

### Mac
```bash
brew install ollama
```

### Ubuntu / Debian
```bash
curl -fsSL https://ollama.com/install.sh | sh
```

## 2. Télécharger un modèle léger

```bash
# Démarrer Ollama
ollama serve &

# Télécharger un modèle ~1.5B (~900 MB)
ollama pull qwen2.5:1.5b

# Vérifier
ollama list
```

**Modèles recommandés pour les tests :**

| Modèle | Taille | RAM requise | Qualité |
|--------|--------|-------------|---------|
| `qwen2.5:0.5b` | ~400 MB | ~1 GB | Basique, très rapide |
| `qwen2.5:1.5b` | ~900 MB | ~2 GB | ← **Recommandé** |
| `qwen2.5:3b` | ~1.8 GB | ~4 GB | Meilleure qualité |
| `qwen2.5-coder:1.5b` | ~900 MB | ~2 GB | Optimisé code |

> 💡 Sur Ubuntu en CPU, préférer `qwen2.5:0.5b` ou `qwen2.5:1.5b`
> car l'inférence CPU est plus lente.

## 3. Installer Docker (Ubuntu uniquement)

Si Docker n'est pas installé :

```bash
# Docker Engine
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
# Se déconnecter/reconnecter pour appliquer le groupe

# Vérifier
docker compose version
```

## 4. Lancer la stack

```bash
cd tom-infra

# Copier la config de test
cp config/.env.test .env

# Lancer les services Docker (Qdrant, Open WebUI, OTel)
docker compose -f docker-compose.test.yml up -d

# Vérifier que tout tourne
docker compose -f docker-compose.test.yml ps
```

## 5. Tester

### Test API directe (Ollama)
```bash
curl http://localhost:11434/api/chat -d '{
  "model": "qwen2.5:1.5b",
  "messages": [{"role": "user", "content": "Écris hello world en C++"}],
  "stream": false
}'
```

### Test Open WebUI
1. Ouvrir http://localhost:3001
2. Créer un compte (signup activé en mode test)
3. Sélectionner le modèle `qwen2.5:1.5b`
4. Chatter !

### Test Qdrant
```bash
curl http://localhost:6333/healthz
```

### Monitoring (optionnel)
```bash
docker compose -f docker-compose.monitoring.yml up -d
# → Grafana : http://localhost:3000 (admin/admin)
```

## 6. Ce que ça valide

| Composant | Testé | Différence vs prod |
|-----------|-------|-------------------|
| **LLM Chat** | ✅ via Ollama | vLLM + Devstral-24B en prod |
| **Open WebUI** | ✅ identique | Même image Docker |
| **Qdrant** | ✅ identique | Même image Docker |
| **Grafana stack** | ✅ identique | Mêmes images Docker |
| **FIM autocomplete** | ❌ | Nécessite vLLM en prod |
| **tom-rag** | ❌ | Nécessite build local |
| **Continue.dev** | ⚠️ partiel | Peut tester avec Ollama provider |

## 7. Tester Continue.dev avec Ollama (optionnel)

Créer `~/.continue/config.json` :

```json
{
  "models": [
    {
      "title": "TOM Chat (Test)",
      "provider": "ollama",
      "model": "qwen2.5:1.5b"
    }
  ],
  "requestOptions": {
    "maxTokens": 2048
  }
}
```

## 8. Arrêter

```bash
# Arrêter les services Docker
docker compose -f docker-compose.test.yml down

# Arrêter Ollama
pkill ollama
# ou sur Ubuntu avec systemd :
sudo systemctl stop ollama
```

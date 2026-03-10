# TOM — Guide de test sur Mac Apple Silicon (M1/M2/M3)

> Tester la stack TOM localement **sans GPU NVIDIA**.
> Ollama remplace vLLM et tourne en natif sur le Mac (accès Metal).

---

## 1. Installer Ollama

```bash
# Installer via Homebrew
brew install ollama

# OU télécharger depuis https://ollama.com/download/mac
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
| `qwen2.5:3b` | ~1.8 GB | ~4 GB | Meilleur qualité |
| `qwen2.5-coder:1.5b` | ~900 MB | ~2 GB | Optimisé code |

## 3. Lancer la stack

```bash
cd tom-infra

# Copier la config de test
cp config/.env.test .env

# Lancer les services Docker (Qdrant, Open WebUI, OTel)
docker compose -f docker-compose.test.yml up -d

# Vérifier que tout tourne
docker compose -f docker-compose.test.yml ps
```

## 4. Tester

### Test API directe (Ollama)
```bash
curl http://localhost:11434/api/chat -d '{
  "model": "qwen2.5:1.5b",
  "messages": [{"role": "user", "content": "Écris une fonction C++ hello world"}],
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

## 5. Ce que ça valide

| Composant | Testé | Différence vs prod |
|-----------|-------|-------------------|
| **LLM Chat** | ✅ via Ollama | vLLM + Devstral en prod |
| **Open WebUI** | ✅ identique | Même image Docker |
| **Qdrant** | ✅ identique | Même image Docker |
| **Grafana stack** | ✅ identique | Même images Docker |
| **FIM autocomplete** | ❌ | Nécessite vLLM en prod |
| **tom-rag** | ❌ | Nécessite build local |
| **Continue.dev** | ⚠️ partiel | Peut tester avec Ollama provider |

## 6. Tester Continue.dev avec Ollama (optionnel)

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

## 7. Arrêter

```bash
# Arrêter les services Docker
docker compose -f docker-compose.test.yml down

# Arrêter Ollama
pkill ollama
```

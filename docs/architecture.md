# TOM — Architecture technique

## 1. Vue d'ensemble

```
┌─────────────────────────────────────────────────────────────────────────┐
│                        RÉSEAU INTERNE                                   │
│                                                                         │
│  ┌──────────────┐    ┌──────────────┐         ┌──────────────────────┐  │
│  │  Continue.dev │    │  Continue.dev │   ...   │     Navigateur      │  │
│  │  (VSCode)     │    │  (VSCode)     │         │     (Open WebUI)    │  │
│  └──┬───┬───┬────┘    └──┬───┬───┬────┘         └──────────┬─────────┘  │
│     │   │   │            │   │   │                         │            │
│     │   │   │ @TOM RAG   │   │   │                         │            │
└─────┼───┼───┼────────────┼───┼───┼─────────────────────────┼────────────┘
      │   │   │            │   │   │                         │
╔═════╪═══╪═══╪════════════╪═══╪═══╪═════════════════════════╪════════════╗
║     │   │   │    SERVEUR TOM (Ubuntu 22.04 + RTX Pro 6000 Blackwell)   ║
║     │   │   │                                              │            ║
║     │   │   └──────────┐                                   │            ║
║     │   │              ▼                                   │            ║
║     │   │   ┌──────────────────┐                           │            ║
║     │   │   │    tom-rag       │                           │            ║
║     │   │   │    :8080         │                           │            ║
║     │   │   │  ┌────────────┐  │                           │            ║
║     │   │   │  │  BGE-M3    │  │                           │            ║
║     │   │   │  │  Embeddings│  │                           │            ║
║     │   │   │  └────────────┘  │                           │            ║
║     │   │   └───┬──────────┬───┘                           │            ║
║     │   │       │          │                               │            ║
║     │   │       │ search   │ enriched prompt               │            ║
║     │   │       ▼          │                               │            ║
║     │   │   ┌──────────┐   │                               │            ║
║     │   │   │  Qdrant  │   │                               │            ║
║     │   │   │  :6333   │   │                               │            ║
║     │   │   └──────────┘   │                               │            ║
║     │   │                  │                               │            ║
║     ▼   │                  ▼                               ▼            ║
║  ┌──────┴───────────────────────┐          ┌────────────────────────┐   ║
║  │      vLLM Chat               │          │    Open WebUI          │   ║
║  │      :8000                   │◄─────────│    :3001               │   ║
║  │  Devstral-Small-2 (FP8)     │          │    Auth native         │   ║
║  │  Context: 262k tokens       │          └────────────────────────┘   ║
║  │  gpu-mem: 0.55 (~53 GB)     │                                       ║
║  └──────────────────────────────┘                                       ║
║                                                                         ║
║  ┌──────────────────────────────┐                                       ║
║  │      vLLM FIM                │                                       ║
║  │      :8001                   │◄── Continue.dev (Tab autocomplete)    ║
║  │  Devstral-Small-2 (AWQ 4b)  │                                       ║
║  │  Context: 16k tokens        │                                       ║
║  │  gpu-mem: 0.25 (~24 GB)     │                                       ║
║  └──────────────────────────────┘                                       ║
║                                                                         ║
║  ┌─────────────────────────────────────────────────────────────────┐     ║
║  │                    OBSERVABILITÉ                                │     ║
║  │                                                                 │     ║
║  │  ┌──────────────┐  ┌────────────┐  ┌───────┐  ┌──────────┐   │     ║
║  │  │ OTel         │─▶│ Prometheus │─▶│Grafana│  │          │   │     ║
║  │  │ Collector    │  │ :9090      │  │:3000  │  │  Loki    │   │     ║
║  │  │ :4317        │─▶│ 90j rét.   │  │       │◀─│  :3100   │   │     ║
║  │  └──────────────┘  └────────────┘  └───────┘  │  90j rét.│   │     ║
║  │       ▲                                        └──────────┘   │     ║
║  │       │ traces + métriques                          ▲         │     ║
║  │       │                                             │ logs    │     ║
║  │  vLLM Chat + vLLM FIM + tom-rag                tom-rag       │     ║
║  └─────────────────────────────────────────────────────────────────┘     ║
╚═════════════════════════════════════════════════════════════════════════╝
```

---

## 2. Flux de données détaillés

### 2.1 Requête Chat direct

```
Continue.dev → HTTP POST :8000/v1/chat/completions → vLLM Chat → Réponse SSE
```

1. Le développeur pose une question dans Continue.dev
2. Continue.dev envoie la requête à `vLLM Chat` (port 8000)
3. vLLM génère la réponse en streaming (SSE)
4. Continue.dev affiche la réponse dans le panneau latéral

### 2.2 Requête FIM (autocomplétion)

```
Continue.dev → HTTP POST :8001/v1/completions → vLLM FIM → Suggestion inline
```

1. Le développeur tape du code dans l'éditeur
2. Continue.dev détecte une pause et envoie le contexte (préfixe + suffixe)
3. vLLM FIM génère la complétion
4. Continue.dev affiche la suggestion grisée
5. Le développeur accepte (Tab) ou ignore (Échap)

### 2.3 Requête Chat augmentée RAG

```
Continue.dev (@TOM RAG) → :8080/search → tom-rag → Qdrant (search)
                                                   → vLLM Chat (:8000)
                                                   → Réponse enrichie
```

1. Le développeur tape `@TOM RAG` suivi de sa question
2. Continue.dev envoie la requête à `tom-rag` (port 8080)
3. tom-rag vectorise la question via BGE-M3
4. tom-rag interroge Qdrant pour trouver les documents pertinents
5. tom-rag construit un prompt enrichi (question + contexte documentaire)
6. tom-rag envoie le prompt enrichi à vLLM Chat (port 8000)
7. La réponse remonte au développeur avec les sources citées

### 2.4 Session Open WebUI

```
Navigateur → :3001 → Open WebUI → :8000/v1/chat/completions → vLLM Chat
```

1. Le développeur se connecte à Open WebUI (port 3001)
2. Open WebUI gère l'authentification et l'historique
3. Les requêtes sont transmises à vLLM Chat
4. L'historique est persisté dans le volume Docker

---

## 3. Description des composants

| Composant | Image Docker | Rôle |
|-----------|-------------|------|
| **vLLM Chat** | `vllm/vllm-openai` | Inférence LLM pour le chat et le tool-calling |
| **vLLM FIM** | `vllm/vllm-openai` | Inférence LLM pour l'autocomplétion (Fill-in-Middle) |
| **Qdrant** | `qdrant/qdrant` | Base de données vectorielle pour le RAG |
| **tom-rag** | Build local | Middleware RAG : embeddings, recherche, enrichissement |
| **Open WebUI** | `ghcr.io/open-webui/open-webui` | Interface web conversationnelle |
| **OTel Collector** | `otel/opentelemetry-collector-contrib` | Collecte des traces et métriques |
| **Prometheus** | `prom/prometheus` | Stockage des métriques (90 jours) |
| **Loki** | `grafana/loki` | Stockage des logs (90 jours) |
| **Grafana** | `grafana/grafana` | Visualisation et dashboards |

---

## 4. Interfaces entre composants

| Source | Destination | Port | Protocole | Format |
|--------|------------|------|-----------|--------|
| Continue.dev | vLLM Chat | 8000 | HTTP/SSE | OpenAI API v1 |
| Continue.dev | vLLM FIM | 8001 | HTTP | OpenAI API v1 |
| Continue.dev | tom-rag | 8080 | HTTP | JSON custom |
| Open WebUI | vLLM Chat | 8000 | HTTP/SSE | OpenAI API v1 |
| tom-rag | Qdrant | 6333 | HTTP | REST API Qdrant |
| tom-rag | vLLM Chat | 8000 | HTTP/SSE | OpenAI API v1 |
| vLLM * | OTel Collector | 4317 | gRPC | OTLP |
| OTel Collector | Prometheus | 9090 | HTTP | Remote Write |
| OTel Collector | Loki | 3100 | HTTP | Loki Push API |
| Grafana | Prometheus | 9090 | HTTP | PromQL |
| Grafana | Loki | 3100 | HTTP | LogQL |

---

## 5. Pipeline d'observabilité

```
vLLM Chat ─┐
vLLM FIM  ─┤  OTLP (gRPC :4317)    ┌─ Prometheus (:9090) ─┐
tom-rag   ─┤ ──────────────────────▶│                       │──▶ Grafana (:3000)
Qdrant    ─┘  Prometheus scrape     └───────────────────────┘
                                     ┌─ Loki (:3100) ───────┘
                              logs ──▶│                       │
                                     └───────────────────────┘
```

**Métriques collectées** (via Prometheus) :
- `vllm:gpu_cache_usage_perc` — KV cache utilization
- `vllm:time_to_first_token_seconds` — TTFT (histogramme)
- `vllm:generation_tokens_total` — Tokens générés
- `vllm:request_success_total` / `request_failure_total` — Taux d'erreur
- `vllm:num_requests_waiting` / `running` — Queue depth

**Logs collectés** (via Loki) :
- Logs Docker de tous les conteneurs
- Logs d'audit tom-rag (requêtes RAG, utilisateurs)

---

## 6. Pipeline d'audit

```
Requête utilisateur → tom-rag middleware → Log structuré → OTel → Loki
```

tom-rag journalise chaque requête avec :
- Timestamp
- Identifiant utilisateur (via token API)
- Type de requête (chat / RAG)
- Nombre de tokens (prompt + completion)
- Temps de réponse
- Sources documentaires utilisées (si RAG)

Les logs sont interrogeables via Grafana (LogQL) pour l'analyse
d'usage dans le dashboard **TOM — Usage**.

---

## 7. Gestion de la mémoire VRAM

**GPU** : NVIDIA RTX Pro 6000 Blackwell — **96 GB VRAM**

| Composant | Poids modèle | gpu-memory-utilization | VRAM allouée |
|-----------|-------------|----------------------|--------------|
| vLLM Chat (FP8) | ~24 GB | 0.55 | ~53 GB |
| vLLM FIM (AWQ 4-bit) | ~14 GB | 0.25 | ~24 GB |
| BGE-M3 (embeddings) | ~2 GB | — | ~2 GB |
| Qdrant | — | — | ~2 GB |
| Système / overhead | — | — | ~4 GB |
| **Total** | | | **~60 GB / 96 GB** |

**Marge disponible** : ~36 GB

> `gpu-memory-utilization` dans vLLM contrôle le % de VRAM totale
> que l'instance peut utiliser. Cela inclut les poids du modèle ET le KV cache.
> Un KV cache plus grand = plus de requêtes concurrentes possibles.

### Alertes configurées
- **KV cache > 85%** : les nouvelles requêtes seront mises en file d'attente
- **TTFT p95 > 5s** : la latence est trop élevée, réduire la charge
- **Service down** : un conteneur ne répond plus

---

## 8. Sécurité et isolation réseau

### Périmètre réseau
- Le serveur est accessible **uniquement** depuis le réseau interne classifié
- **Aucun accès internet** — toutes les ressources sont déployées via disque externe (station blanche)
- Aucun port exposé vers l'extérieur

### Authentification
| Composant | Mécanisme | Détails |
|-----------|-----------|---------|
| vLLM | API Key | Token `tom-dev-*` dans le header `Authorization: Bearer` |
| Open WebUI | Comptes natifs | Email + mot de passe, signup désactivé |
| Grafana | Comptes natifs | Admin uniquement |
| tom-rag | API Key passthrough | Même token que vLLM |

### Isolation Docker
- Tous les conteneurs partagent un réseau Docker bridge isolé (`tom-net`)
- Les volumes sont des volumes nommés Docker (pas de bind mounts sensibles)
- Les modèles sont montés en lecture seule (`:ro`)

### Données sensibles
- `/opt/tom/admin/token-registry.json` : permissions `600`, accès root uniquement
- `.env` : ne jamais committer, contient les clés API
- Les conversations Open WebUI sont persistées dans le volume Docker et accessibles uniquement via l'interface authentifiée

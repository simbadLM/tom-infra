# TOM — Troubleshooting

Guide de résolution des problèmes courants.

---

## Driver NVIDIA non détecté après installation

### Symptômes
- `nvidia-smi` retourne "command not found" ou une erreur
- `lspci | grep -i nvidia` ne retourne rien

### Solutions

1. **Redémarrer le serveur** — nécessaire après l'installation du driver DKMS
   ```bash
   sudo reboot
   ```

2. **Vérifier que le module est chargé** :
   ```bash
   lsmod | grep nvidia
   ```
   Si aucun résultat :
   ```bash
   sudo modprobe nvidia
   dmesg | tail -20  # Vérifier les erreurs
   ```

3. **Secure Boot activé** — les drivers non signés sont bloqués :
   ```bash
   mokutil --sb-state
   ```
   Si activé, désactiver dans le BIOS ou signer le module :
   ```bash
   sudo mokutil --disable-validation
   sudo reboot
   ```

4. **Conflit avec nouveau (driver open-source)** :
   ```bash
   # Blacklister nouveau
   echo "blacklist nouveau" | sudo tee /etc/modprobe.d/blacklist-nouveau.conf
   echo "options nouveau modeset=0" | sudo tee -a /etc/modprobe.d/blacklist-nouveau.conf
   sudo update-initramfs -u
   sudo reboot
   ```

5. **Relancer l'installation** :
   ```bash
   sudo ./scripts/install-gpu-drivers.sh
   ```

---

## VRAM insuffisante au démarrage vLLM

### Symptômes
- vLLM crash au démarrage avec `OutOfMemoryError` ou `CUDA out of memory`
- `docker compose logs vllm-chat` montre une erreur VRAM

### Solutions

1. **Vérifier la VRAM disponible** :
   ```bash
   nvidia-smi
   ```
   Si un autre processus occupe la VRAM :
   ```bash
   # Identifier les processus GPU
   nvidia-smi --query-compute-apps=pid,name,used_memory --format=csv
   # Tuer le processus si nécessaire
   sudo kill -9 <PID>
   ```

2. **Vérifier que les deux instances ne dépassent pas 96 GB** :
   - Chat (0.55 × 96) = ~53 GB
   - FIM (0.25 × 96) = ~24 GB
   - Total = ~77 GB — OK

3. **Réduire la consommation** temporairement :
   ```bash
   # Réduire le contexte max du Chat (dans docker-compose.yml)
   --max-model-len 131072   # au lieu de 262144
   ```

4. **Démarrer les instances séquentiellement** :
   ```bash
   docker compose up -d vllm-chat
   # Attendre que le modèle soit chargé
   docker compose logs -f vllm-chat  # Attendre "Uvicorn running"
   docker compose up -d vllm-fim
   ```

---

## Qdrant ne démarre pas (volume corrompu)

### Symptômes
- `docker compose logs qdrant` montre des erreurs de corruption
- Le container redémarre en boucle

### Solutions

1. **Vérifier les logs** :
   ```bash
   docker compose logs qdrant --tail 50
   ```

2. **Restaurer depuis un snapshot** (si disponible) :
   ```bash
   # Lister les backups
   ls /opt/tom/backups/
   
   # Restaurer
   ./scripts/restore.sh /opt/tom/backups/tom-backup-XXXXXXXX-XXXXXX.tar.gz
   ```

3. **Dernière option — réinitialiser le volume** :
   ```bash
   # ⚠️ PERTE DE DONNÉES — toutes les données vectorielles seront perdues
   docker compose stop qdrant
   docker volume rm tom-infra_qdrant-data
   docker compose up -d qdrant
   
   # Il faudra réindexer les documents dans tom-rag
   ```

---

## benchmark.sh échoue sur TTFT p95

### Symptômes
- Le benchmark indique `"status": "fail"` pour le test `ttft_p95`
- TTFT p95 > 5 secondes

### Causes possibles et solutions

1. **Modèle encore en cours de chargement** :
   ```bash
   # Vérifier que le modèle est prêt
   curl http://localhost:8000/health
   # Attendre que l'endpoint réponde "OK" avant de relancer le benchmark
   ```

2. **KV cache saturé** (si le serveur est déjà utilisé) :
   ```bash
   # Vérifier le KV cache
   curl -s http://localhost:8000/metrics | grep gpu_cache_usage
   ```
   Si > 0.85, attendre que la charge baisse.

3. **Premier démarrage** — le prefix caching n'a pas encore warmé :
   ```bash
   # Relancer le benchmark après quelques minutes
   ./scripts/benchmark.sh
   ```

4. **Problème de performance GPU** :
   ```bash
   # Vérifier que le GPU n'est pas en mode power-saving
   nvidia-smi -q -d PERFORMANCE
   
   # Forcer le mode performance max
   sudo nvidia-smi -pm 1
   sudo nvidia-smi -ac <mem_clock>,<gpu_clock>
   ```

---

## Continue.dev : icône absente après installation .vsix

### Symptômes
- Après l'installation du `.vsix`, pas d'icône Continue dans la barre latérale
- VSCode ne montre pas l'extension comme installée

### Solutions

1. **Vérifier que l'installation a réussi** :
   ```bash
   code --list-extensions | grep -i continue
   ```

2. **Réinstaller proprement** :
   ```bash
   # Désinstaller si déjà présent
   code --uninstall-extension continue.continue
   
   # Réinstaller
   code --install-extension continue-[version].vsix
   ```

3. **Vérifier la compatibilité VSCode** :
   - Continue.dev nécessite VSCode 1.70+
   - Vérifier : `code --version`

4. **Redémarrer VSCode complètement** :
   - Fermer toutes les fenêtres VSCode
   - Depuis le terminal : `code .`

5. **Vérifier les logs VSCode** :
   - Help → Toggle Developer Tools → Console
   - Chercher des erreurs liées à "continue"

---

## Continue.dev : erreur de connexion au serveur

### Symptômes
- Message "Failed to connect" ou "Connection refused" dans Continue.dev
- Les requêtes ne reçoivent pas de réponse

### Solutions

1. **Vérifier que les services sont actifs** :
   ```bash
   curl http://[IP_SERVEUR]:8000/health    # vLLM Chat
   curl http://[IP_SERVEUR]:8001/health    # vLLM FIM
   curl http://[IP_SERVEUR]:8080/health    # tom-rag
   ```

2. **Vérifier votre `config.json`** :
   ```bash
   cat ~/.continue/config.json
   ```
   - `apiBase` doit pointer vers la bonne IP et le bon port
   - `apiKey` doit contenir votre token personnel (pas `REMPLACER_PAR_TOKEN_DEV`)

3. **Tester la connexion manuellement** :
   ```bash
   curl -X POST http://[IP_SERVEUR]:8000/v1/chat/completions \
     -H "Content-Type: application/json" \
     -H "Authorization: Bearer VOTRE_TOKEN" \
     -d '{"model":"devstral-small-2","messages":[{"role":"user","content":"hello"}],"max_tokens":10}'
   ```

4. **Vérifier le réseau** :
   ```bash
   ping [IP_SERVEUR]
   telnet [IP_SERVEUR] 8000
   ```

5. **Vérifier le firewall** (côté serveur) :
   ```bash
   sudo ufw status
   # S'assurer que les ports 8000, 8001, 8080 sont ouverts
   ```

---

## Open WebUI inaccessible (port 3001)

### Symptômes
- `http://[IP]:3001` ne charge pas dans le navigateur
- ERR_CONNECTION_REFUSED

### Solutions

1. **Vérifier le container** :
   ```bash
   docker compose ps open-webui
   docker compose logs open-webui --tail 30
   ```

2. **Redémarrer le service** :
   ```bash
   docker compose restart open-webui
   ```

3. **Vérifier le port** :
   ```bash
   ss -tlnp | grep 3001
   ```

4. **Vérifier la dépendance vLLM Chat** :
   - Open WebUI dépend de vLLM Chat — si ce dernier est KO, Open WebUI peut ne pas démarrer
   ```bash
   docker compose logs vllm-chat --tail 20
   ```

5. **Volume corrompu** :
   ```bash
   # Recréer le container (les données utilisateur seront conservées dans le volume)
   docker compose stop open-webui
   docker compose rm -f open-webui
   docker compose up -d open-webui
   ```

---

## Grafana sans données (OTel Collector déconnecté)

### Symptômes
- Les dashboards Grafana affichent "No data"
- Les panels sont vides

### Solutions

1. **Vérifier l'OTel Collector** :
   ```bash
   docker compose logs otel-collector --tail 30
   curl http://localhost:8888/metrics  # Self-monitoring OTel
   ```

2. **Vérifier Prometheus** :
   ```bash
   # Prometheus UI — targets actifs
   curl http://localhost:9090/api/v1/targets | python3 -m json.tool
   ```
   Tous les targets doivent afficher `"health": "up"`.

3. **Vérifier Loki** :
   ```bash
   curl http://localhost:3100/ready
   ```

4. **Vérifier les datasources Grafana** :
   - Aller dans Grafana → Configuration → Data Sources
   - Cliquer sur "Test" pour chaque datasource

5. **Recréer la stack de monitoring** :
   ```bash
   docker compose -f docker-compose.monitoring.yml down
   docker compose -f docker-compose.monitoring.yml up -d
   ```

6. **Vérifier que les services émettent des métriques** :
   ```bash
   # Métriques vLLM
   curl http://localhost:8000/metrics | head -20
   curl http://localhost:8001/metrics | head -20
   
   # Métriques Qdrant
   curl http://localhost:6333/metrics | head -20
   ```

---

## Aide supplémentaire

Si le problème persiste :

1. **Collecter les logs** :
   ```bash
   docker compose logs --since 1h > /tmp/tom-logs.txt 2>&1
   docker compose -f docker-compose.monitoring.yml logs --since 1h >> /tmp/tom-logs.txt 2>&1
   nvidia-smi >> /tmp/tom-logs.txt
   ```

2. **Relancer le benchmark** :
   ```bash
   ./scripts/benchmark.sh
   # Le rapport benchmark-report.json aide au diagnostic
   ```

3. Contacter l'administrateur TOM avec les fichiers de diagnostic.

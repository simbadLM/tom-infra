# TOM — Guide utilisateur

> Guide à destination des 35 développeurs embarqués C++ du projet.

---

## 1. Les deux façons d'utiliser TOM

| | **Continue.dev** (VSCode) | **Open WebUI** (Navigateur) |
|---|---|---|
| **Usage** | Code au quotidien | Conversations libres |
| **Chat** | ✅ Panneau latéral | ✅ Interface web |
| **Autocomplétion** | ✅ Inline (Tab/Échap) | ❌ |
| **RAG** | ✅ Via `@TOM RAG` | ❌ |
| **Historique** | Session VSCode | Persisté (compte personnel) |
| **Accès** | VSCode avec extension | `http://[IP]:3001` |

---

## 2. Installation de Continue.dev

> ⚠️ **Le serveur n'a pas accès au marketplace VSCode.**
> L'extension est installée manuellement via un fichier `.vsix`.

### Étapes

1. **Récupérer les fichiers** depuis le partage réseau :
   - `continue-[version].vsix` — l'extension
   - `continue-config.json` — votre configuration personnalisée

2. **Installer l'extension** :
   - **Via VSCode** : Extensions → `···` (menu) → "Install from VSIX…"
   - **Via terminal** :
   ```bash
   code --install-extension continue-[version].vsix
   ```

3. **Copier votre configuration** :
   ```bash
   # Créer le répertoire si nécessaire
   mkdir -p ~/.continue

   # Copier votre config personnalisée
   cp continue-config.json ~/.continue/config.json
   ```

4. **Redémarrer VSCode**

5. **Vérifier** : l'icône Continue.dev devrait apparaître dans la barre latérale gauche

> **Si l'icône n'apparaît pas** → voir [Troubleshooting](troubleshooting.md#continuedev--icône-absente-après-installation-vsix)

---

## 3. Utiliser TOM Chat (conversation directe)

1. Cliquer sur l'icône **Continue** dans la barre latérale
2. Taper votre question dans le champ texte
3. Vous pouvez référencer des fichiers ouverts avec `@fichier`

### Bonnes pratiques
- **Ne pas épingler plus de 2-3 fichiers** simultanément — un contexte trop lourd ralentit les réponses
- Être précis dans vos questions : "Explique la fonction `parse_frame()` dans `decoder.cpp`" > "Explique ce code"
- Pour du code C++, préciser le standard cible (C++17, C++20…)

### Exemples de prompts utiles
```
Écris une classe C++17 qui gère un buffer circulaire thread-safe
pour des trames CAN de 64 octets. Utilise std::mutex et std::condition_variable.
```

```
Revois ce code et identifie les problèmes de memory safety.
Propose des corrections avec explication.
```

---

## 4. Utiliser l'autocomplétion FIM

L'autocomplétion se déclenche **automatiquement** pendant la frappe.

| Action | Raccourci |
|--------|-----------|
| Accepter la suggestion | `Tab` |
| Ignorer la suggestion | `Échap` |
| Voir la suggestion suivante | `Alt+]` |

### Comportement
- La suggestion apparaît en **texte grisé** après une courte pause
- Si aucune suggestion n'apparaît, le serveur est peut-être en charge
- L'autocomplétion fonctionne mieux avec du contexte (fichier pas vide)

> 💡 **Astuce** : commencez à écrire un commentaire `//` décrivant ce que vous
> voulez, puis passez à la ligne — TOM propose souvent le code correspondant.

---

## 5. Utiliser le RAG — Base de connaissances interne

Le RAG permet de poser des questions sur la documentation interne
(Jira, Confluence, Git, spécifications techniques).

### Comment l'invoquer

Dans le chat Continue.dev, tapez **`@TOM RAG`** suivi de votre question :

```
@TOM RAG Quelles sont les contraintes temps-réel du module navigation ?
```

```
@TOM RAG Trouve les tickets Jira liés au bug de décodage ARINC 429
```

### Points importants
- ⚠️ **Le RAG ne se déclenche jamais automatiquement** — il faut toujours taper `@TOM RAG`
- Sans `@TOM RAG`, Continue.dev envoie la question directement à TOM Chat (pas de recherche documentaire)
- **Vérifiez systématiquement les sources** citées dans la réponse
- Le RAG cherche dans les documents indexés — il ne "sait" pas tout

### Quand utiliser le RAG vs le Chat direct ?

| Situation | Utiliser |
|-----------|---------|
| Écrire du code, refactorer | **Chat direct** |
| Question sur une spec interne | **@TOM RAG** |
| Debug d'un bug connu | **@TOM RAG** |
| Syntaxe C++ / question générale | **Chat direct** |
| Retrouver un ticket / une décision | **@TOM RAG** |

---

## 6. Utiliser Open WebUI

1. Ouvrir `http://[IP_SERVEUR]:3001` dans le navigateur
2. Se connecter avec vos identifiants (email + mot de passe)
3. Créer une nouvelle conversation ou reprendre une ancienne

### Caractéristiques
- **Historique persisté** : vos conversations sont sauvegardées et privées
- Idéal pour les échanges longs ou l'exploration de concepts
- Interface similaire à ChatGPT

### Quand préférer Open WebUI au chat Continue.dev ?
- Questions longues nécessitant plusieurs échanges
- Exploration de concepts architecturaux
- Rédaction de documentation
- Quand vous n'êtes pas dans VSCode

---

## 7. Que faire si TOM répond lentement ?

| Symptôme | Cause probable | Action |
|----------|---------------|--------|
| Réponse très lente (> 10s) | KV cache saturé | Réduire le contexte (moins de fichiers épinglés) |
| Pas de réponse FIM | Serveur en charge | Attendre quelques secondes, réessayer |
| Timeout | Service potentiellement down | Vérifier Grafana |

**Pour vérifier l'état du serveur** :
- Ouvrir `http://[IP_SERVEUR]:3000` (Grafana)
- Dashboard **TOM — Ops** : vérifier le KV cache et la queue depth
- Si le KV cache est > 85%, les requêtes sont mises en attente

> 💡 **Conseil** : si le FIM ne propose rien, ça ne bloque pas votre travail.
> Continuez à coder et les suggestions reviendront quand la charge baissera.

---

## 8. Ce qu'il ne faut pas faire

| ❌ Ne pas faire | Pourquoi |
|-----------------|----------|
| Coller des données classifiées dans Open WebUI hors périmètre homologué | Sécurité — les conversations sont persistées |
| Partager votre token API | Traçabilité — chaque token est nominatif |
| Épingler 10 fichiers dans le contexte | Performance — surcharge le serveur et dégrade la qualité |
| Utiliser TOM comme source de vérité | Il peut halluciner — toujours vérifier le code généré |
| Désactiver l'autocomplétion sans raison | Elle consomme peu de ressources et est très utile au quotidien |

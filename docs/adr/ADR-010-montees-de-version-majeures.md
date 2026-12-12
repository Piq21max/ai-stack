# ADR-010 : Montées de version majeures de la v1.8

**Statut :** Accepté
**Date :** 12 décembre 2026
**Décideurs :** Maxime Piquet
**Version :** v1.8.0

## Contexte

Au 12 décembre 2026, plusieurs composants épinglés en v1.7 avaient une ou plusieurs versions majeures de retard :

| Composant | v1.7 | Dernière publiée | Écart |
|---|---|---|---|
| n8n | 1.108.2 | 3.6.1 (3.x stable depuis le 26/11/2026) | **deux majeures** |
| Modèles locaux | Qwen3, Qwen2.5-Coder, Qwen2.5-VL | Qwen3.5 (02/2026), Qwen3.6 | une génération |
| Meilisearch | 1.35.1 | 1.60.1 | format d'index incompatible |
| Open WebUI | 0.11.0 | 0.14.0 | variables renommées |
| AnythingLLM | 1.16.0 | 1.21.0 | — |
| LibreChat | 0.8.7 | 0.8.9 | blocage SSRF des serveurs MCP |

Les montées mineures sont traitées dans `CHANGELOG.md`. Cet ADR consigne les trois qui demandent une décision.

## Décision

1. **n8n passe en 3.x** (3.6.1), avec un chemin de migration documenté pour une instance 1.x existante.
2. **Le catalogue local passe à Qwen3.5 / Qwen3.6**, dont les propriétés (multimodalité générale, attention hybride) sont intégrées au dimensionnement et à `ai-manager.sh context`.
3. **Meilisearch monte en 1.60** ; l'index, dérivé de MongoDB, est reconstruit plutôt que migré.

## Options envisagées

### n8n

| Option | Pour | Contre |
|---|---|---|
| Rester en 1.123.x (dernier correctif 1.x) | aucun changement cassant | branche en fin de vie ; écart croissant avec la documentation amont |
| **Passer en 3.6.1** (retenue) | branche maintenue ; exécuteurs de code isolés par défaut ; accès à l'environnement fermé par défaut | migration en deux temps pour une instance existante ; nœuds retirés à remplacer |

Effets pris en compte dans la stack : `N8N_RESTRICT_FILE_ACCESS_TO` doit désormais autoriser `/data/sandbox` ; `N8N_BLOCK_ENV_ACCESS_IN_NODE` reste à `true`, donc LiteLLM et le bus se branchent par **identifiants** n8n et non plus par variables d'environnement ; sonde de santé par `node` plutôt que `wget`.

### Modèles locaux

| Option | Pour | Contre |
|---|---|---|
| Garder Qwen3 | aucun téléchargement | génération dépassée ; vision et code exigent deux modèles de plus |
| **Qwen3.5 / Qwen3.6** (retenue) | une seule famille pour texte et image ; KV cache ~4× plus léger ; licence Apache 2.0 | ~70 Go à télécharger ; Ollama ≥ 0.30 exigé |

L'embedding (`bge-m3`) et le reranker (`bge-reranker-v2-m3`) **ne changent pas** : changer d'embedding imposerait de réindexer tout le corpus pour un gain non mesuré.

### Meilisearch

Migrer l'index (dump puis import) ou le reconstruire. **Reconstruire** est retenu : l'index n'est qu'une projection de MongoDB, déjà exclu de la sauvegarde pour cette raison.

## Analyse des compromis

Pour n8n, rester en 1.x aurait reporté la même migration à plus tard, avec un écart plus grand. Le risque principal — un workflow utilisant un nœud retiré — est neutralisé par le *Migration Report* de la dernière 2.x, que la procédure rend obligatoire. Pour les modèles, le gain mémoire de l'attention hybride compense largement des poids un peu plus lourds pour `local-smart` et `local-moe`.

## Conséquences

- **Plus facile :** une conversation qui mêle texte et image sans rechargement ; des fenêtres de contexte plus larges pour le même coût mémoire.
- **Plus difficile :** la première montée d'une instance n8n existante (deux étapes).
- **À revoir :** élargir la fenêtre par défaut (`ai-manager.sh context set 64k`) maintenant que le KV cache coûte quatre fois moins.

## Actions

1. [x] Images, variables et documentation mises à jour.
2. [x] `docs/MIGRATION-v1.8.md` : n8n, Meilisearch, Valkey, modèles.
3. [ ] Sur le Mac : `ai-manager.sh context show` puis, si l'écart mémoire le permet, `context set 64k`.

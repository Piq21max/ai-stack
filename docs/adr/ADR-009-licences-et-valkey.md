# ADR-009 : Licences — inventaire exact, Redis remplacé par Valkey

**Statut :** Accepté
**Date :** 12 décembre 2026
**Décideurs :** Maxime Piquet
**Version :** v1.8.0

## Contexte

La contrainte posée dès l'origine est « 100 % open source, aucune licence commerciale » — c'est elle qui a écarté Docker Desktop. Le README affirmait en conséquence que tous les composants étaient sous licence **permissive** (Apache 2.0, MIT ou BSD). La relecture v1.8 a vérifié composant par composant : **c'était faux** sur cinq points.

| Composant | Licence réelle | OSI ? | Effet pour cet usage (poste personnel) |
|---|---|---|---|
| Redis 8 | AGPLv3 / SSPLv1 / RSALv2 (au choix) | AGPL oui | aucun, mais pas permissive |
| MongoDB 8 (scénario B) | SSPL v1 | **non** | aucun pour un usage interne |
| n8n | *Sustainable Use License* (« fair-code ») | **non** | usage interne et personnel autorisé ; revente de l'**hébergement** interdite |
| Open WebUI | BSD-3 + clause de marque | **non** depuis 2025 | interdiction de retirer la marque au-delà de 50 utilisateurs — sans effet ici |
| SearXNG / ComfyUI | AGPL-3.0 / GPL-3.0 | oui | copyleft, sans effet pour un usage non distribué |

Tout le reste est bien permissif (LiteLLM, Ollama, llama.cpp, MLX, mlx-audio, Qdrant, PostgreSQL, Valkey, AnythingLLM, LibreChat, Meilisearch Community, CrewAI, LangChain, FastAPI, FastMCP, Colima, Lima, Tailscale client). Plusieurs outils en ligne de commande installés par Homebrew sont en revanche sous GPL (git, bc, coreutils, socat, ffmpeg dans sa compilation Homebrew, ShellCheck) : copyleft open source, sans effet pour un usage non distribué.

## Décision

1. **Corriger la documentation** : la stack est « open source pour tout le cœur, avec trois exceptions documentées (n8n, MongoDB, Open WebUI), et **aucun abonnement exigé** pour cet usage ». La formule « 100 % permissif » disparaît.
2. **Remplacer Redis par Valkey** (`valkey/valkey:9.2.2-alpine`, BSD-3), service `valkey`, variables `VALKEY_*`.
3. **Conserver** n8n, MongoDB et Open WebUI, chacun pour une raison explicite (ci-dessous).

## Options envisagées

### Pour le cache : garder Redis 8 (AGPL) ou passer à Valkey

| Dimension | Redis 8 | Valkey 9 |
|---|---|---|
| Licence | AGPL / SSPL / RSAL | **BSD-3** |
| Compatibilité LiteLLM | native | native (même protocole) |
| Risque de migration | — | **nul** : cache non persistant (`appendonly no`) |
| Gouvernance | Redis Ltd. | Linux Foundation |

Valkey est retenu : coût nul, alignement total avec la doctrine.

### Pour n8n : garder ou remplacer (Node-RED, Activepieces, Windmill)

n8n est **conservé**. C'est l'orchestrateur que l'exploitant de la stack maîtrise et pour lequel des workflows existent déjà ; la licence autorise pleinement l'usage interne et personnel. Le remplacer coûterait la compétence et les workflows existants pour un gain purement doctrinal.

### Pour MongoDB (scénario B) : garder ou FerretDB

MongoDB est **conservé** : LibreChat est développé et testé contre lui, et le scénario B est optionnel. FerretDB (Apache 2.0, compatible MongoDB sur PostgreSQL) reste l'alternative à réévaluer si le scénario B devient le scénario principal.

### Pour Open WebUI

**Conservé** : la clause de marque ne s'applique qu'au retrait du nom au-delà de 50 utilisateurs. Le scénario B (LibreChat, MIT) existe déjà pour qui veut une interface entièrement permissive.

## Analyse des compromis

La vraie exigence derrière « 100 % open source » est double : **aucun abonnement** et **aucune dépendance à un éditeur qui peut changer les règles**. Les trois exceptions respectent la première ; la seconde est couverte par la réversibilité (Valkey fait la preuve par l'exemple que le remplacement d'une brique est peu coûteux quand l'architecture passe par un protocole standard).

## Conséquences

- **Plus facile :** affirmer exactement ce que la stack garantit, sans formule fausse.
- **À surveiller :** tout changement de licence amont (Open WebUI en a déjà changé une fois) — à relire à chaque montée de version majeure.
- **À revoir :** FerretDB si le scénario B devient principal.

## Actions

1. [x] Valkey dans `compose.yml`, `.env.example`, scripts, sauvegarde, documentation.
2. [x] README et ARCHITECTURE corrigés.
3. [ ] Sur le Mac : `ai-manager.sh update containers` (l'ancien conteneur `aistack-redis` est retiré par `--remove-orphans`), puis supprimer `data/redis` (cache, sans valeur).

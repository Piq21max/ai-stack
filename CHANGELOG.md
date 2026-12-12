# Journal des changements

Format inspiré de *Keep a Changelog* ; versions selon *SemVer* appliqué à la
stack (une version majeure = une migration de données imposée).

## [1.8.0] — 12 décembre 2026

Relecture intégrale du dépôt, puis mise à jour intégrale. Détail des constats,
fichier par fichier : [`docs/revue/RELECTURE-v1.8.0.md`](docs/revue/RELECTURE-v1.8.0.md).
Procédure pour une installation existante : [`docs/MIGRATION-v1.8.md`](docs/MIGRATION-v1.8.md).

### Sécurité

- **Toutes les dépendances Python s'installent depuis des verrous** — versions
  exactes, empreintes SHA-256 exigées, délai de carence de 7 jours (ADR-007).
  Jusqu'ici, `litellm[proxy]` s'installait sans version alors que LiteLLM a été
  publié piégé deux fois sur PyPI en 2026 (1.82.7/1.82.8 en mars, 1.107.0 en
  octobre). Nouveaux : `conf/python/*.in` et `*.lock.txt`,
  `scripts/lock-deps.sh`, `ai-manager.sh update lock`.
- Images `ai-bus` et `ai-bus-mcp` construites par `pip install --require-hashes
  --only-binary=:all:`.
- Plus aucun tag d'image flottant : `postgres:17.12-alpine`, Valkey en version
  exacte, image de diagnostic `curlimages/curl:8.24.0` (au lieu de `latest`).
- `OLLAMA_NO_CLOUD=1` : Ollama ne peut plus servir de modèle « :cloud » par la
  voie locale (sortie de la machine comptée à 0 $).
- Documentation interactive de LiteLLM réellement coupée (`NO_DOCS=True`) :
  la clé `disable_swagger_ui` n'était lue par aucune version.
- `secrets show` n'affiche plus les six derniers caractères de chaque secret
  (empreinte SHA-256 tronquée à la place) et contrôle les 23 secrets, scénario B
  compris (15 auparavant).
- mlx-audio limité aux origines du loopback (CORS « * » par défaut).
- SearXNG exécuté sous son utilisateur dédié (977), configuration montée en
  lecture seule ; l'image ne tente plus de `chown` le dossier du dépôt.
- `SECURITY.md` rédigé (le fichier était le gabarit anglais de GitHub).

### Corrigé — défauts silencieux (aucun message, une fonction éteinte)

1. **AnythingLLM** : la clé d'embeddings était passée sous un nom qu'il ne lit
   pas (`EMBEDDING_API_KEY` → `GENERIC_OPEN_AI_EMBEDDING_API_KEY`) : toute
   l'ingestion documentaire partait sans clé.
2. **Open WebUI** : variables de recherche web renommées en amont
   (`ENABLE_WEB_SEARCH`, `WEB_SEARCH_ENGINE`) ; la recherche web restait éteinte.
3. **LibreChat** : serveurs MCP sur adresse privée bloqués par défaut ; ajout de
   `mcpSettings.allowedAddresses` pour la façade — sans quoi aucun outil.
4. **`keys bootstrap`** : une clé existante n'était jamais mise à jour ; baisser
   un budget dans `.env` n'avait aucun effet. La commande converge désormais
   (`/key/update`).
5. **`update containers`** : l'interface (profils `ui-a` / `ui-b`) n'était ni
   tirée ni recréée ; les images construites n'étaient pas reconstruites.
6. **`update venvs`** : sautait tous les venvs créés par `uv` (pas de `pip`),
   sans erreur.
7. **`retry_policy`** placé dans `litellm_settings`, où LiteLLM ne le lit pas :
   déplacé dans `router_settings`.
8. **`disable_swagger_ui`** jamais lu (voir Sécurité).
9. **AnythingLLM** : `SIG_KEY` / `SIG_SALT` régénérés à chaque recréation du
   conteneur, rendant illisibles les identifiants chiffrés ; désormais fixés
   dans `.env`.

### Corrigé — autres défauts

- **Installation impossible sur un vrai Mac** (défaut présent depuis la 1.7) :
  l'étape 8 (bornes des journaux) et `doctor config` lisaient le YAML avec
  `python3`, qui n'a PyYAML ni chez Apple ni chez Homebrew — seulement sous
  Ubuntu, d'où son invisibilité hors Mac. Ils utilisent désormais le venv
  `litellm` (`ais_python_yaml`). Révélé par la CI macOS dès sa première
  exécution ; la simulation échoue désormais si ce contrôle n'a pas tourné.
- **`doctor config` ne pouvait jamais passer sur un Mac neuf** : son contrôle
  16 exige shellcheck (et échoue volontairement sans lui), mais l'installation
  ne l'installait pas. Ajouté aux paquets de l'étape 1.
- **Conditions aléatoirement fausses sous `pipefail`** (15 endroits) :
  `commande | grep -q motif` peut échouer alors que le motif est trouvé —
  grep s'arrête au premier résultat, la commande reçoit SIGPIPE (141) et le
  tuyau entier est déclaré en échec. Effets possibles : un conteneur actif
  affiché arrêté, et surtout `backup.sh` sautant le dump PostgreSQL ou
  MongoDB sans le dire. Remplacé par `grep … <<< "$var"` et
  `grep … < <(commande)`. Signalé (SC2337) par le shellcheck de Homebrew,
  plus récent, sur la CI macOS.
- **Alertes CodeQL** (8, aucune sur les workflows) :
  - 6 « injections de chemin » dans le bus : de faux positifs — le chemin
    était déjà résolu puis vérifié composant par composant — mais CodeQL ne
    reconnaît pas `pathlib`. Le contrôle est réécrit avec `os.path.realpath`
    et un préfixe suivi du séparateur, la forme qu'il reconnaît ;
    comportement inchangé, vérifié par les tests. Au passage, un chemin
    contenant un octet nul renvoyait une erreur 500 : il est refusé (403).
  - 2 dans le générateur de la présentation : `.replace('\n', …)` ne
    remplaçait que le premier saut de ligne (`replaceAll`). Présentation
    identique, chaque libellé n'en comptant qu'un.
  Les résultats CodeQL sont désormais aussi écrits dans le journal du job et
  publiés en artefact.
- **26 avertissements yamllint** (alignement en colonnes de `config.yaml`,
  indentation de `codeql.yml`) : corrigés, contenu YAML identique.
- **Scénario B sans image** : LibreChat a changé d'espace (`danny-avila` →
  `librechat-ai`) ; `ghcr.io/danny-avila/librechat:v0.8.9` n'existe pas.
  Image corrigée en `ghcr.io/librechat-ai/librechat:v0.8.9`. Révélé par le
  job « images » de la CI.
- **Installation bloquée** : le greffon `docker compose` de Homebrew n'était pas
  déclaré dans `~/.docker/config.json` ; `10-install-brew-packages.sh` le fait.
- Les venvs utilisaient le `python3` lié par Homebrew (3.13/3.14) au lieu de
  3.12 ; la version est désormais imposée (`AI_STACK_PYTHON_VERSION`).
- `llama-server` : `--log-disable` vidait le journal désigné comme source de
  diagnostic ; remplacé par `--no-webui`.
- mlx-audio écrivait ses journaux dans le répertoire courant (`--log-dir`).
- Bus : recherche Qdrant migrée vers l'API `points/query` (`points/search`
  dépréciée depuis Qdrant 1.10).
- `salt_key` retiré de `general_settings` (jamais lu ; LiteLLM lit
  `LITELLM_SALT_KEY` dans l'environnement).
- Commentaires faux corrigés dans `config.yaml` (`alerting_threshold`,
  `store_prompts_in_spend_logs`, `disable_cooldowns`, mécanisme du coût
  OpenRouter) et dans `.env.example` (variables orphelines, `LITELLM_NUM_WORKERS`).
- Façade MCP : la route `/health` n'est plus exposée comme outil.
- Fin d'installation : l'adresse du chat dépend du scénario ; rappel de créer
  les comptes propriétaires immédiatement.

### Modifié

- **Redis → Valkey 9.2.2** (BSD-3), service `valkey`, variables `VALKEY_*`
  (ADR-009). Les variables `LITELLM_REDIS_*` gardent leur nom (protocole).
- **n8n 1.108.2 → 3.6.1** (ADR-010) : `N8N_RESTRICT_FILE_ACCESS_TO` autorise le
  bac à sable, LiteLLM et le bus se branchent par **identifiants** n8n, sonde de
  santé par `node`.
- **Modèles locaux** : Qwen3.5 (`4b`, `9b`) et Qwen3.6 (`27b`, `35b-a3b`,
  `27b-coding`) ; `local-vision` réutilise le modèle de `local-chat` ;
  `ai-manager.sh context` tient compte de l'attention hybride (KV ÷ 4).
  `OLLAMA_MIN_VERSION=0.30.0`. MLX : Qwen3.6-35B-A3B-4bit-DWQ.
- **Modèles OpenRouter** : `anthropic/claude-sonnet-5.5`,
  `google/gemini-3.7-flash` (voies cheap, longctx, vision).
- Images : Open WebUI 0.14.0, AnythingLLM 1.21.0, Qdrant 1.20.3,
  LibreChat 0.8.9 (`librechat.yaml` 1.3.18), MongoDB 8.0.40,
  Meilisearch 1.60.1, PostgreSQL 17.12.
- Python verrouillé : LiteLLM 1.112.2, CrewAI 1.15.50, mlx-lm 0.32.2,
  mlx-audio 0.6.9, torch 2.15.0, FastAPI 0.165.1, FastMCP 4.2.7.
- ComfyUI cloné depuis `Comfy-Org/ComfyUI`, figé sur l'étiquette v0.47.3.
- Licences : documentation corrigée — la v1.7 affirmait à tort « toutes
  permissives » (ADR-009).

### Ajouté

- **Suite de tests automatiques** (`ai-manager.sh test`, ADR-008) : statique,
  cohérence, 29 tests unitaires (bus, façade MCP), 11 tests d'intégration contre
  la vraie bibliothèque LiteLLM, **installation simulée** (7 scénarios,
  60 assertions), validation compose des deux scénarios.
- **Intégration continue** GitHub Actions, dont la simulation sur macOS arm64 et
  la vérification hebdomadaire des images épinglées ; CodeQL étendu aux
  workflows.
- Contrôles de cohérence n°34 (dépendances verrouillées) et n°35 (variables
  retirées en amont) ; le n°25 lit désormais les verrous.
- `00-bootstrap.sh --sans-demarrage`.
- `doctor deps` signale un venv resté sur un ancien verrou.
- ADR-007 à ADR-010, `docs/MIGRATION-v1.8.md`, rapport de relecture,
  `tests/README.md`.
- Livraison régénérée (page web, PDF des schémas) ; ses générateurs tournent
  désormais depuis n'importe quel répertoire et lisent la version dans
  `ai-manager.sh`. `audit.py` échoue sur un défilement horizontal ou une ancre
  morte (la page débordait sur téléphone).

### Retiré

- `POUSSER.md` (mode d'emploi de création du dépôt, sans objet).
- `services/*/requirements.txt` (remplacés par `requirements.in` + verrou).

## [1.7.0] — 29 novembre 2026

Relecture ligne à ligne des scénarios A et B, remise à plomb de la
documentation, 33 contrôles de cohérence, publication du dépôt.

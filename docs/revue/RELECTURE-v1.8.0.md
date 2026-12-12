# Relecture intégrale v1.8.0 — rapport

**Date :** 12 décembre 2026
**Point de départ :** v1.7.0 (commit `32a69ab`)
**Périmètre :** tout le dépôt — 18 scripts Bash, `ai-manager.sh`, les deux
services Python, la configuration (`compose/`, `conf/`, `.env.example`), la
documentation, les ADR, les générateurs de `livraison/`, la CI.

## Méthode

1. **Lecture ligne à ligne** de chaque fichier, en confrontant chaque réglage à
   la documentation **actuelle** du composant qui le lit (Context7, pages
   officielles), pas à la mémoire.
2. **Relevé des versions publiées** de chaque composant épinglé
   (`git ls-remote --tags`, registres, PyPI), délai de carence de sept jours
   appliqué (ADR-007).
3. **Exécution** plutôt que lecture partout où c'était possible : la
   configuration LiteLLM chargée dans la vraie bibliothèque, le bus et la
   façade MCP appelés pour de vrai, l'installation rejouée dans un macOS
   simulé (ADR-008).
4. Chaque correction est couverte par un test ou un contrôle de cohérence qui
   **échouerait** si le défaut revenait (ADR-005).

## Défauts trouvés

Les défauts 27 à 30 ont été trouvés **après** la première publication de la
v1.8, par l'intégration continue qu'elle introduisait — sur un vrai macOS et
contre les vrais registres. C'est exactement ce que l'ADR-008 en attendait.

Gravité : 🔴 fonction perdue ou sécurité · 🟠 fonction dégradée · 🟡 documentation fausse.
« Silencieux » : aucun message d'erreur, nulle part.

| # | Gravité | Fichier | Défaut | Silencieux | Garde-fou ajouté |
|---|---|---|---|---|---|
| 1 | 🔴 | `scripts/20-setup-python-venvs.sh` | dépendances Python sans version ni empreinte ; LiteLLM publié piégé deux fois en 2026 | oui | contrôle 34, verrous |
| 2 | 🔴 | `scripts/10-install-brew-packages.sh` | greffon `docker compose` de Homebrew non déclaré : stack inutilisable au premier démarrage | non | doublure `docker compose version` |
| 3 | 🔴 | `compose/compose.yml` | AnythingLLM : clé d'embeddings sous un nom qu'il ne lit pas — ingestion sans clé | oui | contrôle 35 |
| 4 | 🔴 | `conf/librechat/librechat.yaml` | façade MCP bloquée par la protection SSRF de LibreChat : aucun outil | oui | documenté §8.5 |
| 5 | 🟠 | `compose/compose.yml` | Open WebUI : variables de recherche web renommées en amont, recherche éteinte | oui | contrôle 35 |
| 6 | 🟠 | `ai-manager.sh` | `keys bootstrap` ne mettait jamais à jour une clé existante (budgets figés) | oui | scénario S5 |
| 7 | 🟠 | `ai-manager.sh` | `update containers` ignorait l'interface et ne reconstruisait pas le bus | oui | scénario S6 |
| 8 | 🟠 | `ai-manager.sh` | `update venvs` sautait tout venv créé par `uv` (pas de `pip`) | oui | `update venvs` réécrit |
| 9 | 🟠 | `conf/litellm/config.yaml` | `retry_policy` dans `litellm_settings`, où il n'est pas lu | oui | test `router_settings` |
| 10 | 🟠 | `conf/litellm/config.yaml` | `disable_swagger_ui` et `salt_key` lus par aucune version | oui | test `general_settings` |
| 11 | 🟠 | `compose/compose.yml` | AnythingLLM : `SIG_KEY`/`SIG_SALT` régénérés à chaque recréation | oui | `secrets init` |
| 12 | 🟠 | `ai-manager.sh` | `secrets show` révélait les 6 derniers caractères, ignorait le scénario B | non | scénario S4 |
| 13 | 🟠 | `scripts/start-rerank.sh` | `--log-disable` vidait le journal désigné pour le diagnostic | oui | — |
| 14 | 🟠 | `scripts/start-audio.sh` | CORS « * » par défaut ; journaux dans le répertoire courant | oui | — |
| 15 | 🟠 | `scripts/start-ollama.sh` | modèles « :cloud » servis par la voie locale, comptés à 0 $ | oui | `OLLAMA_NO_CLOUD` |
| 16 | 🟠 | `compose/compose.yml` | n8n 3 : accès au bac à sable bloqué ; variables d'environnement inaccessibles | oui | §6.6 |
| 17 | 🟠 | `compose/compose.yml` | SearXNG en root, `chown` du dossier du dépôt | non | — |
| 18 | 🟠 | `services/ai-bus/app.py` | API Qdrant `points/search` dépréciée | non | test unitaire |
| 19 | 🟠 | `scripts/verify-coherence.py` | contrôle 25 devenu incapable d'échouer après le passage aux verrous | — | contrôle réécrit |
| 20 | 🟠 | `livraison/ai-stack-page-web.html` | défilement horizontal de toute la page sur téléphone | non | `audit.py` échoue désormais |
| 21 | 🟡 | `README.md`, `ARCHITECTURE.md` | « toutes les licences sont permissives » : faux (Redis, MongoDB, n8n, Open WebUI) | — | ADR-009 |
| 22 | 🟡 | `conf/litellm/config.yaml`, §4.2 | « LiteLLM connaît la grille d'OpenRouter » : faux, c'est OpenRouter qui renvoie le coût | — | test du coût OpenRouter |
| 23 | 🟡 | `scripts/10-install-brew-packages.sh` | Colima présenté sous Apache 2.0 (il est MIT) | — | — |
| 24 | 🟡 | `SECURITY.md` | gabarit anglais de GitHub, jamais rempli | — | — |
| 25 | 🟡 | `README.md`, `POUSSER.md` | installation depuis une archive ; mode d'emploi de création du dépôt obsolète | — | — |
| 26 | 🟡 | `livraison/outils/` | générateurs aux chemins d'un autre environnement, version « v1.7.0 » en dur | — | chemins et version déduits |
| 27 | 🔴 | `scripts/40-setup-logrotate.sh`, `ai-manager.sh` | `python3` + `import yaml` : échoue sur un vrai Mac (ni Apple ni Homebrew n'ont PyYAML) ; présent depuis la 1.7 | non | CI macOS ; S1 vérifie que le YAML a été lu |
| 28 | 🔴 | `.env.example` | image LibreChat dans l'ancien espace `danny-avila`, où la v0.8.9 n'existe pas | non | job `images` de la CI |
| 29 | 🟠 | `scripts/10-install-brew-packages.sh` | shellcheck non installé, alors que `doctor config` l'exige : jamais vert sur un Mac neuf | non | CI macOS (S3) ; vérification de l'étape 1 |
| 30 | 🟠 | `ai-manager.sh`, `backup.sh`, `30-`/`40-setup-*.sh`, `verify-scenario-b.sh` | `cmd \| grep -q` sous `pipefail` : condition aléatoirement fausse (SIGPIPE) — dont un dump de base sauté par la sauvegarde | oui | contrôle 16 avec le shellcheck de Homebrew (SC2337) |
| 31 | 🟡 | `services/ai-bus/app.py` | un chemin avec un octet nul faisait répondre 500 au lieu de refuser | non | `test_octet_nul_refuse_sans_erreur_500` |

## Ce qui n'a pas pu être vérifié ici

À confirmer sur le Mac ou par la CI — rien de ce qui suit n'est supposé juste :

- **Exécution réelle** : `ai-manager.sh doctor`, `doctor librechat --deep`,
  Metal, launchd, Homebrew. La simulation prouve l'enchaînement des scripts,
  pas le comportement de ces outils (ADR-008).
- **Existence des images épinglées** : vérifiée par la CI le 12 décembre pour
  neuf des dix ; la dixième (LibreChat) a été corrigée par le défaut n°28 et
  est revérifiée à chaque poussée et chaque semaine.
- **Étiquette SearXNG** (`2026.8.22-9fea41204`) : inchangée, non réévaluée.
- **Identifiants des modèles cloud** hors OpenRouter (Anthropic, OpenAI,
  Mistral…) : non réactualisés, signalés dans `.env.example`. À contrôler par
  `ai-manager.sh cloud pricing` et un appel de test par voie.
- **Liste complète des nœuds retirés par n8n 2.0 et 3.0** : seul le *Migration
  Report* de l'instance fait foi (`docs/MIGRATION-v1.8.md`, étape 4).
- **Épinglage des images par empreinte** (`@sha256:`) : exige les registres,
  reporté (ADR-007, action 4).
- **Deux tentatives de connexion à huggingface.co**, intermittentes, pendant
  certaines exécutions complètes de la suite de tests, malgré
  `HF_HUB_OFFLINE=1`. Aucune famille isolée ne les reproduit ; aucun test
  n'en dépend (la suite passe sans y accéder). Origine non attribuée.

## Bilan

| | v1.7.0 | v1.8.0 |
|---|---|---|
| Contrôles de cohérence | 33 | 35 |
| Tests automatiques hors `doctor` | 22 (garde-fou) | 22 + 40 pytest + 7 scénarios d'installation |
| Alertes CodeQL ouvertes | — | 0 (8 corrigées le 12 décembre) |
| Dépendances Python à version exacte | 0 % | 100 %, empreintes exigées |
| Tags d'image flottants | 3 | 0 |
| ADR | 6 | 10 |

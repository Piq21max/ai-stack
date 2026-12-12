# ADR-008 : Tests automatiques et installation simulée

**Statut :** Accepté
**Date :** 12 décembre 2026
**Décideurs :** Maxime Piquet
**Version :** v1.8.0

## Contexte

Jusqu'en v1.7, la stack disposait de deux suites : `doctor config` (cohérence des fichiers **entre eux**, trente-trois contrôles à l'époque) et `doctor guard` (22 tests du garde-fou de contexte). Deux angles morts restaient, et la relecture v1.8 les a confirmés par des défauts réels :

1. **La cohérence avec les bibliothèques installées.** Trois réglages de `config.yaml` n'étaient lus par aucune version de LiteLLM (`retry_policy` mal placé, `disable_swagger_ui`, `salt_key`) ; Open WebUI avait renommé ses variables de recherche web ; AnythingLLM lisait un autre nom de clé d'embeddings ; LibreChat bloquait désormais par défaut les serveurs MCP sur adresse privée. Aucun ne produisait d'erreur.
2. **L'installation elle-même**, qui ne s'éprouvait que sur un Mac neuf. Le greffon `docker compose` installé par Homebrew restait invisible du client Docker : **toute** la stack était inutilisable au premier démarrage, sans que rien ne l'ait révélé avant.

## Décision

Ajouter une suite de tests **exécutable sans `.env` ni service démarré**, lancée par `ai-manager.sh test` (`tests/run.sh`), en six familles, et la rejouer en intégration continue.

| Famille | Moyen | Portée |
|---|---|---|
| statique | bash -n, shellcheck, yamllint, py_compile | syntaxe et lint |
| coherence | `verify-coherence.py` (35 contrôles), `test-context-guard.py` | fichiers entre eux |
| unitaires | pytest + respx ; FastMCP réel branché sur le bus réel par transport ASGI | bus et façade MCP |
| integration | `config.yaml` dans le **vrai** `litellm.Router` de la version du verrou ; serveur OpenRouter simulé | passerelle |
| installation | `00-bootstrap.sh --sans-demarrage` dans un macOS simulé (doublures), puis commandes d'exploitation | installation et CLI |
| compose | `docker compose config` des scénarios A et B | superposition |

En CI (`.github/workflows/ci.yml`) : les mêmes familles, plus la simulation sur un **vrai macOS arm64** (Bash 3.2, outils BSD), la construction réelle des images depuis leurs verrous, et une vérification hebdomadaire de l'existence de chaque image épinglée.

## Options envisagées

### Option A : documenter une recette manuelle sur le Mac

| Dimension | Évaluation |
|---|---|
| Complexité | Faible |
| Fréquence réelle | Une fois, à l'installation |
| Détection | Tardive, sur la machine de production |

**Contre :** ne s'exécute jamais au moment où un défaut est introduit.

### Option B : machine virtuelle macOS complète en CI

**Pour :** fidélité maximale (vrai launchd, vrai Homebrew). **Contre :** minutes macOS coûteuses, installation de 20 à 60 minutes, téléchargements de plusieurs dizaines de Go, impossible de démarrer Metal dans un exécuteur — le cœur de la stack resterait non éprouvé.

### Option C : simulation par doublures + tests contre les vraies bibliothèques (retenue)

| Dimension | Évaluation |
|---|---|
| Complexité | Moyenne : une doublure, un banc, quelques tests pytest |
| Durée | ~2 minutes pour toute la suite |
| Fidélité | Les **vrais** scripts et les **vraies** bibliothèques ; seuls les outils système sont imités |

**Pour :** s'exécute à chaque modification, sur Linux comme sur macOS. **Contre :** une doublure peut diverger du vrai outil — d'où la règle ci-dessous.

## Analyse des compromis

Une simulation n'a de valeur que si elle **peut échouer pour la bonne raison**. Les doublures n'imitent donc que le comportement utile, et certaines vérifient réellement : `plutil -lint` charge le XML avec plistlib, `newsyslog -n` contrôle la forme des règles, `uv pip sync` refuse une installation sans `--require-hashes`, `docker compose version` reproduit le vrai piège du greffon. Ce que la simulation ne prouve pas — le comportement réel de launchd, d'Homebrew ou de Metal — reste explicitement du ressort de `doctor` sur la machine.

## Conséquences

- **Plus facile :** modifier un script en sachant en deux minutes s'il casse l'installation ; monter une bibliothèque de version en sachant si un réglage cesse d'être lu.
- **Plus difficile :** une doublure à maintenir quand un script appelle un nouvel outil système. Sous Linux, un outil macOS non simulé est introuvable et le banc échoue ; sous macOS, il serait **réellement exécuté**. La liste des commandes simulées est donc explicite (`simulate-install.sh`) et doit suivre les scripts.
- **Constaté :** dès sa première exécution, la simulation a relevé deux écarts que la relecture avait laissés passer — une variable lue par un script mais absente de `.env.example`, et un nombre de scripts annoncé faux dans un ADR. Puis la **première exécution de la CI** a trouvé ce que ni la relecture ni la simulation sous Linux ne pouvaient voir : l'installation échouait sur un vrai Mac (`python3` y est dépourvu de PyYAML, contrairement à celui d'Ubuntu), et l'image LibreChat épinglée n'existait pas. Leçon retenue : les venvs simulés délèguent désormais à un vrai interpréteur au lieu de répondre « 0 » à tout, et la simulation vérifie que le YAML a réellement été lu.

## Actions

1. [x] `tests/run.sh`, `ai-manager.sh test`, six familles.
2. [x] Simulation d'installation : sept scénarios, 60 assertions.
3. [x] CI GitHub Actions, macOS arm64 compris ; CodeQL étendu aux workflows.
4. [ ] Après la première installation réelle : comparer le journal des appels de la simulation à la réalité et corriger toute divergence des doublures.

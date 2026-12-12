# Tests automatiques

```bash
ai-manager.sh test                       # toute la suite (~2 minutes)
ai-manager.sh test unitaires integration # une ou plusieurs familles
tests/run.sh statique coherence          # équivalent, sans passer par le CLI
```

**Aucun prérequis de fonctionnement** : ni `.env`, ni service démarré, ni Mac.
La suite tourne aussi bien sur le poste que dans l'intégration continue
(`.github/workflows/ci.yml`, Linux et macOS arm64). Pourquoi cette suite
existe, et ce qu'elle ne prouve pas : **ADR-008**.

## Les six familles

| Famille | Ce qu'elle exécute | Ce qu'elle attrape |
|---|---|---|
| `statique` | `bash -n`, shellcheck, yamllint, compilation Python | erreurs de syntaxe, pièges Bash |
| `coherence` | `scripts/verify-coherence.py` (35 contrôles), `scripts/test-context-guard.py` (22 tests) | fichiers qui se contredisent entre eux |
| `unitaires` | `tests/unit/` — pytest + respx | régressions du bus et de la façade MCP |
| `integration` | `tests/integration/` — la **vraie** bibliothèque LiteLLM du verrou | un réglage que LiteLLM ne lit pas ; un repli qui ne se déclenche pas ; un coût compté à zéro |
| `installation` | `tests/install/simulate-install.sh` — macOS simulé | une installation qui casse, une commande d'exploitation qui ne converge pas |
| `compose` | `docker compose config` des scénarios A et B | une superposition compose invalide |

La famille `compose` exige Docker : sans lui, elle est **signalée comme non
exécutée**, jamais comptée comme réussie.

## L'environnement de test

Les familles Python tournent dans `venvs/tests`, créé à la première
utilisation **depuis `tests/requirements.lock.txt`**, empreintes exigées. Les
tests s'exécutent donc sur les versions exactes que la stack installera :
LiteLLM, FastAPI, FastMCP… sont alignés sur les verrous des venvs et des
images par `scripts/lock-deps.sh` (fonction `align_test_requirements`).

Hors de l'arborescence : `AI_STACK_TESTS_VENV=/chemin/vers/un/venv`.

## L'installation simulée

`simulate-install.sh` copie le dépôt (fichiers suivis par git uniquement)
dans un bac à sable temporaire, pose un `PATH` dont les outils système sont
remplacés par **une doublure unique** (`install/fakebin/_doublure`, liée sous
chaque nom), puis exécute les vrais scripts.

| Scénario | Vérifie |
|---|---|
| S1 | installation neuve, `00-bootstrap.sh --sans-demarrage` |
| S2 | seconde exécution idempotente, aucun secret régénéré |
| S3 | `doctor config` sur l'arborescence installée |
| S4 | `secrets show` ne révèle aucun caractère d'aucun secret |
| S5 | `keys bootstrap` converge : un budget baissé dans `.env` est appliqué |
| S6 | `update containers` en scénario B tire **et** construit les bons profils |
| S7 | `context show` tient compte de l'attention hybride de Qwen3.5/3.6 |

**Règle des doublures : elles n'imitent que ce qui est utile, et vérifient
quand elles le peuvent.** `plutil -lint` charge réellement le XML,
`newsyslog -n` contrôle la forme des règles, `uv pip sync` refuse une
installation sans `--require-hashes`, `docker compose version` reproduit le
piège du greffon Homebrew non déclaré, `launchctl` garde un état, `sudo`
reloge `/etc` et `/Library` dans le bac à sable. Tout appel est journalisé.

Les venvs créés par la doublure de `uv` répondent eux-mêmes aux sondes de
l'installation (version, `torch`, architecture) et **délèguent tout le reste à
un vrai interpréteur**, `SIM_VENV_PYTHON` — par défaut le venv de test, qui a
comme le vrai venv `litellm` PyYAML à la version du verrou. Jusqu'à la v1.8
ils répondaient « 0 » à tout : une analyse YAML qui n'avait jamais eu lieu
passait pour réussie, et l'absence de PyYAML sur macOS est restée invisible.

```bash
SIM_GARDER=1 tests/install/simulate-install.sh   # conserve le bac à sable pour l'examiner
# Reproduire un Mac sous Linux : un python3 SANS PyYAML en tête du PATH
python3 -m venv /tmp/sans-yaml && PATH=/tmp/sans-yaml/bin:$PATH tests/run.sh installation
```

`install/fake_litellm.py` imite les trois routes de gestion des clés
(`/key/generate`, `/key/update`, `/key/list`) avec le comportement réel de
LiteLLM sur un alias déjà pris.

## Ajouter un test

- Un réglage de `config.yaml` ? → `integration/test_litellm_routing.py` le
  vérifie déjà contre les paramètres réels de `Router`, de `general_settings`
  et de `litellm_settings`.
- Une route du bus ? → `unit/test_ai_bus.py` ; la façade MCP en dérive ses
  outils automatiquement (`unit/test_ai_bus_mcp.py` le vérifie).
- Un script qui appelle un nouvel outil système ? → l'ajouter à la liste des
  commandes simulées (boucle `for c in …` de `simulate-install.sh`) **et** lui
  donner un cas dans `_doublure` qui imite le comportement réel. ⚠ Un outil
  absent de cette liste est *introuvable* sous Linux (le banc échoue) mais
  *réellement exécuté* sous macOS : ne jamais compter sur l'échec pour s'en
  apercevoir.
- Une nouvelle dépendance de test ? → `tests/requirements.in`, puis
  `ai-manager.sh update lock`.

# ADR-007 : Chaîne d'approvisionnement — verrous, empreintes et délai de carence

**Statut :** Accepté
**Date :** 12 décembre 2026
**Décideurs :** Maxime Piquet (propriétaire de la stack)
**Version :** v1.8.0

## Contexte

Jusqu'en v1.7, les cinq environnements Python de l'hôte s'installaient **sans aucune version** : `litellm[proxy]`, `crewai`, `mlx-lm`, `torch`… Le script prenait ce que PyPI servait le jour de l'installation, et `ai-manager.sh update venvs` faisait `pip install --upgrade` sur la même liste ouverte. Les images `ai-bus` et `ai-bus-mcp` épinglaient par version mineure (`fastapi~=0.115`), ce qui, en Python, ouvre en réalité toute la branche `0.x`.

Trois faits rendent cette situation inacceptable :

1. **LiteLLM a été compromis deux fois sur PyPI en 2026.** Les versions 1.82.7 et 1.82.8 (24 mars) puis 1.107.0 (21 octobre) contenaient un voleur d'identifiants, retiré chaque fois en moins de deux heures. LiteLLM est précisément le processus qui lit `.env`, donc **toutes** les clés cloud, la clé maîtresse et les mots de passe des bases.
2. **Rien ne l'aurait signalé.** Un venv piégé fonctionne parfaitement — il exfiltre en plus. Aucun contrôle de la stack ne regardait la provenance des paquets.
3. **`update venvs` ne mettait de toute façon rien à jour** sur le chemin recommandé : `uv venv` ne crée pas `pip`, et la commande sautait chaque venv avec un simple avertissement. Le défaut de sécurité et le défaut fonctionnel se masquaient l'un l'autre.

À cela s'ajoutait une imprécision de version : `python@3.12` était installé, mais les venvs étaient créés avec `python3`, qui désigne la version liée **par défaut** par Homebrew (3.13 ou 3.14 selon la date).

## Décision

Toute dépendance Python de la stack s'installe **depuis un verrou**, avec **empreintes SHA-256 exigées**, et les verrous ne retiennent que des versions publiées depuis **au moins sept jours**.

- `conf/python/<venv>.in` dit *ce que l'on veut* ; `conf/python/<venv>.lock.txt` dit *quelle version exacte*, avec ses empreintes (macOS arm64, Python 3.12).
- `services/*/requirements.in` + `requirements.lock.txt` pour les deux images (toutes plateformes Linux) ; les Dockerfiles installent par `pip install --require-hashes --only-binary=:all:`.
- `tests/requirements.lock.txt` aligne la suite de tests sur les versions de la stack.
- `scripts/lock-deps.sh` (et `ai-manager.sh update lock`) régénère les verrous avec `uv pip compile --generate-hashes --exclude-newer <aujourd'hui − AI_STACK_DEPS_COOLDOWN_DAYS>`.
- `20-setup-python-venvs.sh` crée chaque venv avec `uv venv --python ${AI_STACK_PYTHON_VERSION}`, l'installe par `uv pip sync --require-hashes`, et y inscrit l'empreinte du verrou appliqué ; `doctor` compare et signale un venv périmé.
- ComfyUI est cloné sur une **étiquette** (`COMFYUI_REF`) et son `requirements.txt` doit être identique à la copie verrouillée.
- Le contrôle de cohérence n°34 refuse un verrou sans empreinte et toute installation Python hors verrou dans les scripts.

## Options envisagées

### Option A : statu quo (listes ouvertes, `--upgrade`)

| Dimension | Évaluation |
|---|---|
| Complexité | Faible |
| Coût | Nul |
| Reproductibilité | Nulle : deux installations à un mois d'écart diffèrent |
| Exposition | Maximale : toute version publiée, piégée ou non, est installée |

**Pour :** rien à maintenir. **Contre :** exactement le scénario des deux incidents de 2026.

### Option B : versions exactes sans empreintes (`==`)

| Dimension | Évaluation |
|---|---|
| Complexité | Faible |
| Reproductibilité | Bonne |
| Exposition | Réduite, mais un fichier republié sous le même numéro passe |

**Pour :** simple, lisible. **Contre :** ne protège ni d'un miroir altéré ni d'une republication ; ne protège pas non plus de la version piégée choisie *au moment* de l'épinglage.

### Option C : verrous à empreintes + délai de carence (retenue)

| Dimension | Évaluation |
|---|---|
| Complexité | Moyenne : un script, des fichiers `.in` / `.lock.txt` |
| Coût | Nul (uv, déjà requis) |
| Reproductibilité | Totale |
| Exposition | Faible : contenu vérifié octet par octet, versions « refroidies » |

**Pour :** protège contre les trois modes d'attaque connus ; vérifiable par un contrôle. **Contre :** les correctifs de sécurité légitimes arrivent avec une semaine de retard (réglable, et contournable consciemment).

### Option D : miroir PyPI privé / proxy d'analyse

**Pour :** contrôle maximal. **Contre :** une infrastructure de plus à maintenir pour un poste unique — disproportionné.

## Analyse des compromis

Le délai de carence est le seul paramètre réellement arbitré. Une semaine écarte les deux incidents de 2026 (retirés en moins de deux heures) et la plupart des compromissions publiques, qui sont détectées en heures ou en jours. Le coût est un retard d'une semaine sur les correctifs : acceptable pour un poste personnel, et contournable pour un correctif urgent en abaissant ponctuellement `AI_STACK_DEPS_COOLDOWN_DAYS` — décision consciente, visible dans le diff du verrou.

## Conséquences

- **Plus facile :** reproduire une installation ; savoir exactement ce qui tourne ; relire une mise à jour (un diff de verrou).
- **Plus difficile :** ajouter une dépendance demande de régénérer un verrou — c'est voulu.
- **Constaté dès la mise en œuvre :** LiteLLM 1.113.3, CrewAI 1.15.52, mlx-audio 0.6.10 et ComfyUI 0.48.x étaient publiés depuis moins de sept jours ; les verrous retiennent 1.112.2, 1.15.50, 0.6.9 et 0.47.3.
- **À revoir :** l'épinglage des images Docker par empreinte (`image@sha256:…`), qui exige d'interroger les registres depuis la machine réelle.

## Actions

1. [x] Verrous des cinq venvs, des deux images et de la suite de tests.
2. [x] `lock-deps.sh`, `update lock`, `update venvs` depuis les verrous.
3. [x] Contrôle n°34 ; détection des venvs périmés par `doctor`.
4. [ ] Épingler les images tierces par empreinte (`docker compose config --resolve-image-digests` sur le Mac, puis report dans `.env`).
5. [ ] Après installation sur le Mac : vérifier qu'aucun venv n'a été créé avant la v1.8 avec une version piégée (`pip show litellm` dans `venvs/litellm`) ; si une version 1.82.7, 1.82.8 ou 1.107.0 apparaît, **régénérer tous les secrets**.

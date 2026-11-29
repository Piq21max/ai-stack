# ADR-001 — Sort d'Open WebUI Pipelines dans la stack ai-stack

**Statut :** Accepté — appliqué le 25 août 2026 (v1.3.0)
**Date :** 25 août 2026
**Décideur :** Maxime
**Portée :** `pipelines/budget_guard_filter.py`, service `pipelines` de `compose.yml`, profil de clé `pipeline`

---

## Contexte

La stack embarque un conteneur `pipelines` (Open WebUI Pipelines, port 9099) qui exécute
un filtre Python, `budget_guard_filter.py`, dans le flux de chaque requête de chat.

La question posée était : **faut-il le conserver si l'on bascule sur LibreChat ?**
LibreChat n'a aucun mécanisme de filtre équivalent — vérifié : ni middleware, ni hook,
ni plugin exécutant du code arbitraire avant/après chaque appel. La réponse évidente
serait « on le perd, il faut le remplacer ».

**La vérification a fait apparaître un fait qui déplace la question :**

> « Pipelines are legacy and are no longer recommended. They predate the in-process
> Functions (Pipes, Filters, Actions) and Tools system, which now covers the same use
> cases **without running a separate worker container**. »
> — documentation Open WebUI, page Pipelines

Et, explicitement : *« For message pre/post-processing → use a Filter Function. »*

Autrement dit : **le conteneur Pipelines est déjà obsolète dans le scénario actuel**,
indépendamment de LibreChat. La stack livre un composant que son éditeur déconseille.

## Ce que fait réellement le filtre, fonction par fonction

L'analyse ligne à ligne de `budget_guard_filter.py` donne quatre fonctions, pas une.
Leur pertinence n'est pas la même :

| # | Fonction | Couverture ailleurs | Verdict |
|---|---|---|---|
| 1 | Troncature d'historique (> 20 messages, message système préservé) | aucun équivalent natif ; LiteLLM expose `trim_messages()` **côté SDK uniquement**, sans réglage proxy | à relocaliser |
| 2 | Plafond de caractères (élagage du plus ancien) | idem | à relocaliser |
| 3 | Rétrogradation de modèle (prompt court → `local-fast`) | aucun équivalent nulle part | à revoir — voir ci-dessous |
| 4 | Journalisation en `outlet` (`print()` de la taille de réponse) | **déjà fait par LiteLLM** : coût, modèle et latence sont écrits en base | à supprimer |

### La fonction 3 ne fait pas ce que son nom promet

Le fichier s'appelle `budget_guard_filter`. Il ne garde aucun budget :

```python
if is_short and not looks_complex and original_model.startswith("local-"):
```

La condition `startswith("local-")` fait que **la rétrogradation ne se déclenche jamais
sur un modèle cloud**. Elle n'a donc aucun effet sur la facture. Son bénéfice réel est la
latence et la mémoire unifiée — ce qui est légitime, mais ce n'est pas ce que le nom
annonce, et un garde-fou qu'on croit financier alors qu'il ne l'est pas est pire qu'absent.

Deuxième défaut, de conception celui-là : la décision ne regarde que **la longueur du
dernier message utilisateur**. Dans une conversation, « et pourquoi ? » fait quinze
caractères et appelle le modèle le plus capable, pas le plus rapide. L'heuristique
rétrograde exactement au mauvais moment — sur les questions de relance, qui sont
précisément celles qui dépendent du contexte accumulé.

## Décision proposée

**Supprimer le conteneur `pipelines` et le fichier `budget_guard_filter.py`, dans les
deux scénarios d'interface.** Redistribuer ses fonctions ainsi :

- fonctions **1 et 2** → un hook `async_pre_call_hook` dans LiteLLM ;
- fonction **3** → abandonnée sous sa forme actuelle ;
- fonction **4** → supprimée, sans remplacement.

## Options considérées

### Option A — Conserver Pipelines (statu quo)

| Dimension | Évaluation |
|---|---|
| Complexité | Faible à court terme, croissante ensuite |
| Coût | 1 conteneur, 49 lignes de compose, 230 de Python, 5 variables, 1 port, 1 clé |
| Pérennité | **Mauvaise — déprécié en amont** |
| Portée | Open WebUI seulement |

**Pour :** rien à faire aujourd'hui.
**Contre :** maintient un composant déconseillé par son éditeur ; interdit toute bascule
d'interface sans réécriture ; ne couvre qu'un client sur six.

### Option B — Porter le filtre en Function native Open WebUI

| Dimension | Évaluation |
|---|---|
| Complexité | Faible — même interface `inlet`/`outlet`, mêmes Valves |
| Coût | −1 conteneur, −49 lignes de compose, −5 variables, −1 port |
| Pérennité | Bonne côté Open WebUI |
| Portée | Open WebUI seulement |

**Pour :** c'est le chemin officiellement recommandé ; supprime un conteneur sans rien perdre.
**Contre :** attache définitivement la logique à Open WebUI — donc à refaire intégralement
en cas de bascule. Et laisse cinq clients sur six sans garde-fou de contexte.

### Option C — Relocaliser dans LiteLLM (recommandée)

| Dimension | Évaluation |
|---|---|
| Complexité | Moyenne — un hook Python d'une cinquantaine de lignes |
| Coût | −1 conteneur, −230 lignes, −5 variables, −1 port, −1 profil de clé |
| Pérennité | **Bonne — indépendante de l'interface** |
| Portée | **Tous les clients** |

**Pour :** la logique s'applique à Open WebUI, AnythingLLM, n8n, CrewAI, au bus et à tout
client futur. Elle survit à un changement d'interface. Elle se place là où vivent déjà les
autres garde-fous (budgets, débit, replis) — principe n°2 : une seule porte d'entrée.
**Contre :** du code à écrire ; un hook LiteLLM mal écrit casse *tous* les clients à la fois,
là où un filtre Open WebUI défaillant n'en cassait qu'un. Le rayon d'action est aussi le
rayon de panne.

### Option D — Suppression pure et simple

| Dimension | Évaluation |
|---|---|
| Complexité | Nulle |
| Coût | Le plus faible de toutes les options |
| Pérennité | Sans objet |
| Portée | Sans objet |

**Pour :** LiteLLM couvre déjà le dépassement de fenêtre par `context_window_fallbacks`
(bascule vers un modèle à long contexte) et écarte en amont les backends trop petits via
`enable_pre_call_checks`. Le service ne tombe pas sans le filtre.
**Contre :** `context_window_fallbacks` **bascule de modèle** au lieu d'élaguer. Sur une
conversation longue, cela envoie silencieusement vers `cloud-longctx` — donc vers une
dépense — ce que la troncature évitait. Supprimer sans remplacer transforme une hygiène
de contexte en consommation cloud.

## Arbitrage

L'axe qui tranche n'est pas la fonctionnalité : c'est **la portée**.

Le filtre actuel protège un seul client. Or les clients qui accumulent du contexte sans
surveillance humaine sont justement les autres : un agent CrewAI qui boucle, un workflow
n8n qui empile des documents, le bus qui ingère 500 pages. **Le garde-fou est aujourd'hui
posé sur le seul client où un humain voit ce qui se passe et peut fermer l'onglet.**

Le déplacer dans LiteLLM le met là où le risque est réel. C'est aussi le seul endroit qui
survit à la décision Open WebUI ↔ LibreChat, laquelle reste ouverte — et une décision
d'architecture qui rend une autre décision moins coûteuse a de la valeur en soi.

L'option D est écartée pour une raison précise et vérifiable : sans troncature, le
dépassement de fenêtre déclenche `context_window_fallbacks`, donc une bascule vers
`cloud-longctx`. Le filtre ne garde pas le budget, mais son absence, elle, le dépense.

## Conséquences

**Ce qui devient plus simple**

- Un conteneur de moins au profil `core` : 7 → 6.
- La bascule d'interface perd une ligne de coût : plus rien à porter.
- Le garde-fou de contexte devient vrai pour les six clients.
- La somme des plafonds passe de 28 $ à 27 $ sur cinq profils ; garde-fou inchangé à 35 $, toujours cohérent.

**Ce qui devient plus difficile**

- Un hook LiteLLM défaillant affecte tous les clients : il exige un test avant mise en service.
- Les Valves d'Open WebUI (réglage depuis l'interface) disparaissent ; les seuils redeviennent des variables de `.env`, modifiables sans redémarrage d'interface mais avec redémarrage de LiteLLM.

**Ce qu'il faudra revoir**

- Si la rétrogradation par taille de prompt est jugée utile, elle doit être reconstruite sur un signal fiable — nombre de jetons du contexte complet, ou choix explicite de l'utilisateur — et non sur la longueur du dernier message.
- La documentation §1.1, §1.4, §4.3 et §7.3 mentionne Pipelines comme l'un des trois orchestrateurs : le triptyque devient un duo (n8n + CrewAI), ce qui touche aussi le schéma réseau.

## Actions

1. [x] Hook `async_pre_call_hook` écrit — `conf/litellm/hooks/context_guard.py`, seuils dans `.env`
2. [x] Logique de troncature testée hors LiteLLM : cinq cas, dont deux cas limites (plus de messages système que le plafond, contenu multimodal en liste)
3. [x] Service `pipelines` retiré de `compose.yml` (48 lignes) et 5 variables `PIPELINES_*` supprimées
4. [x] `pipelines/budget_guard_filter.py` et le répertoire supprimés (230 lignes)
5. [x] Profil de clé `pipeline` retiré — 5 profils, somme 27 $, garde-fou inchangé à 35 $
6. [x] Port 9099 libéré, entrée du catalogue de services retirée
7. [x] Documentation, page web et PDF mis à jour : trois orchestrateurs → deux
8. [x] Rétrogradation par taille de prompt **abandonnée** — heuristique jugée fausse (voir §4.7)

## Ce que l'application a fait apparaître en plus

L'analyse a mis au jour trois failles sans rapport avec Pipelines, et plus larges que lui.
Elles ont été corrigées dans le même mouvement :

| Faille | Correction | Fichier |
|---|---|---|
| **Aucun `max_tokens` nulle part** — la sortie était illimitée, alors qu'un jeton produit coûte 3 à 5 fois un jeton lu | `MAX_TOKENS_CLOUD_*` sur les quatre alias cloud | `config.yaml` |
| **`rpm_limit` compte des requêtes, pas des jetons** — 30 req/min à 100 000 jetons reste ruineux | `TPM_LIMIT_*` sur les cinq clés | `.env` + `ais_create_key` |
| **`RPM_LIMIT_CHAT="0"`** — la plus grosse enveloppe (13 $) sans aucune limite de débit | porté à 600 req/min | `.env` |
| **La dépense ne se découvrait qu'en tapant la commande** | tâche launchd quotidienne, muette tant que rien ne dépasse | `com.aistack.budget.plist` |

Et un palier **fictif** a été retiré de `context_window_fallbacks` : la ligne
`local-fast → local-chat → cloud-longctx` laissait croire à un repli local
intermédiaire gratuit. Les cinq modèles locaux partageant la même fenêtre, ce
qui déborde chez l'un déborde chez l'autre. Le palier n'existait pas.

Un outil a par ailleurs été ajouté pour rendre l'arbitrage praticable :
`ai-manager.sh context` affiche, simule et applique la fenêtre de contexte
locale — en modifiant d'un coup `.env`, les cinq déclarations de `config.yaml`
et le seuil du garde-fou, qui doivent rester cohérents entre eux.

---

**Note de méthode.** Cet ADR contredit une décision antérieure de cette même stack, qui
présentait Pipelines comme l'un des trois orchestrateurs complémentaires. Le motif du
revirement est factuel et vérifiable : la dépréciation en amont, qui n'avait pas été
contrôlée au moment de la conception.

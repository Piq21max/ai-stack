# ADR-006 — Scénario B : LibreChat consomme le bus, pas son propre RAG

- **Statut** : accepté
- **Date** : 2026-09-03
- **Portée** : `compose/compose.librechat.yml`, `conf/librechat/librechat.yaml`, `services/ai-bus-mcp/`
- **Dépend de** : ARCHITECTURE.md §3.1–3.2 (le bus comme réponse au cloisonnement), principe n°6
  *(corrigé : renvoyait à l'ADR-001, qui traite du sort des Pipelines.)*

## Contexte

Le scénario B remplace Open WebUI par LibreChat. La substitution est simple sur
le papier — deux interfaces de chat devant la même passerelle — et elle l'est
effectivement pour les modèles : `librechat.yaml` déclare un *custom endpoint*
pointant sur LiteLLM, avec la même clé virtuelle `chat`, donc la même
enveloppe, le même plafond et la même journalisation. Basculer ne change rien à
la comptabilité.

Deux points ne se substituent pas aussi proprement, et ce sont eux qui font
l'objet de cette décision.

### Point 1 — LibreChat apporte son propre pipeline documentaire

Le `docker-compose.yml` officiel du projet déploie six services, dont deux qui
n'existent que pour le RAG :

| Service | Image | Rôle |
|---|---|---|
| `vectordb` | `pgvector/pgvector` | base vectorielle dédiée |
| `rag_api` | `librechat-rag-api-*` | découpage, vectorisation, recherche |

Adopter ce pipeline donnerait à la stack **deux bases vectorielles** — Qdrant et
pgvector — et **deux corpus documentaires sans recouvrement**. Un document
déposé dans LibreChat serait vectorisé par `rag_api` dans pgvector, et resterait
invisible d'AnythingLLM, des agents CrewAI et de n8n. Symétriquement, les 500
pages ingérées par le bus resteraient invisibles de LibreChat.

C'est **exactement le cloisonnement décrit au §3.1** — « on a quatre outils, pas
une stack » — et que le bus existe pour supprimer. La capacité redeviendrait
prisonnière de l'outil qui l'héberge.

### Point 2 — Les deux interfaces ne consomment pas les outils de la même façon

| | Protocole d'outils |
|---|---|
| Open WebUI | serveurs **OpenAPI** (`TOOL_SERVER_CONNECTIONS`) |
| LibreChat | serveurs **MCP** (`mcpServers` dans `librechat.yaml`) |

C'est la seule incompatibilité réelle entre les deux scénarios. Le bus publie
de l'OpenAPI : LibreChat ne sait pas le consommer directement.

## Options examinées

| Option | Ce qu'elle coûte | Retenue |
|---|---|---|
| **A. Déployer `rag_api` + `vectordb`** | ~600 Mo, deux corpus disjoints, deux pipelines d'embedding, deux modèles de vectorisation à garder alignés. Et le RAG de LibreChat serait le seul à ne pas bénéficier du reranking cross-encodeur sur Metal (§3.13). | non |
| **B. Écrire un serveur MCP qui réimplémente les capacités** | Une seconde implémentation des neuf routes, à maintenir en parallèle de la première. La première dérive qu'on oublierait de reporter produirait deux comportements selon l'interface — le pire des deux mondes. | non |
| **C. Façade MCP dérivée du schéma OpenAPI du bus** | Un conteneur de plus (~60 Mo) et une dépendance (`fastmcp`). Aucune logique métier dupliquée. | **oui** |

## Décision

**Le pipeline RAG natif de LibreChat n'est pas déployé. `RAG_API_URL` reste
vide, et LibreChat accède au corpus par le bus, via une façade MCP.**

```
   ┌──────────┐   OpenAPI     ┌──────────────┐    MCP     ┌───────────┐
   │  ai-bus  │ ────────────▶ │  ai-bus-mcp  │ ─────────▶ │ LibreChat │
   │ 9 routes │ /openapi.json │  0 route     │            │           │
   └────┬─────┘   (lu au      │  métier      │            └───────────┘
        │          démarrage) └──────────────┘
        │
        └──── Open WebUI (scénario A) consomme le MÊME bus, en OpenAPI direct
```

`services/ai-bus-mcp/server.py` ne contient **aucune logique métier** : il
appelle `FastMCP.from_openapi()` sur le schéma que le bus publie déjà. Ajouter
une route au bus la rend disponible dans les **deux** scénarios sans toucher à
la façade.

La façade porte elle-même la clé du bus. LibreChat n'en a donc jamais
connaissance : compromettre l'interface ne donne pas accès au bus, d'autant que
la façade n'est pas publiée sur l'hôte.

## Ce que cette décision coûte, sans le minimiser

**On perd le « chat with files » natif de LibreChat.** Déposer un PDF dans une
conversation pour l'interroger immédiatement passe par `rag_api` : sans lui,
cette fonction est indisponible. Le chemin de remplacement existe — l'outil
`rag_ingest` du bus dépose le document dans le corpus partagé, et `rag_search`
l'interroge — mais il est **asynchrone** : le document n'est pas interrogeable
dans la seconde, il l'est après vectorisation.

C'est un vrai recul d'ergonomie sur un cas d'usage fréquent, et il faut le
peser : on échange l'immédiateté contre l'unicité du corpus. Le document ingéré
par le bus est ensuite visible d'AnythingLLM, des agents et de n8n — ce que le
pipeline natif ne permettrait jamais.

**On dépend de la qualité des descriptions du bus.** Les outils MCP générés
portent les `summary` et `description` du schéma OpenAPI. Un modèle choisit ses
outils sur cette seule foi : une route au résumé vague produit un outil mal
choisi. Ces textes cessent d'être de la documentation pour devenir du
**comportement** — et LibreChat y est plus sensible qu'Open WebUI, qui les
présente aussi à un humain capable de corriger le tir.

## Le coût mémoire, chiffré

| | Scénario A | Scénario B |
|---|---|---|
| Interface | Open WebUI ~250 Mo | LibreChat ~450 Mo |
| Base de l'interface | — (SQLite embarqué) | **MongoDB ~350 Mo** |
| Façade d'outils | — (OpenAPI direct) | ai-bus-mcp ~60 Mo |
| Recherche de conversations | — | Meilisearch ~120 Mo *(optionnel, désactivé)* |
| **Total** | **~250 Mo** | **~860 Mo** *(980 avec Meilisearch)* |

**Surcoût net : ~610 Mo.** Sur 64 Go c'est peu, mais c'est pris sur les 7 Go de
marge anti-swap du profil `chat` (§2.5) — la marge qui empêche le débit
d'inférence de s'effondrer. Le chiffre est à connaître, pas à balayer.

Deux réglages le bornent :

- `MONGO_CACHE_GB="0.25"`. **Sans cette borne, MongoDB s'octroie la moitié de la
  RAM visible moins 1 Go**, soit ~3 Go dans une VM Colima de 8 Go — pour une
  base qui contiendra quelques dizaines de mégaoctets de conversations. C'est le
  réglage qui décide si le scénario B coûte 350 Mo ou 3 Go ;
- Meilisearch dans un profil distinct (`ui-b-search`), désactivé par défaut.

## Trois décisions de mise en œuvre qui méritent d'être écrites

**MongoDB tourne avec authentification.** Le compose officiel lance
`mongod --noauth`, ce qui est défendable dans un réseau Docker isolé. Mais nous
plaçons Mongo aux côtés de bases qui sont, elles, authentifiées : une exception
au milieu de deux règles est une exception que personne ne remarquera dans six
mois.

**MongoDB a son propre réseau, pas `backend`.** La solution évidente — poser
Mongo avec Qdrant et PostgreSQL — ferait de LibreChat le **troisième** service à
cheval sur les deux réseaux, alors que §5.5 pose que tout troisième pont doit
être refusé par défaut. Et le pont serait injustifié : LibreChat n'a besoin ni
de Qdrant (le bus s'en charge) ni de PostgreSQL (c'est la base de LiteLLM). D'où
`librechat-data`, lui aussi `internal: true`, à deux membres.

**Le CLI compose les profils ; le fichier ne le fait pas.** La façon naturelle
d'exclure Open WebUI serait de surcharger son profil depuis la superposition.
Vérification faite avec `docker compose config` : **les listes `profiles` de
deux fichiers sont fusionnées, pas remplacées.** Le service se retrouverait avec
`["ui-a", "jamais"]` et `--profile ui-a` le démarrerait quand même — les deux
interfaces tourneraient en parallèle, chacune avec son historique, sans que rien
ne le signale. Chaque interface a donc son profil, et `ais_ui_profile()` en
renvoie exactement un.

*(De la même façon, une ancre YAML ne traverse pas les fichiers : la
superposition doit redéfinir `x-logging`, `x-restart`, `x-hostgw` et
`x-security`. Cette duplication est subie, et le contrôle n°23 échoue si les
deux blocs divergent.)*

## État de vérification — ce qui a été éprouvé, et où

Cette section existe parce que le reste de ce dépôt applique une règle
(ADR-005) que cet ADR doit s'appliquer à lui-même : **ne pas affirmer plus que
ce qui a été vérifié.**

Le scénario B a été conçu dans un environnement **sans accès à PyPI ni aux
registres d'images, et sans démon Docker**. Trois classes de vérification y
étaient donc impossibles, et elles se distinguent de celles qui ont bien eu
lieu.

### Vérifié, et comment

| Point | Moyen |
|---|---|
| Les deux fichiers Compose fusionnent correctement | `docker compose config` sur la configuration réelle — A ne contient pas LibreChat, B ne contient pas Open WebUI |
| Les trois réseaux et l'isolation | même sortie : `backend` garde exactement deux ponts, `librechat-data` est `internal: true` |
| Les listes `profiles` sont fusionnées, pas remplacées | test dédié — c'est ce qui a fait abandonner la surcharge de profil |
| Une ancre YAML ne traverse pas les fichiers | test dédié — `unknown anchor 'common' referenced` |
| Longueurs imposées `CREDS_KEY` / `CREDS_IV` | **`secrets init` réellement exécuté** dans une racine temporaire sans `.env`, puis les longueurs mesurées (contrôle 30) |
| Les 33 contrôles de cohérence, dont les neuf propres à B (23 à 31) | chacun vu échouer sur un test négatif |
| Tags des images LibreChat, MongoDB, Meilisearch | relevés sur le registre et le compose officiel du projet |
| Le refus d'une valeur inconnue d'`AI_STACK_UI` | **fonction réellement exécutée** : code 78 vérifié jusqu'à l'appelant (contrôle 27) |
| Le tableau de bord `status` | **commande réellement exécutée sous les deux scénarios** (contrôle 29) |
| La décision de sauvegarde de chaque montage | confrontée aux listes `BACKUP_*` (contrôle 31) |

**La relecture ligne à ligne des ~800 lignes de B est faite**, en cinq unités :
la superposition Compose · `librechat.yaml` et son bloc `.env` · la façade MCP ·
les greffes dans `ai-manager.sh` · `backup.sh` et la suite de vérification.
Ses deux dernières unités ont produit **dix-sept défauts confirmés**, dont
quinze de la famille décrite par l'ADR-005 — plusieurs dans du code partagé par
les deux scénarios. Le détail est en ARCHITECTURE.md §8.7 ; les trois plus
coûteux :

1. `AI_STACK_UI` comparée à la chaîne `"librechat"` en **trois** endroits :
   une faute de casse retirait `mongodump` de la sauvegarde, **en silence** ;
2. `secrets init` mourait sur une machine neuve **avant** de substituer
   `__SEARXNG_SECRET__`, laissant ce littéral pour secret ;
3. `status` ignorait entièrement le scénario B et envoyait vers un port mort.

### Écrit sans avoir pu être exécuté

| Point | Pourquoi | Couvert par |
|---|---|---|
| Résolution des versions Python épinglées | PyPI bloqué (403) | `verify-scenario-b.sh` §2 |
| Construction de l'image `ai-bus-mcp` | pas de démon Docker | §2 |
| Démarrage de la façade et dérivation des outils | idem | §3 |
| Healthchecks LibreChat et MongoDB | images non tirables | §4 |
| `mongodump` via `docker exec` | idem | §5 |

### Ce que la relecture a trouvé malgré tout

L'épinglage initial était **`fastmcp~=2.11`**, recopié d'une documentation en
ligne qui décrivait la ligne 2.x. Le paquet est en **4.x**. L'erreur aurait été
bruyante — l'image n'aurait pas fonctionné — mais elle illustre un piège
général : *une documentation trouvée en ligne décrit la version où son auteur
l'a écrite, pas celle qu'on installera.*

Deux corrections en découlent :

- `fastmcp~=4.0` ;
- **`httpx2` et non `httpx`** — FastMCP 4.0 attend un `httpx2.AsyncClient`.
  `httpx2` est la continuation maintenue d'httpx, reprise par Pydantic. Un
  `httpx.AsyncClient` reste accepté avec un avertissement de dépréciation,
  c'est-à-dire une dette dont on ne choisit pas l'échéance.

Un troisième point a été corrigé au passage : le champ `version` de
`librechat.yaml` valait `1.2.8`, inventé ; la documentation de la version
livrée montre `1.3.5`. Un fichier invalide fait sortir LibreChat en code 1 —
échec bruyant, donc bon échec.

Quatre autres contrôles sont nés de la relecture qui a suivi — **27** (un seul
interpréteur d'`AI_STACK_UI`, capable de refuser), **28** (l'en-tête et la
documentation décrivent-ils ce que le script exécute ?), **29** (le tableau de
bord, exécuté sous les deux scénarios) et **30** (`secrets init` sur une racine
neuve). Tous **exécutent** la commande au lieu de relire le fichier qui la
décrit : c'est la cinquième règle de l'ADR-005, née d'un test négatif qui avait
berné la version textuelle du contrôle 27.

Le contrôle **n°25** est né de cette séance : il compare les `import` de chaque
service à son `requirements.txt`. Il aurait attrapé mécaniquement le couple
`import httpx` / `httpx2` épinglé — une divergence que ni `py_compile` ni
l'analyse de noms (contrôle 20) ne voient, puisque le nom *est* importé, mais
que le paquet qui le fournit n'est pas installé.

> **Conséquence pratique.** Avant de compter sur le scénario B, une commande :
> ```bash
> ai-manager.sh doctor librechat --deep
> ```
> Elle couvre les cinq points de la seconde table. Tant qu'elle n'a pas été
> passée, B est un scénario *écrit et cohérent*, pas un scénario *éprouvé*.

## Conséquences

**Positives** — un seul corpus documentaire, quel que soit le scénario. Une
capacité ajoutée au bus est disponible dans les deux sans une ligne de code.
Basculer d'un scénario à l'autre est une variable dans `.env`, pas une
migration : `AI_STACK_UI="librechat"`, puis `ai-manager.sh restart containers`.

**Négatives** — le dépôt de fichier immédiat est perdu (voir plus haut). Un
troisième moteur de stockage entre dans la stack, avec sa sauvegarde propre
(`mongodump`, ajouté à `backup.sh`), sa surveillance et ses montées de version.

**Ce qui ferait revenir sur cette décision** — si LibreChat rendait `rag_api`
capable de pointer sur un Qdrant existant plutôt que sur son pgvector dédié, la
question se reposerait entièrement : on récupérerait le dépôt immédiat sans
scinder le corpus, et l'option A deviendrait préférable. C'est le seul
changement amont qui invaliderait ce raisonnement.

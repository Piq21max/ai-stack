# Stack IA locale — Mac Mini M4 Pro 64 Go

**Architecture de référence — hybride bare-metal / conteneurs, Zero-Trust, open source et sans abonnement** (inventaire exact des licences : ADR-009)

| | |
|---|---|
| **Cible matérielle** | Mac Mini M4 Pro, 64 Go de mémoire unifiée (48 Go minimum), GPU 16–20 cœurs, bande passante mémoire **273 Go/s** |
| **Système** | macOS 15 ou supérieur (les commandes `sysctl` diffèrent selon la version — voir §6.3) |
| **Racine unique** | `~/ai-stack/` — configuration, volumes, bases vectorielles, environnements Python, journaux et outil CLI |
| **Licences de la pile** | Open source (OSI) pour tout le cœur — Apache 2.0, MIT, BSD, AGPL (SearXNG), GPL (ComfyUI). **Trois exceptions documentées** : n8n (*Sustainable Use License*, « fair-code »), MongoDB (SSPL, scénario B seulement), Open WebUI (BSD-3 + clause de marque). **Aucun abonnement exigé** pour cet usage. Inventaire et arbitrage : **ADR-009**. |
| **Portée fonctionnelle** | Multi-modèle et multi-usage : LLM, RAG, IA agentique — sur du **texte, des images, de l'audio et des fichiers**, et sur leurs croisements. |
| **Version du document** | **1.8.0** — relecture et mise à jour intégrales : dépendances verrouillées par empreintes, 9 défauts silencieux corrigés, n8n 3, Valkey, modèles Qwen3.5/3.6, suite de tests automatiques (installation simulée comprise), 35 contrôles de cohérence. Journal : `CHANGELOG.md`. |

---

## Sommaire

1. [Vue d'ensemble, inventaire, arborescence et diagrammes](#section-1)
2. [Moteurs de conteneurs et matrice de déploiement](#section-2)
3. [Capacités transverses — documents, images, audio, fichiers](#section-3)
4. [Configuration LiteLLM et garde-fou financier](#section-4)
5. [Sécurité, isolation et topologie réseau](#section-5)
6. [Guide de mise en œuvre pas à pas](#section-6)
7. [Outil d'administration centralisé (CLI Bash)](#section-7)
8. [Scénario B — LibreChat à la place d'Open WebUI](#section-8)

**Décisions d'architecture (ADR), documents séparés :**

| ADR | Sujet | Pourquoi le lire |
|---|---|---|
| **001** | Sort des pipelines Open WebUI | Pourquoi le composant a été retiré plutôt que porté (§4.7) |
| **002** | Ouverture multi-fournisseurs cloud | Le raisonnement derrière les huit voies et neuf fournisseurs (§4.2) |
| **003** | Colima ne remappe pas les UID | Le prix technique du choix de Colima, et comment il se détecte (§6.6) |
| **004** | n8n 1.x — l'authentification basique n'existe plus | Une protection déclarée qui n'existait pas (§6.6) |
| **005** | Tout contrôle doit pouvoir échouer | La règle née des deux relectures : 21 défauts d'une même famille pour A, 15 sur 17 pour B — et la 5ᵉ règle qui en découle (§7.6, §8.7) |
| **006** | Scénario B — LibreChat consomme le bus | Pourquoi son pipeline RAG natif est refusé, et ce que cela coûte (§8) |
| **007** | Chaîne d'approvisionnement — verrous, empreintes, délai de carence | LiteLLM compromis deux fois sur PyPI en 2026 ; comment la stack s'en protège désormais (§5.9) |
| **008** | Tests automatiques et installation simulée | Prouver l'installation sans Mac neuf ; ce que la simulation prouve et ce qu'elle ne prouve pas (§7.7) |
| **009** | Licences — inventaire exact, Redis remplacé par Valkey | La promesse « 100 % permissif » était fausse ; ce qui a été corrigé, ce qui est assumé |
| **010** | Montées de version majeures de la v1.8 | n8n 1 → 3, Qwen3 → Qwen3.5/3.6, Meilisearch : pourquoi maintenant, et le chemin de migration (§6.6, §2.6) |

---

## Les six principes qui gouvernent toute l'architecture

Chaque décision technique de ce document découle de l'un de ces six principes. Quand deux options se valent techniquement, c'est le principe qui tranche.

**1. Le silicium avant la commodité.**
Ce qui touche au GPU tourne en natif. Sur Apple Silicon, un conteneur s'exécute dans une machine virtuelle Linux qui **ne voit ni Metal, ni le Neural Engine, ni la mémoire unifiée**. Conteneuriser un moteur d'inférence, c'est le condamner au CPU — un facteur 10 à 30 de perte. Les moteurs restent donc bare-metal ; les conteneurs sont réservés aux services applicatifs.

**2. Une seule porte d'entrée, deux voies derrière.**
Aucun client n'appelle un moteur directement : tout passe par LiteLLM. Derrière cette porte, le local et le cloud sont deux voies **de même rang**, choisies pour ce que chacune sait faire. Le cloud n'est pas un secours ; c'est la seconde moitié de la capacité de la stack. La porte unique est ce qui permet d'ouvrir cette seconde voie sans crainte : chaque client y entre avec sa propre enveloppe.

**3. La mémoire est un budget, pas une ressource infinie.**
64 Go partagés entre le système, les conteneurs et Metal. Chaque gigaoctet immobilisé par un service au repos est un gigaoctet retiré à l'inférence. D'où la stratégie « serverless local » : ce qui n'est pas utilisé ne tourne pas.

**4. Rien n'écoute sur le réseau.**
Zéro port ouvert, zéro redirection sur la box. L'accès distant passe exclusivement par un mesh VPN chiffré. Un service qui écoute sur `0.0.0.0` est un défaut de configuration, pas un choix.

**5. Une seule racine, une seule source de vérité.**
Tout vit sous `~/ai-stack/`. Un port, un chemin, un secret ne sont définis qu'à un seul endroit : `.env`. Sauvegarder, migrer ou supprimer la stack se fait avec un seul chemin.

**6. Une capacité appartient à la stack, pas à l'outil qui l'a installée.**
Une stack multi-usage se juge à ce qu'elle sait **croiser**. Transcrire un enregistrement, chercher dans un corpus, générer une image, lire un fichier : chacune de ces capacités doit être appelable par **n'importe quel** client — l'humain dans Open WebUI, un agent CrewAI, un workflow n8n — et non rester prisonnière du composant qui l'héberge. C'est le rôle du **bus de capacités** (§3) : ce que LiteLLM fait pour les jetons, le bus le fait pour tout le reste.

---

<a name="section-1"></a>
# Section 1 — Vue d'ensemble, inventaire, arborescence et diagrammes

## 1.1 Inventaire complet des composants

Base imposée complétée. La colonne **Mode** est la conséquence directe du principe n°1 ; la colonne **Écoute** celle du principe n°4. La colonne **Modalité** dit ce que chaque composant sait traiter — c'est la lecture « multi-usage » du même tableau.

| Composant | Port | Mode | Écoute | Modalité | Rôle |
|---|---|---|---|---|---|
| **Ollama** | `11434` | Bare-metal | `127.0.0.1` strict | texte, image ⇢ texte | Moteur d'inférence local (LLM, VLM, embeddings). Accès direct Metal. |
| **LiteLLM** | `4000` | Bare-metal (venv) | `127.0.0.1` strict | **tous les jetons** | Passerelle unique. Arbitre les deux voies (locale et cloud), porte l'enveloppe budgétaire de chaque client. Depuis la v1.4 : **19 alias fonctionnels** devant 11 moteurs locaux et **9 fournisseurs cloud**. |
| **ai-bus** | `9100` | Conteneur | `127.0.0.1` | ⭐ **transverse** | **Bus de capacités.** Expose en une API OpenAPI stable ce qui n'est pas un jeton : RAG, image, audio, fichiers, web. Le pendant de LiteLLM pour les capacités (§3.2). |
| **Open WebUI** | `8080` | Conteneur | `127.0.0.1` (+ IP Tailscale) | texte, image, audio | Chat quotidien. Consomme le bus comme serveur d'outils OpenAPI. |
| **AnythingLLM** | `3001` | Conteneur | `127.0.0.1` (+ IP Tailscale) | documents | Workspaces, gestion documentaire, chat RAG avancé. |
| **Collector** | `8888` | Conteneur | **interne au conteneur** | fichiers ⇢ texte | Extraction de documents pour AnythingLLM. Non publié sur l'hôte. |
| **MLX LM** | `8081` | Bare-metal (venv) | `127.0.0.1` strict | texte | Moteur Apple Silicon natif. Seconde implémentation locale, comparatif de perf. |
| **Reranker** | `8082` | Bare-metal | `127.0.0.1` strict | texte (scoring) | `llama-server --reranking` : cross-encodeur GGUF accéléré Metal. |
| **mlx-audio** | `8083` | Bare-metal (venv) | `127.0.0.1` strict | ⭐ **audio ⇄ texte** | Transcription (STT) **et** synthèse vocale (TTS) sur Metal, dans un seul processus. API compatible OpenAI. À la demande. |
| **ComfyUI** | `8188` | Bare-metal (venv) | `127.0.0.1` strict | ⭐ **texte ⇢ image** | Génération d'images, PyTorch MPS. À la demande, piloté par le bus. |
| **Qdrant** | `6333` / `6334` | Conteneur | **réseau interne seul** | — | Base vectorielle. Aucune route Internet (`internal: true`). |
| **PostgreSQL** | `5432` | Conteneur | `127.0.0.1` | — | État de LiteLLM : budgets, clés virtuelles, historique de dépense. |
| **Valkey** | `6379` | Conteneur | `127.0.0.1` | — | Cache de réponses LiteLLM (protocole Redis, licence BSD-3 — remplace Redis depuis la v1.8, ADR-009). Première défense budgétaire. |
| **n8n** | `5678` | Conteneur (à la demande) | `127.0.0.1` | — | Orchestrateur de workflows. Démarrage manuel via CLI. |
| **SearXNG** | `8181` | Conteneur (à la demande) | `127.0.0.1` | — | Métamoteur de recherche privé. `8080` étant pris, décalé sur `8181`. |
| **Colima** | — | VM | — | — | Runtime de conteneurs. Remplace Docker Desktop. |
| **Tailscale** | `41641/udp` | Démon macOS | — | — | Mesh VPN WireGuard. Aucun port entrant à ouvrir. |
| **launchd** | — | Système | — | — | Supervision : démarrage auto, WatchPaths, rotation, plafond Metal. |

> **Trois collisions de ports à connaître.** `mlx_lm.server` écoute sur **8080 par défaut** — exactement le port d'Open WebUI ; la stack le force sur `8081`. `mlx_audio.server` écoute sur **8000 par défaut**, port trop banal pour être laissé tel quel sur une machine de développement ; il est aligné sur le bloc natif `808x`, en `8083`. SearXNG écoute nativement sur `8080` dans son conteneur : il est publié sur `8181` côté hôte. Ces trois décalages sont la raison pour laquelle `MLX_PORT`, `AUDIO_PORT` et `SEARXNG_PORT` existent comme variables.

> **Le bloc `808x` se lit comme une famille.** `8081` MLX LM, `8082` reranking, `8083` audio : trois moteurs natifs, à la demande, tous en `127.0.0.1` strict. Ajouter un quatrième moteur natif, c'est prendre `8084` — la convention est explicite pour que le prochain ajout ne demande aucune décision.

## 1.2 Inventaire par stack technique

| Stack | Composants | Rôle exact dans l'architecture |
|---|---|---|
| **Inférence** | Ollama, MLX LM, llama.cpp (`llama-server`), **mlx-audio**, ComfyUI | Exécution des modèles sur Metal/ANE — texte, vision, embeddings, scoring, **audio dans les deux sens**, **diffusion d'images**. Seule couche qui touche le GPU. Toujours bare-metal. |
| **Routage des jetons** | LiteLLM Proxy | Point d'entrée unique pour tout ce qui se compte en jetons — y compris STT et TTS, déclarés comme des modèles à part entière. Traduction de protocole, routage par alias, arbitrage entre les deux voies, enveloppe budgétaire par client, dégradation automatique, clés virtuelles. |
| **Routage des capacités** | **ai-bus** (FastAPI/OpenAPI), `mcpo` | ⭐ Le pendant de LiteLLM pour ce qui n'est pas un jeton : recherche documentaire, ingestion, génération d'image, transcription, synthèse, lecture de fichiers, recherche web. Une capacité écrite une fois, disponible partout (§3.2). |
| **Interfaces** | Open WebUI, AnythingLLM | Surfaces humaines. Open WebUI pour le dialogue courant — texte, image et voix — AnythingLLM pour le travail documentaire cloisonné par workspace. |
| **Bases de données** | Qdrant, PostgreSQL, Valkey | Qdrant : index vectoriel du RAG. PostgreSQL : état financier de la passerelle. Valkey : cache de réponses. Toutes trois conteneurisées, sur réseau interne. |
| **Orchestration** | n8n, CrewAI/LangChain + launchd | Deux modèles d'exécution complémentaires : workflow persistant et déclenchement par événement système. **Les deux consomment le même bus**, donc les mêmes capacités. |
| **Garde-fous d'exécution** | hook LiteLLM `context_guard` | Troncature d'historique et plafond de volume, appliqués **dans la passerelle**, donc à tous les clients à la fois. A remplacé Open WebUI Pipelines (§4.7). |
| **Runtime & supervision** | Colima, launchd, `ai-manager.sh` | Colima héberge les conteneurs. launchd supervise les processus natifs. Le CLI unifie les trois mondes. |
| **Réseau & sécurité** | Tailscale, Seatbelt (`sandbox-exec`), réseaux Docker internes | Accès distant Zero-Trust, confinement des agents au niveau du noyau, isolation des bases. |
| **Observabilité** | newsyslog, log-opts Docker, `ai-manager.sh logs` | Rotation à trois niveaux, consultation unifiée, quota disque. |

## 1.3 Arborescence complète

```
~/ai-stack/                              ← RACINE UNIQUE. Rien de la stack ne vit ailleurs.
│
├── .env                                 ★ SOURCE UNIQUE DE VÉRITÉ (mode 600)
│                                          ports, chemins, images, secrets, budgets
├── .env.example                            modèle versionnable, sans aucun secret
├── .gitignore                              exclut .env, data/, logs/, venvs/
├── ai-manager.sh                        ★ TOUR DE CONTRÔLE — le seul point d'entrée
│
├── bin/
│   └── lib/
│       └── common.sh                       bibliothèque Bash : logs, PID, sondes réseau
│
├── conf/                                ← CONFIGURATIONS — versionnable, sauvegardé
│   ├── python/                          ★ dépendances des 5 venvs (v1.8, ADR-007)
│   │   ├── <venv>.in                       ce que l'on veut — seul fichier édité
│   │   ├── <venv>.lock.txt                 versions exactes + empreintes SHA-256
│   │   └── comfyui-upstream-<tag>.txt      requirements.txt de l'étiquette ComfyUI
│   ├── litellm/
│   │   ├── config.yaml                  ★ routage, replis, budgets, clés virtuelles
│   │   └── hooks/
│   │       └── context_guard.py         ★ LE frein sur l'escalier vers le payant
│   ├── anythingllm/                        réglages de workspace exportés
│   ├── openwebui/                          prompts système et fonctions
│   ├── qdrant/                             paramètres de collection
│   ├── n8n/                                workflows exportés (JSON)
│   ├── searxng/
│   │   └── settings.yml                    ⚠ doit inclure le format `json`
│   ├── launchd/                         ← MODÈLES de services (marqueur __AI_STACK_ROOT__)
│   │   ├── com.aistack.ollama.plist        LaunchAgent, KeepAlive conditionnel
│   │   ├── com.aistack.litellm.plist       LaunchAgent, dépendances gérées par le script
│   │   ├── com.aistack.colima.plist        LaunchAgent optionnel (choix à l'installation)
│   │   ├── com.aistack.agent-watch.plist ★ WatchPaths → déclencheur d'agents
│   │   ├── com.aistack.logrotate.plist     purge quotidienne 03h15
│   │   ├── com.aistack.budget.plist        contrôle de dépense 09h30, muet si RAS
│   │   └── com.aistack.vram.plist          ⚠ LaunchDaemon (root) — plafond Metal au boot
│   ├── newsyslog/
│   │   └── ai-stack.conf                   rotation des journaux natifs
│   └── pf/
│       └── agent-sandbox.sb                profil Seatbelt de confinement des agents
│
├── compose/
│   └── compose.yml                      ★ services conteneurisés, profils core/ondemand
│
├── services/                            ← CODE APPLICATIF CONSTRUIT LOCALEMENT
│   └── ai-bus/                          ★ BUS DE CAPACITÉS — le décloisonneur (§3.2)
│       ├── app.py                          9 routes : RAG, image, audio, fichiers, web
│       ├── Dockerfile                       image construite à la volée par compose
│       ├── requirements.in                  fastapi, httpx, pydantic — rien d'autre
│       └── requirements.lock.txt            versions exactes + empreintes SHA-256 (ADR-007)
│
├── data/                                ← VOLUMES PERSISTANTS (bind mounts, pas de volumes nommés)
│   ├── ollama/models/                      ⛔ EXCLU des sauvegardes — retéléchargeable, ~100–400 Go
│   ├── mlx/hf/                             ⛔ EXCLU — cache Hugging Face
│   ├── rerank/                             modèle GGUF du cross-encodeur (~700 Mo)
│   ├── audio/hf/                           ⛔ EXCLU — poids Whisper + Kokoro (~2 Go)
│   ├── qdrant/                          ✔ SAUVEGARDÉ — index vectoriel
│   ├── openwebui/                       ✔ SAUVEGARDÉ — conversations, prompts
│   ├── anythingllm/
│   │   ├── storage/                     ✔ SAUVEGARDÉ — workspaces, documents vectorisés
│   │   └── hotdir/                         dépôt à chaud : tout fichier ici est ingéré
│   ├── n8n/                             ✔ SAUVEGARDÉ — workflows et credentials chiffrés
│   ├── postgres/                        ✔ SAUVEGARDÉ — budgets, clés, dépense
│   ├── valkey/                             cache, jetable par nature
│   └── comfyui/
│       ├── src/                            dépôt git ComfyUI (reclonable)
│       ├── models/                      ⛔ EXCLU — checkpoints de diffusion
│       ├── input/  output/                 images
│       └── workflows/                   ★ gabarits d'API à trous (__PROMPT__, __SEED__…)
│                                          c'est ce qui rend ComfyUI pilotable par le bus
│
├── logs/                                ← JOURNAUX (rotation obligatoire à 3 niveaux)
│   ├── ollama/  litellm/  mlx/  rerank/  audio/  comfyui/  agents/  manager/
│   └── archive/                            archives compressées par newsyslog
│
├── runtime/                             ← ÉTAT VOLATIL (jamais sauvegardé)
│   ├── pid/                                fichiers PID des processus natifs
│   └── state/                              verrous, marqueurs
│
├── scripts/                             ← INSTALLATION ET DÉMARRAGE
│   ├── 00-bootstrap.sh                     installation complète en 11 étapes
│   ├── 10-install-brew-packages.sh         paquets système, chacun justifié
│   ├── 20-setup-python-venvs.sh            5 venvs depuis leurs verrous + ComfyUI épinglé
│   ├── lock-deps.sh                     ★ recalcule les verrous (délai de carence 7 j)
│   ├── 30-setup-launchd.sh                 substitution + bootstrap des plists
│   ├── 40-setup-logrotate.sh               newsyslog + vérification des log-opts
│   ├── start-ollama.sh                     ⚡ bare-metal
│   ├── start-litellm.sh                    ⚡ bare-metal, vérifie ses dépendances
│   ├── start-mlx.sh                        ⚡ bare-metal, à la demande
│   ├── start-rerank.sh                     ⚡ bare-metal, à la demande
│   ├── start-audio.sh                      ⚡ bare-metal, à la demande — STT + TTS Metal
│   ├── start-comfyui.sh                    ⚡ bare-metal, à la demande
│   ├── run-agent.sh                     ★ exécuteur déclenché par WatchPaths
│   ├── host-bridge-relay.sh                relais socat de secours conteneurs→hôte
│   └── backup.sh                           sauvegarde sélective + pg_dump
│
├── tests/                               ← SUITE DE TESTS AUTOMATIQUES (v1.8, ADR-008)
│   ├── run.sh                              lanceur unique : ai-manager.sh test
│   ├── unit/                               bus de capacités, façade MCP (pytest)
│   ├── integration/                        config.yaml contre la vraie bibliothèque LiteLLM
│   ├── install/                            installation rejouée dans un macOS simulé
│   └── requirements.lock.txt               versions des verrous de la stack, empreintes
│
├── venvs/                               ← ENVIRONNEMENTS PYTHON ISOLÉS (5, volontairement)
│   ├── litellm/                            litellm[proxy], prisma, client redis (pour Valkey)
│   ├── mlx/                                mlx, mlx-lm
│   ├── audio/                              mlx-audio (mlx + torch audio) — séparé de mlx/
│   │                                       car ses dépendances entrent en conflit
│   ├── agents/                             crewai, langchain
│   └── comfyui/                            torch + MPS
│
├── agents/                              ← ORCHESTRATEUR PAR ÉVÉNEMENT
│   ├── crewai/run_crew.py                  exécution puis extinction — 5 outils du bus
│   ├── inbox/                           ★ SURVEILLÉ PAR launchd — déposer un .json ici
│   │   └── EXEMPLE-tache.json.template     gabarit commenté, champ `capabilities`
│   └── outbox/                             résultats (.json + .md)
│

├── sandbox/                             ← ⚠ SEUL RÉPERTOIRE ÉCRIVABLE PAR LES AGENTS
│   ├── in/   work/   out/                  confinement imposé par Seatbelt (noyau)
│
├── backups/                                archives .tar.gz (mode 600 — contiennent .env)
│
└── docs/
    ├── ARCHITECTURE.md                     ce document
    └── adr/                             ★ LES SIX DÉCISIONS D'ARCHITECTURE
        ├── ADR-001-sort-des-pipelines.md
        ├── ADR-002-ouverture-multi-fournisseurs-cloud.md
        ├── ADR-003-colima-remappage-uid.md
        ├── ADR-004-n8n-authentification.md
        ├── ADR-005-controles-capables-d-echouer.md
        └── ADR-006-scenario-b-librechat.md
```

> **Les ADR font partie de la livraison, et c'est récent.** Ils n'existaient
> auparavant qu'à côté de l'archive : ce document y renvoyait six fois, et
> l'arborescence extraite sur le Mac ne les contenait pas — un renvoi vers rien.
> Le contrôle **32** vérifie désormais que tout ADR cité est présent, et qu'il
> porte bien le numéro annoncé par son titre (deux renvois désignaient le
> mauvais document).

**Ce que cette organisation garantit concrètement :**

| Besoin | Commande |
|---|---|
| Sauvegarder l'essentiel | `ai-manager.sh backup` — ~200 Mo, pas 400 Go |
| Exclure les poids de Time Machine | exclure `~/ai-stack/data/ollama` et `data/mlx` |
| Migrer vers une autre machine | copier `~/ai-stack/`, lancer `00-bootstrap.sh` |
| Tout supprimer | `ai-manager.sh stop all` puis `rm -rf ~/ai-stack` |
| Auditer une configuration | tout est dans `conf/` et `.env`, rien ailleurs |

## 1.4 Schéma réseau — quatre couches et le bus transverse

Les quatre couches se lisent de haut en bas : qui appelle, qui orchestre, qui arbitre, qui calcule. **Le bus de capacités se lit horizontalement** : il traverse les couches 3 et 2 pour rendre chaque capacité disponible à chaque client. C'est la seule pièce du schéma qui n'appartient à aucune couche — c'est précisément son rôle.

```
╔══════════════════════════════════════════════════════════════════════════════════════╗
║  COUCHE 4 · CLIENTS                                        aucun port ouvert         ║
╚══════════════════════════════════════════════════════════════════════════════════════╝

   Navigateur local          iPhone / iPad / portable          Client API / IDE
   127.0.0.1                 hors du réseau domestique          127.0.0.1:4000/v1
        │                              │                                │
        │                              │ WireGuard chiffré              │
        │                              │ (100.64.0.0/10)                │
        │                    ┌─────────┴─────────┐                      │
        │                    │  TAILSCALE        │  aucune redirection  │
        │                    │  mesh Zero-Trust  │  de port sur la box  │
        │                    └─────────┬─────────┘                      │
        │                              │                                │
        ▼                              ▼                                ▼
╔══════════════════════════════════════════════════════════════════════════════════════╗
║  COUCHE 3 · INTERFACES ET ORCHESTRATEURS         conteneurs · réseau aistack-net     ║
╚══════════════════════════════════════════════════════════════════════════════════════╝

  ┌───────────────┐ ┌───────────────┐ ┌───────────────┐ ┌──────────┐
  │  Open WebUI   │ │  AnythingLLM  │ │      n8n      │ │ SearXNG  │
  │     :8080     │ │     :3001     │ │     :5678     │ │  :8181   │
  │               │ │  ┌─────────┐  │ │  à la demande │ │ à la dem.│
  │  chat humain  │ │  │Collector│  │ │  workflows    │ │ métamot. │
  │  texte·image  │ │  │  :8888  │  │ │  webhooks     │ │  privé   │
  │  ·voix        │ │  │ INTERNE │  │ │               │ │    ▲     │
  └───────┬───────┘ └──┴────┬────┴──┘ └───────┬───────┘ └────┼─────┘
          │                 │                 │              │
          │   ┌─────────────────────────────────────────────────────────────┐  │
          │   │  AGENTS CrewAI / LangChain — « serverless local »           │  │
          │   │  déclenchés par launchd WatchPaths sur agents/inbox/        │  │
          │   │  s'exécutent, écrivent dans outbox/, S'ÉTEIGNENT            │  │
          │   │  ⇒ 0 octet de RAM au repos                                  │  │
          │   │  leurs OUTILS = capacités du bus, accordées tâche par tâche │  │
          │   └──────────────────────────┬──────────────────────────────────┘  │
          │                 │            │            │                        │
          └────────┬────────┴────────────┘                                     │
                   │                                                           │
        ┌──────────┴───────────┐                                               │
        │                      │                                               │
   appels de JETONS       appels de CAPACITÉS                                   │
   chat · embed · vision  RAG · image · audio · fichiers · web                  │
   STT · TTS                   │                                                │
        │                      ▼                                                │
        │   ┌──────────────────────────────────────────────────────────────┐    │
        │   │      a i - b u s   : 9 1 0 0       OpenAPI · clé d'API       │    │
        │   │                                                              │    │
        │   │   /rag/search        vecteur + reranking, en un seul appel   │    │
        │   │   /rag/ingest        découpe, vectorise, indexe              │    │
        │   │   /image/generate    gabarit ComfyUI à trous  →  PNG         │    │
        │   │   /audio/transcribe  fichier audio  →  texte        (STT)    │    │
        │   │   /audio/speak       texte  →  fichier audio        (TTS)    │    │
        │   │   /files/list /read  bac à sable UNIQUEMENT                  │    │
        │   │   /web/search        métamoteur privé ───────────────────────┼────┘
        │   │                                                              │
        │   │   ⭐ ÉCRITE UNE FOIS, APPELABLE PARTOUT — Open WebUI la voit  │
        │   │      comme un outil, CrewAI comme un tool, n8n comme un      │
        │   │      nœud HTTP. Une implémentation, zéro duplication.        │
        │   │                                                              │
        │   │   SEUL composant présent sur LES DEUX réseaux Docker : c'est │
        │   │   ce qui permet à Qdrant de rester totalement isolé (§3.2).  │
        │   └───┬─────────────────────┬────────────────────┬───────────────┘
        │       │                     │                    │
        │       │ vecteurs            │ image              │ fichiers
        │       ▼                     ▼                    ▼
        │   Qdrant :6333        ComfyUI :8188     sandbox/in · work · out
        │   couche 1, isolé     couche 1, natif   confinement Seatbelt
        │
        │   Tous les appels de jetons convergent ici — SANS EXCEPTION.
        │   Le bus lui-même y passe : ses embeddings, son reranking et sa
        │   transcription sont des appels LiteLLM, donc comptés et plafonnés
        │   comme les autres. (Open WebUI a ENABLE_OLLAMA_API=false :
        │   aucune voie parallèle vers un moteur.)
        │
        │   franchissement VM → hôte via ${CONTAINER_HOST_GATEWAY}
        ▼
╔══════════════════════════════════════════════════════════════════════════════════════╗
║  COUCHE 2 · L'AIGUILLEUR                            bare-metal · 127.0.0.1 strict    ║
╚══════════════════════════════════════════════════════════════════════════════════════╝

        ┌─────────────────────────────────────────────────────────────────────┐
        │                    L i t e L L M   P r o x y   : 4 0 0 0            │
        │                                                                     │
        │   ENTRÉE   un seul protocole (OpenAI) · une clé virtuelle par profil│
        │            chat · bus · rag · agent · automation                    │
        │            ⭐ y compris l'audio : STT et TTS sont des modèles        │
        │              déclarés (local-stt, local-tts), pas un cas à part     │
        │                                                                     │
        │   FILTRE   ⭐ context_guard : tronque l'historique AVANT que    │
        │            la fenêtre locale ne déborde — donc avant que        │
        │            context_window_fallbacks ne bascule sur le PAYANT.   │
        │            S'applique aux CINQ clients (§4.7).                  │
        │                                                                     │
        │   DÉCIDE   ┌──────────────────────────────────────────────────┐     │
        │            │ 1. clé autorisée pour ce modèle ?      → sinon 401│     │
        │            │ 2. enveloppe du client sur CE modèle ? → sinon    │     │
        │            │    budget_fallbacks → équivalent local           │     │
        │            │ 3. réponse identique en cache Valkey ? → 0 appel  │     │
        │            │ 4. contexte tient dans la fenêtre ?               │     │
        │            │ 5. backend vivant ?                               │     │
        │            └──────────────────────────────────────────────────┘     │
        │                                                                     │
        │   DEUX VOIES DE MÊME RANG — le client choisit, LiteLLM arbitre      │
        │                                                                     │
        │     LOCAL  confidentialité · coût nul · hors-ligne · illimité       │
        │     CLOUD  raisonnement lourd · contexte >128k · multimodal         │
        │            vitesse extrême · catalogue ouvert · fraîcheur           │
        │            ⭐ et 0 octet de mémoire unifiée consommé                 │
        │                                                                     │
        │   UN ALIAS PEUT GROUPER PLUSIEURS FOURNISSEURS                      │
        │            cloud-smart  →  OpenRouter (9)  ·  AI/ML API (1)         │
        │            l'échec de l'un fait réessayer l'autre AVANT tout repli  │
        │                                                                     │
        │   REPLI DE PANNE — symétrique, chaque voie couvre l'autre           │
        │            local-smart  → local-moe   → cloud-smart                 │
        │            cloud-smart  → local-smart → local-moe                   │
        │            ⚠ un cloud ne replie JAMAIS sur un autre cloud           │
        │                                                                     │
        │   COMPTE   coût par appel · par clé · par modèle → PostgreSQL       │
        └───┬──────────────────┬──────────────────┬────────────────┬──────────┘
            │                  │                  │                │
            │ 127.0.0.1        │ 127.0.0.1        │ 127.0.0.1      │ HTTPS sortant
            ▼                  ▼                  ▼                ▼
╔══════════════════════════════════════════════════════════════════════════════════════╗
║  COUCHE 1 · MOTEURS ET DONNÉES              bare-metal ⚡Metal  ·  conteneurs 📦     ║
╚══════════════════════════════════════════════════════════════════════════════════════╝

  ⚡ NATIF — accès direct GPU/ANE/mémoire unifiée      📦 CONTENEURS — réseau backend
                                                          (internal: true, sans Internet)
  ┌──────────────┐ ┌──────────────┐ ┌──────────────┐   ┌──────────┐ ┌──────────┐
  │   Ollama     │ │   MLX LM     │ │ llama-server │   │  Qdrant  │ │ Postgres │
  │   :11434     │ │    :8081     │ │    :8082     │   │  :6333   │ │  :5432   │
  │              │ │              │ │              │   │          │ │          │
  │ LLM · VLM    │ │ 2ᵉ implém.   │ │  reranking   │   │ vecteurs │ │ budgets  │
  │ · embeddings │ │ locale       │ │ cross-encoder│   │  isolé   │ │ clés     │
  │ keep_alive 5m│ │ à la demande │ │ à la demande │   │          │ │ dépense  │
  └──────┬───────┘ └──────┬───────┘ └──────┬───────┘   └────┬─────┘ └────┬─────┘
         │                │                │                │            │
  ┌──────┴───────┐ ┌──────┴───────┐        │                │       ┌────┴─────┐
  │  mlx-audio   │ │   ComfyUI    │        │                │       │  Valkey  │
  │    :8083     │ │    :8188     │        │                │       │  :6379   │
  │              │ │              │        │                │       │  cache   │
  │ ⭐ STT + TTS  │ │ ⭐ diffusion  │        │                │       └──────────┘
  │ dans UN seul │ │ PyTorch MPS  │        │                │
  │ processus    │ │ piloté par   │        │                │
  │ à la demande │ │ le bus       │        │                │
  └──────┬───────┘ └──────┬───────┘        │                │
         │                │                │                │
         └────────────────┴────────────────┘                │
                          │                                 │
                          ▼                                 │
              ╔════════════════════════╗                    │
              ║    MÉMOIRE UNIFIÉE     ║                    │
              ║        64 Go          ║                     │
              ║  iogpu.wired_limit_mb  ║     ┌──────────────┘
              ║  = 40 960 (profil chat)║     │
              ║                        ║     │
              ║  ⚠ TOUT ce qui est ci- ║     │
              ║  dessus la partage :   ║     │
              ║  un TTS chargé, c'est  ║     │
              ║  0,3 Go de moins pour  ║     │
              ║  le LLM. D'où « à la   ║     │
              ║  demande » partout.    ║     │
              ╚════════════════════════╝     │
                                             │
                                             │  ┌──────────────────────────────────────┐
                                             └─▶│  LA SECONDE VOIE — 9 fournisseurs    │
                                                │  derrière 8 alias fonctionnels        │
                                                │                                      │
                                                │  généraliste  OpenRouter · AI/ML API │
                                                │  vitesse      Groq · Cerebras        │
                                                │  open-source  Together · DeepInfra   │
                                                │  fraîcheur    Hugging Face           │
                                                │  entreprise   Bedrock · Vertex AI    │
                                                │                                      │
                                                │  enveloppe PAR CLIENT et PAR ALIAS   │
                                                │  0 Go de mémoire unifiée             │
                                                │  ⚠ tout appel payant porte un prix   │
                                                │    déclaré — sinon il compterait 0   │
                                                └──────────────────────────────────────┘
```

**Lecture du rôle d'aiguilleur.** LiteLLM n'est pas un simple proxy HTTP. Il prend, à chaque appel, cinq décisions successives — autorisation, enveloppe du client sur ce modèle précis, cache, fenêtre de contexte, santé du backend — avant de choisir une destination.

C'est cette concentration qui permet la chose la plus importante de l'architecture : **ouvrir le cloud largement sans jamais craindre la facture**. Chaque client entre avec son enveloppe par modèle ; quand elle est épuisée, la requête bascule automatiquement sur l'équivalent local au lieu d'échouer. Le pire scénario n'est donc pas une dépense imprévue — c'est un retour silencieux au 100 % local (§4).

**Un point d'architecture souvent négligé** : un appel cloud ne consomme **aucune mémoire unifiée**. Pendant qu'un 32B local immobilise 23 Go et occupe le GPU, un appel cloud simultané coûte 0 Go. Les deux voies peuvent donc travailler **en parallèle** — un agent de fond sur le cloud pendant que l'humain garde le GPU — ce qui serait impossible avec deux modèles locaux. C'est ce qui les rend réellement complémentaires plutôt que redondantes.

**Lecture du bus transverse.** Les couches répondent à « qui appelle qui ». Le bus répond à une autre question, plus importante pour une stack multi-usage : **« cette capacité, qui peut s'en servir ? »** Sans lui, la réponse dépend de l'outil — la transcription appartiendrait à Open WebUI, la recherche documentaire à AnythingLLM, la génération d'images à ComfyUI, et un agent CrewAI n'aurait accès à aucune des trois. Avec lui, la réponse est uniforme : **tout le monde, avec la même API, sous la même clé, dans les mêmes limites.**

C'est ce qui permet de *croiser les ensembles* — transcrire une réunion, chercher dans le corpus contractuel ce qu'elle évoque, produire une note et l'illustrer, en une seule chaîne. Quatre modalités, un seul enchaînement d'appels HTTP (§3.7).

**Le point de friction de l'architecture** est le franchissement VM → hôte entre les couches 3 et 2. Il est traité en détail en §2.4 et §5.6 ; c'est le premier élément que vérifie `ai-manager.sh doctor net`.

---

<a name="section-2"></a>
# Section 2 — Moteurs de conteneurs et matrice de déploiement

## 2.1 Pourquoi Docker Desktop est écarté

Deux raisons, dont une seule suffirait.

**Licence.** Depuis 2021, l'usage de Docker Desktop en entreprise au-delà de certains seuils (effectif ou chiffre d'affaires) exige un abonnement payant. Bâtir une infrastructure de référence sur une dépendance dont le modèle de licence peut changer est un risque inutile quand des alternatives complètes existent sous Apache 2.0.

**Empreinte.** Docker Desktop installe un service résident, une interface graphique Electron et un mécanisme de télémétrie. Sur une machine dont chaque gigaoctet de mémoire unifiée est disputé par Metal, un client graphique permanent pour piloter six conteneurs est un mauvais échange.

## 2.2 Comparatif des alternatives libres sur Apple Silicon

| Critère | **Colima** ✅ | Podman Desktop | Lima (brut) | Rancher Desktop | OrbStack |
|---|---|---|---|---|---|
| Licence | **Apache 2.0** | Apache 2.0 | Apache 2.0 | Apache 2.0 | **propriétaire, payante en usage pro** |
| Coût | gratuit | gratuit | gratuit | gratuit | payant |
| Interface graphique | aucune (CLI) | oui | aucune | oui | oui |
| `Virtualization.framework` (vz) | **oui** | oui | oui | oui | oui |
| `virtiofs` (partage rapide) | **oui** | oui | oui | partiel | oui |
| Rosetta pour images amd64 | **oui** | oui | oui | non | oui |
| Compatibilité `docker compose` | **native** | via alias, écarts sur les profils | à configurer soi-même | native | native |
| Socket Docker standard | **oui** | émulé | à configurer | oui | oui |
| Ressources réglables finement | **oui** (`--cpu/--memory/--disk`) | oui | oui | oui | oui |
| Empreinte au repos | **~150 Mo hors VM** | ~400 Mo (GUI) | ~150 Mo | ~500 Mo (GUI) | ~200 Mo |
| Effort de configuration | faible | faible | **élevé** | faible | très faible |
| Verdict | **retenu** | viable, GUI superflue | trop de travail manuel | trop lourd | exclu (licence) |

**Colima est retenu** parce qu'il est le seul à réunir : licence permissive, absence totale d'interface graphique, compatibilité `docker compose` native sans adaptation, et contrôle explicite des ressources. Il s'appuie sur Lima, lui-même sur `Virtualization.framework` : la pile est mince et chaque couche est auditable.

**Podman Desktop** est le concurrent le plus sérieux. Il est écarté pour deux raisons pratiques : son interface graphique n'apporte rien ici, et sa compatibilité `docker compose` passe par `podman-compose`, dont le support des **profils** (`--profile core` / `--profile ondemand`) — pilier de notre stratégie « serverless local » — est moins fiable que celui du plugin Compose v2 officiel.

**Configuration Colima retenue :**

```bash
colima start --profile aistack \
  --cpu 4 --memory 8 --disk 80 \
  --vm-type vz --vz-rosetta --mount-type virtiofs \
  --mount "$HOME/ai-stack:w"
```

| Option | Justification |
|---|---|
| `--cpu 4` | Le M4 Pro a 12 à 14 cœurs. Aucune inférence ne tourne dans la VM : 4 vCPU suffisent pour des services applicatifs. |
| `--memory 8` | Retiré à Metal. Ajusté par profil (`ai-manager.sh profile heavy` → 4 Go). |
| `--vm-type vz` | `Virtualization.framework` d'Apple : natif, rapide, économe. `qemu` émule et coûte ~30 % de performance. |
| `--vz-rosetta` | Exécute les images amd64 restantes à vitesse acceptable. Ne fonctionne qu'avec `vz`. |
| `--mount-type virtiofs` | Partage de fichiers natif. Nettement plus rapide que `sshfs` — mesurable sur les écritures Qdrant. |
| `--mount ...:w` | Monte l'arborescence **en écriture**. Sans cela, les bind mounts de `compose.yml` échouent. |

## 2.3 Matrice de déploiement — bare-metal ou conteneur

| Composant | Mode | Justification technique |
|---|---|---|
| **Ollama** | ⚡ Bare-metal | Accès direct à Metal via `ggml-metal`. En conteneur : CPU seul, facteur 10–30 de perte. |
| **MLX LM** | ⚡ Bare-metal | MLX est conçu pour la mémoire unifiée : aucune copie CPU↔GPU. Absurde à conteneuriser. |
| **llama-server (rerank)** | ⚡ Bare-metal | Même moteur Metal que llama.cpp. |
| **mlx-audio** | ⚡ Bare-metal | Whisper et Kokoro tournent sur MLX, donc sur Metal. Conteneurisé, la transcription passerait du temps réel à plusieurs fois la durée de l'enregistrement. |
| **ComfyUI** | ⚡ Bare-metal | PyTorch MPS n'existe que sur macOS natif. |
| **LiteLLM** | ⚡ Bare-metal (venv) | **Exception assumée.** Doit rester joignable quand Colima est arrêté (mode minimal) ; appelle Ollama sur le loopback sans traverser le NAT ; Python pur, sans dépendance système. |
| **Open WebUI** | 📦 Conteneur | Service web sans besoin GPU. Isolation des dépendances Node/Python. |
| **AnythingLLM** | 📦 Conteneur | Idem. Embarque son collecteur sur `:8888` en interne. |
| **ai-bus** | 📦 Conteneur | **Ne fait aucune inférence** — il orchestre des appels HTTP. Aucun besoin de Metal, donc aucune raison de rester natif. Et le conteneuriser est ce qui **préserve l'isolation de Qdrant** (§3.2) : le contraire obligerait à publier la base sur l'hôte. |
| **Qdrant** | 📦 Conteneur | Binaire Rust, aucun besoin GPU. Isolé sur réseau `internal: true`. |
| **PostgreSQL / Valkey** | 📦 Conteneur | Bases standard. Conteneuriser évite de polluer macOS avec des services système. |
| **n8n** | 📦 Conteneur, à la demande | 400 Mo – 1 Go au repos pour un usage occasionnel : ne doit pas tourner en permanence. |
| **SearXNG** | 📦 Conteneur, à la demande | Service d'appoint. |

### Le compromis, exposé honnêtement

| | Bare-metal | Conteneur |
|---|---|---|
| Accès Metal / ANE | **total** | **aucun** |
| Latence réseau interne | nulle (loopback) | traversée NAT VM→hôte |
| Isolation des dépendances | par venv (moyenne) | **forte** |
| Reproductibilité | moyenne (dépend de brew) | **forte** (image épinglée) |
| Empreinte mémoire | processus seul | processus + part de VM |
| Supervision | launchd | orchestrateur Compose |
| Mise à jour | `brew upgrade`, risque de casse | changer un tag d'image |
| Nettoyage | manuel | `docker system prune` |

La règle qui en découle : **la performance GPU l'emporte sur l'isolation quand le GPU est en jeu ; l'isolation l'emporte partout ailleurs.**

## 2.4 Le franchissement VM → hôte : le point de friction

C'est la conséquence directe de l'architecture hybride, et la panne la plus difficile à diagnostiquer si on ne l'anticipe pas.

**Le problème.** Ollama et LiteLLM écoutent strictement sur `127.0.0.1` (principe n°4). Les conteneurs vivent dans la VM Linux : pour eux, `localhost` désigne la VM, pas le Mac.

**La solution nominale.** Lima expose le loopback de l'hôte à l'invité — la documentation Lima énonce que « les adresses de loopback de l'hôte sont `192.168.5.2`, accessible depuis l'invité sous le nom `host.lima.internal` ». Colima ajoute `host.docker.internal`. Chaque service de `compose.yml` déclare `extra_hosts: ["host.docker.internal:host-gateway"]`, et toutes les URL internes passent par la variable `${CONTAINER_HOST_GATEWAY}`.

**Pourquoi ce n'est pas garanti.** Selon le type de VM (`vz` ou `qemu`) et la version de Lima, ce pont peut ne pas atteindre un service lié *strictement* au loopback. Le symptôme est trompeur : Open WebUI affiche « aucun modèle disponible », sans erreur réseau explicite.

**Ce que fait l'architecture.** Elle ne suppose rien : elle vérifie, puis propose un remède.

```
ai-manager.sh doctor net
   │
   ├─ lance un conteneur jetable qui appelle http://host.docker.internal:4000/health
   │
   ├─ SUCCÈS → le pont fonctionne, rien à faire
   │
   └─ ÉCHEC  → deux remèdes documentés, du plus propre au plus universel :
                1. scripts/host-bridge-relay.sh start
                   relais socat lié à l'IP du pont Colima → 127.0.0.1
                   ⇒ les services restent en loopback strict
                2. CONTAINER_HOST_GATEWAY = <IP du pont> dans .env
                   ⇒ plus simple, mais l'IP peut changer au redémarrage
```

Le relais socat est préféré parce qu'il **préserve la posture Zero-Trust** : les services eux-mêmes restent liés à `127.0.0.1`, et seul le relais écoute sur une interface privée à la machine (non routable depuis le LAN).

## 2.5 Stratégie « serverless local » — zéro gaspillage de RAM

Le raisonnement est arithmétique. Sur 64 Go, si n8n (0,8 Go), SearXNG (0,3 Go), ComfyUI (5 Go), MLX (18 Go) et le reranker (0,7 Go) tournent en permanence, ce sont **24,8 Go immobilisés** pour des usages occasionnels — soit la différence entre faire tourner un 32B confortablement et ne pas pouvoir.

### Les quatre mécanismes

**1. Profils Compose.** Aucun service n'est sans profil. `core` démarre au besoin ; `ondemand` uniquement sur commande explicite.

```bash
ai-manager.sh start containers    # profil core seul
ai-manager.sh start n8n           # ajoute n8n, et lui seul
ai-manager.sh stop n8n            # le retire
```

**2. `OLLAMA_KEEP_ALIVE`.** Un modèle non sollicité pendant 5 minutes est déchargé automatiquement. `OLLAMA_MAX_LOADED_MODELS=1` garantit qu'un seul réside à la fois — c'est la protection anti-swap la plus efficace de la stack.

**3. Déclenchement par événement (`WatchPaths`).** L'apport le plus élégant. Un démon Python d'agent immobiliserait 150 à 400 Mo rien que pour ses imports. Ici :

```
dépôt d'un .json dans agents/inbox/
   → FSEvents notifie le noyau
   → launchd exécute scripts/run-agent.sh
   → l'agent s'exécute, écrit dans outbox/
   → le processus SE TERMINE
   → empreinte au repos : 0 octet
```

**4. Profils de ressources.** Un profil est un arbitrage global, pas un réglage isolé : sur mémoire unifiée, augmenter la part de Metal réduit mécaniquement celle de la VM.

| Profil | Plafond Metal | VM Colima | Usage visé |
|---|---|---|---|
| `chat` | 40 960 Mo (40 Go) | 8 Go | Quotidien : LLM 14B–32B Q4, toutes les interfaces |
| `heavy` | 51 200 Mo (50 Go) | 4 Go | 70B Q4 ou 32B Q8, interfaces réduites |
| `image` | 45 056 Mo (44 Go) | 6 Go | ComfyUI prioritaire, LLM déchargés |

```bash
ai-manager.sh profile heavy
# → décharge les modèles, ajuste le plafond Metal, redimensionne Colima,
#   persiste le choix dans .env
```

### Budget mémoire du profil `chat`

```
64,0 Go  mémoire unifiée installée
─ 8,0 Go  macOS, Finder, navigateur, applications
─ 8,0 Go  VM Colima (6 conteneurs core : ~2,6 Go réellement utilisés)
─ 1,0 Go  processus natifs (Ollama au repos, LiteLLM, CLI)
═══════
 47,0 Go  disponibles pour l'inférence
          → plafond Metal fixé à 40 Go : 7 Go de marge contre le swap
```

**Et les modalités supplémentaires ?** Elles ne figurent pas dans ce budget parce qu'elles ne tournent pas en permanence. Quand elles sont sollicitées, elles s'ajoutent :

| En plus, à la demande | Coût |
|---|---|
| `local-stt` + `local-tts` (mlx-audio) | ~1,9 Go, le temps de la transcription ou de la synthèse |
| `local-rerank` (llama-server) | ~0,7 Go, chargé pendant une session de RAG |
| ComfyUI + un modèle de diffusion | 6–12 Go — **le seul qui entre réellement en concurrence avec le LLM** |

Les deux premières lignes se glissent dans les 7 Go de marge sans rien déloger. La troisième non : générer une image pendant qu'un 32B est chargé provoque du swap. C'est exactement ce que `ai-manager.sh profile image` gère — il décharge les modèles avant de démarrer ComfyUI, plutôt que de laisser macOS arbitrer à coups de compression mémoire.

## 2.6 Dimensionnement des modèles

### Empreinte mémoire

Poids = paramètres × octets/paramètre. Les quantifications `K_M` de llama.cpp/Ollama tournent autour de **0,60 o/param en Q4** et **1,06 o/param en Q8**.

| Modèle | Q4_K_M | Q8_0 | KV 32k (f16) | KV 32k (q8_0) | **Total Q4 + KV q8** | Tient en profil… |
|---|---|---|---|---|---|---|
| **4B** | 2,4 Go | 4,3 Go | 2,4 Go | 1,2 Go | **3,6 Go** | tous |
| **8B** | 4,8 Go | 8,5 Go | 4,8 Go | 2,4 Go | **7,2 Go** | tous |
| **14B** | 8,4 Go | 14,9 Go | 5,4 Go | 2,7 Go | **11,1 Go** | tous |
| **24B** | 14,4 Go | 25,5 Go | 6,6 Go | 3,3 Go | **17,7 Go** | tous |
| **32B** | 19,2 Go | 34,0 Go | 8,6 Go | 4,3 Go | **23,5 Go** | `chat`, `heavy` |
| **32B Q8** | — | 34,0 Go | 8,6 Go | 4,3 Go | **38,3 Go** | `heavy` |
| **30B-A3B** (MoE) | 18,0 Go | 32,0 Go | 6,0 Go | 3,0 Go | **21,0 Go** | `chat`, `heavy` |
| **70B** | 42,0 Go | 74,0 Go | 10,2 Go | 5,1 Go | **47,1 Go** | `heavy` **uniquement** |

> **Le cache KV n'est pas un détail.** À 32k de contexte, un 32B en f16 consomme 8,6 Go rien qu'en contexte — 45 % du poids du modèle. Activer `OLLAMA_KV_CACHE_TYPE=q8_0` (avec `OLLAMA_FLASH_ATTENTION=1`) le divise par deux pour une dégradation de qualité négligeable. C'est le réglage au meilleur rapport bénéfice/risque de toute la configuration.

### Débit attendu

La génération est **limitée par la bande passante mémoire** : chaque jeton produit exige de relire l'intégralité des poids actifs. Le M4 Pro offre **273 Go/s** ; le rendement pratique se situe entre 65 et 80 %.

| Modèle | Poids Q4 | Débit estimé | Ressenti |
|---|---|---|---|
| 4B | 2,4 Go | **60–80 j/s** | instantané |
| 8B | 4,8 Go | **35–45 j/s** | plus rapide que la lecture |
| 14B | 8,4 Go | **20–26 j/s** | confortable |
| **30B-A3B** (3B actifs) | 18 Go | **30–40 j/s** | ⭐ qualité d'un 30B, vitesse d'un petit |
| 24B | 14,4 Go | **12–16 j/s** | acceptable |
| 32B | 19,2 Go | **9–12 j/s** | réservé aux tâches de fond |
| 32B Q8 | 34 Go | **5–7 j/s** | patience requise |
| 70B | 42 Go | **4–5 j/s** | démonstration, pas usage courant |

Le traitement du prompt (*prefill*), lui, est **limité par le calcul** : comptez 200 à 600 j/s selon la taille du modèle. Un prompt de 10 000 jetons prend donc 15 à 50 secondes avant le premier mot — d'où l'importance du reranking (§3), qui réduit drastiquement le volume injecté.

### Le catalogue v1.8 — Qwen3.5 et Qwen3.6

Les tables ci-dessus raisonnent par taille et valent pour toute famille. Le catalogue livré a changé en v1.8 (ADR-010) : **Qwen3.5** (février 2026) et **Qwen3.6**, sous Apache 2.0, toutes vérifiées sur la bibliothèque Ollama le 12 décembre 2026. Deux propriétés de ces familles changent le dimensionnement :

- **Toutes sont multimodales** (texte + image). La voie `local-vision` n'exige plus de modèle à part : elle réutilise celui de `local-chat`, déjà chargé — **0 Go de plus, aucun rechargement**. Avec `OLLAMA_MAX_LOADED_MODELS=1`, c'est un changement d'expérience autant que de mémoire : passer d'une question à une capture d'écran ne décharge plus rien.
- **Leur attention est hybride** : une couche sur quatre seulement conserve un cache clés/valeurs. À fenêtre égale, le KV cache pèse **environ quatre fois moins** que dans la table ci-dessus. `ai-manager.sh context` applique ce facteur (fonction `ais_kv_family_factor`) ; sans lui, il dissuaderait d'élargir une fenêtre qui ne coûte presque rien.

| Alias | Modèle Ollama | Poids (Q4_K_M) | KV 32k (q8_0) | Notes |
|---|---|---|---|---|
| `local-fast` | `qwen3.5:4b` | 3,4 Go | ~0,3 Go | réflexe |
| `local-chat` | `qwen3.5:9b` | 6,6 Go | ~0,6 Go | **défaut** — plus léger que l'ancien 14B, plus récent |
| `local-vision` | `qwen3.5:9b` | **0 Go de plus** | — | même modèle que `local-chat` |
| `local-smart` | `qwen3.6:27b` | 17 Go | ~0,9 Go | dense, le plus capable des locaux |
| `local-moe` | `qwen3.6:35b-a3b` | 24 Go | ~0,9 Go | ⭐ 3 milliards de paramètres actifs |
| `local-code` | `qwen3.6:27b-coding` | 18 Go | ~0,9 Go | variante « coding » avec décodage spéculatif |

> **Ollama 0.30 au minimum.** Ces familles exigent un Ollama récent ; `start-ollama.sh` avertit si le binaire est plus ancien que `OLLAMA_MIN_VERSION`.

### Attribution recommandée pour une stack polyvalente

| Alias LiteLLM | Taille | Quant. | Rôle |
|---|---|---|---|
| `local-fast` | 4B | Q4 | Classification, titres, reformulation, routage |
| `local-chat` | 9B multimodal | Q4 | **Défaut**. Conversation, RAG, synthèse, images |
| `local-moe` | 35B-A3B | Q4 | ⭐ Meilleur compromis qualité/vitesse de la table |
| `local-smart` | 27B dense | Q4 | Raisonnement lourd, sollicité explicitement |
| `local-code` | 27B « coding » | Q4 | Complétion, refactoring, revue |
| `local-vision` | = `local-chat` | Q4 | Captures d'écran, schémas, OCR — sans modèle supplémentaire |
| `local-embed` | bge-m3 | f16 | Vectorisation multilingue (1024 dim) |
| `local-rerank` | bge-reranker-v2-m3 | Q8 | Cross-encodeur, ~700 Mo |
| `local-stt` | whisper-large-v3-turbo | 4-bit MLX | Transcription multilingue, ~1,6 Go, à la demande |
| `local-tts` | Kokoro-82M | 4-bit MLX | Synthèse vocale, ~0,3 Go, à la demande |

**Ce que coûte réellement la polyvalence.** Les quatre modèles « de service » — embeddings, reranking, STT, TTS — pèsent **environ 3,6 Go à eux quatre**, tous chargés simultanément. C'est moins que l'écart entre un 14B et un 24B. Autrement dit : couvrir quatre modalités coûte moins cher, en mémoire, que de monter d'un cran sur le modèle de conversation.

C'est l'argument central en faveur d'une stack multi-usage sur cette machine — et la raison pour laquelle `AUDIO_ENABLED="false"` par défaut n'est pas une frilosité mais une hygiène : ces 3,6 Go ne se justifient que **pendant** leur usage.

> **Le 70B est possible, il n'est pas recommandé.** En profil `heavy`, un 70B Q4 tient (47 Go). Mais à 4–5 j/s, la moindre réponse d'un millier de jetons demande plus de trois minutes, et la machine ne peut plus rien faire d'autre. Un **30B-A3B** produit une qualité voisine à sept fois la vitesse. Gardez le 70B pour les cas où la qualité prime absolument sur le temps.

### Le choix de la quantification

| Quant. | Bits/param | Perte de qualité | Verdict |
|---|---|---|---|
| Q3_K_M | ~3,9 | notable, sensible | à éviter |
| **Q4_K_M** | ~4,8 | faible | ✅ **défaut recommandé** |
| Q5_K_M | ~5,7 | très faible | si la mémoire le permet |
| Q6_K | ~6,6 | quasi nulle | rarement justifié |
| **Q8_0** | ~8,5 | négligeable | ✅ modèles ≤ 14B seulement |
| F16 | 16 | référence | jamais sur cette machine |

La règle : **à mémoire égale, un modèle plus gros en Q4 bat presque toujours un modèle plus petit en Q8.** Un 32B Q4 (19 Go) surpasse un 14B Q8 (15 Go) sur pratiquement toutes les tâches.

---

<a name="section-3"></a>
# Section 3 — Capacités transverses : documents, images, audio, fichiers

Une stack multi-usage ne se juge pas au nombre de modèles qu'elle héberge, mais à ce qu'elle sait **croiser**. Cette section traite d'abord de ce qui rend le croisement possible — le découplage des capacités et des interfaces — puis entre dans le détail de la plus exigeante d'entre elles, le pipeline documentaire.

## 3.1 Le problème : une capacité prisonnière de l'outil qui l'héberge

C'est le défaut le plus courant des stacks IA locales, et il ne se voit pas au montage — il se voit au premier usage un peu ambitieux.

Chaque brique arrive avec ses propres capacités intégrées. Open WebUI sait transcrire. AnythingLLM sait chercher dans un corpus. ComfyUI sait générer une image. Prises séparément, elles fonctionnent. Assemblées naïvement, elles produisent une stack où **chaque capacité n'est accessible qu'à un seul client** :

| Capacité | Vit dans | Accessible à | Inaccessible à |
|---|---|---|---|
| Transcription | Open WebUI | l'humain devant son navigateur | agents, n8n |
| Recherche documentaire | AnythingLLM | son propre chat | Open WebUI, agents, n8n |
| Génération d'image | ComfyUI | son interface de nœuds | absolument tout le reste |
| Lecture de fichiers | nulle part | — | — |

Le symptôme est reconnaissable : **on a quatre outils, pas une stack.** Un agent qui doit transcrire un enregistrement puis chercher dans le corpus n'a aucun moyen de le faire, alors que la machine sait faire les deux. Et la tentation est alors de recoder la capacité une troisième fois, dans l'agent.

**Le principe n°6 tranche :** une capacité appartient à la stack, pas à l'outil qui l'a installée.

## 3.2 La réponse : le bus de capacités (`ai-bus`)

LiteLLM résout exactement ce problème — mais uniquement pour ce qui se compte en jetons. `ai-bus` en est le pendant strict : **une API OpenAPI unique pour ce qui n'est pas un jeton.**

```
   AVANT — N clients × M capacités          APRÈS — N clients → 1 bus → M capacités

   Open WebUI ──┐  ┌── transcription        Open WebUI ──┐
   AnythingLLM ─┼──┼── recherche doc.       AnythingLLM ─┤
   n8n ─────────┼──┼── image                n8n ─────────┼──▶ ai-bus ──▶ toutes
   CrewAI ──────┘  └── fichiers             CrewAI ──────┤            les capacités
   chaque lien = une intégration            chaque client = UNE intégration
   à écrire, tester et maintenir            la capacité est écrite UNE fois
```

### Les neuf routes

| Route | Entrée | Sortie | Ce qu'elle fait vraiment |
|---|---|---|---|
| `GET /health` | — | JSON | État du bus **et de chaque dépendance** (LiteLLM, Qdrant, ComfyUI). Base de `doctor bus`. |
| `POST /rag/search` | question | passages classés | ⭐ Recherche **à deux étages** : vectoriel large puis reranking cross-encodeur. Le client n'a rien à orchestrer. |
| `POST /rag/ingest` | fichier | accusé de dépôt | Dépose le fichier dans la *hot directory* d'AnythingLLM, qui l'extrait, le découpe et le vectorise. **Un seul mécanisme d'ingestion** — le même que le glisser-déposer manuel. |
| `POST /image/generate` | prompt, dimensions, seed | PNG | Remplit un gabarit ComfyUI à trous, soumet, attend, renvoie l'image. |
| `POST /audio/transcribe` | fichier audio | texte | STT via `local-stt` → mlx-audio sur Metal. |
| `POST /audio/speak` | texte, voix | fichier audio | TTS via `local-tts` → mlx-audio sur Metal. |
| `GET /files/list` | chemin | liste | Bac à sable **uniquement**. |
| `GET /files/read` | chemin | texte | Idem, avec confinement vérifié après résolution du chemin. |
| `GET /web/search` | requête | résultats | SearXNG — métamoteur privé, sans traceur ni compte. |

### Trois décisions de conception qui méritent d'être expliquées

**1. Le bus est conteneurisé, et c'est ce qui sauve l'isolation de Qdrant.**

Le bus a besoin de parler à Qdrant. Qdrant est sur le réseau `backend`, déclaré `internal: true` — sans aucune route vers Internet. Deux options s'offraient :

| Option | Conséquence |
|---|---|
| Bus en natif sur l'hôte | il faudrait **publier Qdrant sur l'hôte** → l'isolation `internal: true` perd tout son sens |
| ⭐ **Bus conteneurisé, sur les deux réseaux** | Qdrant **reste totalement isolé** ; le bus est le seul pont, et il est auditable |

Le bus est, avec AnythingLLM, l'un des **deux seuls** composants déclarés à la fois sur `frontend` et sur `backend` — et le seul à l'être pour servir tous les clients. C'est une position privilégiée, assumée comme telle : c'est aussi la raison pour laquelle il exige une clé d'API, comparée en temps constant (`hmac.compare_digest`).

Le bus ne fait par ailleurs **aucune inférence lui-même** — il n'a besoin ni de Metal, ni de mémoire unifiée. Le conteneuriser ne coûte donc rien au principe n°1. Son empreinte est celle d'un FastAPI au repos : quelques dizaines de mégaoctets.

**2. Le bus ne parle à aucun moteur en direct.**

Toute inférence déclenchée par le bus — embeddings d'ingestion, reranking, transcription — **passe par LiteLLM**, avec sa propre clé virtuelle (`bus`). Il aurait été plus court d'appeler Ollama directement.

C'eût été une erreur : une ingestion de 500 pages représente des milliers d'appels d'embedding. Les faire passer par la passerelle, c'est les **compter**, les **mettre en cache**, et surtout **garantir** qu'ils ne partent jamais chez un fournisseur cloud. Le bus est un client de la stack comme les autres, soumis aux mêmes règles — pas une voie de contournement.

**3. Le bac à sable est le seul système de fichiers visible.**

`/files/read` résout le chemin demandé (`realpath`) **puis** vérifie qu'il commence bien par la racine du bac à sable. L'ordre est essentiel : vérifier avant de résoudre laisserait passer `sandbox/in/../../.env`. C'est la même frontière que celle imposée aux agents par Seatbelt (§5.6), ici au niveau applicatif — deux barrières indépendantes pour la même limite.

## 3.3 Les quatre modalités, moteur par moteur

| Modalité | Sens | Moteur | Alias LiteLLM | Accès | Coût mémoire |
|---|---|---|---|---|---|
| **Texte** | ⇄ | Ollama, MLX LM, **9 fournisseurs cloud** | `local-*`, `cloud-*` (8 voies) | direct + bus | 5–35 Go selon le modèle (0 Go pour le cloud) |
| **Image** | image → texte | Ollama (VLM) | `local-vision`, `cloud-vision` | direct + bus | ~9 Go |
| **Image** | texte → image | ComfyUI | — (hors jetons) | **bus seul** | 6–12 Go, à la demande |
| **Audio** | audio → texte | mlx-audio (Whisper) | `local-stt` | direct + bus | ~1,6 Go, à la demande |
| **Audio** | texte → audio | mlx-audio (Kokoro) | `local-tts` | direct + bus | ~0,3 Go, à la demande |
| **Fichiers** | fichier → texte | Collector, bus | — | bus + AnythingLLM | négligeable |
| **Web** | requête → texte | SearXNG | — | bus seul | négligeable |

Deux lignes de ce tableau demandent une explication.

## 3.4 L'audio dans les deux sens, dans un seul processus

**Le choix de `mlx-audio` plutôt que `whisper.cpp`** n'est pas évident et mérite d'être justifié : `whisper.cpp` est plus mûr et transcrit très bien sur Metal.

| | whisper.cpp | ⭐ mlx-audio |
|---|---|---|
| Transcription (STT) | excellente, Metal | excellente, MLX |
| Synthèse (TTS) | **absente** | incluse (Kokoro) |
| API | dialecte propre, à adapter | **compatible OpenAI nativement** |
| Intégration LiteLLM | passerelle à écrire | déclaration directe |
| Processus à superviser | 1 (+ 1 pour le TTS) | **1 pour les deux sens** |

Le facteur décisif est le troisième : `mlx_audio.server` expose `/v1/audio/transcriptions` **et** `/v1/audio/speech`, aux formats OpenAI exacts. LiteLLM les déclare comme deux modèles ordinaires — `local-stt` et `local-tts` — et **l'audio cesse d'être un cas particulier** : il hérite gratuitement des clés virtuelles, des enveloppes, du cache, de la journalisation et des replis. Un composant de moins à traiter à part.

```bash
# Les deux sens, par la même porte, avec la même clé :
curl -s http://127.0.0.1:4000/v1/audio/transcriptions \
     -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
     -F model=local-stt -F file=@reunion.m4a

curl -s http://127.0.0.1:4000/v1/audio/speech \
     -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
     -d '{"model":"local-tts","input":"Bonjour","voice":"af_heart"}' \
     --output bonjour.wav
```

> **Deux détails d'exploitation.** `mlx_audio.server` écoute sur `0.0.0.0:8000` par défaut — les deux valeurs sont mauvaises ici : `start-audio.sh` force `127.0.0.1:8083` explicitement (principe n°4). Et le venv `audio/` est séparé du venv `mlx/` : leurs dépendances (`torch`, `transformers`, codecs audio) entrent en conflit de version. Les fusionner ferait gagner ~1 Go de disque et coûterait des heures de résolution de dépendances.

## 3.5 L'image générative : ComfyUI derrière une API stable

ComfyUI est un éditeur de graphes. Sa force — tout est un nœud reconfigurable — est aussi ce qui le rend **impossible à appeler proprement** : son API attend un graphe JSON complet, pas un prompt.

La stack impose donc un contrat : les graphes vivent dans `data/comfyui/workflows/`, au **format API**, avec des marqueurs à la place des valeurs variables.

```
   data/comfyui/workflows/default.json        POST /image/generate
   ┌────────────────────────────────┐         ┌──────────────────────────┐
   │  "text": "__PROMPT__"          │◀────────│  {"prompt": "un phare",  │
   │  "seed":  __SEED__             │  le bus │   "width": 1024,         │
   │  "width": __WIDTH__            │  remplit│   "steps": 25}           │
   │  … le graphe complet …         │         └──────────────────────────┘
   └────────────────────────────────┘
              │  soumission, attente, récupération du PNG
              ▼
      data/comfyui/output/  ────▶  image renvoyée au client
```

**Ce que ce contrat achète :** changer de modèle de diffusion, ajouter un ControlNet ou un LoRA se fait en modifiant le graphe — **sans toucher une ligne de code** du bus ni d'aucun client. Le graphe est la configuration ; l'API ne change pas.

**Le graphe par défaut n'est pas livré**, et c'est délibéré : il dépend entièrement des modèles que vous aurez téléchargés. `data/comfyui/workflows/README.md` explique comment l'exporter depuis l'interface (⚙ → *Enable dev mode* → *Save (API format)*) et où placer les marqueurs. Sans graphe, `/image/generate` renvoie une erreur explicite plutôt qu'un échec obscur.

## 3.6 Les fichiers : le bac à sable comme espace d'échange

Les quatre modalités ont besoin d'un endroit commun où déposer et récupérer des choses. C'est `sandbox/` — mais son rôle est double, et les deux rôles se renforcent :

| Vu comme | Il sert à |
|---|---|
| **Espace d'échange** | déposer un enregistrement à transcrire, récupérer une image générée, laisser un rapport à un agent |
| **Frontière de sécurité** | la **seule** zone écrivable par les agents, garantie par Seatbelt au niveau du noyau (§5.6) |

Ce n'est pas un compromis entre commodité et sécurité : c'est la même décision qui produit les deux. Un chemin unique et étroit est plus simple à utiliser *et* plus simple à défendre.

```
sandbox/in/     ce qu'on donne à la stack     (audio, documents, données)
sandbox/work/   ce qu'elle produit en route   (fichiers intermédiaires)
sandbox/out/    ce qu'on récupère             (transcriptions, images, notes)
```

## 3.7 ⭐ Croiser les ensembles — quatre chaînes de bout en bout

C'est ici que l'architecture se justifie. Aucun de ces scénarios n'est réalisable avec des outils cloisonnés ; tous le sont avec le bus, et **chacun n'utilise que des composants déjà décrits**.

### Chaîne A — De la réunion enregistrée à la note sourcée

```
  reunion.m4a              sandbox/in/
      │
      ▼  POST /audio/transcribe          mlx-audio · Metal · ~1,6 Go
  transcription (texte brut)
      │
      ▼  POST /rag/search                Qdrant + reranking Metal
  les 6 passages du corpus contractuel que la réunion évoque
      │
      ▼  POST /v1/chat/completions       LiteLLM → local-chat (ou cloud-longctx
  note de synthèse citant ses sources     si la transcription dépasse la fenêtre)
      │
      ▼  POST /rag/ingest                la note rejoint le corpus
  ⇒ la prochaine recherche la trouvera
```

**Quatre capacités, trois modalités, une seule clé d'API.** La dernière étape est celle qui compte : le résultat est réinjecté, donc la stack **apprend de son propre travail**.

### Chaîne B — Le rapport illustré, produit pendant la nuit

Un fichier `.json` déposé dans `agents/inbox/` déclenche `launchd` (WatchPaths) :

```json
{
  "task": "Résumer les notes de sandbox/in/, illustrer le résultat",
  "capabilities": ["rag", "fichiers", "image"],
  "model": "local-chat"
}
```

L'agent CrewAI reçoit exactement trois outils — pas de web, pas d'audio : ce dont la tâche a besoin, rien de plus (moindre privilège). Il lit, cherche, rédige, génère l'illustration, écrit dans `outbox/`, **puis s'éteint**. Coût au repos : zéro octet. Coût cloud : au plus l'enveloppe du profil `agent`, après quoi il continue en local.

### Chaîne C — La veille documentaire hebdomadaire

`n8n`, démarré à la demande, sur planification :

```
SearXNG (/web/search) ──▶ filtrage local-fast ──▶ /rag/ingest ──▶ synthèse ──▶ /audio/speak
   sources de la semaine     tri du bruit          mise en corpus    rédaction   version écoutable
```

Le corpus grossit tout seul ; la synthèse est disponible **en texte et en audio**. La même chaîne sans bus demanderait quatre intégrations distinctes dans n8n.

### Chaîne D — La conversation vraiment multimodale

Dans Open WebUI, sans quitter le fil : parler au lieu de taper (STT), joindre une photo d'un schéma (`local-vision`), interroger le corpus (outil `/rag/search` déclaré en serveur OpenAPI), demander une illustration (`/image/generate`), écouter la réponse (TTS).

**Le point important n'est pas la liste** — c'est qu'elle n'a demandé aucune intégration spécifique à Open WebUI. Le bus est déclaré une fois dans `TOOL_SERVER_CONNECTIONS` ; toute capacité ajoutée au bus plus tard y apparaîtra sans reconfiguration.

### Ce que ces quatre chaînes ont en commun

| | |
|---|---|
| **Une seule authentification** | clé LiteLLM pour les jetons, clé du bus pour les capacités. Deux secrets, pas neuf. |
| **Un seul point de journalisation** | tout appel de jeton est compté, quelle que soit la modalité et quel que soit le client. |
| **Une seule frontière de fichiers** | `sandbox/`, imposée applicativement et au niveau du noyau. |
| **Aucune duplication** | le reranking est écrit une fois. AnythingLLM, un agent et n8n exécutent le même code. |
| **Extensible sans rupture** | ajouter une capacité = une route de plus. Aucun client à modifier. |

---

## 3.8 Le corpus documentaire — deux interfaces, deux besoins

Les deux font du RAG. Ils ne répondent pas au même besoin.

| | Open WebUI | AnythingLLM |
|---|---|---|
| Unité de travail | la conversation | le **workspace** |
| Documents | pièces jointes d'un fil | corpus persistant, réutilisable |
| Isolation | par conversation | par workspace : documents, modèle, prompt système, collection vectorielle propres |
| Ingestion | glisser-déposer | **hot directory**, URL, API, connecteurs |
| Cas d'usage | « analyse ce PDF » | « interroge mes 300 contrats » |

La ligne de partage retenue : **Open WebUI pour le dialogue, AnythingLLM pour le corpus.** Un workspace « Juridique » et un workspace « Documentation technique » n'ont aucune raison de partager un index vectoriel ni un prompt système.

> **⚠ Il existe deux chemins d'accès au RAG, et il faut le savoir.** AnythingLLM orchestre son propre pipeline en interne, pour ses workspaces. Le bus (`/rag/search`) en expose un second, identique dans son principe, pour tous les autres clients — agents, n8n, Open WebUI. Les deux frappent le **même Qdrant** et le **même reranker** ; ils diffèrent par le point d'entrée, pas par le moteur.
>
> Ce n'est pas une redondance accidentelle : imposer à AnythingLLM de passer par le bus reviendrait à le forker. **Le coût réel de cette dualité mérite d'être compris précisément, parce qu'il produit la panne la plus silencieuse de la stack.**

L'ingestion est unique : `/rag/ingest` dépose dans la *hot directory*, et c'est **AnythingLLM** qui vectorise — dans la collection de **son workspace**. Le bus, lui, interroge par défaut `${QDRANT_COLLECTION}` (`aistack_documents`). Les deux ne se rencontrent pas d'elles-mêmes.

Si l'on n'y prend pas garde, `/rag/search` fonctionne parfaitement et ne renvoie jamais rien. Pas d'erreur, pas de message : une liste vide, qu'on interprète comme « le corpus ne contient pas la réponse ».

Deux protections, ajoutées précisément pour cela :

- le champ `collection` de `/rag/search` permet de viser explicitement la collection d'un workspace AnythingLLM ;
- `ai-manager.sh doctor bus` affiche l'**existence**, le **nombre de passages** et la **dimension** de la collection interrogée. Une collection absente, vide, ou construite avec un autre modèle d'embedding y apparaît immédiatement — au lieu de se manifester par des résultats décevants qu'on met des semaines à mettre en cause.

## 3.9 Architecture interne d'AnythingLLM — et le port 8888

L'image officielle exécute **deux processus dans un même conteneur** :

```
┌─────────────── conteneur aistack-anythingllm ────────────────┐
│                                                               │
│   ┌──────────────────────┐        ┌───────────────────────┐  │
│   │  Serveur Node.js     │───────▶│  Collector            │  │
│   │  :3001               │  HTTP  │  :8888                │  │
│   │                      │◀───────│                       │  │
│   │  · API et interface  │ texte  │  · PDF, DOCX, PPTX    │  │
│   │  · SQLite (métadonn.)│ découpé│  · HTML, Markdown     │  │
│   │  · orchestration RAG │        │  · transcription audio│  │
│   └──────────┬───────────┘        │  · scraping d'URL     │  │
│              │                    │  · découpage en pass. │  │
│              │                    └───────────┬───────────┘  │
│              │                                │              │
│   PUBLIÉ ────┘                    NON PUBLIÉ ─┘              │
│   127.0.0.1:3001                  interne uniquement          │
└───────────────────────────────────────────────────────────────┘
```

**Le collecteur n'est délibérément pas publié sur l'hôte.** Il n'est appelé que par le serveur, en `127.0.0.1` *à l'intérieur* du conteneur. L'exposer ouvrirait une surface d'attaque — un endpoint acceptant l'upload de fichiers arbitraires — sans aucun bénéfice fonctionnel.

**La hot directory** est le chemin le plus commode pour alimenter un corpus : tout fichier déposé dans `~/ai-stack/data/anythingllm/hotdir/` est détecté, extrait, découpé et vectorisé automatiquement. Un `rsync` nocturne depuis un dossier de travail suffit à maintenir un index à jour.

## 3.10 Qdrant plutôt que Chroma — quatre raisons mesurables

AnythingLLM propose LanceDB (par défaut) et Chroma. La stack impose **Qdrant**.

| | Pourquoi cela compte ici |
|---|---|
| **Filtrage par métadonnées à l'échelle** | Qdrant construit un index sur les charges utiles. « Cherche uniquement dans les contrats de 2024 » reste rapide sur 500 000 vecteurs, là où Chroma dégrade. |
| **Quantification scalaire** | Divise par ~4 l'empreinte mémoire de l'index (`float32` → `int8`) pour une perte de rappel de l'ordre du pour cent. **Sur mémoire unifiée disputée par Metal, c'est décisif.** |
| **Stockage mmap** | Au-delà de `memmap_threshold`, les vecteurs restent sur SSD et sont projetés à la demande. L'index ne « mange » pas la RAM que le GPU réclame. |
| **Écrit en Rust** | Empreinte au repos très faible (~50 Mo), pas de ramasse-miettes qui provoque des pics. |

Configuration retenue (dans `compose.yml`) :

```yaml
QDRANT__STORAGE__OPTIMIZERS__MEMMAP_THRESHOLD_KB: "20000"   # → mmap au-delà de 20 Mo
QDRANT__SERVICE__API_KEY: ${QDRANT_API_KEY}                 # auth obligatoire
QDRANT__SERVICE__ENABLE_STATIC_CONTENT: "false"             # pas d'UI web
```

Qdrant est **exclusivement sur le réseau `backend`**, déclaré `internal: true` : il n'a aucune route vers Internet et n'est pas publié sur l'hôte. C'est une garantie du noyau Linux, pas une règle de pare-feu qu'on peut oublier d'appliquer.

## 3.11 Le pipeline RAG complet

```
┌──────────────────────────────────────────────────────────────────────────┐
│  PHASE 1 · INGESTION                                     hors ligne      │
└──────────────────────────────────────────────────────────────────────────┘

  document (PDF/DOCX/URL)
        │
        ▼
  ┌─────────────┐   extraction du texte, des tableaux, des métadonnées
  │  Collector  │   → OCR si le PDF est une image
  │   :8888     │
  └──────┬──────┘
         ▼
  ┌─────────────────────────────────────────────────────────────┐
  │  DÉCOUPAGE EN PASSAGES         1024 jetons · 20 % de recouvr.│
  │                                                              │
  │  Pourquoi 1024 : assez grand pour qu'un passage porte un     │
  │  raisonnement complet, assez petit pour rester précis.       │
  │  Pourquoi le recouvrement : une phrase coupée au milieu      │
  │  perd son sens dans les deux passages voisins.               │
  └──────┬───────────────────────────────────────────────────────┘
         ▼
  ┌─────────────────────────────────────────────────────────────┐
  │  VECTORISATION            via LiteLLM → alias `local-embed`  │
  │                           → Ollama → bge-m3 sur Metal        │
  │                                                              │
  │  ⚠ Passer par LiteLLM et non par Ollama en direct : une      │
  │  ingestion de 500 pages représente des milliers d'appels.    │
  │  On les compte, on les met en cache, et surtout on           │
  │  GARANTIT qu'ils ne partent pas chez un fournisseur cloud.   │
  └──────┬───────────────────────────────────────────────────────┘
         ▼
  ┌─────────────┐   collection dédiée au workspace
  │   Qdrant    │   1024 dimensions · distance cosinus · quantif. scalaire
  └─────────────┘

┌──────────────────────────────────────────────────────────────────────────┐
│  PHASE 2 · INTERROGATION                                  en ligne       │
└──────────────────────────────────────────────────────────────────────────┘

  question de l'utilisateur
        │
        ▼
  ┌─────────────────────────────────────────────────────────────┐
  │  ÉTAGE 1 · RECHERCHE VECTORISÉE            top 30–50         │
  │                                                              │
  │  Bi-encodeur : la question et les passages sont vectorisés   │
  │  SÉPARÉMENT, puis comparés par similarité cosinus.           │
  │  Rapide (les vecteurs de documents sont pré-calculés)        │
  │  mais grossier : le modèle n'a jamais « vu » la question     │
  │  et le passage ensemble.                                     │
  │                                                              │
  │  ⇒ On récupère LARGE, quitte à ramasser du bruit.            │
  └──────┬───────────────────────────────────────────────────────┘
         ▼
  ┌─────────────────────────────────────────────────────────────┐
  │  ÉTAGE 2 · RERANKING                       top 30 → top 6    │
  │  llama-server --reranking · Metal · :8082                    │
  │                                                              │
  │  Cross-encodeur : la paire (question, passage) traverse le   │
  │  modèle ENSEMBLE. Bien plus précis — impossible à            │
  │  pré-calculer, il faut un passage par candidat.              │
  │                                                              │
  │  ⭐ C'EST LE MEILLEUR RAPPORT QUALITÉ/EFFORT DU PIPELINE.     │
  │  Souvent plus rentable que de passer à un modèle de          │
  │  génération plus gros : ~700 Mo de mémoire, ~200 ms sur 30   │
  │  passages en Metal.                                           │
  └──────┬───────────────────────────────────────────────────────┘
         ▼
  ┌─────────────────────────────────────────────────────────────┐
  │  ÉTAGE 3 · GÉNÉRATION              LiteLLM → `local-chat`    │
  │                                                              │
  │  6 passages ≈ 6 000 jetons de contexte au lieu de 30 000.    │
  │  Conséquences directes :                                     │
  │    · prefill 6 fois plus court (15 s → 2,5 s)                │
  │    · pas de dépassement de fenêtre → pas de bascule cloud    │
  │    · moins de bruit → moins d'hallucinations                 │
  └──────┬───────────────────────────────────────────────────────┘
         ▼
  réponse sourcée
```

## 3.12 Stratégie d'embeddings

**Modèle retenu : `bge-m3`** (1024 dimensions).

| Critère | Pourquoi ce modèle |
|---|---|
| **Multilingue** | Traite le français nativement, sans dégradation face à l'anglais. Un modèle anglophone sur un corpus français perd 15 à 25 % de rappel. |
| **8 192 jetons par passage** | Permet des passages longs sans troncature — la plupart des modèles d'embedding plafonnent à 512. |
| **1024 dimensions** | Compromis : 1536 ou 3072 dimensions coûtent proportionnellement plus de RAM d'index pour un gain marginal sur un corpus personnel. |
| **Fonctionne sur Metal via Ollama** | Vectorisation d'un passage en quelques millisecondes. |

> **⚠ La dimension est un engagement irréversible.** `OLLAMA_MODEL_EMBED_DIM` **doit** correspondre à la configuration de la collection Qdrant. Changer de modèle d'embedding impose de **réindexer l'intégralité du corpus** : les vecteurs d'un modèle ne sont pas comparables à ceux d'un autre. Choisissez avant d'ingérer 10 000 documents, pas après.

## 3.13 Reranking sur Metal — mise en œuvre

Ollama **n'expose pas** d'endpoint `/rerank`. La stack utilise `llama-server` en mode `--reranking` :

```bash
llama-server \
  --model data/rerank/bge-reranker-v2-m3-Q8_0.gguf \
  --host 127.0.0.1 --port 8082 \
  --reranking --pooling rank \
  --ctx-size 8192 \
  --n-gpu-layers 99          # 99 = toutes les couches sur le GPU Metal
```

Il est déclaré dans LiteLLM sous l'alias `local-rerank`, via le provider `infinity/` qui parle le dialecte `/rerank` standard (question + documents → scores).

> **Cette intégration doit être validée, pas supposée.** Les schémas de requête/réponse de `llama-server` et d'Infinity sont proches mais pas garantis identiques dans le temps. `ai-manager.sh doctor rerank` effectue un appel réel et affiche le résultat. En cas d'échec, la marche à suivre est documentée : retirer l'entrée `local-rerank` de `config.yaml` et appeler `llama-server` directement depuis la couche RAG via `RERANK_URL_FROM_HOST`.

**Coût mémoire du reranking :** ~700 Mo pour le modèle, ~200 ms pour scorer 30 passages sur Metal. À comparer au gain : un contexte divisé par six à l'étage de génération.

## 3.14 Réglages recommandés par type de corpus

| Corpus | Taille de passage | Recouvrement | Top-K vectoriel | Top-N après rerank |
|---|---|---|---|---|
| Documentation technique | 1024 | 15 % | 40 | 6 |
| Contrats, textes juridiques | 1536 | 25 % | 50 | 8 |
| Notes personnelles, courriels | 512 | 10 % | 30 | 5 |
| Code source | 768 | 0 % (par fonction) | 40 | 8 |
| Articles de presse | 1024 | 20 % | 30 | 5 |

Les corpus juridiques justifient des passages plus longs et un recouvrement plus large : une clause contractuelle perd son sens si on la sépare de sa condition d'application.

---

<a name="section-4"></a>
# Section 4 — Configuration LiteLLM et garde-fou financier

Le fichier complet et commenté est `conf/litellm/config.yaml`. Cette section expose la **logique** qu'il implémente.

## 4.1 Le principe des alias fonctionnels

Aucun client ne connaît le nom d'un modèle réel. Ils ne manipulent que des **alias fonctionnels** :

```
    CLIENT                    LITELLM                     BACKEND RÉEL
  ────────────              ───────────                 ───────────────
  "local-chat"     ──────▶  alias public       ──────▶  ollama_chat/qwen3.5:9b
  "local-embed"    ──────▶  alias public       ──────▶  ollama/bge-m3
  "local-stt"      ──────▶  alias public       ──────▶  mlx-audio /transcriptions
  "local-tts"      ──────▶  alias public       ──────▶  mlx-audio /speech

  "cloud-smart"    ──────▶  alias public   ──┬──▶  openrouter/anthropic/…   (9)
                            = GROUPE DE      └──▶  aiml/gpt-4o              (1)
                              DÉPLOIEMENTS
```

**Dix-neuf alias couvrent l'ensemble des modalités** : six de conversation (`local-fast`, `local-chat`, `local-smart`, `local-moe`, `local-code`, `mlx-fast`), un de vision (`local-vision`), deux de traitement documentaire (`local-embed`, `local-rerank`), deux d'audio (`local-stt`, `local-tts`) et **huit voies cloud** (`cloud-smart`, `cloud-cheap`, `cloud-longctx`, `cloud-vision`, `cloud-turbo`, `cloud-open`, `cloud-lab`, `cloud-enterprise`). Un client qui connaît ces dix-neuf noms sait tout faire ; il n'a jamais besoin de connaître une URL de moteur, ni même le nom d'un fournisseur.

### Un alias n'est pas un modèle : c'est un groupe de déploiements

C'est l'évolution majeure de la version 1.4, et elle ne change **rien** côté client — ce qui est précisément l'intérêt.

Plusieurs entrées de `model_list` peuvent partager le même `model_name`. LiteLLM les traite alors comme un **groupe**, répartit la charge entre elles selon les poids déclarés, et — c'est le point important — **réessaie sur les pairs du groupe avant de descendre dans les chaînes de repli**. Le repli vers un modèle local ne survient donc que si *tous* les fournisseurs d'une voie sont tombés en même temps.

```
     Le client demande « cloud-smart ».
     Il ne sait pas, et n'a pas à savoir, qui répond.

         ┌───────────────────────────────────────────────────┐
         │  1.  tirage pondéré dans le groupe                │
         │      OpenRouter (poids 9)  ·  AI/ML API (poids 1) │
         ├───────────────────────────────────────────────────┤
         │  2.  échec ?  → l'autre pair du groupe            │
         ├───────────────────────────────────────────────────┤
         │  3.  tous les pairs tombés ?  → fallbacks (§4.4)  │
         │      c'est-à-dire vers un modèle LOCAL            │
         └───────────────────────────────────────────────────┘
```

**Pourquoi un poids de 1 sur le second fournisseur plutôt que 0 ?** Parce qu'une voie de secours qu'on n'exerce jamais est une voie dont on découvre la panne le jour où on en a besoin : clé expirée, quota épuisé, compte suspendu. Un appel sur dix suffit à le détecter immédiatement, pour une fraction négligeable de la facture. C'est le même raisonnement qu'un groupe électrogène qu'on fait tourner une fois par mois.

**Le bénéfice est concret.** Changer le modèle de conversation par défaut se fait en éditant **une ligne** de `.env` :

```bash
OLLAMA_MODEL_CHAT="qwen3.5:9b"    →     OLLAMA_MODEL_CHAT="qwen3.5:27b"
ai-manager.sh restart litellm
```

Open WebUI, AnythingLLM, n8n et les agents suivent instantanément. Sans alias, il faudrait modifier quatre configurations et redémarrer quatre services.

**Le catalogue complet des alias** est en tête de `config.yaml`. Les identifiants réels vivent dans `.env` (sections 5bis et 5ter), jamais dans le YAML — **à une exception près, documentée au §4.2, et c'est la seule de toute la stack** : les prix.

## 4.2 Le cloud n'est pas un secours : c'est la seconde voie

C'est le point de doctrine le plus structurant de l'architecture, et celui qu'on rate le plus souvent en montant une stack locale.

**Local et cloud ne s'opposent pas — ils ne savent pas faire les mêmes choses.** On choisit la voie qui convient à la tâche, pas celle qui reste après une panne.

| Ce que le **local** fait mieux | Ce que le **cloud** fait mieux |
|---|---|
| Confidentialité absolue — rien ne sort | Raisonnement lourd, au-delà d'un 32B Q4 |
| Coût nul, volume illimité | Contexte au-delà de 128k jetons |
| Latence stable, fonctionne hors-ligne | Multimodal avancé (documents scannés denses) |
| Aucune dépendance externe | Fraîcheur des connaissances |

**Et surtout, l'argument qui vaut spécifiquement sur cette machine :**

> Un appel cloud **ne consomme aucune mémoire unifiée**. Pendant qu'un 32B local immobilise 23 Go et occupe le GPU, un appel cloud simultané coûte 0 Go et ne bloque rien.

Cela change la nature de la relation entre les deux voies. Deux modèles locaux se disputent la même ressource — c'est un arbitrage, et l'un des deux perd. Un modèle local et un modèle cloud travaillent **en parallèle** : un agent traite un lot en tâche de fond sur le cloud pendant que l'humain garde le GPU pour sa conversation. C'est une capacité que le tout-local ne peut pas offrir, quelle que soit la quantité de RAM installée.

### Neuf fournisseurs, huit voies — et pourquoi les recouvrements ne posent aucun problème

La version 1.4 ouvre huit portes d'entrée supplémentaires. La question légitime, en les ajoutant, est : *ne sont-ce pas neuf façons de faire la même chose ?*

Non — et il faut distinguer deux niveaux, parce que la réponse n'est pas la même.

**Au niveau des CATALOGUES, les recouvrements sont massifs et assumés.** Le même Llama 3.3 70B est servi par Groq, Cerebras, Together, DeepInfra, Hugging Face et OpenRouter. C'est normal : ce sont des hébergeurs de modèles ouverts. Chercher à les dédoublonner serait une perte de temps.

**Au niveau des CAPACITÉS, il n'y a presque aucun recouvrement** — et c'est là que se joue l'intérêt réel :

| Voie | Ce qu'elle apporte que les autres n'ont pas | Fournisseurs |
|---|---|---|
| `cloud-smart` · `cloud-cheap`<br>`cloud-longctx` · `cloud-vision` | **L'étendue.** Une clé, une facture, des centaines de modèles propriétaires et ouverts. Le socle généraliste. | OpenRouter · AI/ML API |
| `cloud-turbo` | **La vitesse.** Plus de 500 jetons/seconde, grâce à du silicium conçu pour l'inférence (LPU, Wafer-Scale Engine). Hors d'atteinte de tout GPU généraliste — et *a fortiori* d'un M4 Pro, borné à 273 Go/s de bande passante mémoire. | Groq · Cerebras |
| `cloud-open` | **La profondeur.** Les centaines de dérivés « fine-tunés » par la communauté, qu'aucun courtier généraliste ne référence. Sur une tâche étroite, un 8B affiné pour elle bat souvent un 70B généraliste. | Together AI · DeepInfra |
| `cloud-lab` | **La fraîcheur.** Le modèle publié ce matin, servi ce matin — avant que quiconque l'ait empaqueté. | Hugging Face |
| `cloud-enterprise` | **L'exclusivité et le cadre.** Les gammes Nova et Titan ne sortent pas de Bedrock, certaines versions professionnelles de Gemini ne sortent pas de Vertex. S'y ajoute le contrat : résidence des données par région, non-réutilisation des prompts. | AWS Bedrock · Google Vertex AI |

**Et surtout : le recouvrement des catalogues ne crée aucun risque financier**, pour une raison structurelle qui mérite d'être explicitée, parce qu'elle est contre-intuitive.

> Une enveloppe (`model_max_budget`) est libellée **en dollars**, jamais en jetons.
>
> Quand deux fournisseurs aux tarifs différents se partagent un alias, le fournisseur qui répond change donc **combien de jetons on obtient** pour l'enveloppe — **jamais combien on paie**. Le plafond tient dans tous les cas de figure.

C'est ce qui autorise à ouvrir largement : on peut ajouter autant de fournisseurs qu'on veut sur un alias sans jamais recalculer un budget. **À une condition, et c'est la contrepartie exacte de cette liberté** : que LiteLLM connaisse le prix de chaque appel.

### La seule valeur écrite en dur de toute la stack — et pourquoi

Le principe n°5 (« une seule source de vérité ») veut que rien ne soit codé en dur. Les prix des fournisseurs cloud sont la seule exception de tout le projet. Elle est délibérée, et la ligne de raisonnement est la suivante.

**Ce que fait LiteLLM quand il ne connaît pas le prix d'un modèle : il n'échoue pas. Il enregistre la dépense à zéro.**

Les conséquences s'enchaînent en silence : l'enveloppe du client ne descend jamais → `budget_fallbacks` ne se déclenche jamais → le garde-fou global n'est jamais atteint → `ai-manager.sh budget` affiche 0,00 $ pendant que le fournisseur facture. **Un modèle sans prix déclaré est un modèle à budget illimité, et rien ne le signale.** C'est le seul chemin, dans cette architecture, vers une dépense non maîtrisée.

Il faut donc déclarer le prix de tout déploiement qui ne rapporte pas lui-même son coût — c'est-à-dire tous, sauf OpenRouter.

> **Correction v1.8 — pourquoi OpenRouter fait exception.** Jusqu'en v1.7, cette page affirmait que « LiteLLM connaît la grille d'OpenRouter ». C'est faux : la grille embarquée de LiteLLM 1.112 ne contient que 21 modèles OpenRouter, et **aucun** de ceux de la stack — ni ceux de la v1.7, ni ceux de la v1.8. La dépense est pourtant juste, pour une autre raison : LiteLLM demande d'office à OpenRouter son coût réel (`usage: {include: true}`) et enregistre le `usage.cost` renvoyé, en streaming comme sans. Déclarer un prix à la main **remplacerait** ce coût exact par une estimation — vérifié. La règle était bonne, sa justification ne l'était pas ; elle est désormais **un test** (`tests/integration/test_litellm_routing.py`) qui simule OpenRouter et échoue si une version future de LiteLLM cesse de compter ce coût, avant qu'elle n'arrive sur le Mac.

**Pourquoi pas dans `.env`, alors ?** Parce que la substitution `os.environ/` de LiteLLM ne s'applique qu'aux clés de `litellm_params`. Elle **ne descend pas** dans `model_info`, où vivent les prix. Écrire `input_cost_per_token: os.environ/PRIX` y déposerait la chaîne littérale `« os.environ/PRIX »` dans un champ numérique : le calcul de coût échouerait — et, comme ci-dessus, **silencieusement**. On retomberait exactement sur le scénario que l'on cherche à éviter.

Un prix est donc, ici et seulement ici, une valeur littérale dans `config.yaml`. C'est le seul endroit de toute la stack où le nombre en dur est le choix **sûr**.

**Deux garde-fous compensent cette entorse :**

```bash
ai-manager.sh cloud pricing     # tarifs déclarés, déploiement par déploiement
                                # → sortie en erreur si un prix manque
ai-manager.sh doctor cloud      # même contrôle, intégré au diagnostic général
```

**Et les valeurs sont volontairement majorées.** Les deux erreurs possibles ne coûtent pas la même chose :

| Erreur | Effet | Visibilité |
|---|---|---|
| Prix **surestimé** | L'enveloppe s'épuise plus tôt qu'en réalité → bascule en local plus tôt que nécessaire | Immédiate, gratuite, réversible |
| Prix **sous-estimé** | On dépense plus que ce que le compteur affiche | **Aucune, jusqu'à la facture** |

En cas de doute, on arrondit vers le haut. Après un mois d'usage réel, on compare le relevé du fournisseur au compteur de la stack et on ajuste.

## 4.3 Le plafond est piloté par le client

Si le cloud est une voie de première classe, la question n'est plus « comment le rationner » mais « comment l'ouvrir largement sans risque ». La réponse tient en deux champs posés sur **chaque clé virtuelle**, donc sur **chaque client**.

```json
{
  "model_max_budget": {
    "cloud-smart":   {"budget_limit": 6.0, "time_period": "30d"},
    "cloud-longctx": {"budget_limit": 3.0, "time_period": "30d"}
  },
  "budget_fallbacks": {
    "cloud-smart":   ["local-smart", "local-moe"],
    "cloud-longctx": ["local-moe"]
  }
}
```

| Champ | Rôle |
|---|---|
| `model_max_budget` | ⭐ **Le pilote.** Une enveloppe par modèle cloud **et par client**. Ce n'est pas un budget commun qu'on se dispute : chacun a le sien. |
| `budget_fallbacks` | ⭐ **La dégradation.** Enveloppe épuisée → la requête part vers l'équivalent **local** au lieu de renvoyer une erreur. La dépense est imputée au modèle de repli, donc à zéro. |
| `rpm_limit` | Limite de débit. Un agent qui boucle est d'abord un problème de **débit**, pas de budget : le brider à 30 requêtes/minute l'arrête avant toute dépense. |
| `models` | La liste des alias autorisés — locaux **et** cloud, sans hiérarchie entre les deux. |

**Ce que cela change concrètement.** Le pire scénario n'est plus une facture imprévue : c'est un **retour silencieux au 100 % local**. Le service ne s'interrompt jamais, il se dégrade en capacité. C'est précisément ce qui autorise à donner du cloud à tous les clients, agents autonomes compris.

### La matrice

Cinq profils, un par client réel. La colonne **Modalités** est la lecture qui compte pour une stack multi-usage : elle dit ce que chaque client sait *faire*, pas seulement ce qu'il a le droit de dépenser.

| Profil | Voies locales | Modalités | Voies cloud (enveloppe / 30 j) | Total | RPM |
|---|---|---|---|---|---|
| **`chat`**<br>Open WebUI | tous les `local-*`,<br>`mlx-fast` | texte · image · **audio ⇄** · RAG | **les huit voies**<br>`cloud-smart` 6 $ · `cloud-longctx` 3 $<br>`cloud-cheap` 2 $ · `cloud-vision` 2 $<br>`cloud-turbo` 2 $ · `cloud-enterprise` 1,5 $<br>`cloud-open` 1,5 $ · `cloud-lab` 1 $ | 19 $ | 600 |
| **`bus`**<br>ai-bus | `local-fast`, `local-chat`,<br>`local-embed`, `local-rerank`,<br>`local-vision`, `local-stt`, `local-tts` | texte · image · **audio ⇄** · RAG | `cloud-longctx` 2 $ · `cloud-turbo` 1 $ | 3 $ | 300 |
| **`rag`**<br>AnythingLLM | `local-chat`, `local-moe`,<br>`local-embed`, `local-rerank`,<br>`local-vision`, `local-stt` | texte · image · audio → | `cloud-longctx` 4 $ · `cloud-smart` 2 $<br>`cloud-open` 1 $ | 7 $ | 120 |
| **`agent`**<br>CrewAI | `local-fast`, `local-chat`,<br>`local-code`, `local-embed`,<br>`local-rerank`, `local-vision`,<br>`local-stt`, `local-tts` | texte · image · **audio ⇄** · RAG | `cloud-cheap` 1,5 $ · `cloud-smart` 1,5 $<br>`cloud-turbo` 1 $ | 4 $ | 30 |
| **`automation`**<br>n8n | `local-fast`, `local-chat`,<br>`local-embed`, `local-rerank`,<br>`local-stt` | texte · audio → · RAG | `cloud-cheap` 3 $ · `cloud-turbo` 1 $ | 4 $ | 60 |

**Chaque client reçoit du cloud ce qui sert son rôle**, pas une part d'un gâteau commun :

**`bus`** est le profil au débit le plus large (300 rpm) et à l'enveloppe cloud la plus étroite (2 $). Ce n'est pas une contradiction : il travaille pour *tous les autres* — chaque ingestion passe par ses embeddings, chaque recherche par son reranking — donc un volume d'appels très élevé, mais **presque exclusivement local, donc gratuit**. Sa seule enveloppe cloud est le long contexte : résumer d'un bloc un document que le local ne peut pas ingérer entièrement.

**`rag`** reçoit la plus grosse enveloppe long-contexte de la matrice. C'est sa vraie valeur ajoutée : analyser 200 pages d'un coup, ce qu'aucun modèle local de cette machine ne sait faire. Lui refuser cette voie, c'est amputer la fonction même du composant.

**`agent`** a désormais un accès cloud **réel** — c'est le changement le plus notable par rapport à une approche « aucun cloud pour les agents ». La protection n'est pas l'interdiction, c'est la combinaison enveloppe serrée + dégradation + limite de débit. Une boucle folle consomme 1,5 $ en quelques minutes, puis **l'agent continue de tourner en local** : sans facture, sans erreur, sans intervention. C'est à la fois plus utile qu'un blocage et plus sûr qu'une enveloppe large sans dégradation.

**`chat`** garde l'enveloppe la plus large parce qu'un humain voit ce qui se passe en direct et ferme l'onglet si la réponse part de travers.

#### La distribution des quatre nouvelles voies — ce qui est refusé compte autant que ce qui est accordé

Les voies ouvertes en v1.4 ne sont **pas** distribuées uniformément. Chaque client reçoit celles qui servent son métier, et seulement celles-là.

| | `turbo` | `open` | `lab` | `enterprise` | Le raisonnement |
|---|:-:|:-:|:-:|:-:|---|
| `chat` | ✅ | ✅ | ✅ | ✅ | Le siège de l'exploration. Un humain compare, essaie, juge. C'est le seul poste où « essayer pour voir » est un usage légitime. |
| `bus` | ✅ | — | — | — | De l'infrastructure : beaucoup d'appels, tous petits, où seul le débit compte. Un composant dont le comportement change parce qu'un modèle expérimental a été mis à jour en amont est un composant dont on ne peut plus interpréter les sorties. |
| `rag` | — | ✅ | — | — | Les dérivés open-source affinés pour l'extraction et le résumé sont son travail de fond. Pas de `turbo` : une ingestion n'attend personne. **Pas de `lab` : une chaîne RAG doit être reproductible** — réindexer le même corpus dans deux mois doit donner le même résultat. |
| `agent` | ✅ | — | — | — | Un agent enchaîne 30 à 40 appels pour une tâche. À 30 jetons/s il est inutilisable ; à 500, il devient interactif. **Ni `lab` ni `enterprise` : personne ne le regarde travailler**, et un processus non surveillé ne doit ni explorer des modèles instables, ni consommer les tarifs les plus élevés. |
| `automation` | ✅ | — | — | — | Un workflow déclenché par un webhook fait attendre quelque chose à l'autre bout : sa latence est visible de l'extérieur. |

Et ce qui n'a pas changé : **chacune de ces enveloppes est adossée à un repli vers un modèle local.** Épuiser `cloud-turbo` ne casse aucun agent — cela le ralentit. C'est toute la différence entre un plafond et un interrupteur.

**Révocation d'urgence** — fuite de clé, agent devenu erratique :

```bash
ai-manager.sh keys revoke agent
```

Seul ce profil est coupé. Le reste de la stack continue de fonctionner.

## 4.4 Les chaînes de repli de panne — symétriques

⚠ **Deux mécanismes distincts, à ne pas confondre :**

| | Déclencheur | Où c'est déclaré |
|---|---|---|
| `fallbacks` | **Panne technique** : timeout, 5xx, modèle en cours de chargement, fournisseur indisponible | `config.yaml`, `router_settings` |
| `budget_fallbacks` | **Épuisement économique** : l'enveloppe du client sur ce modèle est consommée | sur la clé virtuelle (§4.3) |

Les deux voies étant de premier rang, les replis de panne sont **symétriques** : le cloud secourt le local, et le local secourt le cloud.

```yaml
fallbacks:
  # Voie locale en panne → autre local, puis équivalent cloud
  - local-fast:    ["local-chat", "cloud-cheap"]
  - local-chat:    ["local-moe",  "cloud-cheap"]
  - local-moe:     ["local-chat", "cloud-cheap"]
  - local-smart:   ["local-moe",  "cloud-smart"]
  - local-code:    ["local-chat", "cloud-smart"]
  - local-vision:  ["cloud-vision"]
  - mlx-fast:      ["local-chat"]
  # Voie cloud en panne → équivalent local (symétrie)
  - cloud-cheap:   ["local-chat"]
  - cloud-smart:   ["local-smart", "local-moe"]
  - cloud-longctx: ["local-moe"]
  - cloud-vision:  ["local-vision"]
  # Les quatre voies spécialisées (v1.4) replient vers l'équivalent local
  # le plus proche de leur RAISON D'ÊTRE :
  - cloud-turbo:      ["local-fast", "local-chat"]    # on perd le débit,
                                                      # on garde la réactivité
  - cloud-open:       ["local-chat"]                  # le généraliste remplace
                                                      # le spécialisé
  - cloud-lab:        ["local-chat"]                  # un modèle expérimental
                                                      # indisponible n'est pas
                                                      # une urgence
  - cloud-enterprise: ["local-smart", "local-moe"]    # voie du raisonnement
                                                      # soigné → le plus
                                                      # capable des locaux
```

**⚠ Un cloud ne replie jamais sur un autre cloud.** Une cascade entre modèles payants est le meilleur moyen de multiplier une facture par trois sans s'en apercevoir : la sortie de secours d'un modèle payant est toujours un modèle gratuit.

**⚠ `local-stt`, `local-tts`, `local-embed` et `local-rerank` n'ont délibérément aucun repli.** Il n'existe pas d'équivalent qui préserve les propriétés attendues :

| Alias | Pourquoi aucun repli |
|---|---|
| `local-embed` | Les vecteurs d'un autre modèle ne sont **pas comparables** à ceux déjà indexés. Un repli produirait des résultats silencieusement faux — bien pire qu'une erreur. |
| `local-rerank` | Un repli renverrait les passages **non reclassés**, en dégradant la qualité sans le signaler. Mieux vaut une erreur explicite que le pipeline pense avoir reranké. |
| `local-stt` / `local-tts` | Le seul repli possible serait un service cloud, donc **l'envoi d'un enregistrement vocal chez un tiers** — exactement ce que cette architecture existe pour éviter. |

Dans ces quatre cas, l'échec est explicite et `ai-manager.sh doctor` indique quel moteur démarrer. C'est le seul endroit de la stack où l'on préfère une panne visible à une dégradation silencieuse.

Deux autres types de repli existent, pour des situations différentes :

| Type | Déclencheur | Comportement |
|---|---|---|
| `context_window_fallbacks` | la requête **dépasse** la fenêtre du modèle | va **directement** vers un modèle à long contexte — réessayer localement serait absurde |
| `content_policy_fallbacks` | refus de contenu | bascule vers un modèle aux règles différentes |

## 4.5 Le dispositif financier complet — cinq niveaux

**Avant de lire les cinq niveaux, l'hypothèse sur laquelle ils reposent tous.**

```
╔═══════════════════════════════════════════════════════════════════════════╗
║  NIVEAU −1 · LE PRIX EST-IL SEULEMENT CONNU ?          ⚠ LE PRÉALABLE     ║
║                                                                           ║
║  Les cinq niveaux ci-dessous comptent tous des DOLLARS. Ils supposent     ║
║  donc que LiteLLM sait ce que coûte l'appel qu'il vient de passer.        ║
║                                                                           ║
║  Quand il l'ignore, il n'échoue pas : il compte ZÉRO. L'enveloppe ne      ║
║  descend jamais, la dégradation ne se déclenche jamais, le garde-fou      ║
║  n'est jamais atteint. Les cinq niveaux restent en place et ne servent    ║
║  plus à rien — sans le moindre message.                                   ║
║                                                                           ║
║  C'est le SEUL chemin vers une dépense non maîtrisée dans cette           ║
║  architecture, et il est entièrement silencieux. D'où :                   ║
║      · un prix littéral sur tout déploiement hors OpenRouter (§4.2)       ║
║      · `ai-manager.sh cloud pricing`  → sort en erreur s'il en manque un  ║
║      · `ai-manager.sh doctor cloud`   → même contrôle, dans le diagnostic ║
╚═══════════════════════════════════════════════════════════════════════════╝
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│  NIVEAU 0 · LE PLAFOND DE SORTIE (max_tokens)     ⭐ AGIT PENDANT L'APPEL │
│                                                                          │
│  Un jeton produit coûte 3 à 5 fois un jeton lu. Tous les autres niveaux   │
│  se CONSTATENT après coup ; celui-ci tronque la réponse sur-le-champ      │
│  (finish_reason: "length"), ce qui se voit immédiatement.                │
│                                                                          │
│  Sans lui, un modèle qui ne s'arrête pas — boucle de répétition, JSON     │
│  jamais refermé — n'était borné par RIEN.                                │
└──────────────────────────────────────────────────────────────────────────┘
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│  NIVEAU 1 · LE CACHE VALKEY                              coût évité      │
│                                                                          │
│  Deux appels strictement identiques ne sont facturés qu'une fois.        │
│  En usage agentique (relances, boucles, retries), le taux de succès      │
│  dépasse souvent 20 %. La défense la moins visible et la plus rentable : │
│  elle agit avant même que le compteur ne tourne. TTL 24 h.               │
└──────────────────────────────────────────────────────────────────────────┘
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│  NIVEAU 2 · LES DEUX LIMITES DE DÉBIT                 anti-emballement   │
│            rpm_limit  ·  tpm_limit                                       │
│                                                                          │
│  `rpm` compte des REQUÊTES, `tpm` compte des JETONS. Les deux sont       │
│  nécessaires, parce qu'ils arrêtent deux pannes différentes :            │
│     · rpm arrête une BOUCLE  (beaucoup d'appels, chacun petit)           │
│     · tpm arrête une FUITE   (peu d'appels, chacun énorme)               │
│                                                                          │
│  Un agent bridé à 30 requêtes/minute qui envoie 100 000 jetons à chaque  │
│  fois reste ruineux : c'est précisément ce que `rpm` seul ne voyait pas. │
└──────────────────────────────────────────────────────────────────────────┘
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│  NIVEAU 3 · L'ENVELOPPE PAR MODÈLE ET PAR CLIENT       ⭐ LE PILOTE       │
│            model_max_budget + budget_fallbacks                           │
│                                                                          │
│  Chaque client a SON enveloppe sur CHAQUE modèle cloud. À l'épuisement,  │
│  la requête bascule automatiquement vers l'équivalent local.             │
│                                                                          │
│  ⭐ CONSÉQUENCE : dépasser son enveloppe n'est PAS un incident. C'est un  │
│  changement de voie, silencieux et gratuit. C'est ce qui permet          │
│  d'ouvrir le cloud largement à tous les clients — agents compris.        │
└──────────────────────────────────────────────────────────────────────────┘
                                    ▼
┌──────────────────────────────────────────────────────────────────────────┐
│  NIVEAU 4 · LE GARDE-FOU GLOBAL                          45 $ / 30 j     │
│                                                                          │
│  Disjoncteur, pas thermostat. Il DOIT rester au-dessus de la somme des   │
│  plafonds par clé (37 $ sur cinq profils), sinon il court-circuite la     │
│  logique par client et rend les enveloppes illisibles.                   │
│                                                                          │
│  ⚠ Il est passé de 35 $ à 45 $ en v1.4, et ce n'est PAS une autorisation │
│    de dépenser davantage : la dépense maximale réelle reste la SOMME des │
│    enveloppes (37 $), aucune clé ne pouvant dépasser la sienne. Le       │
│    garde-fou a suivi mécaniquement pour rester au-dessus. Contrainte     │
│    arithmétique, pas arbitrage. Pour dépenser moins : baisser les        │
│    enveloppes du niveau 3, jamais relever ni abaisser ce nombre.         │
│                                                                          │
│  `ai-manager.sh budget` vérifie cette inégalité à chaque appel et le     │
│  signale — c'est la seule incohérence de la matrice qui ne se voit pas   │
│  à l'œil nu.                                                             │
│                                                                          │
│  S'il se déclenche un jour, ce n'est pas lui qu'il faut relever : ce     │
│  sont les enveloppes du niveau 3 qui sont mal dimensionnées.             │
└──────────────────────────────────────────────────────────────────────────┘
```

**Le détail qui rend tout le dispositif lisible** : les modèles locaux sont déclarés avec `input_cost_per_token: 0.0` — une déclaration explicite, et non une absence de prix, dont on vient de voir qu'elle produirait exactement le même 0,00 $ à l'affichage pour une raison radicalement différente. Conséquence directe sur le tableau de bord — toute ligne à 0,00 $ est un calcul local, toute ligne strictement positive est une sortie cloud. On lit sa consommation d'un coup d'œil, sans interprétation.

```bash
ai-manager.sh budget
# → plafond total par client
# → ENVELOPPES PAR MODÈLE CLOUD   ← le tableau qui compte
# → garde-fou global
# → cohérence : somme des plafonds < garde-fou ?

ai-manager.sh cloud pricing
# → tarif déclaré de chaque déploiement payant
# → ERREUR si l'un d'eux n'en a pas   ← le contrôle du niveau −1
```

> **Note de version.** `model_max_budget` et `budget_fallbacks` sont des champs relativement récents de LiteLLM. `ai-manager.sh keys bootstrap` détecte une version qui ne les accepterait pas et le signale explicitement, plutôt que de laisser croire que le plafond par client est en place — dans ce cas seul `max_budget` (le plafond total de la clé) s'applique, sans enveloppe par modèle ni dégradation automatique.

## 4.6 Réglages de fiabilité

| Réglage | Valeur | Pourquoi |
|---|---|---|
| `drop_params: true` | activé | Les clients envoient parfois des paramètres qu'un modèle local ignore (`logit_bias`, `seed`). Sans cette option, l'appel échoue en 400. **Indispensable dans une stack hétérogène.** |
| `num_retries: 2` | 2 | Au-delà, c'est au repli de prendre le relais, pas à l'acharnement sur un backend défaillant. |
| `allowed_fails: 2` + `cooldown_time: 60` | — | Après 2 échecs, un backend est retiré 60 s. Évite de marteler un Ollama en train de charger 40 Go. |
| `routing_strategy: simple-shuffle` | v1.4 | Répartition **déclarée** entre les déploiements d'un même alias, par le champ `weight`. A remplacé `latency-based-routing` pour deux raisons cumulées. **(a)** Ce réglage était jusque-là *inerte* : une stratégie ne s'applique qu'à un groupe, et aucun alias n'avait plus d'un déploiement avant la v1.4 — `mlx-fast` et `local-chat` sont deux alias distincts, pas deux membres d'un groupe. L'arbitrage MLX/Ollama qu'il était censé produire ne pouvait pas se produire. **(b)** `latency-based-routing` ignore `weight` (le mot n'apparaît pas dans `router_strategy/lowest_latency.py`) : impossible d'y exprimer « OpenRouter porte le trafic, le pair reste chaud ». Et surtout, arbitrer deux fournisseurs **payants** au chronomètre, c'est choisir en ignorant le prix — l'inverse de ce que veut une stack pilotée par le coût. La vitesse n'est pas perdue : elle est devenue un **alias** (`cloud-turbo`), donc un choix explicite du client au lieu d'un effet de bord du routage. |
| `enable_pre_call_checks: true` | activé | Écarte en amont un backend dont la fenêtre est trop petite, au lieu d'attendre son erreur. |
| `turn_off_message_logging: true` | activé | **Confidentialité.** Le coût, le modèle et la latence sont enregistrés ; le contenu des messages ne l'est pas. On garde la comptabilité sans conserver les données. |
| `health_check_interval: 600` | 10 min | Un health check sur un modèle local **déclenche son chargement en mémoire**. Espacer largement est ici une optimisation mémoire, pas une négligence. |

---

## 4.7 Le garde-fou de contexte — ce qui a remplacé Pipelines

Cette section documente un revirement, et le motif qui l'a provoqué.

La stack embarquait un conteneur **Open WebUI Pipelines** exécutant un filtre Python dans le flux de chaque requête. Vérification faite, sa documentation amont est sans ambiguïté :

> *« Pipelines are legacy and are no longer recommended. They predate the in-process Functions (Pipes, Filters, Actions) and Tools system, which now covers the same use cases without running a separate worker container. »*

Le composant a donc été retiré. Mais le porter en Function native aurait reconduit son défaut principal, qui n'était pas technique.

### Ce que le filtre faisait, et ce qu'il ne faisait pas

| Fonction | Sort | Motif |
|---|---|---|
| Troncature d'historique | **déplacée dans LiteLLM** | doit valoir pour tous les clients, pas pour un seul |
| Plafond de volume | **déplacée dans LiteLLM** | idem |
| Rétrogradation des requêtes courtes | **abandonnée** | heuristique fausse — voir ci-dessous |
| Journalisation de la réponse | **supprimée** | LiteLLM enregistre déjà coût, modèle et latence |

**La rétrogradation ne faisait pas ce que son nom annonçait.** Le fichier s'appelait `budget_guard_filter` ; sa condition de déclenchement était `original_model.startswith("local-")`, ce qui l'empêchait de se déclencher sur un modèle cloud. Elle n'a donc jamais eu le moindre effet sur la facture. Son bénéfice réel — latence et mémoire — était légitime, mais un garde-fou qu'on croit financier alors qu'il ne l'est pas est plus dangereux qu'un garde-fou absent.

Second défaut, de conception : la décision ne regardait que **la longueur du dernier message utilisateur**. Dans une conversation, « et pourquoi ? » fait quinze caractères et appelle le modèle le plus capable. L'heuristique rétrogradait précisément sur les questions de relance — celles qui dépendent le plus du contexte accumulé.

### Le vrai risque, et pourquoi il fallait le déplacer

Le garde-fou protégeait Open WebUI. Or les clients qui accumulent du contexte sans qu'un humain regarde sont les autres : un agent CrewAI qui boucle, un workflow n8n qui empile des documents, le bus qui ingère 500 pages. **Il était posé au seul endroit où quelqu'un pouvait fermer l'onglet.**

Dans LiteLLM, il couvre les cinq clients — parce qu'il vit dans la passerelle par laquelle tout le monde passe (principe n°2).

```
   AVANT                                  APRÈS
   Open WebUI ─── filtre ─── LiteLLM      Open WebUI ──┐
   AnythingLLM ───────────── LiteLLM      AnythingLLM ─┤
   n8n ───────────────────── LiteLLM      n8n ─────────┼─── LiteLLM ─── context_guard
   CrewAI ────────────────── LiteLLM      CrewAI ──────┤        (un seul endroit)
   ai-bus ────────────────── LiteLLM      ai-bus ──────┘
   1 client protégé sur 5                 5 clients sur 5
```

### L'escalier qu'il empêche de monter

```
  conversation qui s'allonge
        │
        ▼  dépassement de la fenêtre locale (32k par défaut)
  context_window_fallbacks
        │
        ▼  aucun repli local possible : les cinq modèles locaux
  cloud-longctx           partagent la MÊME fenêtre
        │
        ▼
  ⚠ PAYANT
```

C'est le point qu'il faut retenir : **la configuration envoie tout dépassement de contexte vers un modèle payant.** Le palier local intermédiaire qui figurait auparavant dans `context_window_fallbacks` (`local-fast → local-chat → cloud-longctx`) a été retiré parce qu'il était fictif — ce qui déborde chez l'un déborde identiquement chez l'autre. Il donnait l'illusion d'un filet gratuit.

Retirer le garde-fou ne casse donc rien de visible. C'est exactement le problème : **la stack continue de fonctionner et se met simplement à se facturer.**

### Deux leviers, à arbitrer avec des chiffres

| Levier | Coût | Quand le préférer |
|---|---|---|
| **Tronquer** (`context_guard`) | perte des messages les plus anciens | par défaut — gratuit, immédiat |
| **Élargir la fenêtre** (`context set`) | KV cache en mémoire unifiée | quand les troncatures deviennent fréquentes |

L'arbitrage se chiffre : `ai-manager.sh context show` compte les troncatures réellement survenues. Chacune est une escalade cloud qui n'a pas eu lieu. Au-delà d'une vingtaine par mois, élargir la fenêtre coûte moins cher que de payer les escalades — c'est ce que calcule `ai-manager.sh context cost 64k` (§7.4).

> **Deux compteurs, et pas un seul.** `context show` affiche séparément les
> *troncatures* et les *erreurs avalées*. La distinction n'est pas cosmétique :
> le hook écrit sur la même sortie deux lignes de sens opposé — « j'ai fait mon
> travail » et « je n'ai rien fait, et j'ai avalé la raison ». Les additionner,
> ce que faisait un `grep -c context-guard`, produisait un indicateur qui
> **culminait au moment précis où la protection avait disparu** : un hook devenu
> inerte émet une ligne d'erreur *par requête*, le compteur explosait, et la
> commande conseillait d'élargir la fenêtre — c'est-à-dire de dépenser de la
> mémoire pour résoudre un problème qui n'était pas celui-là. Une seule erreur
> suffit désormais à déclencher une alerte : elle vaut panne, pas statistique.

### Ce que le hook garantit — et pourquoi chaque garantie a dû être écrite

Un composant qui réécrit les requêtes se trompe *silencieusement* : il ne lève
pas d'erreur, il livre une réponse plausible à une question amputée. Chacune des
garanties ci-dessous correspond à un défaut constaté, et chacune est couverte par
un test de `ai-manager.sh doctor guard`.

| Garantie | Ce qui se produisait sans elle |
|---|---|
| **La liste n'est jamais vidée** | Un message unique dépassant le seuil — cas *nominal* du bus qui ingère un document, ou d'une photo de 120 ko — produisait `"messages": []`. Le fournisseur répondait 400. |
| **Le dernier message est intact** | La boucle *sautait* les messages trop gros et continuait vers les plus anciens : la **question** disparaissait au profit d'un historique périmé, et le modèle répondait au tour précédent. Aucune erreur, aucun code HTTP anormal. |
| **La troncature coupe par le milieu** | Le début d'un document porte le contexte, sa fin porte souvent la consigne (« … résume l'article 12 »). Couper la fin fait perdre la demande elle-même. |
| **`tool_calls` et `tool` restent appariés** | La coupe tombait entre un appel d'outil et sa réponse. Toute API compatible OpenAI rejette alors la requête : les agents échouaient en dur au bout d'une dizaine d'appels — c'est-à-dire dès qu'ils travaillaient. |
| **La mesure porte sur le message entier** | `len(str(content))` se trompait dans les deux sens : une image base64 de 30 ko comptait 40 000 caractères, un message de 60 ko de `tool_calls` en comptait **quatre** — `str(None)`. Le message le plus lourd d'une conversation agentique était compté comme le plus léger. |
| **`cloud-longctx` et `cloud-lab` sont exemptés** | Le garde-fou tronquait l'alias dont le contexte long *est* la raison d'être : on payait le tarif premium d'un modèle 200k pour lui envoyer un document amputé des deux tiers. Sur ces deux voies, la protection est `max_budget` — un plafond en dollars, la bonne unité pour un modèle dont l'usage normal est de coûter cher. |

**Le seuil est calculé, pas choisi.** `fenêtre × 3,2 car./jeton × 0,9` — la borne
pessimiste (le français tourne entre 3,5 et 4 ; retenir 3,2 garantit que le seuil
ne vaudra jamais *plus* de jetons qu'annoncé) multipliée par une marge de 10 %.
Sans cette marge, le garde-fou couperait au jeton près où le fournisseur refuse :
ce n'est plus un frein, c'est une course. Le même produit apparaît à trois
endroits — `.env.example`, `context_guard.py`, `context set` — et `doctor config`
vérifie mécaniquement qu'ils ne divergent pas. Ils avaient divergé.

### Les quatre plafonds ajoutés au passage

L'analyse a mis au jour quatre trous sans rapport avec Pipelines, et plus larges que lui :

| Trou | Correction |
|---|---|
| **Aucun `max_tokens` nulle part** — la sortie était illimitée, alors qu'un jeton produit coûte 3 à 5 fois un jeton lu | `MAX_TOKENS_CLOUD_*` sur les **huit** alias cloud (quatre à l'origine, quatre ajoutés en v1.4). Le plus serré est `cloud-turbo` : à plus de 500 jetons/seconde, une boucle folle remplit un plafond haut en quelques secondes — la vitesse transforme une erreur en facture instantanée. |
| **`rpm_limit` compte des requêtes, pas des jetons** — 30 req/min à 100 000 jetons reste ruineux | `TPM_LIMIT_*` sur les cinq clés |
| **La clé `chat` n'avait aucune limite de débit** — la plus grosse enveloppe, illimitée | `RPM_LIMIT_CHAT` porté à 600 |
| **La dépense ne se découvrait qu'en tapant la commande** | tâche launchd quotidienne, muette tant que rien ne dépasse |

> **`max_tokens` est le seul garde-fou qui agit PENDANT la génération.** Le débit et l'enveloppe se constatent après coup ; un plafond de sortie tronque la réponse sur-le-champ (`finish_reason: "length"`), ce qui se voit immédiatement — contrairement à une facture qu'on découvre en fin de mois.

---

<a name="section-5"></a>
# Section 5 — Sécurité, isolation et topologie réseau

## 5.1 Le modèle de menace

Contre quoi cette architecture protège, explicitement :

| Menace | Défense |
|---|---|
| Balayage de ports depuis Internet | **Aucun port ouvert.** Aucune redirection sur la box. Rien à trouver. |
| Compromission depuis le réseau local (Wi-Fi invité, IoT) | Tout écoute sur `127.0.0.1`. Rien n'est joignable depuis le LAN. |
| Envoi involontaire de données au cloud | Le cloud est une voie assumée (§4.2), mais **jamais implicite** : un alias `cloud-*` doit être explicitement autorisé sur la clé du client ET nommé dans la requête. Un client qui n'a que des alias `local-*` dans sa liste `models` ne peut techniquement pas sortir. Les embeddings et le reranking, eux, passent exclusivement par le local — de même que la transcription et la synthèse vocale, qui n'ont **volontairement aucun repli cloud** : un enregistrement de voix ne part jamais chez un tiers. |
| **Élargissement de la surface de confiance** (v1.4) | Passer d'un à neuf fournisseurs multiplie par neuf le nombre de tiers susceptibles de voir un prompt. C'est un coût réel, et il est assumé plutôt que minimisé. Trois éléments le bornent : **(a)** la liste `models` de chaque clé — un client ne peut sortir que par les voies qu'on lui a explicitement accordées, et la matrice du §4.3 en refuse délibérément à quatre profils sur cinq ; **(b)** la voie `cloud-enterprise` existe précisément pour les traitements soumis à une contrainte contractuelle — résidence des données par région, non-réutilisation des prompts pour l'entraînement — là où un courtier généraliste ne peut rien garantir sur l'hébergeur final ; **(c)** un fournisseur dont la clé reste vide est un fournisseur inatteignable : n'activer que ce qu'on utilise réellement est le réglage par défaut, et `ai-manager.sh cloud list` dit à tout moment qui est réellement joignable. |
| Agent autonome qui déraille | Confinement Seatbelt (noyau) + enveloppe cloud serrée (1,5 $ par voie) avec **dégradation vers le local** à l'épuisement + limite de débit 30 rpm / 60 k jetons-min + délai maximal. L'agent n'est pas privé de cloud : il est borné, et il continue de tourner en local une fois borné. |
| Vol d'une clé d'API | Clés virtuelles révocables individuellement, chacune plafonnée. La clé maîtresse n'est distribuée à personne. |
| Conteneur compromis exfiltrant des données | Réseau `backend` en `internal: true` : aucune route vers Internet, garantie par le noyau. |
| Saturation du disque par les journaux | Rotation à trois niveaux indépendants (§5.7). |

## 5.2 Accès distant Zero-Trust — Tailscale

**Le principe.** Tailscale construit un réseau maillé WireGuard chiffré de bout en bout. Chaque appareil reçoit une adresse virtuelle stable dans la plage CGNAT `100.64.0.0/10`. Les connexions sont établies en pair-à-pair après traversée de NAT ; le serveur de coordination ne voit **jamais** le trafic.

```
   iPhone (4G)                                    Mac Mini (domicile)
  100.101.102.103                                  100.64.0.42
        │                                                │
        │      ┌────────────────────────────────┐        │
        └─────▶│  Coordination Tailscale        │◀───────┘
               │  échange de clés publiques     │
               │  ⚠ ne voit PAS le trafic       │
               └────────────────────────────────┘
        │                                                │
        └────────────────────────────────────────────────┘
              tunnel WireGuard direct, chiffré
              AUCUN port ouvert sur la box
              AUCUNE redirection à configurer
```

**Mise en place :**

```bash
brew install tailscale
sudo tailscale up --hostname=macmini-ai --accept-routes=false
tailscale ip -4                     # → 100.64.0.42
```

Puis dans `.env` :

```bash
TAILSCALE_IP="100.64.0.42"
OPENWEBUI_BIND="${TAILSCALE_IP}"        # scénario A — accessible depuis le mesh
LIBRECHAT_BIND="${TAILSCALE_IP}"        # scénario B — l'équivalent
ANYTHINGLLM_BIND="${TAILSCALE_IP}"      # accessible depuis le mesh
# Ollama, LiteLLM, Postgres, Valkey restent sur 127.0.0.1 : ils n'ont
# aucune raison d'être joignables, même depuis le mesh.
```

> **⚠ L'interface à ouvrir dépend du scénario actif.** `OPENWEBUI_BIND` n'a
> aucun effet quand `AI_STACK_UI="librechat"`, et réciproquement — le service
> correspondant n'est simplement pas démarré. Régler la mauvaise des deux ne
> produit aucune erreur : l'interface reste sur la boucle locale, et l'accès
> distant échoue par un délai réseau que rien ne relie à ce réglage.
> `ai-manager.sh net ports` montre l'adresse d'écoute RÉELLE de l'interface
> active : c'est là qu'on vérifie, pas dans `.env`.

**Pourquoi `--accept-routes=false`** : sans cette option, la machine accepte les routes annoncées par les autres nœuds du tailnet. Sur un serveur, cela peut détourner du trafic de façon inattendue et créer des boucles de routage.

**ACL recommandée** (console Tailscale) — le principe du moindre privilège s'applique aussi au mesh :

```json
{
  "acls": [
    {
      "action": "accept",
      "src":    ["user:vous@example.com"],
      "dst":    ["macmini-ai:8080", "macmini-ai:3001"]
    }
  ]
}
```

Seuls les deux ports d'interface sont joignables, et uniquement par votre compte. Un appareil compromis du tailnet ne peut pas atteindre LiteLLM ni les bases.

## 5.3 Coexistence avec un VPN commercial sortant

Le besoin est légitime et courant : **Tailscale pour entrer** (accès distant à ses services), **NordVPN pour sortir** (confidentialité de la navigation).

### Ce qui casse, précisément

| Cause | Symptôme observé |
|---|---|
| Le *kill switch* bloque tout ce qui n'est pas le tunnel commercial | Le trafic de coordination Tailscale est bloqué → la machine devient injoignable |
| Les deux clients revendiquent la route par défaut | Routage imprévisible, connexions qui alternent |
| Les deux clients imposent leurs serveurs DNS | Fuites DNS, résolution incohérente |
| La plage `100.64.0.0/10` traitée comme du trafic Internet | Le VPN commercial tente de chiffrer le trafic du mesh |

### Solution A — Split tunneling (une seule machine)

Sur macOS, NordVPN propose un split tunneling **par application** (« Bypass VPN »). Trois réglages :

1. **Désactiver le kill switch**, ou l'assortir d'une exception pour la plage `100.64.0.0/10`.
2. **Exclure l'application Tailscale** de la liste des applications passant par le VPN.
3. **Activer la découverte du réseau local** (« Allow LAN » / « Local network discovery »), sans quoi le trafic mesh est traité comme du trafic Internet.

Sur les plateformes où le client NordVPN offre une interface en ligne de commande, l'équivalent est explicite :

```bash
nordvpn set killswitch disabled
nordvpn set lan-discovery enable
nordvpn allowlist add subnet 100.64.0.0/10       # plage CGNAT de Tailscale
nordvpn allowlist add port 41641 protocol UDP    # port WireGuard de Tailscale
```

Vérification :

```bash
ai-manager.sh net status
# → nombre d'interfaces utun, route par défaut, état Tailscale
```

### Solution B — Séparation des rôles (recommandée)

**La solution la plus robuste consiste à ne pas faire cohabiter les deux clients sur le serveur.**

```
   Poste de travail                          Mac Mini (serveur IA)
   ┌──────────────────┐                      ┌──────────────────┐
   │  Tailscale       │◀────── mesh ────────▶│  Tailscale       │
   │  NordVPN (sortie)│                      │  PAS de NordVPN  │
   └──────────────────┘                      └──────────────────┘
        │                                          │
        └──▶ Internet via NordVPN                  └──▶ Internet direct
                                                        (uniquement pour
                                                         OpenRouter et les
                                                         mises à jour)
```

**Pourquoi c'est mieux :** le Mac Mini est un serveur. Son trafic sortant se limite à OpenRouter et aux mises à jour de paquets — deux flux qui n'ont aucun besoin d'être anonymisés. Lui imposer un VPN commercial ajoute de la latence, un point de panne, et le conflit de routage décrit ci-dessus, pour un bénéfice nul.

## 5.4 Restriction des écoutes réseau

**La règle** : deux adresses d'écoute autorisées, et deux seulement.

| Adresse | Portée | Services concernés |
|---|---|---|
| `127.0.0.1` | strictement local | Ollama, LiteLLM, MLX, rerank, audio, ComfyUI, Postgres, Valkey, n8n, SearXNG |
| `${TAILSCALE_IP}` | mesh VPN uniquement | Open WebUI, AnythingLLM |
| ~~`0.0.0.0`~~ | ❌ **jamais** | — |

Dans `compose.yml`, l'adresse est **toujours explicite** :

```yaml
ports:
  - "${OPENWEBUI_BIND}:${OPENWEBUI_PORT}:8080"
#    ↑ sans cette partie, Docker publierait sur 0.0.0.0,
#      donc sur le Wi-Fi et l'Ethernet
```

**Vérification automatique** — `ai-manager.sh net ports` croise la configuration déclarée avec ce que voit réellement `lsof` :

```
  SERVICE        ADRESSE                ÉTAT      EXPOSITION
  ollama         127.0.0.1:11434        OUVERT    local uniquement
  litellm        127.0.0.1:4000         OUVERT    local uniquement
  open-webui     100.64.0.42:8080       OUVERT    mesh VPN
  anythingllm    100.64.0.42:3001       OUVERT    mesh VPN

  VÉRIFICATION INDÉPENDANTE (lsof)
  OK  Aucun service n'écoute sur 0.0.0.0 — posture Zero-Trust respectée
```

Ce double contrôle attrape le cas où une application tierce, ou une mauvaise configuration, ouvrirait un port sans qu'on l'ait déclaré.

## 5.5 Isolation réseau des conteneurs

Deux réseaux, deux niveaux de confiance :

```
┌────────────────────────── aistack-net (frontend) ──────────────────────────┐
│  172.31.240.0/24 · bridge · accès à l'hôte et à Internet                   │
│                                                                             │
│   open-webui     anythingllm     ai-bus     n8n     searxng                 │
│        │              ║             ║         │         │                   │
│        └──────────┬───╫─────────────╫─────────┴─────────┘                   │
│                          │ ${CONTAINER_HOST_GATEWAY}                        │
└──────────────────────────┼──────╫──────────╫───────────────────────────────┘
                           ▼      ║          ║
              LiteLLM sur l'hôte  ║          ║   ║ = les DEUX réseaux
              (127.0.0.1:4000)    ║          ║
┌───────────────────────── aistack-backend ─╫──────────╫─────────────────────┐
│  172.31.241.0/24 · bridge · ⚠ internal: true                               │
│                                            ▼          ▼                     │
│  ⛔ AUCUNE ROUTE PAR DÉFAUT VERS L'EXTÉRIEUR                                │
│     Qdrant, PostgreSQL et Valkey ne PEUVENT PAS initier de connexion       │
│     Internet, même compromis. C'est une garantie du noyau Linux, pas une   │
│     règle de pare-feu qu'on peut oublier d'appliquer.                      │
│                                                                             │
│   qdrant :6333        postgres :5432        valkey :6379                    │
│                                                                             │
│   DEUX services seulement sont présents sur les deux réseaux :              │
│     · anythingllm — a besoin de Qdrant (backend) ET de LiteLLM (frontend)   │
│     · ai-bus      — même raison, et c'est CE qui permet à Qdrant de rester  │
│                     non publié sur l'hôte (§3.2)                            │
│   Toute demande d'ajouter un troisième service ici doit être refusée par    │
│   défaut : chaque pont est une brèche potentielle dans l'isolation.         │
└─────────────────────────────────────────────────────────────────────────────┘
```

Durcissement complémentaire appliqué à chaque service :

```yaml
security_opt:
  - no-new-privileges:true    # interdit l'acquisition de privilèges (setuid)
cap_drop:
  - ALL                       # SearXNG : aucune capability Linux nécessaire
```

## 5.6 Sandboxing du système de fichiers pour les agents

**Le raisonnement.** Un agent autonome exécute du code décidé par un modèle de langage. Une consigne dans un prompt système n'est **pas** une barrière de sécurité — c'est une suggestion. Le confinement doit venir du noyau.

**Quatre couches indépendantes**, qui échouent différemment :

```
┌──────────────────────────────────────────────────────────────────────────┐
│ COUCHE 1 · SYSTÈME DE FICHIERS — Seatbelt (sandbox-exec)                 │
│                                                                          │
│   deny default                          ← tout est interdit d'abord      │
│   allow file-write* (subpath sandbox/)  ← une seule exception            │
│   allow file-read*  (subpath agents/, venvs/agents/, .env)               │
│   deny  file-read*  (subpath /Users)    ← ni Documents, ni Bureau        │
│   deny  file-read*  (regex ".ssh")      ← ni clés SSH                    │
│   deny  mach-lookup securityd           ← ni trousseau                   │
│                                                                          │
│   Fichier : conf/pf/agent-sandbox.sb                                     │
│   ⚠ sandbox-exec est déprécié par Apple mais reste fonctionnel.          │
│     Traitez-le comme une défense en profondeur, jamais comme unique      │
│     protection — d'où les trois couches suivantes.                       │
└──────────────────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────────────────┐
│ COUCHE 2 · RÉSEAU — le profil Seatbelt n'autorise que le loopback        │
│                                                                          │
│   allow network-outbound (remote ip "localhost:*")                       │
│                                                                          │
│   L'agent ne peut PAS appeler une API externe directement, ni exfiltrer  │
│   des données, ni scanner le réseau. Toute sortie passe obligatoirement  │
│   par LiteLLM, où elle est comptée et plafonnée.                         │
└──────────────────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────────────────┐
│ COUCHE 3 · MODÈLES ET BUDGET — la clé virtuelle « agent »                │
│                                                                          │
│   models : local-fast, local-chat, local-code, local-embed, local-rerank,
            local-vision, local-stt, local-tts + cloud-cheap et cloud-smart,
            chacun sous une enveloppe de 1,5 $ avec dégradation locale              │
│   budget : 3 $ / 30 jours                                                │
│                                                                          │
│   Même en cas d'évasion des couches 1 et 2, l'agent ne peut pas          │
│   générer de dépense significative.                                      │
└──────────────────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────────────────┐
│ COUCHE 4 · RESSOURCES — launchd et le wrapper                            │
│                                                                          │
│   HardResourceLimits.ResidentSetSize : 4 Go                              │
│   AGENTS_TIMEOUT_SECONDS : 900 s, appliqué par `timeout` dans le wrapper │
│   ProcessType Background + Nice 5 : ne vole pas de GPU à l'interactif    │
└──────────────────────────────────────────────────────────────────────────┘
```

**La concession assumée** : l'agent doit pouvoir lire `.env` pour y trouver sa clé LiteLLM. Sans cela, il ne peut rien faire. C'est précisément pour cette raison que la clé `agent` est la plus restreinte de toute la matrice — la couche 3 compense la brèche nécessaire de la couche 1.

## 5.7 Stratégie anti-explosion des journaux

Sur un Mac Mini, **le SSD est soudé et non extensible**. Une saturation disque n'est pas un désagrément, c'est un incident. Trois niveaux indépendants, volontairement redondants :

```
┌──────────────────────────────────────────────────────────────────────────┐
│ NIVEAU 1 · CONTENEURS — borne DURE appliquée par le démon Docker         │
│                                                                          │
│   logging:                                                               │
│     driver: json-file                                                    │
│     options:                                                             │
│       max-size: "10m"      ← rotation à 10 Mo                           │
│       max-file: "3"        ← 3 fichiers conservés                       │
│                                                                          │
│   ⇒ 30 Mo MAXIMUM par conteneur, garantis, sans rien planifier.          │
│                                                                          │
│   ⚠ Sans ces options, json-file écrit SANS AUCUNE LIMITE. Un conteneur   │
│     en boucle d'erreur remplit le disque virtuel Colima en une nuit —    │
│     et le remplissage se voit mal, puisque les fichiers sont dans la VM. │
└──────────────────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────────────────┐
│ NIVEAU 2 · PROCESSUS NATIFS — newsyslog, natif macOS                    │
│                                                                          │
│   /etc/newsyslog.d/ai-stack.conf                                         │
│   ~/ai-stack/logs/ollama/*.log  user:staff  644  5  10240  *  GZ         │
│                                  ↑          ↑    ↑    ↑    ↑   ↑         │
│                        propriétaire      mode  count size when flags     │
│                                                    (Ko)                  │
│                                                                          │
│   AUCUNE de ces valeurs n'est écrite en dur : le gabarit                 │
│   conf/newsyslog/ai-stack.conf ne contient que des marqueurs, remplis    │
│   depuis .env à l'installation. Trois paliers de taille (10/5/2 Mo selon │
│   le débit du service), deux de rétention (5 archives là où l'historique │
│   sert au diagnostic, 3 ailleurs).                                       │
│                                                                          │
│   Exécuté toutes les ~30 min par un job launchd d'Apple.                 │
│   Aucun démon supplémentaire à installer ni à surveiller.                │
│                                                                          │
│   ⚠ Aucun signal n'est envoyé après rotation, DÉLIBÉRÉMENT : nos         │
│     services écrivent par redirection shell et n'ont pas de gestionnaire │
│     de SIGHUP — le signal les TUERAIT. Conséquence assumée : le          │
│     processus continue d'écrire dans l'inode renommé jusqu'au prochain   │
│     redémarrage. Le niveau 3 couvre ce cas.                              │
└──────────────────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────────────────┐
│ NIVEAU 3 · FILET DE SÉCURITÉ — ai-manager.sh logs purge                 │
│                                                                          │
│   Quotidien à 03h15 (com.aistack.logrotate). Couvre ce que les deux      │
│   premiers ne voient pas :                                               │
│                                                                          │
│     · RÉTENTION EN JOURS   suppression des archives > 14 jours           │
│                            (newsyslog raisonne en NOMBRE de fichiers)    │
│     · JOURNAUX D'EXÉCUTION suppression des logs DATÉS > 14 jours —       │
│                            un par exécution d'agent, jamais rouverts     │
│     · QUOTA GLOBAL         2 048 Mo sur l'ensemble de logs/              │
│     · TRONCATURE EN PLACE  `: > fichier` sur un journal actif devenu     │
│                            énorme — vide sans supprimer, le descripteur  │
│                            du processus reste valide                     │
│                                                                          │
│   ⚠ `: >` et non `rm` : supprimer un fichier ouvert ne libère PAS        │
│     l'espace tant que le processus tient son descripteur.                │
└──────────────────────────────────────────────────────────────────────────┘
```

**Le trou que les trois niveaux laissaient ouvert.** `run-agent.sh` crée un
fichier par exécution — `logs/agents/<tâche>-20260902-121500.log`. Aucun des
trois niveaux ne les enlevait : le niveau 1 ne concerne que les conteneurs ; le
niveau 2 fait tourner chaque `*.log` à son seuil, mais un fichier de six octets
ne tourne jamais et newsyslog ne *supprime* jamais le fichier actif ; le niveau 3
ne supprimait que `.gz`, `.bz2` et `.N`, et ne faisait que *tronquer* les `.log`.
Quatre cents exécutions laissaient donc quatre cents fichiers, quel que soit leur
âge. Le volume restait modeste — c'est le **nombre** qui gêne, `logs list`
devenant illisible et le diagnostic une fouille. La troisième ligne ci-dessus
referme ce cas, en épargnant explicitement le journal canonique
`logs/<svc>/<svc>.log`, dans lequel un processus écrit peut-être encore.

**Ce que la purge refuse de faire.** Elle valide ses quatre seuils avant de
toucher au moindre fichier, et refuse d'opérer si `AI_STACK_LOGS` désigne une
racine dangereuse (`/`, `/logs`, le répertoire personnel, `/var`…). Ce n'est pas
de la paranoïa : `AI_STACK_LOGS` vaut `${AI_STACK_ROOT}/logs`, et un
`AI_STACK_ROOT` vide en fait `/logs`. Surtout, une variable de seuil absente
faisait auparavant échouer `find` en silence — `2>/dev/null` — et la commande
annonçait « Purge terminée » sans avoir rien effacé. Sur le dernier filet contre
la saturation d'un SSD soudé, un no-op silencieux est la pire issue possible :
pire qu'une erreur, qui aurait au moins alerté.

**Pourquoi trois niveaux et non un.** Parce qu'ils échouent différemment. Un conteneur ajouté sans `logging:` échappe au niveau 1. newsyslog ne s'exécute pas si son fichier a une erreur de syntaxe. La purge quotidienne, elle, ne dépend que de Bash. La redondance est justifiée par l'enjeu.

## 5.8 Gestion des secrets

| Secret | Rôle | Conséquence de sa perte |
|---|---|---|
| `LITELLM_MASTER_KEY` | administre le proxy | régénérable, il faut recréer les clés virtuelles |
| `LITELLM_SALT_KEY` | chiffre les credentials en base | **tous les credentials stockés sont à re-saisir** |
| `N8N_ENCRYPTION_KEY` | chiffre les credentials n8n | **les workflows deviennent inutilisables** |
| `OPENWEBUI_SECRET_KEY` | signe les jetons de session | tout le monde est déconnecté |
| `POSTGRES_PASSWORD` | accès base | régénérable |
| `QDRANT_API_KEY` | accès index vectoriel | régénérable |

**Règles appliquées :**

1. `.env` est en mode `600`. `ais_load_env` le **corrige automatiquement** s'il est trouvé plus permissif.
2. `.env` est dans `.gitignore`. Seul `.env.example`, sans aucun secret réel, est versionné.
3. `ai-manager.sh secrets init` génère des valeurs de 192 bits (`openssl rand -hex 24`) et **ne régénère jamais** une valeur déjà personnalisée — relancer la commande ne casse pas une installation en service.
4. Les services **refusent de démarrer** si un secret est resté à `CHANGEME` (`ais_assert_no_placeholder`).
5. `ai-manager.sh secrets show` affiche l'état sans jamais révéler une valeur — seulement une empreinte tronquée.
6. Les archives de sauvegarde contiennent `.env` : elles sont créées en mode `600` et le script rappelle de les chiffrer.

---

## 5.9 Chaîne d'approvisionnement — ce que l'on installe, exactement

**Le risque n'est pas théorique, il est daté.** LiteLLM — le composant qui lit `.env`, donc toutes les clés cloud — a été publié **piégé** deux fois sur PyPI en 2026 : les versions 1.82.7 et 1.82.8 le 24 mars, puis la 1.107.0 le 21 octobre, chaque fois un voleur d'identifiants retiré en moins de deux heures. Jusqu'en v1.7, la stack installait `litellm[proxy]` **sans version** et mettait à jour par `pip install --upgrade` : une installation lancée dans l'une de ces fenêtres aurait exécuté le code malveillant, sans rien qui le signale. Le venv aurait parfaitement fonctionné — en exfiltrant en plus.

Trois protections cumulées, détaillées dans l'**ADR-007** :

| Protection | Mise en œuvre | Ce qu'elle arrête |
|---|---|---|
| **Versions exactes** | `conf/python/<venv>.lock.txt`, `services/*/requirements.lock.txt`, `tests/requirements.lock.txt` | la dérive : deux installations à un mois d'écart produisent le même environnement |
| **Empreintes SHA-256** | `uv pip sync --require-hashes` (venvs), `pip install --require-hashes --only-binary=:all:` (images) | un fichier republié ou altéré, même sous le même numéro de version |
| **Délai de carence** | `scripts/lock-deps.sh` ne retient que des versions publiées depuis **au moins 7 jours** (`AI_STACK_DEPS_COOLDOWN_DAYS`) | une version piégée retirée en quelques heures — les deux incidents de 2026 |

On édite les fichiers `*.in` (ce que l'on veut) ; `ai-manager.sh update lock` recalcule les verrous ; on relit le diff ; `update venvs` et `update containers` appliquent. `doctor` signale tout venv resté sur un ancien verrou, et le contrôle n°34 refuse toute installation Python hors verrou dans les scripts.

Le reste de la chaîne suit la même règle : **images épinglées sur une version exacte** (plus aucun tag flottant — `postgres:17-alpine`, `redis:8-alpine` et `curlimages/curl:latest` ont disparu), **ComfyUI figé sur une étiquette** avec ses dépendances, et une tâche de CI hebdomadaire qui vérifie que chaque image épinglée existe encore dans son registre.

> **Ce qui reste hors de ce périmètre.** Homebrew ne fige pas les versions : Ollama, llama.cpp ou Colima suivent `brew upgrade`. C'est un compromis assumé — ces outils sont signés et distribués par Homebrew, pas par un compte de publication individuel — et compensé par `OLLAMA_MIN_VERSION`. L'épinglage des images **par empreinte** (`@sha256:…`) est la prochaine marche ; il exige d'interroger les registres depuis la machine réelle (ADR-007, actions).

---

<a name="section-6"></a>
# Section 6 — Guide de mise en œuvre pas à pas

## 6.1 Installation automatique

```bash
# 1. Récupérer l'arborescence
git clone https://github.com/Piq21max/ai-stack.git ~/ai-stack
chmod +x ~/ai-stack/ai-manager.sh ~/ai-stack/scripts/*.sh

# 2. Tout installer
~/ai-stack/scripts/00-bootstrap.sh
```

Le script enchaîne les onze étapes, demande confirmation aux points sensibles (sudo, choix du démarrage automatique) et se termine par un diagnostic de bout en bout. Comptez 20 à 60 minutes, l'essentiel étant le téléchargement de PyTorch.

Les sections qui suivent détaillent chaque étape, pour qui préfère procéder manuellement ou comprendre ce qui se passe.

## 6.2 Étape 1 — Paquets système

```bash
# Homebrew, si absent
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Runtime de conteneurs — alternative libre à Docker Desktop
brew install colima docker docker-compose lima

# Moteurs d'inférence natifs
brew install ollama llama.cpp

# Réseau et sécurité
brew install tailscale socat

# Outillage
brew install jq bc coreutils watch git cmake
brew install python@3.12 uv            # 3.12 = AI_STACK_PYTHON_VERSION des verrous

# Rosetta 2, pour les images amd64 résiduelles
softwareupdate --install-rosetta --agree-to-license
```

Ou, avec justification de chaque paquet affichée :

```bash
~/ai-stack/scripts/10-install-brew-packages.sh
```

## 6.3 Étape 2 — Plafond mémoire Metal

**C'est le réglage le plus important de la machine**, et le plus souvent mal documenté.

> **⚠ Le nom exact de la clé `sysctl`.** La clé fréquemment citée `iogpu.wired_mem_limit` **n'existe pas**. Les clés réelles sont :
>
> | macOS | Clé | Unité |
> |---|---|---|
> | récent (26 et +) | `iogpu.wired_limit_mb` | **mégaoctets** |
> | antérieur | `debug.iogpu.wired_limit` | **octets** |
>
> `ai-manager.sh vram` détecte celle qui existe et convertit l'unité automatiquement.

```bash
# Lire l'état courant
sysctl iogpu.wired_limit_mb hw.memsize

# Appliquer — via le CLI, qui valide et convertit
ai-manager.sh vram set chat          # 40 960 Mo
ai-manager.sh vram set heavy         # 51 200 Mo
ai-manager.sh vram set 45000         # valeur explicite en Mo
ai-manager.sh vram reset             # retour au défaut Apple

# Équivalent brut
sudo sysctl iogpu.wired_limit_mb=40960
```

**Trois points à retenir :**

1. **Ce réglage ne survit pas au redémarrage** — il retombe à `0`. Le LaunchDaemon `com.aistack.vram` le réapplique au boot. Sans lui, l'oubli se manifeste par un échec de chargement de gros modèle, difficile à relier à sa cause.
2. **Le CLI refuse toute valeur dépassant 85 % de la mémoire installée.** Au-delà, macOS n'a plus de quoi fonctionner : le symptôme est un gel de l'interface, pas un message d'erreur.
3. **Un plafond trop haut ne « plante » pas la machine, il la fait ramer.** Le système bascule en swap, et le swap sur un modèle d'inférence s'observe comme un effondrement brutal du débit — facteur 20 ou pire. Vérifiez avec `ai-manager.sh resources`.

## 6.4 Étape 3 — Environnements Python

```bash
~/ai-stack/scripts/20-setup-python-venvs.sh
```

Cinq environnements séparés, parce que leurs dépendances entrent réellement en conflit — et, depuis la v1.8, **chacun s'installe depuis un verrou** : versions exactes et empreintes SHA-256 exigées (`uv pip sync --require-hashes`), Python 3.12 imposé explicitement (§5.9, ADR-007).

| venv | Ce que l'on veut (`conf/python/*.in`) | Verrou | Pourquoi séparé |
|---|---|---|---|
| `litellm` | `litellm[proxy]` (≥ 1.106.2, ≠ 1.107.0), prisma, redis | 146 paquets | versions de pydantic/fastapi épinglées serré |
| `mlx` | mlx-lm | 40 paquets | suit de près les publications d'Apple |
| `audio` | mlx-audio | 48 paquets | sa propre cadence de publication |
| `agents` | crewai, langchain | 158 paquets | longue chaîne de dépendances transitives |
| `comfyui` | torch + le `requirements.txt` de ComfyUI **v0.47.3** | 88 paquets | très sensible aux versions |

Le code de ComfyUI est lui aussi figé : clonage sur l'étiquette `COMFYUI_REF`, et le script refuse de continuer si le `requirements.txt` de cette étiquette diffère de la copie verrouillée.

Le script vérifie explicitement que **PyTorch voit le GPU Metal** :

```bash
venvs/comfyui/bin/python -c "import torch; print(torch.backends.mps.is_available())"
# doit afficher : True
```

Si la réponse est `False`, ComfyUI tournerait sur CPU — c'est le test qui distingue une installation utilisable d'une installation inutile.

## 6.5 Étape 4 — Secrets et configuration

```bash
cd ~/ai-stack
cp .env.example .env && chmod 600 .env
ai-manager.sh secrets init          # génère 16 secrets aléatoires
ai-manager.sh secrets show          # vérifie qu'aucun n'est resté par défaut
```

Deux valeurs restent à renseigner à la main :

```bash
OPENROUTER_API_KEY="sk-or-v1-…"     # optionnel : sans elle, 100 % local
TAILSCALE_IP="100.64.0.42"          # après `sudo tailscale up`
```

## 6.6 Étape 5 — Colima et les conteneurs

```bash
# Démarrage explicite, avec tous les paramètres visibles
colima start --profile aistack \
  --cpu 4 --memory 8 --disk 80 \
  --vm-type vz --vz-rosetta --mount-type virtiofs \
  --mount "$HOME/ai-stack:w"

# Vérifier que le client parle bien au démon
docker context ls
docker info | head

# Démarrer les services applicatifs
ai-manager.sh start containers
```

Équivalent brut, pour référence :

```bash
docker compose \
  --project-name aistack \
  --env-file ~/ai-stack/.env \
  --file ~/ai-stack/compose/compose.yml \
  --profile core up -d
```

**Le fichier `compose.yml` est fourni intégralement commenté.** Ses points structurants :

| Élément | Rôle |
|---|---|
| Ancres YAML `x-logging`, `x-common` | Garantissent que **tous** les conteneurs partagent la même politique de logs et de sécurité — impossible d'en oublier un |
| `max-size` / `max-file` | Borne dure de 30 Mo de journaux par conteneur |
| `${BIND}:${PORT}:port` | Adresse d'écoute explicite : jamais `0.0.0.0` |
| `extra_hosts: host-gateway` | Pont conteneur → hôte |
| `internal: true` sur `backend` | Qdrant et Postgres sans route Internet |
| `profiles: [core] / [ondemand]` | Stratégie « serverless local » |
| Images épinglées par tag | Aucune mise à jour silencieuse |
| `healthcheck` sur chaque service | Alimente `ai-manager.sh status` |

### Deux gestes à faire immédiatement après le premier démarrage

**1. Vérifier que chaque service à état peut réellement écrire.**

```bash
ai-manager.sh doctor storage
```

Colima **ne remappe pas les UID** sur les montages liés, contrairement à Docker
Desktop. Chaque image tourne sous son propre UID (999 pour PostgreSQL, 1000 pour
Qdrant et n8n) tandis que les répertoires `data/` appartiennent à votre compte
macOS. Le symptôme ne ressemble pas à sa cause : PostgreSQL refuse de démarrer,
Qdrant démarre puis échoue à la *première ingestion*, n8n perd ses workflows à
chaque redémarrage. Trois messages, une seule origine — et `docker ps` peut
afficher `healthy` entre-temps. Cette sonde fait écrire réellement chaque
conteneur dans son montage et affiche la commande de remède. Détail : **ADR-003**.

**2. Prendre le compte propriétaire de n8n, depuis la machine elle-même.**

```bash
ai-manager.sh start n8n
open http://127.0.0.1:5678        # créer le compte MAINTENANT
```

Ce n'est pas une recommandation de confort. n8n a **retiré l'authentification
basique dans sa version 1.0** : `N8N_BASIC_AUTH_*` n'existe plus et serait
ignoré en silence. L'authentification réelle de n8n (1.x comme 3.x) est le compte
propriétaire créé à la première visite — et, entre le premier démarrage du
conteneur et cette création, l'assistant est offert au premier venu. La fenêtre
est étroite sur une machine dont rien n'est publié hors de la boucle locale ;
elle n'est pas nulle si le mesh VPN est déjà actif et partagé. Détail :
**ADR-004**.

### n8n — brancher LiteLLM et le bus (identifiants, une fois)

Depuis la v1.8, l'adresse de LiteLLM, celle du bus et leurs clés **ne sont plus passées au conteneur par l'environnement**. Aucun nœud n8n ne les y lisait : les nœuds OpenAI prennent leur URL et leur clé dans un *identifiant*, et depuis n8n 2.0 les expressions ne voient plus l'environnement (`N8N_BLOCK_ENV_ACCESS_IN_NODE=true`, laissé à sa valeur sûre). Les quatre variables ne servaient qu'à exposer deux clés de plus dans `docker inspect`.

Les deux connexions se créent donc **une fois**, dans n8n, comme identifiants chiffrés par `N8N_ENCRYPTION_KEY` :

| Identifiant n8n | Type | URL de base | Clé |
|---|---|---|---|
| **ai-stack — LiteLLM** | *OpenAI* | `http://host.docker.internal:4000/v1` | `LITELLM_KEY_AUTOMATION` |
| **ai-stack — bus** | *Header Auth* (`Authorization`) | `http://ai-bus:8000` | `Bearer ` + `AIBUS_API_KEY` |

Les valeurs se lisent dans `.env` (`grep -E 'LITELLM_KEY_AUTOMATION|AIBUS_API_KEY' ~/ai-stack/.env`). Un nœud *OpenAI Chat Model* utilise le premier ; un nœud *HTTP Request* vers `http://ai-bus:8000/rag/search` utilise le second.

**Fichiers.** Les nœuds *Read/Write Files from Disk* ne lisent que les répertoires listés dans `N8N_RESTRICT_FILE_ACCESS_TO` — depuis n8n 2.0, `~/.n8n-files` seulement par défaut. La stack y ajoute `/data/sandbox`, le bac à sable des agents monté en lecture seule : sans cela, un workflow ne pouvait plus lire ce qu'un agent dépose, ce qui est précisément la raison de ce montage.

**Montée depuis n8n 1.x.** La v1.8 vise n8n **3.6.1**. Une installation neuve y démarre directement. Une instance 1.x existante passe **obligatoirement** par la dernière 2.x et son *Migration Report* : procédure dans `docs/MIGRATION-v1.8.md`, raisons dans l'**ADR-010**.

## 6.7 Étape 6 — Moteurs natifs

```bash
ai-manager.sh start ollama         # scripts/start-ollama.sh   — toujours
ai-manager.sh start litellm        # scripts/start-litellm.sh  — toujours
ai-manager.sh start mlx            # à la demande — 2ᵉ implémentation locale
ai-manager.sh start rerank         # à la demande — nécessaire au RAG à 2 étages
ai-manager.sh start audio          # à la demande — STT + TTS (~1,9 Go)
ai-manager.sh start comfyui        # à la demande — image (6–12 Go)
```

> **Les quatre « à la demande » sont le cœur de la stratégie mémoire.** Une stack multi-usage qui chargerait ses six moteurs en permanence n'aurait plus de mémoire pour l'inférence. Ici, chaque modalité se paie **à l'usage** : `start audio`, on transcrit, `stop audio`. Le CLI est l'interrupteur, et `ai-manager.sh status` montre en permanence lesquels sont allumés.

Chaque script de démarrage suit le même canevas, pour que le comportement soit prévisible :

```
mode strict (set -euo pipefail)
   └─ localisation de la racine depuis $BASH_SOURCE (pas du cwd — launchd démarre dans /)
      └─ chargement de .env avec export automatique (set -a)
         └─ vérification des pré-requis (binaire, variables, dépendances)
            └─ idempotence : si le service tourne, sortie en succès
               └─ détection d'un conflit de port (instance non gérée)
                  └─ création des répertoires
                     └─ export de l'environnement d'exécution
                        └─ nohup … >> log 2>&1 &   (append, jamais >)
                           └─ écriture du PID AVANT vérification
                              └─ attente active du port
                                 └─ succès, ou affichage des 20 dernières lignes du journal
```

## 6.8 Étape 7 — launchd

```bash
ai-manager.sh install-launchd
```

| Service | Type | Déclencheur | Rôle |
|---|---|---|---|
| `com.aistack.ollama` | LaunchAgent | `RunAtLoad` | Moteur au login, relance sur échec |
| `com.aistack.litellm` | LaunchAgent | `RunAtLoad` | Passerelle au login |
| `com.aistack.colima` | LaunchAgent | `RunAtLoad` | **Optionnel** — choix explicite à l'installation |
| `com.aistack.agent-watch` | LaunchAgent | **`WatchPaths`** | Déclenche un agent au dépôt d'un fichier |
| `com.aistack.logrotate` | LaunchAgent | `StartCalendarInterval` | Purge quotidienne 03h15 |
| `com.aistack.vram` | **LaunchDaemon** | `RunAtLoad` (boot) | Plafond Metal — nécessite root |

### Le mécanisme `WatchPaths`, en détail

```xml
<key>WatchPaths</key>
<array>
    <string>__AI_STACK_ROOT__/agents/inbox</string>
</array>
<key>RunAtLoad</key>
<false/>          <!-- surtout pas : ce n'est pas un service, c'est un déclencheur -->
<key>KeepAlive</key>
<false/>          <!-- surtout pas : le script DOIT se terminer -->
<key>ThrottleInterval</key>
<integer>10</integer>
```

**Quatre contraintes imposées par `WatchPaths`**, toutes implémentées dans `run-agent.sh` :

| Contrainte | Pourquoi | Implémentation |
|---|---|---|
| launchd ne dit **pas quel fichier** a changé, et **fusionne** les changements rapprochés | c'est le comportement de FSEvents | le script liste lui-même le répertoire et traite **tous** les fichiers en attente |
| déplacer un fichier hors du répertoire **redéclenche** la notification | le déplacement est lui-même un changement → boucle infinie | **verrou atomique** par `mkdir` (opération atomique au niveau du système de fichiers), avec détection des verrous abandonnés |
| la notification arrive à la **création**, pas à la fermeture du descripteur | un gros fichier peut être en cours d'écriture | comparaison de taille à 1 s d'intervalle ; report si elle change |
| une tâche qui plante ne doit pas être **rejouée en boucle** | sinon un JSON malformé bloque le système | le fichier est déplacé hors de `inbox/` **avant** l'exécution |

### Trois pièges launchd, documentés

1. **`KeepAlive: true` annule vos arrêts volontaires.** La forme conditionnelle `{SuccessfulExit: false}` relance uniquement sur échec anormal.
2. **Un LaunchDaemon qui n'est pas `root:wheel 644` est refusé silencieusement.** Aucun message, aucun journal. C'est la cause n°1 des « mon daemon ne démarre pas ».
3. **launchd ne lit ni `~/.zshrc` ni `~/.bash_profile`.** Sans `PATH` explicite dans `EnvironmentVariables`, le script ne trouve ni `ollama`, ni `brew`, ni `docker`.

## 6.9 Étape 8 — Rotation des journaux

```bash
ai-manager.sh install-logrotate

# Simulation avant d'écrire dans /etc
sudo newsyslog -n -v -f /etc/newsyslog.d/ai-stack.conf

# Vérification
ai-manager.sh logs list
```

## 6.10 Étape 9 — Modèles et clés

```bash
ai-manager.sh models pull qwen3.5:4b          # local-fast
ai-manager.sh models pull qwen3.5:9b          # local-chat ET local-vision (multimodal)
ai-manager.sh models pull qwen3.6:35b-a3b     # local-moe ⭐
ai-manager.sh models pull qwen3.6:27b         # local-smart
ai-manager.sh models pull qwen3.6:27b-coding  # local-code
ai-manager.sh models pull bge-m3              # local-embed

# Reranker (GGUF, à télécharger depuis Hugging Face)
mkdir -p ~/ai-stack/data/rerank
# → placer bge-reranker-v2-m3-Q8_0.gguf dans ce répertoire

ai-manager.sh keys bootstrap                  # crée les 5 clés virtuelles
ai-manager.sh restart containers              # les conteneurs prennent les clés
```

**Les poids audio ne se téléchargent pas ici** — ils viennent de Hugging Face, pas d'Ollama, et `mlx-audio` les récupère **au premier appel** dans `data/audio/hf/`. Conséquence à connaître : la toute première transcription est lente (téléchargement de ~1,6 Go), les suivantes non. Pour éviter la surprise, on peut amorcer explicitement :

```bash
ai-manager.sh start audio
ai-manager.sh doctor audio        # provoque un vrai aller-retour TTS → STT,
                                  # donc le téléchargement des deux modèles
```

**Le modèle de diffusion pour ComfyUI** relève du même principe : il dépend de ce que vous voulez générer, ne s'installe pas via Ollama, et son graphe d'appel doit être exporté une fois depuis l'interface. `data/comfyui/workflows/README.md` détaille la marche à suivre. Tant que ce n'est pas fait, `/image/generate` renvoie une erreur explicite — les trois autres modalités fonctionnent sans lui.

## 6.11 Vérification finale

```bash
ai-manager.sh doctor
```

Ce diagnostic vérifie, dans l'ordre, les hypothèses **silencieuses** de l'architecture — celles dont l'invalidation produit une panne difficile à interpréter :

```
Dépendances          bash curl docker colima ollama jq openssl python3
Pont VM → hôte       ⭐ conteneur jetable → http://host.docker.internal:4000/health
                        (si échec : deux remèdes affichés, avec les commandes)
Exposition réseau    chaque service : loopback / mesh / 0.0.0.0 (erreur)
Chaîne d'inférence   Ollama joignable → LiteLLM joignable → complétion réelle
                        de bout en bout avec la clé `chat`
Bus de capacités     /health du bus → état de CHAQUE dépendance (LiteLLM,
                        Qdrant, ComfyUI) vu depuis l'intérieur du réseau Docker
Audio                appel STT réel via LiteLLM, puis appel TTS réel
Reranker             appel /rerank réel avec deux documents
Mémoire              plafond Metal appliqué, swap sous contrôle
```

Chaque bloc s'exécute aussi seul, ce qui est la bonne façon de déboguer une modalité en particulier :

```bash
ai-manager.sh doctor bus       # le bus voit-il ses dépendances ?
ai-manager.sh doctor audio     # STT et TTS répondent-ils vraiment ?
ai-manager.sh doctor net       # le pont VM → hôte tient-il ?
```

### Deux portées à lancer AVANT de démarrer quoi que ce soit

Toutes les sondes ci-dessus interrogent des services **vivants**. Deux portées
font l'inverse : elles lisent les fichiers, proxy éteint, et attrapent la
famille de pannes qui laisse **tous les voyants au vert**.

```bash
ai-manager.sh doctor config    # 35 contrôles entre les quatre sources de vérité
ai-manager.sh doctor guard     # 22 tests du garde-fou de contexte
```

C'est l'ordre utile : `config` d'abord, parce qu'un conteneur rattaché à aucun
réseau, un déploiement payant sans prix ou un `restart` qui éteint sans rallumer
ne se voient jamais à l'exécution — la stack démarre et se contente de ne pas
faire son travail, ou de facturer sans compter.

`doctor guard` est par ailleurs le **premier geste** quand quelqu'un signale que
« les réponses se sont dégradées » sans autre indice : le garde-fou est le seul
composant qui réécrit les requêtes, et sa défaillance ne produit aucune erreur.

> Voir §7.6 pour ce que ces deux suites vérifient exactement, et pourquoi
> chacun de leurs 44 contrôles a été vu échouer avant d'être retenu.

> **Ces sondes font de vrais appels, pas des `ping`.** `doctor audio` synthétise réellement une phrase et la retranscrit ; `doctor rerank` score réellement deux documents. Un service qui écoute sur son port mais répond n'importe quoi est le pire cas à diagnostiquer — c'est précisément celui que ces sondes attrapent.

---

<a name="section-7"></a>
# Section 7 — Outil d'administration centralisé

Fichier complet : `~/ai-stack/ai-manager.sh` (**4 640 lignes**, dont 1 512 de commentaire pur — soit un tiers du fichier, et c'est voulu : la plupart de ces commentaires expliquent *pourquoi* une ligne est écrite ainsi, ce qu'aucune relecture du code seul ne permet de retrouver).

## 7.1 Pourquoi cet outil existe

La stack mélange **trois mondes** : des processus natifs supervisés par launchd, des conteneurs orchestrés par Compose, et des réglages système appliqués par `sysctl`. Sans point d'entrée unique, l'administrateur jongle entre `docker compose`, `launchctl`, `brew`, `sysctl`, `ollama` et `kill` — en retenant à chaque fois les bons paramètres.

## 7.2 Les cinq principes de conception

| Principe | Mise en œuvre |
|---|---|
| **Aucune valeur en dur** | Tout vient de `.env`. Le catalogue des services est une table `nom\|type\|script\|port\|bind\|description` : ajouter un service, c'est ajouter une ligne. |
| **Idempotence** | `start` sur un service déjà démarré est un succès, pas une erreur. `ai-manager.sh start all` est rejouable sans danger. |
| **Échec bruyant** | Une dépendance manquante est signalée **avec la commande exacte qui la répare**, jamais par un plantage silencieux. |
| **Confirmation avant destruction** | Toute commande qui efface demande confirmation. `--yes` contourne, pour l'automatisation. |
| **Bash, pas zsh** | Portabilité vers launchd, cron et Linux. Cible **Bash 3.2** (la version livrée par macOS pour raisons de licence) : ni tableaux associatifs, ni `${var,,}`, ni `readarray`. |

## 7.3 Carte des commandes

```
  CONTRÔLE DES SERVICES
    start   [cible]        all · minimal · core · containers · ondemand · colima
                           ollama · litellm · mlx · rerank · audio · comfyui
                           open-webui · anythingllm · ai-bus · n8n · searxng · …
    stop    [cible]        mêmes cibles · « native » = tous les natifs
    restart [cible]        arrêt puis démarrage
    status                 tableau de bord complet

      all      = Colima → conteneurs core → Ollama → LiteLLM
                 (ordre imposé par les dépendances : inverser ferait
                  démarrer LiteLLM sans backend local, donc bascule
                  immédiate sur les replis CLOUD PAYANTS)
      minimal  = Ollama + LiteLLM seuls, empreinte mémoire minimale

      ⭐ Les moteurs de modalité (mlx · rerank · audio · comfyui) ne sont
        JAMAIS dans `all` : ils se démarrent à l'usage, et se coupent
        après. C'est la traduction opérationnelle du principe n°3 —
        une stack multi-usage ne peut pas tout garder chargé.

  MODÈLES LOCAUX                                        Ollama + MLX unifiés
    models list            inventaire des deux moteurs + occupation disque
    models ps              modèles résidents en mémoire unifiée
    models pull <m>        téléchargement            (--mlx pour MLX)
    models rm <m>          suppression               (--mlx pour MLX)
    models update          rafraîchit tous les modèles Ollama
    models unload          ⭐ libère la mémoire immédiatement (keep_alive=0)

  MISES À JOUR
    update all             brew + images + venvs + modèles
    update brew            paquets Homebrew, avec cleanup --prune=7
    update containers      images du scénario ACTIF (interface comprise) +
                           reconstruction d'ai-bus et ai-bus-mcp
    update venvs           réinstalle les 5 venvs DEPUIS LEURS VERROUS
    update lock [cible…]   recalcule les verrous (délai de carence 7 j)
    update ollama          binaire Ollama, avec redémarrage du service

  RESSOURCES ET MÉMOIRE
    resources              RAM unifiée, wired, compressée, swap, Metal,
                           CPU, processus de la stack, conteneurs, disque
    vram show|set|reset    plafond Metal (détection de clé + conversion)
    profile chat|heavy|image
                           ⭐ arbitrage global : décharge les modèles,
                           ajuste Metal, redimensionne Colima, persiste
    context show           fenêtre locale, coût KV par modèle, cohérence
                           du garde-fou, troncatures observées
    context cost <taille>  simule le coût mémoire sans rien appliquer
    context set <taille>   ⭐ modifie .env + config.yaml + le seuil du
                           garde-fou, puis propose de décharger et
                           redémarrer.  Taille : « 65536 » ou « 64k »

  RÉSEAU
    net status             IP Tailscale, interfaces utun, route par défaut
    net ports              table des ports + analyse d'exposition + lsof

  JOURNAUX ET ESPACE DISQUE
    logs list              volumétrie par service
    logs show <svc> [-f]   consultation unifiée (natif OU conteneur)
    logs rotate            force une rotation newsyslog
    logs purge             rétention + quota + troncature en place
    prune                  Docker, caches pip, journaux

  PASSERELLE ET BUDGET
    keys bootstrap         crée les 5 clés virtuelles (idempotent)
                           chat · bus · rag · agent · automation
    keys list              dépense et plafond de chaque clé
    keys revoke <profil>   ⭐ révocation d'urgence, sans arrêt de service
    budget                 tableau des dépenses + alerte macOS
    budget --check         mode silencieux pour launchd : n'écrit rien
                           tant qu'aucun seuil n'est franchi
    cloud list             ⭐ quels fournisseurs sont RÉELLEMENT configurés,
                           ce que chacun sert, et les modèles visés
    cloud pricing          ⭐ tarif déclaré par déploiement — SORT EN ERREUR
                           si l'un en manque : un modèle sans prix est un
                           budget illimité que rien ne signale (§4.5, niveau −1)
    cloud test <alias>     sonde une voie de bout en bout (coût négligeable)
                           et traduit 401 / 403 / 404 en cause probable

  INSTALLATION ET DIAGNOSTIC
    secrets init|show      génération / vérification des secrets
    install-launchd        services launchd
    install-logrotate      configuration newsyslog
    doctor [all|deps|net|llm|bus|audio|rerank|mem|cloud|config|guard
            |storage|librechat]
                           ⭐ diagnostic de bout en bout — chaque portée
                           fait de VRAIS appels, pas des sondes de port
    doctor librechat --deep  ⭐ scénario B : ce que seule la machine réelle
                           peut faire — existence des tags d'images,
                           construction de la façade MCP, healthchecks,
                           mongodump. Exige réseau et démon Docker.
    backup                 sauvegarde sélective + pg_dump + mongodump (B)
    compose <args…>        passe-plat vers docker compose

  TESTS AUTOMATIQUES  (ni .env ni stack démarrée — §7.7)
    test [famille…]        statique · coherence · unitaires · integration
                           · installation (macOS simulé) · compose

  OPTIONS GLOBALES
    --yes  --debug  --quiet  --no-color  --root <chemin>
```

## 7.4 Les commandes qui font la différence au quotidien

*(Le titre annonçait « les huit commandes ». L'ajout de `backup` en a fait neuf,
et le compte est devenu faux au moment même où la section s'améliorait — la
dérive exacte que le contrôle 28 traque ailleurs. Plutôt que de compter à la
main un nombre qui rebougera, le titre ne le porte plus : supprimer une
affirmation vaut mieux que la maintenir.)*

### `status` — le tableau de bord

Croise trois sources : fichiers PID pour les natifs, `docker ps` + `healthcheck` pour les conteneurs, `colima status` pour la VM. Détecte l'état **EXTERNE** : un port occupé par un processus que le CLI ne gère pas (typiquement Ollama.app lancé depuis la barre de menus) — cause fréquente de « ça ne démarre pas » sans message clair.

**Il suit le scénario actif.** L'en-tête du bloc conteneurs annonce lequel, la
liste montre les services de ce scénario **et seulement eux**, et la ligne
« Chat quotidien » des points d'accès pointe vers l'interface réellement
démarrée :

```
  SERVICES APPLICATIFS (conteneurs) — scénario B — LibreChat
  librechat              ARRÊTÉ     Interface de chat — scénario B
  mongodb                ARRÊTÉ     Base de LibreChat (réseau dédié, scénario B)
  ai-bus-mcp             ARRÊTÉ     Façade MCP du bus pour LibreChat (scénario B)
  ai-bus                 ARRÊTÉ     Bus de capacités : RAG, image, audio, fichiers
  …

  POINTS D'ACCÈS
  Chat quotidien      http://127.0.0.1:3080   (LibreChat)
```

> Ce n'était pas le cas avant la relecture du scénario B, et les trois défauts
> qui s'y cachaient sont instructifs (§8.7) : la liste était **figée** sur le
> scénario A — LibreChat n'apparaissait nulle part et `open-webui ARRÊTÉ` se
> lisait comme une panne ; l'URL affichée menait à un port **où rien
> n'écoute** ; et tout service arrêté était accusé d'être « non géré —
> corrigez le catalogue », un diagnostic faux sur l'état le plus courant.
> Les trois sont désormais couverts par le contrôle 29, qui **exécute** la
> commande sous les deux scénarios.

### `models unload` — la commande la plus utile

Libère la mémoire unifiée **sans attendre** l'expiration de `keep_alive`. Le mécanisme : une requête avec `keep_alive: 0` demande à Ollama de décharger dès la fin de l'appel.

Avant une session ComfyUI, avant un gros build, avant de fermer le portable : une commande, et 20 Go reviennent.

### `context` — l'arbitrage entre mémoire et facture

C'est le seul réglage de la stack qui échange **directement** de la mémoire unifiée contre de la dépense cloud, dans un sens comme dans l'autre :

```
fenêtre trop petite   →  dépassement  →  cloud-longctx  →  PAYANT
fenêtre plus grande   →  pas de dépassement            →  0 €
                      →  mais du KV cache en plus, pris sur Metal
```

Sans outil, le modifier demande d'éditer **deux fichiers** — `.env` pour Ollama, `config.yaml` pour les cinq déclarations `max_input_tokens` — de penser au seuil du garde-fou qui doit rester en dessous, puis de redémarrer deux services et de décharger les modèles. Quatre occasions de se tromper, dont trois échouent **silencieusement** : la stack continue de tourner avec des valeurs incohérentes.

```bash
ai-manager.sh context show        # état, coût KV par modèle, troncatures observées
ai-manager.sh context cost 64k    # simule sans appliquer
ai-manager.sh context set 64k     # applique les quatre changements d'un coup
```

`show` affiche le tableau du coût KV modèle par modèle, **et** le nombre de troncatures réellement survenues. C'est ce compteur qui tranche : chaque troncature est une escalade cloud qui n'a pas eu lieu. Au-delà d'une vingtaine par mois, élargir la fenêtre coûte moins cher que de payer les escalades.

> **Deux détails que la commande prend en charge à votre place.** Le seuil du garde-fou est recalculé à 90 % de la nouvelle fenêtre — sinon il coupe après elle et ne protège plus de rien. Et le déchargement des modèles est proposé explicitement : **un modèle déjà chargé garde son ancienne fenêtre**, puisqu'elle est fixée à l'allocation du KV cache. Sans déchargement, le nouveau réglage semble sans effet.

### `profile` — l'arbitrage global

Un profil n'est pas un réglage isolé. Sur mémoire unifiée, augmenter la part de Metal réduit mécaniquement celle de la VM. La commande enchaîne les cinq opérations dans le bon ordre :

```
1. décharge les modèles résidents      ← AVANT de changer le plafond, sinon un
                                          modèle déjà chargé occupe une mémoire
                                          que le nouveau plafond ne prévoit plus
2. (profil image) arrête Ollama        ← rend la totalité de son empreinte
3. applique le plafond Metal           ← avec garde-fou à 85 % de la RAM
4. redimensionne Colima                ← nécessite un redémarrage de la VM
5. persiste dans .env                  ← le profil survit au reboot
```

### `doctor net` — le test qui compte

Lance un conteneur jetable qui appelle LiteLLM sur l'hôte. C'est le seul test qui valide réellement le franchissement VM → hôte. En cas d'échec, il **affiche les deux remèdes avec leurs commandes** plutôt que de laisser l'administrateur chercher.

### `budget` — la visibilité financière

Lit les dépenses par clé virtuelle, calcule le pourcentage consommé, et déclenche une **notification macOS native** aux seuils de 75 % et 95 %. Rien ne remplace le fait de savoir avant d'être coupé.

### `cloud pricing` — le contrôle dont on ne voit jamais l'utilité, jusqu'au jour où

C'est la commande la plus ingrate de l'outil : quand tout va bien, elle affiche un tableau et dit que tout va bien.

Elle existe pour une seule situation, et cette situation ne produit **aucun symptôme**. Quand LiteLLM ne connaît pas le prix d'un modèle, il ne refuse pas l'appel : il enregistre la dépense à zéro. L'enveloppe du client ne descend jamais, la dégradation vers le local ne se déclenche jamais, le garde-fou n'est jamais atteint — et `budget` affiche 0,00 $ pendant que le fournisseur facture. Tous les garde-fous restent visiblement en place, et aucun ne fonctionne.

```bash
ai-manager.sh cloud pricing
#   cloud-turbo   groq/llama-3.3-70b-versatile      MANQUANT   MANQUANT
#   ERROR 1 déploiement(s) payant(s) SANS PRIX DÉCLARÉ
```

Elle sort en code d'erreur, ce qui la rend utilisable dans un script. Le même contrôle est intégré à `doctor cloud`, et y compte comme un **échec** de diagnostic — pas comme un avertissement : une comptabilité fausse rend décoratif l'ensemble du dispositif budgétaire.

### `logs purge` — la troncature en place

Le détail technique qui compte :

```bash
: > "${fichier}"     # vide SANS supprimer
```

Le descripteur du processus reste valide, il continue d'écrire à partir de zéro. Un `rm` obligerait à redémarrer le service pour récupérer l'espace — sur un journal de 4 Go, la différence est immédiate.

### `backup` — ce qui est dans l'archive, et ce qui n'y est pas

L'archive fait ~200 Mo, pas 400 Go : les poids de modèles, les caches et les
environnements Python en sont exclus parce qu'ils se retéléchargent à
l'identique. Ce qui reste est **irremplaçable** — les conversations, les
espaces documentaires, les workflows n8n, les budgets LiteLLM, et `.env`.

Deux bases ne se copient pas fichier par fichier sans risque, parce qu'une
copie à chaud n'est pas garantie cohérente. `backup.sh` en fait donc un dump
propre en plus de la copie :

| Base | Dump | Ce qu'on perd sans lui |
|---|---|---|
| PostgreSQL | `pg_dump` | budgets, clés virtuelles, historique de dépense |
| MongoDB *(scénario B)* | `mongodump` | **toutes** les conversations, comptes et agents LibreChat |

> **Trois répertoires sont volontairement hors sauvegarde**, et c'est désormais
> **écrit** plutôt que sous-entendu : `data/valkey` (cache, se reconstruit),
> `data/meilisearch` (index dérivé de MongoDB, se réindexe) et `sandbox` (sas
> d'échange des agents — ⚠ un résultat laissé dans `sandbox/out` n'est *pas*
> dans l'archive).
>
> La variable `BACKUP_EXCLUDE_DATA` les déclare, le manifeste de chaque archive
> les rappelle, et le **contrôle 31** exige que *tout* montage de l'hôte relève
> de l'une des deux listes. Avant cela, rien ne distinguait « écarté sciemment »
> d'« oublié » : le prochain service ajouté avec ses données serait passé au
> travers de la même façon, et l'absence ne se serait découverte qu'à la
> restauration.

## 7.5 Architecture interne

```
ai-manager.sh
│
├── résolution de la racine (suit les liens symboliques)
│     ⇒ ln -sf ~/ai-stack/ai-manager.sh /usr/local/bin/ai   fonctionne
│
├── source bin/lib/common.sh
│     ├── journalisation à niveaux + couleurs conditionnelles
│     │     (désactivées hors terminal : des séquences ANSI dans un
│     │      fichier de log le rendent illisible)
│     ├── ais_load_env       set -a + contrôle des permissions 600
│     ├── ais_require_vars   indirection ${!nom}
│     ├── ais_assert_no_placeholder   refuse les secrets CHANGEME
│     ├── ais_pid_of         nettoie les PID orphelins au vol
│     ├── ais_stop_pid       SIGTERM → attente → SIGKILL
│     ├── ais_port_open      /dev/tcp, aucune dépendance externe
│     └── ais_notify         notification macOS via osascript
│
├── catalogue des services (table texte, pas de tableau associatif)
│     nom|type|script|port_var|bind_var|description
│
├── 23 blocs de commandes
│
└── main() — options globales, puis aiguillage
```

**Une subtilité Bash importante**, documentée dans le code : `IFS` est restreint à `\n\t` en tête de script. C'est la protection standard contre les chemins contenant des espaces. Conséquence à connaître : une expansion non protégée (`for x in ${LISTE}`) ne serait **pas** découpée sur les espaces. Les boucles énumèrent donc les noms en clair, et les rares endroits qui ont besoin du découpage par espace posent un `IFS=' '` local — chaque cas est commenté sur place.

## 7.6 Qualité du code — et comment elle est vérifiée

### Ce qui passe à chaque modification

- `bash -n` sur les **17** scripts — validation syntaxique
- `shellcheck -S style` — **et non `-S warning`**, voir l'encadré ci-dessous
- `plutil -lint` sur les **7** plists
- validation YAML de `compose.yml`, `config.yaml` et `settings.yml`
- `python3 -m py_compile` sur les **6** fichiers Python
- contrôle croisé : chacune des **83** variables référencées par `compose.yml`
  et des **52** référencées par `config.yaml` existe bien dans `.env.example`

> **Pourquoi `-S style` et non `-S warning`.**
> Deux fautes introduites pendant la relecture de ce dépôt n'étaient visibles
> qu'à ce niveau, et les deux produisent du code qui s'installe et se lit bien :
>
> - des **antiquotes dans un message** — `ais_info "Portée : \`lsof\` sans
>   privilèges…"`. En français, entourer un nom de commande d'antiquotes est un
>   réflexe de rédaction ; en Bash, entre guillemets doubles, c'est une
>   substitution de commande. Le message *exécute* `lsof`. shellcheck le
>   signale sous `SC2006`, classé « style » : muet en `warning` ;
> - une **apostrophe dans une valeur par défaut** — `"${USER:-l'utilisateur
>   courant}"`. Bash y lit l'ouverture d'une chaîne simple, même entre
>   guillemets doubles, et avale le reste du fichier jusqu'à l'apostrophe
>   suivante. L'erreur se signale des dizaines de lignes plus bas, sur une
>   ligne parfaitement correcte : le message d'erreur désigne un innocent.
>
> Les 24 signalements restants à ce niveau sont tous des faux positifs
> structurels (`SC1091` sur le `source` de la bibliothèque, `SC2153` sur les
> variables venant de `.env`, `SC2317` sur les fonctions appelées par `trap`).
> Chacun est justifié par écrit dans la liste `TOLERE` de `verify-coherence.py`
> — une liste d'exceptions sans motif écrit redevient une passoire.

### Les deux suites de vérification

Elles répondent à la même question — *ce que le code fait correspond-il à ce que
la documentation affirme ?* — et se lancent **proxy éteint**, ce qui est la
condition pour qu'elles soient réellement lancées : un contrôle qui exige que la
stack tourne n'est jamais exécuté au moment où il servirait, c'est-à-dire avant
de démarrer.

```bash
ai-manager.sh doctor config    # 35 contrôles de cohérence entre les fichiers
ai-manager.sh doctor guard     # 22 tests du garde-fou de contexte
```

**`doctor config`** (`scripts/verify-coherence.py`) confronte les quatre sources
de vérité — `.env.example`, `config.yaml`, `compose.yml`, `ai-manager.sh` — plus
le gabarit newsyslog et les plists. Aucun de ses 35 contrôles n'est théorique :
chacun est né d'un défaut **réel** trouvé dans ce projet, et chacun a été vu
échouer sur un test négatif avant d'être retenu.

**`doctor guard`** (`scripts/test-context-guard.py`) couvre le seul composant de
la stack qui **réécrit** les requêtes des utilisateurs. Cette position lui donne
un pouvoir de nuisance particulier : quand il se trompe, il ne lève pas
d'erreur — il livre une réponse plausible à une question amputée. Le symptôme
n'est pas une panne, c'est une baisse de qualité que personne n'impute jamais au
bon coupable. Les tests tournent avec une doublure de `CustomLogger` : ni proxy,
ni clé d'API, ni réseau.

### La règle qui gouverne les deux

> **Aucun contrôle n'entre dans la stack sans qu'on ait démontré qu'il échoue.**
> On réintroduit le défaut, on vérifie que le contrôle passe au rouge et que le
> code de retour est non nul. Un contrôle qu'on n'a jamais vu échouer n'est pas
> un contrôle, c'est une décoration.

Cette règle est née d'un constat : sur les quarante défauts confirmés lors de la
relecture intégrale, **vingt et un** appartenaient à la même famille — un
contrôle, un message ou un indicateur affirmant une garantie que le code ne
fournissait pas, et structurellement incapable de s'en apercevoir. Leur
signature commune est ce qui les rend coûteux :

| | Bogue ordinaire | Défaut de cette famille |
|---|---|---|
| Symptôme | erreur, trace, code de retour | **aucun** |
| Voyants | rouges | **verts** |
| Découverte | immédiate | facture, disque plein, qualité qui glisse |
| Imputation | directe | *jamais au bon coupable* |

La relecture du scénario B, conduite ensuite, a **confirmé le motif au lieu de
le démentir** : ses deux dernières unités ont produit dix-sept défauts, dont
quinze de cette famille. La proportion ne baisse pas d'une relecture à l'autre.

Elle a aussi ajouté une **cinquième règle**, née d'un test négatif qui a berné
le contrôle qu'il devait éprouver :

> **On éprouve un comportement en l'exécutant, pas en le relisant.**
> La première version du contrôle 27 cherchait la chaîne `ais_die 78` dans le
> corps d'une fonction. Déplacer ce `ais_die` sur une branche **inatteignable**
> laissait la chaîne en place et le contrôle vert — alors que la fonction
> acceptait désormais n'importe quelle valeur. Chercher un mot atteste de la
> présence d'un mot, jamais d'un comportement.

Les cinq contrôles nés de cette relecture (**27 à 31**) lancent donc réellement
la commande, dans une racine temporaire :

| Contrôle | Ce qu'il exécute vraiment |
|---|---|
| **27** | `ais_ui_profile` avec une valeur invalide d'`AI_STACK_UI` — et vérifie que le code 78 remonte jusqu'à l'appelant |
| **28** | `test-context-guard.py`, pour connaître le nombre réel de tests, puis compare tous les nombres annoncés dans la documentation |
| **29** | `ai-manager.sh status` **sous les deux scénarios** — trois défauts n'étaient visibles d'aucune autre façon |
| **30** | `ai-manager.sh secrets init` sur une racine **sans `.env`**, c'est-à-dire le tout premier geste d'une installation |
| **31** | confronte chaque montage de l'hôte aux listes de sauvegarde : sauvegardé, ou explicitement écarté — pas de troisième cas |

Le contrôle 28 mérite une mention à part : il vérifie **le fichier qui le
contient**. Son premier passage a trouvé sept endroits — dont l'aide en ligne du
CLI — annonçant une couverture périmée. Rien n'immunise un fichier contre son
propre sujet.

Le détail complet, avec l'inventaire des vingt et un, figure dans
**ADR-005 — Tout contrôle doit pouvoir échouer**.

---

## 7.7 Tests automatiques — la suite qui tourne sans Mac

`doctor config` confronte les fichiers entre eux ; `doctor` interroge une stack qui tourne. Restait un angle mort, qu'aucune des deux ne couvre : **ce que la stack attend des bibliothèques et des outils qu'elle installe**, et **l'installation elle-même**, qui ne s'éprouvait que sur un Mac neuf. La v1.8 ajoute une suite de tests qui ne demande ni `.env` ni service démarré (**ADR-008**) :

```bash
ai-manager.sh test                 # tout
ai-manager.sh test installation    # une famille
```

| Famille | Ce qu'elle vérifie | Ce qu'elle a trouvé en v1.8 |
|---|---|---|
| `statique` | `bash -n` et shellcheck sur tous les scripts, yamllint, compilation Python | — |
| `coherence` | les 35 contrôles de `doctor config` + les 22 tests du garde-fou | contrôle 25 devenu incapable d'échouer après le passage aux verrous |
| `unitaires` | bus de capacités (20 tests) et façade MCP (7 tests), dépendances simulées par respx, **vraie** bibliothèque FastMCP branchée sur le **vrai** bus | API `query` de Qdrant, outils MCP dérivés, refus de démarrer à vide |
| `integration` | `config.yaml` chargé dans le **vrai** routeur de la version de LiteLLM du verrou ; chaque réglage effectivement lu ; repli de panne ; coût OpenRouter simulé | `retry_policy`, `disable_swagger_ui`, `salt_key` jamais lus |
| `installation` | `00-bootstrap.sh --sans-demarrage` exécuté dans un **macOS simulé** (doublures de `brew`, `launchctl`, `sysctl`, `uv`…), puis `keys`, `secrets`, `update`, `context` | greffon compose invisible, `keys bootstrap` qui n'appliquait pas les nouveaux budgets, `update containers` qui oubliait l'interface |
| `compose` | `docker compose config` des scénarios A et B | — |

**La simulation d'installation** exécute les *vrais* scripts, ligne à ligne, dans une copie jetable du dépôt, avec un `HOME` et une racine système jetables. Les doublures (`tests/install/fakebin/_doublure`) ne font que consigner les appels et imiter ce qui est utile : `plutil -lint` valide réellement le XML des plists, `newsyslog -n` vérifie réellement la forme des règles, `docker compose version` reproduit le vrai piège du greffon invisible. Ce qu'elle **ne** prouve **pas** : qu'Homebrew, launchd ou Metal se comportent comme leurs doublures — cela reste l'affaire de `doctor` sur la machine réelle.

**L'intégration continue** (`.github/workflows/ci.yml`) rejoue tout cela à chaque poussée, et ajoute ce qu'aucune machine de développement ne fait seule : la simulation d'installation sur un **vrai macOS arm64** (Bash 3.2, `sed` et `date` BSD), la construction réelle des deux images depuis leurs verrous, et une vérification hebdomadaire que chaque image épinglée existe encore dans son registre.

---

<a name="section-8"></a>
# Section 8 — Scénario B : LibreChat à la place d'Open WebUI

Cette section décrit une **variante**, pas une évolution. Le scénario A reste le
défaut livré ; B se démarre par une variable et se défait par la même. Les deux
partagent tout le reste : la passerelle, le bus, les moteurs, les bases, les
clés virtuelles et les enveloppes budgétaires.

## 8.1 Ce qui change, et ce qui ne change pas

```
                    SCÉNARIO A                      SCÉNARIO B
   ─────────────────────────────────────────────────────────────────────
   Interface        Open WebUI  :8080               LibreChat  :3080
   Base de l'IHM    SQLite embarqué                 MongoDB (conteneur)
   Outils du bus    OpenAPI direct                  MCP via ai-bus-mcp
   Recherche conv.  intégrée                        Meilisearch (optionnel)
   ─────────────────────────────────────────────────────────────────────
   IDENTIQUE :  LiteLLM · les 19 alias · les 5 clés virtuelles · les
                enveloppes · le bus et ses 9 capacités · Qdrant · le
                corpus · AnythingLLM · les agents · n8n · les moteurs
                natifs · le garde-fou de contexte · la posture réseau
```

**Une seule ligne bascule :**

```bash
AI_STACK_UI="librechat"        # dans .env  (défaut : "openwebui")
ai-manager.sh restart containers
```

Aucun fichier n'est réécrit. Le CLI ajoute `compose/compose.librechat.yml` au
jeu de fichiers Compose et sélectionne le profil d'interface correspondant.
Revenir en arrière est la même ligne dans l'autre sens — les conversations de
chaque interface restent dans leur base respective.

## 8.2 Pourquoi on voudrait basculer

| Ce que LibreChat apporte | Ce que cela change concrètement |
|---|---|
| **Agents natifs** | Construction d'agents dans l'interface, avec outils et instructions persistantes. Dans le scénario A, un agent se dépose en JSON dans `agents/inbox/` — plus puissant, mais moins immédiat. |
| **MCP de première classe** | Le protocole que l'écosystème adopte. Brancher un serveur MCP tiers est une entrée dans `librechat.yaml`, sans passerelle. |
| **Gestion multi-utilisateurs réelle** | Comptes, rôles, partage de presets et de prompts. Pertinent dès qu'un second utilisateur existe. |
| **Ramifications de conversation** | Reprendre une conversation à un tour antérieur pour explorer une autre voie, sans perdre la première. |
| **Presets et paramètres par conversation** | Température, prompt système et modèle enregistrés ensemble et rappelables. |

Et ce qu'on **perd** en quittant Open WebUI :

| | |
|---|---|
| **Dépôt de fichier immédiat** | C'est le vrai recul, et il vient d'un choix documenté (ADR-006) : le pipeline RAG natif de LibreChat n'est pas déployé. Un document se dépose par l'outil `rag_ingest` du bus et devient interrogeable après vectorisation, pas dans la seconde. |
| **Simplicité d'exploitation** | Un moteur de stockage de plus à sauvegarder, surveiller et mettre à jour. |
| **Empreinte mémoire** | +610 Mo, pris sur les 7 Go de marge anti-swap (§8.3). |

> **Le critère de choix, en une phrase.** Si l'usage est *une personne qui
> converse et travaille ses documents*, A reste préférable — plus léger, dépôt
> de fichier immédiat. Si l'usage est *construire et éprouver des agents, ou
> partager la stack à plusieurs*, B le justifie.

## 8.3 Le coût mémoire, chiffré

| | A | B |
|---|---|---|
| Interface | Open WebUI ~250 Mo | LibreChat ~450 Mo |
| Base de l'interface | — (SQLite) | **MongoDB ~350 Mo** |
| Façade d'outils | — | ai-bus-mcp ~60 Mo |
| Recherche de conversations | — | Meilisearch ~120 Mo *(désactivé par défaut)* |
| **Total** | **~250 Mo** | **~860 Mo** *(hors Meilisearch ; ~980 Mo avec)* |

*(La ligne Meilisearch est chiffrée mais **exclue du total** : le service est
désactivé par défaut. Additionner la colonne donne 980 Mo — c'est le coût
avec la recherche de conversations activée.)*

Le budget du profil `chat` (§2.5) laissait 7 Go de marge contre le swap. Le
scénario B en consomme ~0,6 Go : la marge tombe à **6,4 Go**. C'est confortable,
et il faut savoir que ce n'est pas gratuit — sur mémoire unifiée, la marge est
ce qui empêche le débit d'inférence de s'effondrer.

> **⚠ Le réglage qui décide si B coûte 350 Mo ou 3 Go.**
> Sans borne explicite, MongoDB s'octroie **la moitié de la RAM visible moins
> 1 Go**, soit ~3 Go dans une VM Colima de 8 Go — pour une base qui contiendra
> quelques dizaines de mégaoctets de conversations. `MONGO_CACHE_GB="0.25"` le
> borne. C'est la variable la plus importante de tout ce bloc.

## 8.4 Mise en œuvre

```bash
# 1. Les secrets du scénario B (idempotent : ne touche pas aux autres)
ai-manager.sh secrets init

# 2. Basculer
sed -i '' 's/^AI_STACK_UI=.*/AI_STACK_UI="librechat"/' ~/ai-stack/.env

# 3. Vérifier AVANT de démarrer — 35 contrôles, proxy éteint
ai-manager.sh doctor config

# 4. Démarrer
ai-manager.sh restart containers

# 5. Diagnostic du scénario
ai-manager.sh doctor librechat
```

### Deux gestes à faire tout de suite après le premier démarrage

**1. Prendre le compte propriétaire.** LibreChat n'a pas de compte par défaut :
**le premier visiteur s'inscrit et devient administrateur.** Entre le démarrage
du conteneur et cette inscription, l'interface est offerte au premier venu — la
fenêtre est étroite sur une machine dont rien n'est publié hors de la boucle
locale, elle ne l'est pas si le mesh VPN est déjà actif et partagé.

```bash
open http://127.0.0.1:3080          # créer le compte MAINTENANT
```

**2. Refermer l'inscription.**

```bash
# dans .env
LIBRECHAT_ALLOW_REGISTRATION="false"
ai-manager.sh restart containers
```

`doctor librechat` le rappelle tant que ce n'est pas fait.

### Ce que le diagnostic vérifie

```
LIBRECHAT_CREDS_KEY    exactement 64 caractères   ← longueur IMPOSÉE
LIBRECHAT_CREDS_IV     exactement 32 caractères   ← idem
Inscription            encore ouverte ?
SEARCH ↔ Meilisearch   les deux réglages sont-ils cohérents ?
RAG_API_URL            reste-t-elle vide ? (ADR-006)
Façade MCP             tourne-t-elle, et expose-t-elle des outils ?
```

> **Les deux longueurs ne sont pas du zèle.** LibreChat démarre parfaitement
> avec un `CREDS_KEY` de mauvaise taille : l'échec survient au moment où
> l'utilisateur enregistre ou relit un identifiant, avec un message qui ne
> nomme aucune des deux variables. C'est une panne différée de plusieurs jours,
> que deux comparaisons de longueur suppriment.

## 8.5 La façade MCP — pourquoi elle ne réimplémente rien

Open WebUI consomme des serveurs d'outils **OpenAPI** ; LibreChat consomme du
**MCP**. C'est la seule incompatibilité réelle entre les deux scénarios.

La tentation serait d'écrire un serveur MCP avec neuf outils appelant Qdrant,
ComfyUI et mlx-audio. Ce serait une **seconde implémentation** des mêmes
capacités : la première dérive qu'on oublierait de reporter produirait deux
comportements différents selon l'interface — exactement le cloisonnement que le
principe n°6 existe pour empêcher.

```
   ┌──────────┐   OpenAPI     ┌──────────────┐    MCP     ┌───────────┐
   │  ai-bus  │ ────────────▶ │  ai-bus-mcp  │ ─────────▶ │ LibreChat │
   │ 9 routes │ /openapi.json │  0 route     │            │           │
   └────┬─────┘  (lu au       │  métier      │            └───────────┘
        │         démarrage)  └──────────────┘
        └──── Open WebUI (scénario A) consomme le MÊME bus, en direct
```

`FastMCP.from_openapi()` dérive les outils du schéma que le bus publie déjà.
**Ajouter une route au bus la rend disponible dans les deux scénarios sans
toucher à la façade.**

La façade porte elle-même la clé du bus : LibreChat n'en a jamais connaissance,
et la façade n'est pas publiée sur l'hôte. Compromettre l'interface ne donne pas
accès aux capacités depuis l'extérieur du réseau Docker.

> **Ce que cette approche coûte.** Les outils MCP portent les `summary` et
> `description` du schéma OpenAPI du bus. Un modèle choisit ses outils sur cette
> seule foi : ces textes cessent d'être de la documentation pour devenir du
> **comportement**. LibreChat y est plus sensible qu'Open WebUI, qui les
> présente aussi à un humain capable de corriger le tir.

> **Correction v1.8 — LibreChat bloque par défaut les serveurs MCP privés.**
> Sa protection contre la falsification de requêtes (SSRF) refuse toute
> connexion MCP vers une adresse privée, ce qu'est `ai-bus-mcp:9101` sur le
> réseau Docker. Sans exemption, LibreChat démarre, la façade aussi, et
> **aucun outil n'apparaît** — sans une ligne d'erreur côté utilisateur.
> `conf/librechat/librechat.yaml` exempte donc ce seul couple hôte:port par
> `mcpSettings.allowedAddresses` (vérifié en LibreChat 0.8.9). On n'utilise
> **pas** `allowedDomains` : c'est une liste blanche stricte, qui couperait
> toute autre destination.

## 8.6 Deux pièges vérifiés plutôt que supposés

Les deux ont été testés avec `docker compose config` avant d'être contournés.
Ils valent d'être écrits, parce que l'intuition se trompe dans les deux cas.

**Les listes `profiles` de deux fichiers sont FUSIONNÉES, pas remplacées.**
Neutraliser Open WebUI en surchargeant son profil depuis la superposition ne
marche pas : le service se retrouve avec `["ui-a", "jamais"]` et `--profile
ui-a` le démarre quand même. **Les deux interfaces tourneraient en parallèle**,
chacune consommant sa mémoire et tenant son propre historique, sans que rien ne
le signale. D'où des profils d'interface symétriques (`ui-a` / `ui-b`), et un
CLI qui en sélectionne exactement un.

**Une ancre YAML ne traverse pas les fichiers.** Compose analyse chaque fichier
comme un document indépendant *avant* de les fusionner :

```
$ docker compose -f base.yml -f overlay.yml config
yaml: line 3: unknown anchor 'common' referenced
```

La superposition doit donc redéfinir `x-logging`, `x-restart`, `x-hostgw` et
`x-security`. L'échec initial est bruyant ; la **dérive** qui suivrait ne le
serait pas — on relève `max-size` dans `compose.yml`, on oublie la
superposition, et quatre conteneurs écrivent sans la borne qu'on croit avoir
posée partout. Le contrôle n°23 compare les deux blocs et échoue s'ils
divergent.

## 8.7 État de vérification — ce qui est éprouvé et ce qui ne l'est pas

Le scénario B a **désormais subi la même relecture ligne à ligne que le
scénario A**, en cinq unités : la superposition Compose, `librechat.yaml` et son
bloc `.env`, la façade MCP, les greffes dans `ai-manager.sh`, puis `backup.sh`
et la suite de vérification elle-même. Le tableau ci-dessous dit où en est
chaque chose — y compris ce qui reste hors de portée.

### Ce que la relecture de B a effectivement trouvé

La relecture n'a pas été une formalité. Les trois premières unités avaient déjà
corrigé trois épinglages **inventés** — `fastmcp` visé en 2.x pour un paquet en
4.x, `httpx` au lieu de `httpx2`, un `version:` de `librechat.yaml` qui
n'existait pas — et la perte silencieuse de `TZ` dans les quatre services de B.

Les **deux dernières unités** — les greffes dans `ai-manager.sh`, puis
`backup.sh` et la suite de vérification elle-même — ont produit à elles seules
**dix-sept défauts confirmés**, dont plusieurs dans du code partagé par les deux
scénarios. Les plus coûteux, par ordre de gravité :

| # | Défaut | Ce qu'il produisait | Contrôle né de là |
|---|--------|---------------------|-------------------|
| 1 | `AI_STACK_UI` comparée à la chaîne `"librechat"` en **trois** endroits | une faute de casse dans `.env` — `LibreChat` — retombait en silence sur le scénario A. Conséquence la plus chère : **`backup.sh` sautait `mongodump`** et l'archive, annoncée réussie, ne contenait aucune conversation | **27** |
| 2 | `secrets init` mourait sur `AI_STACK_CONF: unbound variable` | sur une machine **neuve** — le cas le plus courant — après avoir généré les 21 secrets et **avant** de substituer `__SEARXNG_SECRET__`. Ce littéral restait le secret réel de SearXNG, identique sur toute installation | **30** |
| 3 | `status` affichait « type « container » non géré — corrigez le catalogue » | pour **tout** service arrêté, dans les deux scénarios : un diagnostic faux, accusant le catalogue, sur la commande la plus utilisée | **29** |
| 4 | `status` ignorait le scénario B | LibreChat, MongoDB et la façade MCP n'apparaissaient nulle part ; `open-webui ARRÊTÉ` se lisait comme une panne | **29** |
| 5 | « Chat quotidien » pointait toujours vers le port d'Open WebUI | en scénario B, l'URL affichée mène à un port où **rien n'écoute** — et c'est la ligne qu'on copie-colle | **29** |
| 6 | `restart librechat` répondait « Cible inconnue » | `start` et `stop` acceptaient les quatre services de B, `restart` non : une troisième liste écrite à la main | **8** (étendu) |
| 7 | trois montages de données sans décision de sauvegarde écrite | rien ne distinguait « écarté sciemment » d'« oublié » ; le prochain service ajouté serait passé au travers de la même façon | **31** |
| 8 | `verify-scenario-b.sh` §5 : `mongodump \| head -c \| wc -c \| grep -qv '^0$'` | **deux** fautes en sens contraires — SIGPIPE sous `pipefail` faisait échouer le contrôle dans le cas normal, et le `wc` de macOS (aligné à droite) le faisait réussir sur un dump **vide** | réécrit |
| 9 | `verify-coherence.py` : le contrôle 19 écrasait le dictionnaire `env` | tout contrôle ultérieur lisant `env` comparait aux variables d'un plist au lieu de `.env`. Symptôme : un silence, pas une erreur | sentinelle dans **31** |
| 10 | le contrôle 2 annonçait « 0 alias, tous déclarés » **en vert** | une liste vide ne veut pas dire « aucun alias » : elle veut dire que l'analyse a cessé de fonctionner | garde ajouté |

Les sept autres relèvent de la même famille : documentation qui annonce une
couverture qu'elle n'a pas (« vingt-deux » écrits en sept endroits pour
trente et un exécutés), argument non validé de `doctor`, code mort qui laisse
croire à une syntaxe acceptée, en-tête de `backup.sh` muet sur le scénario B.

*(Le chiffre est écrit en toutes lettres à dessein : le contrôle 28 relit les
nombres de contrôles annoncés dans toute la documentation, et une citation
historique en chiffres ferait échouer le contrôle sur une phrase pourtant
exacte.)*

> **Le motif se répète, et il mérite d'être nommé.** Sur ces dix-sept défauts,
> **quinze** sont des affirmations que le code ne tenait pas et qui étaient
> structurellement incapables de se signaler : un message qui accuse, un
> tableau qui omet, une liste qui vieillit, un contrôle vert parce qu'il n'a
> rien lu. C'est exactement l'objet de l'**ADR-005**, et c'est la raison pour
> laquelle chacun des quatre nouveaux contrôles a d'abord été **vu échouer**
> sur une sabotage délibéré avant d'être conservé.

### Ce qui est éprouvé

La fusion des deux fichiers Compose sur la configuration réelle (A ne contient
pas LibreChat, B ne contient pas Open WebUI) · les trois réseaux et le maintien
de `backend` à exactement deux ponts · les longueurs imposées `CREDS_KEY` /
`CREDS_IV`, **générées puis mesurées par un contrôle qui exécute réellement
`secrets init`** · le tableau de bord `status`, **exécuté sous les deux
scénarios** · le refus d'une valeur inconnue d'`AI_STACK_UI`, **exécuté** ·
les 35 contrôles de cohérence, dont les neuf propres à B, chacun vu échouer ·
les tags des trois images, relevés sur leurs registres.

### Ce qui reste écrit sans avoir pu être exécuté

Cette stack a été conçue dans un environnement sans accès à PyPI, sans registre
d'images et sans démon Docker. Cinq points y échappent encore, et aucun
contrôle de fichiers ne peut les atteindre :

la résolution des versions Python épinglées · la construction de l'image
`ai-bus-mcp` · le démarrage de la façade et la dérivation réelle des outils ·
les healthchecks LibreChat, MongoDB et Meilisearch · `mongodump` à travers
`docker exec`.

> **Une commande couvre exactement ces cinq points :**
> ```bash
> ai-manager.sh doctor librechat --deep
> ```
> Tant qu'elle n'a pas été passée sur le Mac, B est un scénario **relu,
> cohérent et partiellement exécuté**, pas un scénario **complètement
> éprouvé**. La distinction n'est pas rhétorique : c'est précisément là qu'une
> erreur a été trouvée — l'épinglage de `fastmcp` visait la ligne 2.x alors que
> le paquet est en 4.x, parce qu'il avait été recopié d'une documentation en
> ligne décrivant la version où son auteur l'avait écrite.
>
> Le contrôle n°25 est né de là : il compare les `import` de chaque service à
> son `requirements.in` et à son verrou, et attrape la divergence que ni `py_compile` ni
> l'analyse de noms ne voient — le nom *est* importé, mais le paquet qui le
> fournit n'est pas installé.

## 8.8 Ce que la superposition ne déploie pas

Le `docker-compose.yml` officiel de LibreChat embarque deux services de plus :
`vectordb` (pgvector) et `rag_api`. Ils sont **écartés**, et ce refus est la
décision structurante du scénario B.

Les déployer donnerait à la stack deux bases vectorielles, deux corpus sans
recouvrement et deux pipelines d'embedding. Un document ingéré par LibreChat
serait invisible d'AnythingLLM, des agents et de n8n.

Le raisonnement complet, le prix payé — la perte du dépôt de fichier immédiat —
et la condition qui ferait revenir sur ce choix : **ADR-006**.

---

## Annexe A — Aide-mémoire

```bash
# Quotidien
ai-manager.sh status                    # où en est la stack
ai-manager.sh resources                 # mémoire, swap, Metal, disque
ai-manager.sh models ps                 # qu'est-ce qui occupe la RAM
ai-manager.sh models unload             # tout libérer maintenant
ai-manager.sh budget                    # combien j'ai dépensé

# Session de travail
ai-manager.sh start all                 # tout démarrer
ai-manager.sh start n8n                 # ajouter n8n ponctuellement
ai-manager.sh profile heavy             # préparer un gros modèle
ai-manager.sh stop all                  # tout rendre au système

# Maintenance
ai-manager.sh update all                # brew + images + venvs + modèles
ai-manager.sh prune                     # récupérer de l'espace
ai-manager.sh backup                    # sauvegarder l'essentiel
ai-manager.sh logs purge                # borner les journaux

# Diagnostic — AVANT de démarrer (ne demande rien d'allumé)
ai-manager.sh doctor config             # 35 contrôles entre les fichiers
ai-manager.sh doctor guard              # 22 tests du garde-fou de contexte

# Diagnostic — sur une stack qui tourne
ai-manager.sh doctor                    # tout vérifier
ai-manager.sh doctor net                # le pont VM → hôte
ai-manager.sh net ports                 # qui écoute où
ai-manager.sh logs show litellm -f      # suivre la passerelle en direct

# « Les réponses se sont dégradées » — premier geste
ai-manager.sh doctor guard              # le seul composant qui réécrit
ai-manager.sh context show              #   les requêtes ; ses erreurs sont
                                        #   avalées par conception

# Raccourci
ln -sf ~/ai-stack/ai-manager.sh /usr/local/bin/ai
ai status
```

## Annexe B — Résolution des pannes courantes

| Symptôme | Cause probable | Remède |
|---|---|---|
| Open WebUI : « aucun modèle disponible » | pont VM → hôte rompu | `ai-manager.sh doctor net` |
| Débit d'inférence effondré | swap actif | `ai-manager.sh models unload`, baisser le plafond Metal |
| « port déjà occupé » au démarrage d'Ollama | Ollama.app tourne en parallèle | quitter depuis la barre de menus, ou `pkill -f 'ollama serve'` |
| Un LaunchDaemon ne démarre pas, sans message | permissions ≠ `root:wheel 644` | `sudo chown root:wheel` + `sudo chmod 644` |
| Un service se relance après un arrêt volontaire | `KeepAlive: true` | utiliser la forme `{SuccessfulExit: false}` |
| Recherche web en erreur 403 | `json` absent de `search.formats` (SearXNG) | ajouter le format dans `conf/searxng/settings.yml` |
| Chargement de gros modèle en échec après un reboot | plafond Metal retombé à 0 | installer `com.aistack.vram`, ou `ai-manager.sh vram set` |
| Un client bascule tout seul en local | son enveloppe cloud est épuisée — c'est le comportement voulu | `ai-manager.sh budget` → colonne ENVELOPPES ; relever la variable `BUDGET_*_CLOUD_*` concernée dans `.env` |
| Garde-fou global déclenché, cloud bloqué partout | les enveloppes par client sont mal dimensionnées | corriger les `BUDGET_*_CLOUD_*`, pas `LITELLM_GLOBAL_MAX_BUDGET` |
| `keys bootstrap` avertit sur `model_max_budget` | version de LiteLLM trop ancienne | `ai-manager.sh update venvs` |
| Disque virtuel Colima plein | journaux de conteneurs non bornés | vérifier `max-size`/`max-file`, puis `ai-manager.sh prune` |
| Agent rejoué en boucle | fichier resté dans `inbox/` | `run-agent.sh` le déplace avant exécution — vérifier le verrou |
| ComfyUI très lent | PyTorch ne voit pas MPS | `venvs/comfyui/bin/python -c "import torch; print(torch.backends.mps.is_available())"` — `20-setup-python-venvs.sh` refuse désormais de se terminer sans MPS |

### Pannes sans symptôme — celles qui n'affichent aucune erreur

Ces lignes n'existent pas par excès de zèle : chacune décrit une panne qui
**laisse tous les voyants au vert**. Le premier réflexe est le même dans les six
cas — `ai-manager.sh doctor config` puis `doctor guard`, qui ne demandent rien
d'allumé.

| Symptôme | Cause probable | Remède |
|---|---|---|
| Les réponses se sont dégradées, sans erreur nulle part | le garde-fou de contexte est **inerte** : son point d'entrée avale toute exception par conception, une faute d'import suffit | `ai-manager.sh doctor guard` ; `context show` affiche le compteur « erreurs avalées » |
| Un réglage modifié dans `.env` n'a **aucun effet** | variable non transmise au conteneur (`compose.yml`), ou marqueur non substitué (gabarit newsyslog), ou clé absente du fichier | `ai-manager.sh doctor config` — contrôles 17, 21 et 22 |
| Facture cloud alors que tout devait rester local | un déploiement payant sans prix : LiteLLM compte alors la dépense à **0**, et aucune enveloppe ne se remplit | `doctor config` — contrôle 5 |
| Le mesh VPN ne joint plus la machine | un VPN commercial capte la route par défaut | `ai-manager.sh net status` — la ligne « Route par défaut » ; exclure `100.64.0.0/10` du tunnel |
| L'accès aux moteurs de recherche est bloqué (CAPTCHA) depuis toute la maison | un agent a bouclé sur `recherche_web` : c'est la seule sortie que les limites de LiteLLM ne bornent pas | baisser `AIBUS_WEB_SEARCH_RPM` ; la limite par défaut est de 20/min |
| Une tâche d'agent reste dans `inbox/` sans explication | déposée pendant une exécution : sa notification a été consommée par l'instance qui a trouvé le verrou | corrigé — `run-agent.sh` relit la file après chaque passe et signale ce qui reste |
| Restauration : base LiteLLM vide, sans erreur | dump `pg_dump` tronqué — `psql` applique zéro instruction et rend la main sans se plaindre | corrigé — `backup.sh` vérifie le marqueur de fin et supprime tout dump inexploitable, plutôt que de le laisser dans l'archive |

---

## Sources

- [Default user-mode network — Lima](https://lima-vm.io/docs/config/network/user/) — mappage de `host.lima.internal` sur le loopback de l'hôte
- [Colima — How to use localhost to access Docker containers](https://github.com/abiosoft/colima/discussions/565) et [Expose VM & container port only on host loopback](https://github.com/abiosoft/colima/discussions/1278) — comportement réel du pont et de la publication de ports
- [How I ended up using Colima for Docker on Apple Silicon](https://marczin.dev/blog/macos-docker-setup/) — configuration `vz` / `rosetta` / `virtiofs`
- [iogpu.wired_limit_mb on Mac: Raising the Metal Memory Ceiling](https://modelpiper.com/blog/iogpu-wired-limit-mb-mac) — nom exact de la clé sysctl, unités, non-persistance
- [Ollama Environment Variables: The Complete Reference](https://modelpiper.com/blog/ollama-environment-variables) — variables, défauts, note sur launchd
- [LiteLLM — Config.yaml overview](https://docs.litellm.ai/docs/proxy/configs), [Virtual Keys](https://docs.litellm.ai/docs/proxy/virtual_keys), [Budgets & Rate Limits](https://docs.litellm.ai/docs/proxy/users)
- [LiteLLM AI Gateway: Route Local + Cloud Models](https://localaimaster.com/blog/ai-gateway-litellm) — exemples de `fallbacks` et de clés virtuelles
- [Open WebUI — Pipelines](https://docs.openwebui.com/features/extensibility/pipelines/) — port 9099, clé par défaut, statut « legacy »
- [AnythingLLM — Local Docker Installation](https://docs.anythingllm.com/installation-docker/local-docker) — image, port 3001, `STORAGE_DIR`
- [MLX LM on Apple Silicon](https://docs.librewebui.org/mlx-apple-silicon) — `mlx_lm.server`, port 8080 par défaut et conflit
- [Using macOS newsyslog to Rotate Service Logs](https://patelhiren.com/blog/macos-newsyslog-openclaw-logs/) — format des colonnes, propriétaire, périodicité
- [How I made Tailscale and NordVPN coexist](https://www.paulwelty.com/tailscale-nordvpn-linux-exit-node-pattern/) — kill switch, allowlist `100.64.0.0/10`, port 41641/UDP
- [MacBook Pro M4 Pro 64GB: Best Local LLMs — VRAM & tok/s](https://willitrunai.com/macs/m4-pro-64gb) — bande passante mémoire de 273 Go/s

**Ajoutées en v1.8** (consultées le 12 décembre 2026) :

- [LiteLLM — Security Update: Suspected Supply Chain Incident](https://docs.litellm.ai/blog/security-update-march-2026) et [GHSA-5mg7-485q-xm76](https://osv.dev/vulnerability/GHSA-5mg7-485q-xm76) — versions 1.82.7 et 1.82.8, mars 2026 (ADR-007)
- [StepSecurity — litellm 1.107.0 compromised on PyPI](https://www.stepsecurity.io/blog/litellm-1-107-0-compromised-pypi-backdoored-wheels-credential-stealer) — second incident, 21 octobre 2026 ; 1.106.2 dernière version saine (ADR-007)
- [n8n — v2.0 Breaking changes](https://docs.n8n.io/changelog/v20-breaking-changes), [v2.0 Migration tool](https://docs.n8n.io/changelog/v20-migration-tool) et [v3.0 Breaking changes](https://docs.n8n.io/changelog/v30-breaking-changes) — accès fichiers, accès à l'environnement, nœuds bloqués par défaut, *Migration Report* (ADR-010, §6.6)
- [n8n — Sustainable Use License](https://docs.n8n.io/n8n-community-license/sustainable-use-license) — ce que la licence autorise (ADR-009)
- [LibreChat — MCP Settings Object Structure](https://www.librechat.ai/docs/configuration/librechat_yaml/object_structure/mcp_settings) — `allowedAddresses` et la protection SSRF des serveurs MCP privés
- [Ollama — qwen3.6](https://ollama.com/library/qwen3.6/tags) et [qwen3.5](https://ollama.com/library/qwen3.5/tags) — étiquettes, tailles, entrée texte + image (ADR-010)
- [valkey-io/valkey-container](https://github.com/valkey-io/valkey-container) — image officielle, utilisateur `valkey` 999:1000 comme l'ancienne image Redis (ADR-003, ADR-009)

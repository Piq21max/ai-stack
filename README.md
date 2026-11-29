# ai-stack

**Stack IA locale pour Mac Mini M4 Pro (64 Go) — hybride bare-metal / conteneurs, Zero-Trust, 100 % open source.**

Multi-modèle et multi-usage : **LLM, RAG et IA agentique**, sur du **texte, des images, de l'audio et des fichiers** — et sur leurs croisements. Toute capacité est appelable par n'importe quel client, humain comme agent.

La documentation d'architecture complète est dans **[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)**.

---

## Installation

```bash
cd ~ && tar -xzf ai-stack.tar.gz
chmod +x ~/ai-stack/ai-manager.sh ~/ai-stack/scripts/*.sh
~/ai-stack/scripts/00-bootstrap.sh
```

Onze étapes, 20 à 60 minutes, confirmation demandée aux points sensibles.

## Premières commandes

```bash
cd ~/ai-stack
./ai-manager.sh help          # carte complète des commandes
./ai-manager.sh doctor config # 33 contrôles entre les fichiers — AVANT de démarrer
./ai-manager.sh status        # tableau de bord
./ai-manager.sh doctor        # diagnostic de bout en bout, stack allumée
```

> `doctor config` ne demande rien d'allumé : il confronte `.env`, `config.yaml`,
> `compose.yml` et `ai-manager.sh` entre eux. C'est la commande à passer après
> toute édition, parce qu'elle attrape la famille de pannes qui laisse **tous
> les voyants au vert** — un conteneur rattaché à aucun réseau, un modèle payant
> sans prix déclaré, un réglage que personne ne lit.

Raccourci pratique :

```bash
ln -sf ~/ai-stack/ai-manager.sh /usr/local/bin/ai
ai status
```

---

## Ce qui tourne, et où

| | Composant | Port | Mode |
|---|---|---|---|
| **Inférence** | Ollama | `11434` | ⚡ natif |
| | MLX LM | `8081` | ⚡ natif, à la demande |
| | llama-server (rerank) | `8082` | ⚡ natif, à la demande |
| | mlx-audio (STT + TTS) | `8083` | ⚡ natif, à la demande |
| | ComfyUI | `8188` | ⚡ natif, à la demande |
| **Routage** | LiteLLM — jetons | `4000` | ⚡ natif (venv) |
| | **ai-bus** — capacités | `9100` | 📦 conteneur |
| **Interfaces** | Open WebUI | `8080` | 📦 conteneur — **scénario A** |
| | LibreChat | `3080` | 📦 conteneur — **scénario B** |
| | AnythingLLM | `3001` | 📦 conteneur |
| | Collector | `8888` | 📦 interne au conteneur |
| **Bases** | Qdrant | `6333` | 📦 réseau interne |
| | PostgreSQL | `5432` | 📦 conteneur |
| | Redis | `6379` | 📦 conteneur |
| | n8n | `5678` | 📦 à la demande |
| | CrewAI | — | ⚡ déclenché par événement |
| **Outils** | SearXNG | `8181` | 📦 à la demande |
| **Scénario B** | MongoDB | — | 📦 réseau dédié, interne |
| | ai-bus-mcp (façade) | — | 📦 réseau interne |
| | Meilisearch | — | 📦 optionnel |

Tout écoute sur `127.0.0.1`. L'accès distant passe par Tailscale, sans ouvrir le moindre port.

---

## Deux scénarios d'interface, une seule stack

Le choix de l'interface de chat tient dans **une variable**, et rien d'autre ne
bouge : les six briques partagées — LiteLLM, le bus de capacités, AnythingLLM,
Qdrant, PostgreSQL, Redis — sont identiques dans les deux cas.

```bash
AI_STACK_UI="openwebui"   # scénario A (défaut)
AI_STACK_UI="librechat"   # scénario B
```

| | **Scénario A — Open WebUI** | **Scénario B — LibreChat** |
|---|---|---|
| Fichiers | `compose.yml` | `compose.yml` **+** `compose.librechat.yml` |
| Base | aucune (SQLite embarqué) | MongoDB, sur un réseau dédié |
| Accès au bus | serveur d'outils OpenAPI | façade **MCP** (`ai-bus-mcp`) |
| Coût mémoire | ~250 Mo | ~860 Mo (+120 Mo si Meilisearch) |
| Comptes | mono-utilisateur de fait | multi-utilisateur, rôles, inscription fermable |
| Recherche dans l'historique | non | oui, si Meilisearch est démarré |

`ai-manager.sh start containers` compose lui-même le bon profil. **Basculer d'un
scénario à l'autre ne réécrit aucun fichier** — voir `docs/ARCHITECTURE.md` §8
et l'**ADR-006** pour ce que la superposition refuse délibérément de déployer
(le pipeline RAG propre à LibreChat, qui donnerait deux corpus sans
recouvrement).

---

## Structure

```
~/ai-stack/
├── .env               ★ source unique de vérité (ports, chemins, secrets)
├── ai-manager.sh      ★ tour de contrôle
├── bin/lib/           bibliothèque Bash
├── conf/              configurations (litellm, launchd, newsyslog, searxng…)
├── compose/           compose.yml + compose.librechat.yml (scénario B)
├── services/ai-bus/   ★ bus de capacités : RAG, image, audio, fichiers, web
├── services/ai-bus-mcp/  façade MCP du bus, pour LibreChat (scénario B)
├── data/              volumes persistants
├── logs/              journaux (rotation à 3 niveaux)
├── runtime/           PID, verrous
├── scripts/           installation et démarrage
├── venvs/             5 environnements Python isolés
├── agents/            inbox/ surveillé par launchd
├── sandbox/           seul répertoire écrivable par les agents
├── backups/           archives (mode 600)
└── docs/              ARCHITECTURE.md + adr/ (les six décisions d'architecture)
```

---

## Les six principes

1. **Le silicium avant la commodité** — l'inférence en natif, jamais en conteneur (pas de Metal dans la VM).
2. **Une seule porte d'entrée, deux voies derrière** — tout passe par LiteLLM : comptage, plafond, journal, repli. Local et cloud sont de même rang.
3. **La mémoire est un budget** — ce qui n'est pas utilisé ne tourne pas (« serverless local »).
4. **Rien n'écoute sur le réseau** — zéro port ouvert, mesh VPN pour l'accès distant.
5. **Une seule racine** — tout sous `~/ai-stack/`, un port ou un secret défini à un seul endroit.
6. **Une capacité appartient à la stack, pas à l'outil qui l'a installée** — le bus rend RAG, image, audio et fichiers appelables par tous.

Corollaire du n°2, appris à nos dépens : **un garde-fou se pose dans la passerelle, pas dans un client.** Le filtre de contexte protégeait le seul Open WebUI ; il vit désormais dans LiteLLM et couvre les cinq clients.

Second corollaire, ajouté en v1.4 avec l'ouverture à neuf fournisseurs cloud : **un garde-fou qui ne peut pas échouer ne garde rien.** Quand LiteLLM ignore le prix d'un modèle, il ne refuse pas l'appel — il compte la dépense à zéro. L'enveloppe ne descend jamais, la dégradation vers le local ne se déclenche jamais, et le tableau de bord affiche 0,00 $ pendant que le fournisseur facture. Tout le dispositif reste visiblement en place et aucune pièce ne fonctionne. D'où un prix déclaré sur chaque déploiement payant, et `ai-manager.sh cloud pricing` pour le vérifier.

---

## Aide-mémoire

```bash
ai-manager.sh start all           # démarrer (Colima → conteneurs → Ollama → LiteLLM)
ai-manager.sh stop all            # tout rendre au système
ai-manager.sh models unload       # libérer la mémoire unifiée maintenant
ai-manager.sh profile heavy       # préparer un gros modèle
ai-manager.sh context show        # fenêtre locale : coût mémoire vs escalades cloud
ai-manager.sh context set 64k     # l'élargir, en une commande
ai-manager.sh budget              # dépenses cloud
ai-manager.sh cloud list          # quels fournisseurs cloud sont actifs (9 possibles)
ai-manager.sh cloud pricing       # tarifs déclarés — un prix manquant = budget illimité
ai-manager.sh cloud test cloud-turbo   # sonder une voie de bout en bout
ai-manager.sh start audio         # activer la voix (STT + TTS), ~1,9 Go
ai-manager.sh doctor config       # cohérence des fichiers (proxy éteint)
ai-manager.sh doctor guard        # le garde-fou de contexte tronque-t-il juste ?
ai-manager.sh doctor net          # vérifier le pont conteneurs → hôte
ai-manager.sh doctor bus          # le bus voit-il toutes ses dépendances ?
ai-manager.sh doctor librechat    # scénario B : secrets, inscription, MongoDB, façade
ai-manager.sh doctor librechat --deep   # + ce que seule la machine réelle peut faire
                                        #   (tags d'images, construction, mongodump)
ai-manager.sh prune               # récupérer de l'espace SSD
ai-manager.sh backup              # sauvegarder l'essentiel (~200 Mo)
```

---

## Licences

Ce dépôt est publié sous **licence MIT** — voir [`LICENSE`](LICENSE).

Les composants tiers que la stack assemble restent sous leurs licences
respectives, toutes permissives : Apache 2.0, MIT ou BSD. Aucune dépendance à
Docker Desktop ni à aucun logiciel dont l'usage professionnel exige un
abonnement.

---

## Organisation du dépôt

La **racine du dépôt est la stack** : `git clone <url> ~/ai-stack` suffit, il
n'y a pas de sous-dossier à déplacer.

| | |
|---|---|
| racine | `ai-manager.sh`, `.env.example`, `bin/`, `compose/`, `conf/`, `scripts/`, `services/`, `agents/` |
| `docs/` | `ARCHITECTURE.md`, les six ADR, les schémas du scénario B |
| `livraison/` | présentation, PDF des schémas, page web — **générés**, avec leurs outils dans `livraison/outils/` |

Les répertoires `data/`, `logs/`, `runtime/`, `venvs/`, `sandbox/` et
`backups/` ne portent que leurs `.gitkeep` : leur contenu est exclu par le
`.gitignore`, avec `.env` et `secrets/`.

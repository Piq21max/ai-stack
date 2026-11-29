# ai-stack — stack IA locale sur Mac Mini M4 Pro

**Architecture de référence — hybride bare-metal / conteneurs, Zero-Trust, 100 % open source.**

Une pile multi-modèle et multi-usage — LLM, RAG, IA agentique — entièrement
hébergée sur un Mac Mini M4 Pro 64 Go. Elle travaille sur du **texte, des
images, de l'audio et des fichiers**, et sait les **croiser**.

| | |
|---|---|
| Cible | Mac Mini M4 Pro, 64 Go unifiés (48 Go minimum), 273 Go/s |
| Système | macOS 15 ou supérieur |
| Racine unique | `~/ai-stack/` — configuration, volumes, venvs, journaux, CLI |
| Licence de la pile | Apache 2.0 / MIT / BSD. **Aucun composant commercial**, pas de Docker Desktop |
| Version | 1.7.0 — deux scénarios relus ligne à ligne, 33 contrôles de cohérence |

---

## Les six principes

1. **Le silicium avant la commodité** — ce qui touche au GPU tourne en natif.
   Un conteneur sur Apple Silicon ne voit ni Metal, ni l'ANE, ni la mémoire
   unifiée : conteneuriser un moteur d'inférence le condamne au CPU.
2. **Une seule porte d'entrée, deux voies derrière** — tout passe par LiteLLM.
   Le cloud n'est pas un secours : c'est la seconde moitié de la capacité.
3. **La mémoire est un budget** — ce qui n'est pas utilisé ne tourne pas.
4. **Rien n'écoute sur le réseau** — zéro port ouvert, accès distant par mesh
   VPN chiffré uniquement.
5. **Une seule racine, une seule source de vérité** — `.env`.
6. **Une capacité appartient à la stack, pas à l'outil qui l'a installée** —
   c'est le rôle du bus de capacités.

---

## Deux scénarios d'interface, une variable

```bash
AI_STACK_UI="openwebui"   # scénario A — le défaut livré
AI_STACK_UI="librechat"   # scénario B
./ai-manager.sh restart containers
```

| | **A — Open WebUI** | **B — LibreChat** |
|---|---|---|
| Mémoire | ~250 Mo | ~860 Mo (+120 Mo avec Meilisearch) |
| Dépôt de fichier | immédiat | passe par le bus, après vectorisation |
| Multi-utilisateurs | non | comptes, rôles, partage |
| Agents | fichier JSON dans `agents/inbox/` | construits dans l'interface |
| Outils du bus | OpenAPI direct | MCP, via `ai-bus-mcp` |

Les six briques partagées — LiteLLM, le bus, AnythingLLM, Qdrant, PostgreSQL,
Redis — sont identiques. Basculer ne réécrit aucun fichier.

---

## Installation

```bash
mv ai-stack ~/ai-stack
chmod +x ~/ai-stack/ai-manager.sh ~/ai-stack/scripts/*.sh
~/ai-stack/scripts/00-bootstrap.sh        # onze étapes, 20 à 60 min
```

Puis, **avant de démarrer quoi que ce soit** :

```bash
cd ~/ai-stack
./ai-manager.sh secrets init     # génère les 21 secrets internes
./ai-manager.sh doctor config    # 33 contrôles entre les fichiers, proxy éteint
./ai-manager.sh doctor guard     # 22 tests du garde-fou de contexte
```

`doctor config` ne demande rien d'allumé. C'est la commande à passer après
chaque modification, parce qu'elle attrape la famille de pannes qui laisse
**tous les voyants au vert** : un conteneur rattaché à aucun réseau, un modèle
payant sans prix déclaré, un réglage que personne ne lit.

---

## La règle qui gouverne le code

> **Aucun contrôle n'entre dans la stack sans qu'on ait démontré qu'il échoue.**

On réintroduit volontairement le défaut, on vérifie que l'alarme sonne, et
seulement ensuite on la garde. Un contrôle qu'on n'a jamais vu échouer n'est
pas un contrôle, c'est une décoration.

Cette règle est née d'un constat : sur les quarante défauts trouvés à la
relecture du scénario A, **vingt et un** appartenaient à une seule famille —
un contrôle, un message ou un indicateur affirmant une garantie que le code ne
fournissait pas, et structurellement incapable de s'en apercevoir. La relecture
du scénario B a confirmé le motif : quinze sur dix-sept.

Une cinquième règle s'y est ajoutée, après qu'un test négatif a berné le
contrôle qu'il devait éprouver :

> **On éprouve un comportement en l'exécutant, pas en le relisant.**

Les contrôles 27 à 31 et 33 lancent donc réellement la commande dans une racine
temporaire, au lieu de chercher une chaîne dans un fichier.

---

## Documentation

| Fichier | Contenu |
|---|---|
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | la documentation complète, 8 sections, ~3 200 lignes |
| [`docs/adr/`](docs/adr/) | les six décisions d'architecture et leur raisonnement |
| [`docs/schemas/`](docs/schemas/) | les schémas ASCII, dont les variantes du scénario B |

| ADR | Sujet |
|---|---|
| 001 | Sort des pipelines Open WebUI |
| 002 | Ouverture multi-fournisseurs cloud — 9 fournisseurs, 8 voies |
| 003 | Colima ne remappe pas les UID |
| 004 | n8n 1.x — l'authentification basique n'existe plus |
| 005 | Tout contrôle doit pouvoir échouer |
| 006 | Scénario B — LibreChat consomme le bus |

---

## État de vérification

Cette stack a été conçue dans un environnement **sans accès à PyPI, sans
registre d'images et sans démon Docker**. Cinq points du scénario B sont donc
écrits et relus, mais **pas exécutés** :

1. la résolution des versions Python épinglées ;
2. la construction de l'image de la façade MCP ;
3. le démarrage de la façade et la dérivation réelle de ses outils ;
4. les healthchecks LibreChat, MongoDB et Meilisearch ;
5. `mongodump` à travers `docker exec`.

Une seule commande couvre exactement ces cinq points, **sur le Mac** :

```bash
./ai-manager.sh doctor librechat --deep
```

Tant qu'elle n'a pas été passée, le scénario B est *relu, cohérent et
partiellement exécuté* — pas complètement éprouvé. Le scénario A n'en dépend
pas.

---

## Licence

MIT — voir [`LICENSE`](LICENSE).

Les composants tiers assemblés par cette stack restent sous leurs licences
respectives, toutes permissives : Apache 2.0, MIT ou BSD.

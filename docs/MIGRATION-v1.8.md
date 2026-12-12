# Migration d'une installation 1.7 vers 1.8

Une installation **neuve** n'a rien à lire ici : `00-bootstrap.sh` installe
directement la 1.8. Ce document concerne une stack 1.7 **déjà en service**.

Durée : 30 à 90 minutes, dont l'essentiel en téléchargements (modèles).
Chaque étape est réversible jusqu'à la suppression finale des anciennes données.

## 0. Avant tout : sauvegarder, et vérifier LiteLLM

```bash
cd ~/ai-stack
ai-manager.sh backup
venvs/litellm/bin/python -c "import importlib.metadata as m; print(m.version('litellm'))"
```

⚠ **Si la version affichée est 1.82.7, 1.82.8 ou 1.107.0** — les trois versions
publiées piégées sur PyPI en 2026 — considérez **tous** les secrets de `.env`
et toutes les clés cloud comme compromis : révoquez les clés chez chaque
fournisseur, puis régénérez les secrets internes (voir ADR-007, action 5). Ne
poursuivez la migration qu'après.

## 1. Récupérer la 1.8 et fusionner `.env`

```bash
git pull                                  # ou : git clone dans un nouveau dossier
diff <(grep -oE '^[A-Z0-9_]+=' .env.example | sort) <(grep -oE '^[A-Z0-9_]+=' .env | sort)
```

Variables **nouvelles** à recopier depuis `.env.example` dans votre `.env` :
`AI_STACK_PYTHON_VERSION`, `AI_STACK_DEPS_COOLDOWN_DAYS`,
`AI_STACK_MACOS_TARGET`, `OLLAMA_NO_CLOUD`, `OLLAMA_MIN_VERSION`,
`AUDIO_ALLOWED_ORIGINS`, `COMFYUI_REPO`, `COMFYUI_REF`, `NO_DOCS`,
`ANYTHINGLLM_SIG_KEY`, `ANYTHINGLLM_SIG_SALT`, `VALKEY_*`,
`N8N_RESTRICT_FILE_ACCESS_TO`, `N8N_BLOCK_ENV_ACCESS_IN_NODE`,
`DOCTOR_CURL_IMAGE`, `OPENWEBUI_ENABLE_WEB_SEARCH`, `OPENWEBUI_WEB_SEARCH_ENGINE`.

Variables **renommées ou retirées** : `REDIS_*` → `VALKEY_*` (reprenez la
valeur de `REDIS_PASSWORD` dans `VALKEY_PASSWORD`, ou laissez `secrets init`
en générer une) ; `OPENWEBUI_ENABLE_RAG_WEB_SEARCH` et
`OPENWEBUI_RAG_WEB_SEARCH_ENGINE` disparaissent. Recopiez aussi les **valeurs**
qui changent : images (`*_IMAGE`), modèles (`OLLAMA_MODEL_*`,
`MLX_DEFAULT_MODEL`, `OPENROUTER_MODEL_*`), `LITELLM_DATABASE_URL` et les
`LITELLM_REDIS_*` de la section 12.

```bash
ai-manager.sh secrets init      # génère SIG_KEY, SIG_SALT, VALKEY_PASSWORD — ne touche pas aux autres
ai-manager.sh doctor config     # 35 contrôles : doit passer AVANT d'aller plus loin
```

> ⚠ `ANYTHINGLLM_SIG_KEY` / `_SIG_SALT` : si AnythingLLM stockait déjà des
> identifiants chiffrés (connecteurs de données), leur clé d'origine vivait dans
> le `.env` **interne** du conteneur. Récupérez-la avant de recréer le conteneur
> (`docker exec aistack-anythingllm grep -E '^SIG_(KEY|SALT)=' /app/server/.env`)
> et reportez ces valeurs dans votre `.env` plutôt que d'en générer de nouvelles.

## 2. Environnements Python depuis les verrous

```bash
brew install python@3.12 uv
ai-manager.sh update venvs      # recrée chaque venv depuis conf/python/*.lock.txt
```

Un venv créé avec une autre version de Python est **refusé** avec la commande
exacte à lancer (`rm -rf venvs/<nom>` puis relancer). ComfyUI passe sur
l'étiquette `v0.47.3` du dépôt `Comfy-Org/ComfyUI`.

## 3. Conteneurs — Valkey, interfaces, bases

```bash
ai-manager.sh update containers   # tire, reconstruit ai-bus / ai-bus-mcp, recrée
docker ps --format '{{.Names}}' | grep aistack-redis && docker rm -f aistack-redis
rm -rf ~/ai-stack/data/redis       # cache, sans valeur
```

**Meilisearch (scénario B avec recherche)** — l'index 1.35 n'est pas relu par
la 1.60. Il est dérivé de MongoDB : on le reconstruit.

```bash
ai-manager.sh stop meilisearch
mv ~/ai-stack/data/meilisearch ~/ai-stack/data/meilisearch.v1.35   # supprimable ensuite
ai-manager.sh start meilisearch
ai-manager.sh restart librechat     # LibreChat réindexe ses conversations au démarrage
```

**Open WebUI** — après la montée, vérifier dans *Paramètres → Recherche web*
que SearXNG est bien activé (il ne l'était pas en 1.7, malgré `.env`), et dans
*Paramètres → Outils externes* que le bus apparaît toujours.

## 4. n8n 1.x → 3.x — en deux temps, obligatoirement

n8n refuse de sauter une version majeure sans préparation : des nœuds ont été
retirés en 3.0, et seule la dernière 2.x sait lister ce qui doit changer.

```bash
# a) Passer temporairement par la dernière 2.x
sed -i '' 's|^N8N_IMAGE=.*|N8N_IMAGE="n8nio/n8n:2.50.9"|' .env
ai-manager.sh restart n8n
open http://127.0.0.1:5678       # Paramètres → Migration Report
```

Corriger d'abord tout ce que le rapport signale comme bloquant ou voué à
l'échec. À savoir en particulier : depuis la 2.0, les nœuds **Execute Command**
et **Local File Trigger** sont bloqués par défaut (`NODES_EXCLUDE`) ; la stack
ne les réactive pas, et un workflow qui en dépend doit être réécrit.

```bash
# b) Puis la 3.x
sed -i '' 's|^N8N_IMAGE=.*|N8N_IMAGE="n8nio/n8n:3.6.1"|' .env
ai-manager.sh restart n8n
```

Enfin, **recréer les deux identifiants** décrits en `ARCHITECTURE.md` §6.6
(« n8n — brancher LiteLLM et le bus ») : la 1.8 ne passe plus ces adresses par
l'environnement. Les workflows qui lisaient `$env.AIBUS_URL` ou
`$env.OPENAI_API_KEY` doivent utiliser ces identifiants à la place.

## 5. Modèles locaux

```bash
brew upgrade ollama               # 0.30 minimum (OLLAMA_MIN_VERSION)
ai-manager.sh restart ollama
ai-manager.sh models pull qwen3.5:4b
ai-manager.sh models pull qwen3.5:9b
ai-manager.sh models pull qwen3.6:35b-a3b
ai-manager.sh models pull qwen3.6:27b
ai-manager.sh models pull qwen3.6:27b-coding
ai-manager.sh context show        # le KV cache coûte ~4× moins : envisager « context set 64k »
```

Les anciens modèles (`qwen3:*`, `qwen2.5-coder:14b`, `qwen2.5vl:7b`) peuvent
être supprimés une fois la nouvelle configuration validée :
`ollama rm qwen3:14b` etc.

## 6. Passerelle, clés, vérification

```bash
ai-manager.sh restart litellm
ai-manager.sh keys bootstrap      # RÉALIGNE désormais les clés existantes sur .env
ai-manager.sh doctor              # dont : venvs à jour vis-à-vis de leurs verrous
ai-manager.sh test                # la suite automatique, pour mémoire
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:4000/   # 404 attendu : Swagger coupé
```

## Retour arrière

Revenir au dernier commit de la 1.7 (`git log --oneline`, puis
`git checkout <empreinte>` — le commit qui précède « v1.8.0 »), restaurer `.env` depuis la
sauvegarde de l'étape 0, `ai-manager.sh update venvs` puis
`ai-manager.sh update containers`. Seule la montée de n8n en 3.x n'est pas
réversible en place : sa base est migrée. Restaurer `data/n8n` depuis la
sauvegarde.

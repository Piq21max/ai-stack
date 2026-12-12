"""
===============================================================================
 ai-bus — LE BUS DE CAPACITÉS DE LA STACK
 Fichier : ~/ai-stack/services/ai-bus/app.py
===============================================================================

 RAISON D'ÊTRE
 -------------
 LiteLLM unifie les MODÈLES. ai-bus unifie les CAPACITÉS.

 Sans lui, chaque domaine de la stack est un silo étanche :

   · AnythingLLM sait chercher dans les documents, mais un agent CrewAI ou un
     workflow n8n n'a aucun moyen de le lui demander ;
   · ComfyUI sait générer une image, mais rien ne sait la déclencher ;
   · le service audio sait transcrire, mais ne parle à personne ;
   · Qdrant est sur un réseau isolé, donc inatteignable par quoi que ce soit
     d'autre qu'AnythingLLM.

 Résultat : la stack est multi-modèle et multi-usage, mais pas TRANSVERSE.
 « Un agent qui cherche dans mes contrats puis illustre sa synthèse » est
 impossible à câbler.

 ai-bus expose une API unique — recherche documentaire, reranking, génération
 d'image, transcription, synthèse vocale, extraction de fichiers, recherche
 web — à TOUS les consommateurs :

     Open WebUI      Tool Server OpenAPI natif (Réglages → Outils)
     n8n             nœud HTTP Request ou nœud d'outil IA
     CrewAI          outils Python enregistrés dans run_crew.py
     clients MCP     via `mcpo`, qui convertit OpenAPI ↔ MCP

 POURQUOI FASTAPI / OPENAPI PLUTÔT QUE MCP DIRECTEMENT
 -----------------------------------------------------
 Open WebUI consomme nativement des serveurs d'outils décrits en OpenAPI, et
 recommande `mcpo` pour exposer un serveur MCP existant sous cette forme.
 Partir d'OpenAPI donne donc l'intégration la plus large sans adaptateur, et
 reste convertible vers MCP par un seul binaire quand un client l'exige.
 L'inverse — partir de MCP — imposerait `mcpo` à Open WebUI, n8n et aux
 scripts, c'est-à-dire à la majorité des consommateurs.

 POURQUOI CE SERVICE EST CONTENEURISÉ, ET SUR LES DEUX RÉSEAUX
 -------------------------------------------------------------
 C'est le seul montage qui préserve toutes les garanties à la fois :

   · il joint Qdrant sur le réseau `backend`, qui reste `internal: true` —
     la base vectorielle ne gagne AUCUNE route vers Internet ;
   · il joint LiteLLM, ComfyUI et l'audio sur l'hôte via le pont ;
   · il est publié sur le loopback, donc atteignable par les agents natifs.

 Un bus bare-metal aurait obligé à sortir Qdrant de son isolation pour le
 publier sur l'hôte — on aurait échangé une garantie du noyau contre une
 commodité.

 AUCUNE VALEUR EN DUR
 --------------------
 Toute la configuration vient de l'environnement, injecté par compose.yml
 depuis .env — comme partout ailleurs dans la stack.
===============================================================================
"""

from __future__ import annotations

import asyncio
import base64
import hmac
import json
import os
import re
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Annotated, Any, Literal

import httpx
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, UploadFile
from fastapi.responses import Response
from pydantic import BaseModel, Field

# =============================================================================
#  CONFIGURATION
# =============================================================================

API_KEY = os.environ["AIBUS_API_KEY"]

LITELLM_URL = os.environ["LITELLM_URL"]          # http://host.docker.internal:4000
LITELLM_KEY = os.environ["LITELLM_KEY"]          # clé virtuelle du profil « bus »
QDRANT_URL = os.environ["QDRANT_URL"]            # http://qdrant:6333 (réseau backend)
QDRANT_API_KEY = os.environ.get("QDRANT_API_KEY", "")
QDRANT_COLLECTION = os.environ.get("QDRANT_COLLECTION", "aistack_documents")
# Dimension attendue des vecteurs. Sert à détecter une collection construite
# avec un AUTRE modèle d'embedding : les vecteurs ne sont alors pas comparables,
# et l'erreur ne se voit qu'à la qualité des résultats — jamais dans un message.
EMBED_DIM = os.environ.get("OLLAMA_MODEL_EMBED_DIM", "")
COMFYUI_URL = os.environ.get("COMFYUI_URL", "")  # http://host.docker.internal:8188
SEARXNG_URL = os.environ.get("SEARXNG_URL", "")  # http://searxng:8080
HOTDIR = Path(os.environ.get("HOTDIR", "/data/hotdir"))
SANDBOX = Path(os.environ.get("SANDBOX", "/data/sandbox"))

RAG_TOP_K = int(os.environ.get("AIBUS_RAG_TOP_K", "30"))
RAG_TOP_N = int(os.environ.get("AIBUS_RAG_TOP_N", "6"))
IMAGE_TIMEOUT = int(os.environ.get("AIBUS_IMAGE_TIMEOUT", "600"))
MAX_UPLOAD_MB = int(os.environ.get("AIBUS_MAX_UPLOAD_MB", "200"))
MAX_UPLOAD_BYTES = MAX_UPLOAD_MB * 1024 * 1024

# Taille maximale d'une lecture via /files/read. Distincte de MAX_UPLOAD_MB :
# on ENVOIE des documents de 200 Mo à ingérer, on ne RELIT jamais 200 Mo de
# texte dans une réponse JSON — le client la reçoit intégralement en mémoire,
# et un agent la reverserait telle quelle dans sa fenêtre de contexte.
MAX_READ_BYTES = int(os.environ.get("AIBUS_MAX_READ_BYTES", "1048576"))

# -----------------------------------------------------------------------------
#  DÉBIT MAXIMAL DE LA RECHERCHE WEB
# -----------------------------------------------------------------------------
#  POURQUOI CETTE LIMITE EXISTE — C'EST LA SEULE SORTIE NON BORNÉE DE LA STACK.
#
#  Tout le dispositif de bridage vit dans LiteLLM : `rpm_limit` arrête une
#  boucle, `tpm_limit` arrête une fuite, `max_budget` arrête une dérive. Or la
#  recherche web NE PASSE PAS PAR LITELLM — elle va du bus à SearXNG, puis de
#  SearXNG aux moteurs publics. Aucune des trois protections ne s'y applique.
#
#  Un agent CrewAI qui boucle sur l'outil `recherche_web` émet donc autant de
#  requêtes que sa boucle en autorise, vers Google, Bing et DuckDuckGo, DEPUIS
#  L'ADRESSE IP DU DOMICILE. La conséquence n'est pas technique mais très
#  concrète : mur de CAPTCHA, puis blocage de l'IP. Il affecte alors la
#  navigation ORDINAIRE de l'utilisateur, sur toutes ses machines, et rien ne
#  relie ce blocage à un agent lancé la veille.
#
#  `limiter: false` dans conf/searxng/settings.yml ne compense pas : ce
#  réglage-là borde les clients de SearXNG, et le bus est un client unique.
#  C'est ici, en amont, que la limite doit vivre.
#
#  Un seau à jetons en mémoire suffit et est EXACT : le conteneur lance uvicorn
#  sans `--workers`, donc un seul processus. Si cela changeait, la limite
#  deviendrait « par worker » — d'où le rappel dans le Dockerfile.
WEB_SEARCH_RPM = int(os.environ.get("AIBUS_WEB_SEARCH_RPM", "20"))
_web_search_hits: list[float] = []


def _web_search_autorise() -> bool:
    """
    Fenêtre glissante d'une minute. Rend False quand le quota est atteint.

    On purge les horodatages sortis de la fenêtre à chaque appel : la liste ne
    dépasse jamais WEB_SEARCH_RPM éléments, il n'y a donc rien à borner.
    """
    maintenant = time.time()
    limite = maintenant - 60.0
    while _web_search_hits and _web_search_hits[0] < limite:
        _web_search_hits.pop(0)
    if len(_web_search_hits) >= WEB_SEARCH_RPM:
        return False
    _web_search_hits.append(maintenant)
    return True


async def _read_bounded(upload: UploadFile, limit: int = MAX_UPLOAD_BYTES) -> bytes:
    """
    Lit un envoi PAR MORCEAUX, en s'arrêtant dès le dépassement du plafond.

    ⚠ POURQUOI PAS `await file.read()` PUIS UN TEST DE TAILLE.
      C'est ce que faisaient `/rag/ingest` et `/audio/transcribe` :

          data = await file.read()                 # ← tout en mémoire
          if len(data) > MAX_UPLOAD_MB * 1024**2:  # ← trop tard
              raise HTTPException(413, ...)

      Le 413 était rendu APRÈS que le fichier entier ait été chargé en RAM. Le
      contrôle protégeait donc le disque, jamais la mémoire — alors que c'est
      la mémoire qu'il était censé protéger. Un envoi de plusieurs gigaoctets
      tuait le conteneur par OOM avant d'avoir pu être refusé, et le tuait
      d'autant plus sûrement que la machine est à mémoire UNIFIÉE : la RAM
      arrachée ici est prise sur celle des modèles chargés.

      Le symptôme observé n'aurait ressemblé à rien : le bus redémarre, les
      requêtes en cours des AUTRES clients échouent, et rien ne relie
      l'incident à un envoi qui, lui, n'apparaît dans aucun journal — il n'a
      jamais été traité.

      On lit donc par blocs de 1 Mo et on abandonne au premier dépassement :
      la mémoire consommée reste bornée quelle que soit la taille annoncée.
    """
    morceaux: list[bytes] = []
    total = 0
    while True:
        bloc = await upload.read(1024 * 1024)
        if not bloc:
            break
        total += len(bloc)
        if total > limit:
            # On libère avant de lever : l'exception remonte à travers
            # plusieurs couches, autant ne pas y traîner les morceaux déjà lus.
            morceaux.clear()
            raise HTTPException(
                413,
                f"Fichier trop volumineux (> {limit // (1024 * 1024)} Mo). "
                f"La lecture a été interrompue sans charger le reste.",
            )
        morceaux.append(bloc)
    return b"".join(morceaux)


def _chemin_dans_le_bac(relatif: str) -> Path:
    """
    Chemin ABSOLU et RÉSOLU de `relatif` à l'intérieur du bac à sable — ou
    refus 403. Toute lecture et toute énumération passent par ici.

    ⚠ `str(cible).startswith(str(SANDBOX))` EST FAUX, et l'a été ici.
      La comparaison porte sur des chaînes, pas sur des chemins :

          SANDBOX = /data/sandbox
          cible   = /data/sandbox-prive/secrets.env
          startswith → VRAI, alors que la cible est AILLEURS.

      Il suffit d'un répertoire frère dont le nom commence par celui du bac
      pour que le confinement cède — et « sandbox-backup » ou « sandbox.old »
      n'ont rien d'exotique. Le préfixe comparé est donc la racine SUIVIE DU
      SÉPARATEUR (« /data/sandbox/ ») : un frère ne peut plus le partager.

    ⚠ LA RÉSOLUTION PRÉCÈDE LE CONTRÔLE. `os.path.realpath` neutralise `..`
      ET suit les liens symboliques : un lien posé dans le bac vers
      l'extérieur est jugé sur sa vraie cible.

    POURQUOI `os.path` ET NON `pathlib` (v1.8)
      La v1.7 écrivait `Path.resolve().is_relative_to(...)`, tout aussi juste.
      Mais l'analyse CodeQL ne reconnaît comme protection que le couple
      « normalisation os.path + startswith » : elle signalait six injections
      de chemin qui n'en étaient pas, et un faux positif qu'on laisse ouvert
      finit par masquer un vrai. Le comportement est inchangé — les tests
      `test_lecture_hors_du_bac_refusee` et suivants le vérifient.

    Toute erreur (octet nul, boucle de liens…) REFUSE : un contrôle d'accès
    qui échoue doit fermer, jamais ouvrir.
    """
    try:
        racine = os.path.realpath(SANDBOX)
        cible = os.path.realpath(os.path.join(racine, relatif))
    except (OSError, ValueError, RuntimeError):
        raise HTTPException(403, "Chemin hors du bac à sable")
    if cible.startswith(racine + os.sep):
        return Path(cible)
    if cible == racine:
        # Le bac lui-même (lister sa racine) : on rend la racine, pas la
        # valeur reçue — elles sont égales, mais seule la première est sûre
        # par construction.
        return Path(racine)
    raise HTTPException(403, "Chemin hors du bac à sable")
STT_LANGUAGE = os.environ.get("AUDIO_STT_LANGUAGE", "auto")

# =============================================================================
#  CLIENTS HTTP PARTAGÉS
# =============================================================================
#  Un client par cible, réutilisé : ouvrir une connexion par appel coûte plus
#  cher que l'appel lui-même sur des services locaux.

_clients: dict[str, httpx.AsyncClient] = {}


def _qdrant_headers() -> dict[str, str]:
    """
    En-tête d'authentification Qdrant, en UN SEUL endroit.

    ⚠ CETTE FONCTION EXISTE PARCE QUE LE MÊME BESOIN ÉTAIT ÉCRIT DEUX FOIS,
      ET JUSTE UNE FOIS SUR DEUX. `/rag/search` envoyait bien la clé ; la sonde
      de collection de `/health`, elle, l'omettait — et recevait donc un 401 sur
      toute installation utilisant le `.env` livré. Les trois diagnostics que
      cette sonde existe pour produire (collection ABSENTE, vide, ou de
      dimension incohérente) ne pouvaient jamais s'afficher.

      Qdrant exempte /healthz, /livez et /readyz de l'authentification, mais
      pas /collections/{nom} : c'est exactement le genre d'asymétrie qu'on
      oublie une fois et qu'on ne retrouve jamais. Une seule fonction, un seul
      oubli possible — et il est ici.
    """
    return {"api-key": QDRANT_API_KEY} if QDRANT_API_KEY else {}


def client(name: str, base_url: str, timeout: float = 120.0) -> httpx.AsyncClient:
    """
    Rend un client HTTP réutilisable, indexé par (nom, délai).

    ⚠ LE DÉLAI FAIT PARTIE DE LA CLÉ, ET C'EST ESSENTIEL. Sans cela, la sonde
    de santé — qui demande un client « litellm » à 5 s — empoisonnerait le
    cache : tous les appels RAG suivants hériteraient de ce délai de 5 s et
    expireraient sur la première vectorisation un peu longue. Ce genre de
    panne est particulièrement pénible à diagnostiquer, parce qu'elle
    n'apparaît qu'APRÈS un passage sur /health.
    """
    key = f"{name}@{timeout}"
    if key not in _clients:
        _clients[key] = httpx.AsyncClient(base_url=base_url, timeout=timeout)
    return _clients[key]


@asynccontextmanager
async def lifespan(_: FastAPI):
    """Ferme proprement les connexions à l'arrêt (remplace on_event, déprécié)."""
    yield
    for c in _clients.values():
        await c.aclose()


app = FastAPI(
    lifespan=lifespan,
    title="ai-bus",
    version="1.1.0",
    description=(
        "Bus de capacités de la stack IA locale. Expose la recherche "
        "documentaire, la génération d'image, l'audio et l'accès aux fichiers "
        "comme des outils utilisables par n'importe quel client — interface, "
        "agent ou workflow."
    ),
)


# =============================================================================
#  AUTHENTIFICATION
# =============================================================================
#  Le bus donne le droit de LIRE le corpus documentaire et de DÉCLENCHER des
#  générations. C'est une surface sensible : elle est protégée par un jeton,
#  même si le service n'écoute que sur le loopback. La défense en profondeur
#  vaut aussi à l'intérieur de la machine.

async def guard(authorization: Annotated[str | None, Header()] = None) -> None:
    """
    Vérifie le jeton porteur.

    `hmac.compare_digest` plutôt que `==` : la comparaison est à temps
    constant, donc insensible aux attaques temporelles. Le surcoût est nul et
    l'habitude évite d'introduire la faille ailleurs par inadvertance.

    ⚠ ON COMPARE DES OCTETS, PAS DES CHAÎNES.
      `hmac.compare_digest` refuse deux `str` dès que l'un contient un
      caractère non-ASCII : il lève alors
          TypeError: comparing strings with non-ASCII characters is not supported
      Un en-tête `Authorization: Bearer clé-é` — copie depuis un document,
      correction automatique d'un guillemet, mot de passe accentué — ne
      produisait donc pas un 401 mais un **500**, avec une trace dans les
      journaux du bus.

      Deux conséquences, la seconde étant la vraie :
        · l'appelant reçoit « erreur serveur » là où il a simplement présenté
          un mauvais jeton, et cherche la panne du mauvais côté ;
        · la distinction 500/401 RENSEIGNE l'attaquant : elle sépare
          « jeton mal formé » de « jeton refusé », ce qui est exactement le
          canal latéral que compare_digest est censé fermer.

      `.encode()` ramène les deux à des octets : la comparaison redevient
      totale, à temps constant, et ne peut plus lever.
    """
    expected = f"Bearer {API_KEY}".encode()
    presented = (authorization or "").encode()
    if not authorization or not hmac.compare_digest(presented, expected):
        raise HTTPException(status_code=401, detail="Jeton ai-bus invalide ou absent")


# Alias de type : `_: Guarded` sur une route suffit à la protéger.
Guarded = Annotated[None, Depends(guard)]


# =============================================================================
#  SANTÉ
# =============================================================================

@app.get("/health", summary="État du bus et de ses dépendances", tags=["système"])
async def health() -> dict[str, Any]:
    """
    Teste chaque dépendance individuellement. Un bus « vivant » dont le RAG est
    injoignable est une panne silencieuse : on préfère la rendre visible.
    """
    async def probe(name: str, url: str, path: str) -> str:
        if not url:
            return "non configuré"
        try:
            r = await client(name, url, timeout=5.0).get(path)
            return "ok" if r.status_code < 500 else f"http {r.status_code}"
        except Exception as exc:  # noqa: BLE001
            return f"injoignable ({type(exc).__name__})"

    checks = await asyncio.gather(
        probe("litellm", LITELLM_URL, "/health/liveliness"),
        probe("qdrant", QDRANT_URL, "/healthz"),
        probe("comfyui", COMFYUI_URL, "/system_stats"),
        probe("searxng", SEARXNG_URL, "/healthz"),
    )
    # --- État de la collection vectorielle -----------------------------------
    #
    #  ⚠ LA PANNE LA PLUS SILENCIEUSE DE TOUTE LA STACK EST ICI.
    #
    #  `/rag/search` interroge ${QDRANT_COLLECTION}. `/rag/ingest`, lui, dépose
    #  le fichier dans la hot directory d'AnythingLLM, qui le vectorise dans SA
    #  PROPRE collection, nommée d'après le workspace. Les deux ne se
    #  rencontrent pas automatiquement.
    #
    #  Conséquence si l'on n'y prend pas garde : une recherche parfaitement
    #  fonctionnelle qui ne renvoie jamais rien. Aucune erreur, aucun message —
    #  juste une liste vide, qu'on interprète comme « le corpus ne contient pas
    #  la réponse » alors que la collection interrogée est vide ou inexistante.
    #
    #  On expose donc ici son existence, son nombre de points ET sa dimension.
    #  La dimension compte autant que le reste : des vecteurs produits par un
    #  autre modèle d'embedding ne sont pas comparables, et le symptôme est le
    #  même — des résultats vides ou absurdes, sans la moindre erreur.
    collection: dict[str, Any] = {"name": QDRANT_COLLECTION, "state": "non vérifié"}
    if QDRANT_URL:
        try:
            #  ⚠ L'EN-TÊTE `api-key` MANQUAIT ICI, ET CE SEUL OUBLI RENDAIT
            #    TOUT CE BLOC INUTILE.
            #
            #    Qdrant exempte /healthz, /livez et /readyz de
            #    l'authentification — mais PAS /collections/{nom}. Comme la
            #    stack livre `QDRANT_API_KEY` renseignée, la sonde recevait
            #    invariablement un 401. Les trois diagnostics que ce bloc
            #    existe pour produire — « ABSENTE », « collection vide »,
            #    « DIMENSION INCOHÉRENTE » — ne pouvaient donc JAMAIS
            #    s'afficher. L'opérateur voyait un « http 401 » opaque juste
            #    à côté d'un « qdrant: ok » rassurant, et la panne la plus
            #    silencieuse de la stack restait invisible.
            #
            #    /rag/search construisait pourtant l'en-tête correctement
            #    vingt lignes plus bas : c'est le même besoin, écrit deux
            #    fois, juste une fois sur deux.
            r = await client("qdrant", QDRANT_URL, timeout=5.0).get(
                f"/collections/{QDRANT_COLLECTION}",
                headers=_qdrant_headers(),
            )
            if r.status_code == 404:
                collection["state"] = "ABSENTE"
                collection["hint"] = (
                    "Aucune collection de ce nom. /rag/search renverra toujours "
                    "une liste vide. Visez la collection du workspace "
                    "AnythingLLM via le champ `collection`, ou créez-la."
                )
            elif r.status_code < 300:
                info = r.json().get("result", {})
                points = info.get("points_count", 0)
                params = (info.get("config", {})
                              .get("params", {})
                              .get("vectors", {}))
                dim = params.get("size") if isinstance(params, dict) else None
                collection.update(state="ok", points=points, dim=dim)
                if not points:
                    collection["hint"] = (
                        "Collection vide : /rag/search ne renverra rien. "
                        "L'ingestion via /rag/ingest passe par AnythingLLM, "
                        "qui écrit dans la collection de SON workspace."
                    )
                if dim and EMBED_DIM and int(dim) != int(EMBED_DIM):
                    collection["hint"] = (
                        f"DIMENSION INCOHÉRENTE : la collection est en {dim}, "
                        f"le modèle d'embedding produit du {EMBED_DIM}. "
                        "Les résultats seront faux sans aucune erreur. "
                        "Réindexez après avoir aligné OLLAMA_MODEL_EMBED_DIM."
                    )
            else:
                collection["state"] = f"http {r.status_code}"
        except Exception as exc:  # noqa: BLE001
            collection["state"] = f"injoignable ({type(exc).__name__})"

    return {
        "service": "ai-bus",
        "dependencies": dict(zip(["litellm", "qdrant", "comfyui", "searxng"], checks)),
        "collection": collection,
        "hotdir_writable": os.access(HOTDIR, os.W_OK),
        "sandbox_writable": os.access(SANDBOX, os.W_OK),
    }


# =============================================================================
#  CAPACITÉ 1 — RECHERCHE DOCUMENTAIRE (le croisement le plus demandé)
# =============================================================================

class RagSearchRequest(BaseModel):
    query: str = Field(..., description="La question, en langage naturel.")
    top_k: int = Field(RAG_TOP_K, ge=1, le=100,
                       description="Candidats ramenés par la recherche vectorielle.")
    top_n: int = Field(RAG_TOP_N, ge=1, le=20,
                       description="Passages conservés après reranking.")
    collection: str | None = Field(None, description="Collection Qdrant à interroger.")
    rerank: bool = Field(True, description="Appliquer le cross-encodeur.")


class Passage(BaseModel):
    text: str
    score: float
    source: str | None = None
    metadata: dict[str, Any] = {}


@app.post("/rag/search", response_model=list[Passage], tags=["documents"],
          summary="Chercher dans le corpus documentaire")
async def rag_search(req: RagSearchRequest, _: Guarded) -> list[Passage]:
    """
    Recherche en deux étages, exactement comme le pipeline d'AnythingLLM :

      1. vectorisation de la question via LiteLLM → `local-embed` ;
      2. recherche de similarité dans Qdrant (top_k large, on ratisse) ;
      3. reranking par cross-encodeur via LiteLLM → `local-rerank`
         (top_k → top_n, on resserre).

    C'est CE point d'entrée qui rend la stack transverse : un agent, un
    workflow n8n ou une conversation Open WebUI peuvent désormais interroger
    le même corpus que l'interface documentaire, avec la même qualité de
    résultat — au lieu de réimplémenter chacun sa propre recherche.
    """
    # --- Étage 1 : vectorisation de la question -------------------------------
    lite = client("litellm", LITELLM_URL, timeout=120.0)
    emb = await lite.post(
        "/v1/embeddings",
        headers={"Authorization": f"Bearer {LITELLM_KEY}"},
        json={"model": "local-embed", "input": req.query},
    )
    if emb.status_code != 200:
        raise HTTPException(502, f"Vectorisation impossible : {emb.text[:200]}")
    vector = emb.json()["data"][0]["embedding"]

    # --- Étage 2 : recherche vectorielle --------------------------------------
    qd = client("qdrant", QDRANT_URL, timeout=60.0)
    collection = req.collection or QDRANT_COLLECTION
    #  ⚠ LISTE BLANCHE SUR LE NOM DE COLLECTION, ET CE N'EST PAS DÉCORATIF.
    #    `collection` vient du CLIENT et était interpolée telle quelle dans le
    #    chemin HTTP. Un `#` y tronque l'URL (règle RFC appliquée par tous les
    #    clients HTTP) : `collection="x#"` transforme
    #      POST /collections/x#/points/search   en   POST /collections/x
    #    c'est-à-dire une requête AUTHENTIFIÉE par notre `api-key` vers un
    #    chemin Qdrant arbitraire — sur le SEUL pont vers le réseau
    #    `internal: true`. Un `../` produit le même genre de détournement.
    #    Les noms de collection légitimes sont alphanumériques : on l'impose.
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", collection):
        raise HTTPException(
            400,
            "Nom de collection invalide : seuls [A-Za-z0-9_-] sont acceptés, "
            "64 caractères au plus.",
        )
    #  API « query » (Qdrant ≥ 1.10) et non « search ».
    #  `/points/search` est DÉPRÉCIÉE depuis Qdrant 1.10 au profit de
    #  `/points/query`, qui la remplace pour tous les usages. Elle répond
    #  encore en 1.20, mais une route dépréciée est une panne datée : on migre
    #  pendant qu'on le décide, pas le jour d'une montée de version.
    #  Différence de forme à connaître : la réponse est {"result": {"points":
    #  [...]}} et non plus {"result": [...]}.
    res = await qd.post(
        f"/collections/{collection}/points/query",
        headers=_qdrant_headers(),
        json={"query": vector, "limit": req.top_k, "with_payload": True},
    )
    if res.status_code != 200:
        raise HTTPException(502, f"Recherche Qdrant impossible : {res.text[:200]}")

    resultat = res.json().get("result") or {}
    hits = resultat.get("points", []) if isinstance(resultat, dict) else []
    passages = [
        Passage(
            text=str(h.get("payload", {}).get("text", "")),
            score=float(h.get("score", 0.0)),
            source=h.get("payload", {}).get("source"),
            metadata={k: v for k, v in h.get("payload", {}).items() if k != "text"},
        )
        for h in hits
    ]
    if not passages or not req.rerank:
        return passages[: req.top_n]

    # --- Étage 3 : reranking par cross-encodeur -------------------------------
    # Si le reranker est absent ou en panne, on rend le résultat vectoriel
    # plutôt que d'échouer : une réponse moins bien triée vaut mieux que pas
    # de réponse.
    try:
        rr = await lite.post(
            "/v1/rerank",
            headers={"Authorization": f"Bearer {LITELLM_KEY}"},
            json={
                "model": "local-rerank",
                "query": req.query,
                "documents": [p.text for p in passages],
                "top_n": req.top_n,
            },
        )
        if rr.status_code == 200:
            ordered = []
            for item in rr.json().get("results", []):
                # Un index hors bornes ne doit pas transformer une recherche
                # réussie en erreur 500 : on ignore l'entrée aberrante.
                idx = item.get("index", -1)
                if not isinstance(idx, int) or not 0 <= idx < len(passages):
                    continue
                p = passages[idx]
                p.score = float(item.get("relevance_score", p.score))
                ordered.append(p)
            return ordered[: req.top_n]
    except Exception:  # noqa: BLE001
        pass

    return passages[: req.top_n]


class IngestResponse(BaseModel):
    filename: str
    bytes: int
    destination: str
    note: str


@app.post("/rag/ingest", response_model=IngestResponse, tags=["documents"],
          summary="Ajouter un document au corpus")
async def rag_ingest(_: Guarded, file: UploadFile = File(...)) -> IngestResponse:
    """
    Dépose le fichier dans la « hot directory » d'AnythingLLM, qui l'extrait,
    le découpe et le vectorise automatiquement.

    On passe par le répertoire plutôt que par l'API pour une raison précise :
    c'est le même chemin que l'ingestion manuelle depuis le Finder. Un seul
    mécanisme d'ingestion, donc un seul comportement à comprendre et à déboguer.
    """
    # Lecture BORNÉE : voir _read_bounded — le plafond doit être appliqué
    # pendant la lecture, pas après.
    data = await _read_bounded(file)

    # Nom assaini : on ne fait jamais confiance à un nom de fichier fourni.
    # `Path(...).name` retire tout composant de répertoire, donc « ../ » comme
    # un chemin absolu. On écarte en plus les noms qui se réduisent à rien ou
    # à un renvoi au répertoire courant, qui feraient écrire SUR le hotdir.
    safe = Path(file.filename or "document").name
    if safe in ("", ".", ".."):
        raise HTTPException(400, "Nom de fichier inexploitable")
    dest = HOTDIR / safe
    dest.write_bytes(data)

    return IngestResponse(
        filename=safe,
        bytes=len(data),
        destination=str(dest),
        note="Ingestion asynchrone : le document sera interrogeable sous peu.",
    )


# =============================================================================
#  CAPACITÉ 2 — IMAGE
# =============================================================================

class ImageRequest(BaseModel):
    prompt: str = Field(..., description="Description de l'image à produire.")
    negative_prompt: str = Field("", description="Ce qu'il faut éviter.")
    width: int = Field(1024, ge=256, le=2048)
    height: int = Field(1024, ge=256, le=2048)
    steps: int = Field(20, ge=1, le=100)
    seed: int = Field(-1, description="-1 pour aléatoire.")


@app.post("/image/generate", tags=["image"],
          summary="Générer une image avec ComfyUI")
async def image_generate(req: ImageRequest, _: Guarded) -> dict[str, Any]:
    """
    Déclenche un workflow ComfyUI et attend le résultat.

    ⚠ ComfyUI ne s'appelle pas comme une API de génération classique : il
    exécute un GRAPHE. Le workflow est donc lu depuis un gabarit JSON, dont on
    ne remplace que les champs variables. C'est volontaire — cela permet de
    changer de modèle, de sampler ou de LoRA en éditant le gabarit, sans
    toucher à ce code.

    Gabarit attendu : /app/workflows/default.json
    """
    if not COMFYUI_URL:
        raise HTTPException(503, "ComfyUI n'est pas configuré (COMFYUI_URL vide)")

    template_path = Path("/app/workflows/default.json")
    if not template_path.exists():
        raise HTTPException(
            503,
            "Gabarit de workflow absent. Exportez un workflow depuis ComfyUI "
            "au format API et placez-le dans data/comfyui/workflows/default.json",
        )

    workflow = json.loads(template_path.read_text(encoding="utf-8"))

    # Substitution des champs marqués dans le gabarit.
    replacements = {
        "__PROMPT__": req.prompt,
        "__NEGATIVE__": req.negative_prompt,
        "__WIDTH__": req.width,
        "__HEIGHT__": req.height,
        "__STEPS__": req.steps,
        "__SEED__": req.seed if req.seed >= 0 else int(time.time() * 1000) % (2**31),
    }
    raw = json.dumps(workflow)
    for marker, value in replacements.items():
        raw = raw.replace(f'"{marker}"', json.dumps(value))
    workflow = json.loads(raw)

    comfy = client("comfyui", COMFYUI_URL, timeout=float(IMAGE_TIMEOUT))
    queued = await comfy.post("/prompt", json={"prompt": workflow})
    if queued.status_code != 200:
        raise HTTPException(502, f"ComfyUI a refusé le workflow : {queued.text[:200]}")
    try:
        prompt_id = queued.json()["prompt_id"]
    except (ValueError, KeyError, TypeError) as exc:
        # Une réponse 200 sans prompt_id exploitable est une incompatibilité de
        # version, pas une erreur de l'appelant : on le dit comme telle plutôt
        # que de laisser remonter un KeyError en 500 anonyme.
        raise HTTPException(
            502,
            f"Réponse inattendue de ComfyUI à /prompt ({exc}) — "
            f"version incompatible ? Corps : {queued.text[:200]}",
        ) from None

    # Scrutation de l'historique jusqu'à obtention du résultat.
    deadline = time.time() + IMAGE_TIMEOUT
    while time.time() < deadline:
        hist = await comfy.get(f"/history/{prompt_id}")
        if hist.status_code == 200:
            #  Un seul décodage : `.json()` était appelé DEUX fois par tour, ce
            #  qui reparse tout le corps de l'historique à chaque scrutation.
            try:
                entry = hist.json().get(prompt_id)
            except ValueError:
                entry = None

            if entry:
                #  ⚠ UN ÉCHEC DE GÉNÉRATION DOIT S'ARRÊTER ICI.
                #    ComfyUI consigne les travaux ratés dans l'historique avec
                #    `status.status_str == "error"` et AUCUNE image. L'ancienne
                #    boucle ne regardait que `images` : elle voyait une entrée
                #    sans image, se rendormait deux secondes, et recommençait
                #    jusqu'à épuisement du délai — plusieurs minutes — pour
                #    finir sur « Génération non terminée après N s ».
                #
                #    Ce message est faux dans les deux moitiés : la génération
                #    ÉTAIT terminée, et elle avait échoué. Le message d'erreur
                #    de ComfyUI — modèle absent, VRAM insuffisante, nœud
                #    inconnu — était jeté, et l'utilisateur repartait chercher
                #    un problème de lenteur là où il y avait un problème de
                #    configuration.
                statut = (entry.get("status") or {})
                if statut.get("status_str") == "error" or statut.get("completed") is False:
                    detail = ""
                    for message in statut.get("messages", []) or []:
                        # messages = [["execution_error", {...}], …]
                        if isinstance(message, list) and len(message) > 1:
                            detail = str(message[1])[:400]
                    raise HTTPException(
                        502,
                        f"ComfyUI a ÉCHOUÉ sur ce workflow (prompt_id={prompt_id}). "
                        f"{detail or 'Aucun détail fourni par ComfyUI.'}",
                    )

                images = [
                    img
                    for node in entry.get("outputs", {}).values()
                    for img in node.get("images", [])
                ]
                if images:
                    first = images[0]
                    blob = await comfy.get(
                        "/view",
                        params={
                            "filename": first["filename"],
                            "subfolder": first.get("subfolder", ""),
                            "type": first.get("type", "output"),
                        },
                    )
                    #  ⚠ LE STATUT DE /view N'ÉTAIT PAS CONTRÔLÉ.
                    #    Sur 404 ou 500, `blob.content` porte le corps d'erreur
                    #    — du HTML ou du JSON — qui était encodé en base64 et
                    #    rendu tel quel avec `"mime": "image/png"` et un
                    #    HTTP 200. Le client recevait donc « une image »
                    #    parfaitement valide du point de vue du protocole, et
                    #    illisible du point de vue de tout décodeur. Le défaut
                    #    ne se manifestait qu'au moment de l'affichage, loin
                    #    d'ici, sans rien qui désigne le bus.
                    if blob.status_code != 200 or not blob.content:
                        raise HTTPException(
                            502,
                            f"Image générée mais illisible : /view a répondu "
                            f"{blob.status_code} pour « {first['filename']} ». "
                            f"Le fichier a-t-il été déplacé ou purgé ?",
                        )
                    return {
                        "prompt_id": prompt_id,
                        "filename": first["filename"],
                        "image_base64": base64.b64encode(blob.content).decode(),
                        "mime": "image/png",
                    }
        await asyncio.sleep(2)

    raise HTTPException(
        504,
        f"Génération non terminée après {IMAGE_TIMEOUT} s. Le travail est "
        f"peut-être toujours en file : prompt_id={prompt_id}",
    )


# =============================================================================
#  CAPACITÉ 3 — AUDIO (les deux sens, via LiteLLM)
# =============================================================================

@app.post("/audio/transcribe", tags=["audio"],
          summary="Transcrire un enregistrement")
async def audio_transcribe(
    _: Guarded,
    file: UploadFile = File(...),
    language: str = Form(""),
) -> dict[str, Any]:
    """
    Transcrit via LiteLLM → `local-stt`, et non en appelant le service audio
    directement. La différence compte : l'appel est compté, journalisé et
    soumis au plafond du client, exactement comme un appel texte.
    """
    data = await _read_bounded(file)

    lite = client("litellm", LITELLM_URL, timeout=900.0)
    form: dict[str, Any] = {"model": (None, "local-stt")}
    # La langue de l'appel prime ; à défaut, celle configurée dans .env.
    # "auto" = détection automatique par le modèle : on n'envoie alors rien.
    lang = language or STT_LANGUAGE
    if lang and lang != "auto":
        form["language"] = (None, lang)

    resp = await lite.post(
        "/v1/audio/transcriptions",
        headers={"Authorization": f"Bearer {LITELLM_KEY}"},
        files={"file": (file.filename or "audio.wav", data), **form},
    )
    if resp.status_code != 200:
        raise HTTPException(502, f"Transcription impossible : {resp.text[:200]}")
    return resp.json()


class SpeakRequest(BaseModel):
    text: str = Field(..., description="Le texte à prononcer.")
    voice: str = Field("af_heart", description="Identifiant de voix.")
    speed: float = Field(1.0, ge=0.5, le=2.0)
    fmt: Literal["wav", "mp3"] = Field("wav", alias="format")


@app.post("/audio/speak", tags=["audio"],
          summary="Lire un texte à voix haute",
          response_class=Response)
async def audio_speak(req: SpeakRequest, _: Guarded) -> Response:
    """Synthèse vocale via LiteLLM → `local-tts`. Rend l'audio brut."""
    lite = client("litellm", LITELLM_URL, timeout=300.0)
    resp = await lite.post(
        "/v1/audio/speech",
        headers={"Authorization": f"Bearer {LITELLM_KEY}"},
        json={
            "model": "local-tts",
            "input": req.text,
            "voice": req.voice,
            "speed": req.speed,
            "response_format": req.fmt,
        },
    )
    if resp.status_code != 200:
        raise HTTPException(502, f"Synthèse impossible : {resp.text[:200]}")
    mime = "audio/wav" if req.fmt == "wav" else "audio/mpeg"
    return Response(content=resp.content, media_type=mime)


# =============================================================================
#  CAPACITÉ 4 — FICHIERS (confinés au bac à sable)
# =============================================================================

@app.get("/files/list", tags=["fichiers"], summary="Lister le bac à sable")
async def files_list(_: Guarded, subdir: str = "") -> list[dict[str, Any]]:
    """
    Liste les fichiers du bac à sable. ⚠ Le chemin est RÉSOLU puis vérifié :
    c'est ce qui empêche `../../etc/passwd` de sortir du périmètre. Contrôler
    la chaîne avant résolution ne suffit pas — les liens symboliques passent.
    """
    target = _chemin_dans_le_bac(subdir)
    if not target.is_dir():
        raise HTTPException(404, "Répertoire introuvable")
    return [
        {
            "name": p.name,
            "size": p.stat().st_size,
            "is_dir": p.is_dir(),
            "modified": int(p.stat().st_mtime),
        }
        for p in sorted(target.iterdir())
    ]


@app.get("/files/read", tags=["fichiers"], summary="Lire un fichier texte du bac à sable")
async def files_read(_: Guarded, path: str, max_bytes: int = 200_000) -> dict[str, Any]:
    """Lit un fichier texte. Même contrôle de confinement que ci-dessus."""
    target = _chemin_dans_le_bac(path)
    if not target.is_file():
        raise HTTPException(404, "Fichier introuvable")

    #  ⚠ `target.read_bytes()[:max_bytes]` LISAIT LE FICHIER ENTIER AVANT DE LE
    #    TRONQUER. La tranche s'applique à un objet déjà intégralement en
    #    mémoire : `max_bytes` bornait la RÉPONSE, jamais la LECTURE. Un
    #    fichier de plusieurs gigaoctets déposé dans le bac — un export, une
    #    archive, un journal oublié — suffisait à tuer le bus par OOM, et la
    #    mémoire arrachée est ici prise sur celle des modèles chargés.
    #
    #    `max_bytes` est en outre fourni par l'appelant : le borner est
    #    indispensable, sans quoi il annule le plafond qu'il est censé porter.
    plafond = max(1, min(max_bytes, MAX_READ_BYTES))
    with target.open("rb") as fh:
        data = fh.read(plafond)
        #  Un octet de plus suffit à savoir s'il reste quelque chose, sans
        #  charger le reste. `len(data) >= plafond` ne le disait pas : un
        #  fichier faisant EXACTEMENT la taille du plafond était annoncé
        #  tronqué alors qu'il était complet.
        tronque = bool(fh.read(1))

    try:
        return {"path": path, "content": data.decode("utf-8"),
                "truncated": tronque, "bytes_lus": len(data),
                "plafond_applique": plafond}
    except UnicodeDecodeError:
        raise HTTPException(
            415, "Fichier binaire : passez par /rag/ingest pour l'extraire"
        ) from None


# =============================================================================
#  CAPACITÉ 5 — RECHERCHE WEB
# =============================================================================

@app.get("/web/search", tags=["web"], summary="Rechercher sur le web (SearXNG)")
async def web_search(_: Guarded, q: str, limit: int = 8) -> list[dict[str, Any]]:
    """
    Recherche via l'instance SearXNG locale : aucune requête ne part chez un
    fournisseur unique, aucun historique n'est conservé.
    """
    if not SEARXNG_URL:
        raise HTTPException(503, "SearXNG n'est pas démarré (profil « ondemand »)")

    #  Voir WEB_SEARCH_RPM : c'est la seule sortie de la stack que les limites
    #  de LiteLLM ne couvrent pas. Le 429 est délibérément explicite — un agent
    #  qui le reçoit doit pouvoir expliquer dans sa trace pourquoi il s'arrête.
    if not _web_search_autorise():
        raise HTTPException(
            429,
            f"Débit de recherche web dépassé ({WEB_SEARCH_RPM} requêtes/minute). "
            f"Cette limite protège l'adresse IP du domicile : sans elle, un agent "
            f"en boucle fait bannir l'accès aux moteurs publics pour TOUTE la "
            f"maison. Réglable via AIBUS_WEB_SEARCH_RPM.",
        )
    sx = client("searxng", SEARXNG_URL, timeout=30.0)
    resp = await sx.get("/search", params={"q": q, "format": "json"})
    if resp.status_code != 200:
        raise HTTPException(502, f"Recherche impossible : {resp.text[:200]}")
    return [
        {"title": r.get("title"), "url": r.get("url"), "content": r.get("content")}
        for r in resp.json().get("results", [])[:limit]
    ]

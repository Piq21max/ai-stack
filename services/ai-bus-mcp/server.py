#!/usr/bin/env python3
# =============================================================================
#  ai-stack — FAÇADE MCP DU BUS DE CAPACITÉS   (scénario B — LibreChat)
#  Fichier : ~/ai-stack/services/ai-bus-mcp/server.py
# =============================================================================
#
#  POURQUOI CE SERVICE EXISTE
#  --------------------------
#  Open WebUI et LibreChat ne consomment pas les outils de la même façon, et
#  c'est la seule véritable incompatibilité entre les deux scénarios :
#
#      Open WebUI  ←  serveurs d'outils OPENAPI  (TOOL_SERVER_CONNECTIONS)
#      LibreChat   ←  serveurs MCP               (mcpServers dans librechat.yaml)
#
#  Le bus (`services/ai-bus/app.py`) publie de l'OpenAPI. Il faut donc, pour
#  LibreChat, un adaptateur — et c'est exactement le genre d'endroit où l'on
#  réimplémente par paresse ce qui existe déjà.
#
#  CE QU'ON NE FAIT PAS : RÉÉCRIRE LES CAPACITÉS
#  ---------------------------------------------
#  La tentation serait d'écrire un serveur MCP avec neuf outils appelant
#  Qdrant, ComfyUI et mlx-audio. Ce serait une SECONDE implémentation des mêmes
#  capacités, à maintenir en parallèle de la première — et la première dérive
#  qu'on oublierait de reporter produirait deux comportements différents selon
#  l'interface utilisée. C'est précisément le cloisonnement que le principe n°6
#  existe pour empêcher.
#
#  CE QU'ON FAIT : GÉNÉRER LA FAÇADE DEPUIS LE SCHÉMA DU BUS
#  ---------------------------------------------------------
#  `FastMCP.from_openapi()` lit le schéma OpenAPI que le bus publie déjà sur
#  `/openapi.json` et en dérive les outils MCP automatiquement. Ce fichier ne
#  contient donc AUCUNE logique métier : il ne sait pas ce qu'est une recherche
#  documentaire, il ne connaît pas Qdrant, et il n'a pas à être modifié quand
#  une route est ajoutée au bus.
#
#      ┌──────────┐   OpenAPI    ┌──────────────┐   MCP    ┌───────────┐
#      │  ai-bus  │ ───────────▶ │  ai-bus-mcp  │ ───────▶ │ LibreChat │
#      │ 9 routes │  /openapi.json│  0 route     │          │           │
#      └──────────┘   (lu au      │  métier      │          └───────────┘
#           ▲          démarrage) └──────────────┘
#           │
#      Open WebUI (scénario A) consomme le MÊME bus, directement en OpenAPI.
#
#  Ajouter une capacité au bus la rend disponible dans les DEUX scénarios,
#  sans toucher à ce fichier. C'est la propriété qui justifie la façade.
#
#  ⚠ CE QUE CETTE APPROCHE COÛTE, ET QU'IL FAUT SAVOIR
#  ---------------------------------------------------
#  Les outils MCP générés portent les noms et descriptions issus du schéma
#  OpenAPI. Un modèle choisit ses outils sur la foi de ces descriptions : si
#  une route du bus a un `summary` vague, l'outil MCP correspondant sera mal
#  choisi par le modèle. La qualité des `summary` et `description` du bus
#  cesse donc d'être de la documentation pour devenir du COMPORTEMENT.
#  C'est vrai dans les deux scénarios, mais LibreChat y est plus sensible :
#  il expose les outils à un agent, là où Open WebUI les présente aussi à un
#  humain qui peut corriger le tir.
# =============================================================================

import os
import sys

import httpx2
from fastmcp import FastMCP
from fastmcp.server.providers.openapi import MCPType, RouteMap

# -----------------------------------------------------------------------------
#  RÉGLAGES — tous depuis l'environnement (principe n°5)
# -----------------------------------------------------------------------------
#  AIBUS_URL est l'adresse du bus VUE DEPUIS CE CONTENEUR, donc son nom de
#  service Docker — pas l'adresse publiée sur l'hôte. Les deux conteneurs
#  partagent le réseau `frontend`.
def _nombre_env(nom: str, defaut: float) -> float:
    """
    Lit un nombre depuis l'environnement sans jamais lever d'exception.

    ⚠ MÊME PRINCIPE QUE `_int_env` DANS context_guard.py, ET POUR LA MÊME
      RAISON. `int(os.environ.get(...))` sur une valeur mal saisie — une unité
      collée (« 30s »), un espace, une virgule décimale — produit un
      ValueError au chargement du module, donc une TRACE PYTHON dans les
      journaux du conteneur. L'utilisateur y lit « invalid literal for int() »
      sans que le nom de la variable fautive n'apparaisse toujours clairement,
      et sans savoir dans quel fichier la corriger.

      On retombe sur la valeur par défaut en le DISANT. Un réglage ignoré qui
      s'annonce vaut mieux qu'un conteneur qui ne démarre pas sur une virgule.
    """
    brut = os.environ.get(nom)
    if brut is None or not str(brut).strip():
        return defaut
    try:
        valeur = float(str(brut).strip())
        if valeur > 0:
            return valeur
        raise ValueError("valeur négative ou nulle")
    except ValueError as exc:
        print(
            f"[ai-bus-mcp] {nom} = {brut!r} inexploitable ({exc}) — "
            f"valeur par défaut retenue : {defaut}",
            file=sys.stderr,
        )
        return defaut


BUS_URL = os.environ.get("AIBUS_URL", "http://ai-bus:8000").rstrip("/")
#  `.strip()` sur la clé : un retour à la ligne accidentel dans .env passerait
#  dans l'en-tête HTTP et provoquerait une erreur de protocole illisible.
BUS_KEY = os.environ.get("AIBUS_API_KEY", "").strip()
BIND = os.environ.get("AIBUS_MCP_BIND", "0.0.0.0")
PORT = int(_nombre_env("AIBUS_MCP_PORT", 9101))

#  Délai de lecture du schéma au démarrage. Le bus interroge lui-même ses
#  dépendances au premier appel ; laisser du temps évite un échec de démarrage
#  quand les deux conteneurs montent ensemble.
SCHEMA_TIMEOUT = _nombre_env("AIBUS_MCP_SCHEMA_TIMEOUT", 30.0)

if not BUS_KEY:
    #  Échec BRUYANT et immédiat. Sans clé, chaque appel d'outil renverrait 401
    #  et LibreChat afficherait « l'outil a échoué » sans autre indice — une
    #  panne qui se diagnostique en une seconde ici, et en une heure là-bas.
    print(
        "[ai-bus-mcp] AIBUS_API_KEY absente : la façade ne peut pas s'authentifier\n"
        "             auprès du bus. Tous les appels d'outils échoueraient en 401,\n"
        "             et LibreChat ne dirait rien de plus que « tool failed ».",
        file=sys.stderr,
    )
    raise SystemExit(78)  # EX_CONFIG


# -----------------------------------------------------------------------------
#  CLIENT HTTP AUTHENTIFIÉ — c'est lui qui portera TOUS les appels d'outils
# -----------------------------------------------------------------------------
#  FastMCP réutilise ce client pour chaque invocation : la clé du bus n'est
#  donc écrite qu'une fois, et n'apparaît dans aucune définition d'outil.
#  Conséquence de sécurité voulue : LibreChat n'a jamais connaissance de la clé
#  du bus. Il parle à la façade ; la façade parle au bus. Compromettre le
#  premier ne donne pas le second.
client = httpx2.AsyncClient(
    base_url=BUS_URL,
    headers={"Authorization": f"Bearer {BUS_KEY}"},
    #  Généreux : /image/generate peut légitimement durer plusieurs minutes,
    #  et une transcription dépend de la longueur de l'enregistrement.
    timeout=httpx2.Timeout(900.0, connect=10.0),
)


def charger_schema() -> dict:
    """
    Récupère le schéma OpenAPI du bus.

    ⚠ ON ÉCHOUE PLUTÔT QUE DE DÉMARRER À VIDE.
      Un serveur MCP qui démarre sans outil est pire qu'un serveur absent :
      LibreChat s'y connecte, n'affiche aucun outil, et l'utilisateur conclut
      que « les outils ne marchent pas » sans savoir lequel des deux services
      interroger. On préfère un conteneur qui redémarre en boucle avec un
      message clair — c'est visible dans `docker ps` et dans `doctor`.
    """
    try:
        reponse = httpx2.get(
            f"{BUS_URL}/openapi.json",
            headers={"Authorization": f"Bearer {BUS_KEY}"},
            timeout=SCHEMA_TIMEOUT,
        )
    except httpx2.HTTPError as exc:
        print(
            f"[ai-bus-mcp] Bus injoignable sur {BUS_URL} : {exc}\n"
            f"             La façade ne peut pas dériver ses outils. Vérifiez que\n"
            f"             le service ai-bus est démarré et sur le même réseau.",
            file=sys.stderr,
        )
        raise SystemExit(69)  # EX_UNAVAILABLE

    if reponse.status_code != 200:
        print(
            f"[ai-bus-mcp] Le bus a répondu HTTP {reponse.status_code} à /openapi.json.\n"
            f"             401 ou 403 = AIBUS_API_KEY ne correspond pas à celle du bus.",
            file=sys.stderr,
        )
        raise SystemExit(77)  # EX_NOPERM

    #  Un 200 ne garantit pas du JSON : un mandataire mal configuré, ou une
    #  page d'erreur HTML rendue avec le mauvais code, produirait ici un
    #  JSONDecodeError non rattrapé — donc une trace Python au lieu d'un
    #  message. On nomme la cause probable plutôt que de la laisser deviner.
    try:
        schema = reponse.json()
    except ValueError:
        apercu = reponse.text[:200].replace("\n", " ")
        print(
            f"[ai-bus-mcp] Le bus a répondu 200 mais le corps n'est pas du JSON.\n"
            f"             AIBUS_URL désigne-t-elle bien le bus, et non un\n"
            f"             mandataire ou une autre application ?\n"
            f"             Début du corps reçu : {apercu}",
            file=sys.stderr,
        )
        raise SystemExit(65)  # EX_DATAERR

    nb_routes = sum(
        1
        for chemin in schema.get("paths", {}).values()
        for methode in chemin
        if methode in ("get", "post", "put", "patch", "delete")
    )
    if nb_routes == 0:
        print(
            "[ai-bus-mcp] Le schéma du bus ne déclare AUCUNE route : il n'y a rien\n"
            "             à exposer. Démarrer serait afficher une liste d'outils vide\n"
            "             dans LibreChat, sans explication.",
            file=sys.stderr,
        )
        raise SystemExit(70)  # EX_SOFTWARE

    print(f"[ai-bus-mcp] Schéma du bus lu : {nb_routes} routes → autant d'outils MCP.")
    return schema


#  ⚠ CET APPEL S'EXÉCUTE À L'IMPORT DU MODULE, PAS DANS `__main__`.
#    C'est voulu : FastMCP a besoin du schéma pour construire ses outils, et
#    un serveur MCP sans outil n'a pas de raison d'exister. Deux conséquences
#    à connaître :
#
#      · le conteneur fait un appel réseau au démarrage. Le `depends_on` sur
#        `ai-bus: service_healthy` garantit que le bus répond déjà — sans
#        cela, la façade échouerait au premier démarrage de la stack ;
#      · si le bus devient injoignable plus tard, la façade sort en 69 et
#        `restart: unless-stopped` la relance. Docker espace les redémarrages
#        de façon exponentielle, donc sans marteler le bus. Le conteneur en
#        boucle est VISIBLE (`docker ps`, `doctor librechat`), ce qui est
#        exactement le comportement voulu : mieux vaut une panne qui se voit
#        qu'une façade vivante sans outil.
#  ROUTES EXCLUES : celles du tag « système » (aujourd'hui /health).
#  Par défaut FastMCP transforme CHAQUE route en outil. /health serait alors
#  proposé au modèle comme une capacité — un outil qui ne fait rien d'utile pour
#  l'utilisateur, mais qui consomme une place dans la liste et des jetons à
#  chaque conversation. Le diagnostic du bus reste l'affaire de `doctor bus`.
#  tests/unit/test_ai_bus_mcp.py vérifie la liste d'outils obtenue.
ROUTES_EXCLUES = [RouteMap(tags={"système"}, mcp_type=MCPType.EXCLUDE)]

mcp = FastMCP.from_openapi(
    openapi_spec=charger_schema(),
    client=client,
    name="ai-stack — bus de capacités",
    route_maps=ROUTES_EXCLUES,
)


if __name__ == "__main__":
    #  Transport HTTP en flux (`streamable-http`) plutôt que `stdio` : le
    #  serveur vit dans SON PROPRE conteneur, pas comme processus fils de
    #  LibreChat. Trois raisons, dans cet ordre :
    #    · en stdio, LibreChat devrait embarquer Python et les dépendances du
    #      bus dans SON image — on recréerait le couplage qu'on veut éviter ;
    #    · un conteneur séparé se redémarre, se journalise et se diagnostique
    #      indépendamment (`ai-manager.sh doctor librechat`) ;
    #    · le même serveur peut servir plusieurs clients MCP, si un troisième
    #      scénario se présente un jour.
    print(f"[ai-bus-mcp] Écoute sur {BIND}:{PORT} (streamable-http)")
    mcp.run(transport="http", host=BIND, port=PORT)

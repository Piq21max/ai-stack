# -*- coding: utf-8 -*-
"""
===============================================================================
 Tests unitaires du BUS DE CAPACITÉS (services/ai-bus/app.py)
===============================================================================

 Le bus est la pièce qui rend la stack transverse ; c'est aussi la seule à
 détenir à la fois un jeton d'accès, un pont vers le réseau isolé de Qdrant et
 un accès en lecture au bac à sable des agents. Chaque test ci-dessous fige un
 comportement dont la régression serait SILENCIEUSE — une recherche qui rend
 une liste vide, un chemin qui sort du bac, un jeton accepté à tort.

 Les dépendances (LiteLLM, Qdrant, SearXNG, ComfyUI) sont simulées par respx :
 aucun réseau, aucun service, et pourtant les VRAIES requêtes que le bus
 construit sont vérifiées (chemin, en-têtes, corps).
===============================================================================
"""
from __future__ import annotations

import importlib
import json
import sys

import httpx
import pytest
import respx
from fastapi.testclient import TestClient

LITELLM = "http://litellm.test:4000"
QDRANT = "http://qdrant.test:6333"
SEARXNG = "http://searxng.test:8080"
COMFY = "http://comfy.test:8188"
JETON = "jeton-de-test"
ENTETE = {"Authorization": f"Bearer {JETON}"}


@pytest.fixture
def bus(depot, tmp_path, monkeypatch):
    """Recharge app.py avec un environnement neuf : l'état module (clients
    HTTP, compteur de recherche web) ne fuit pas d'un test à l'autre."""
    sandbox = tmp_path / "sandbox"
    hotdir = tmp_path / "hotdir"
    sandbox.mkdir()
    hotdir.mkdir()
    for k, v in {
        "AIBUS_API_KEY": JETON, "LITELLM_URL": LITELLM, "LITELLM_KEY": "sk-bus",
        "QDRANT_URL": QDRANT, "QDRANT_API_KEY": "cle-qdrant",
        "QDRANT_COLLECTION": "aistack_documents", "OLLAMA_MODEL_EMBED_DIM": "1024",
        "SEARXNG_URL": SEARXNG, "COMFYUI_URL": COMFY,
        "HOTDIR": str(hotdir), "SANDBOX": str(sandbox),
        "AIBUS_WEB_SEARCH_RPM": "2", "AIBUS_MAX_READ_BYTES": "64",
        "AIBUS_MAX_UPLOAD_MB": "1",
    }.items():
        monkeypatch.setenv(k, v)
    monkeypatch.syspath_prepend(str(depot / "services" / "ai-bus"))
    sys.modules.pop("app", None)
    module = importlib.import_module("app")
    with TestClient(module.app) as client:
        yield module, client, sandbox, hotdir
    sys.modules.pop("app", None)


# --- Authentification ---------------------------------------------------------

# « clé-é » est envoyé en OCTETS UTF-8, comme le ferait un client réel qui a
# copié un jeton accentué : un client HTTP refuse d'encoder lui-même un tel
# en-tête, mais le serveur, lui, doit savoir le recevoir sans lever.
@pytest.mark.parametrize("entete", [None, "Bearer mauvais", "Bearer clé-é".encode(), "jeton-de-test"])
def test_jeton_refuse_en_401_jamais_en_500(bus, entete):
    """Un jeton accentué levait TypeError dans hmac.compare_digest → 500, ce
    qui distinguait « mal formé » de « refusé » (canal latéral)."""
    _, client, *_ = bus
    headers = {"Authorization": entete} if entete else {}
    r = client.get("/files/list", headers=headers)
    assert r.status_code == 401


def test_jeton_valide_accepte(bus):
    _, client, *_ = bus
    assert client.get("/files/list", headers=ENTETE).status_code == 200


# --- Recherche documentaire ---------------------------------------------------

@pytest.mark.parametrize("nom", ["x#", "../points", "a" * 65, "é"])
def test_nom_de_collection_en_liste_blanche(bus, nom):
    """Un `#` tronquait l'URL et détournait une requête AUTHENTIFIÉE vers un
    chemin Qdrant arbitraire, sur le seul pont vers le réseau isolé."""
    _, client, *_ = bus
    with respx.mock(assert_all_called=False) as mock:
        mock.post(f"{LITELLM}/v1/embeddings").respond(200, json={"data": [{"embedding": [0.1] * 4}]})
        r = client.post("/rag/search", headers=ENTETE, json={"query": "q", "collection": nom})
    assert r.status_code == 400


def _points(*textes):
    return {"result": {"points": [
        {"id": i, "score": 1.0 - i / 10, "payload": {"text": t, "source": f"doc{i}"}}
        for i, t in enumerate(textes)]}}


def test_recherche_utilise_l_api_query_de_qdrant_et_reordonne(bus):
    _, client, *_ = bus
    with respx.mock() as mock:
        mock.post(f"{LITELLM}/v1/embeddings").respond(200, json={"data": [{"embedding": [0.5, 0.5]}]})
        route_qdrant = mock.post(f"{QDRANT}/collections/aistack_documents/points/query").respond(
            200, json=_points("alpha", "beta", "gamma"))
        mock.post(f"{LITELLM}/v1/rerank").respond(200, json={"results": [
            {"index": 2, "relevance_score": 0.9}, {"index": 0, "relevance_score": 0.4}]})
        r = client.post("/rag/search", headers=ENTETE, json={"query": "q", "top_n": 2})
    assert r.status_code == 200
    assert [p["text"] for p in r.json()] == ["gamma", "alpha"]
    requete = route_qdrant.calls.last.request
    assert requete.headers["api-key"] == "cle-qdrant"
    assert json.loads(requete.content)["query"] == [0.5, 0.5]


def test_reranker_en_panne_rend_l_ordre_vectoriel(bus):
    """Une réponse moins bien triée vaut mieux que pas de réponse."""
    _, client, *_ = bus
    with respx.mock() as mock:
        mock.post(f"{LITELLM}/v1/embeddings").respond(200, json={"data": [{"embedding": [1.0]}]})
        mock.post(f"{QDRANT}/collections/aistack_documents/points/query").respond(200, json=_points("a", "b", "c"))
        mock.post(f"{LITELLM}/v1/rerank").mock(side_effect=httpx.ConnectError("refusé"))
        r = client.post("/rag/search", headers=ENTETE, json={"query": "q", "top_n": 2})
    assert [p["text"] for p in r.json()] == ["a", "b"]


def test_index_de_rerank_aberrant_ignore(bus):
    _, client, *_ = bus
    with respx.mock() as mock:
        mock.post(f"{LITELLM}/v1/embeddings").respond(200, json={"data": [{"embedding": [1.0]}]})
        mock.post(f"{QDRANT}/collections/aistack_documents/points/query").respond(200, json=_points("a", "b"))
        mock.post(f"{LITELLM}/v1/rerank").respond(200, json={"results": [
            {"index": 7, "relevance_score": 1.0}, {"index": "x"}, {"index": 1, "relevance_score": 0.3}]})
        r = client.post("/rag/search", headers=ENTETE, json={"query": "q"})
    assert r.status_code == 200 and [p["text"] for p in r.json()] == ["b"]


# --- Bac à sable --------------------------------------------------------------

def test_lecture_hors_du_bac_refusee(bus, tmp_path):
    _, client, sandbox, _ = bus
    frere = tmp_path / "sandbox-prive"           # même préfixe de CHAÎNE
    frere.mkdir()
    (frere / "secret.env").write_text("x")
    (sandbox / "lien").symlink_to(frere / "secret.env")
    for chemin in ["../sandbox-prive/secret.env", "lien", "/etc/passwd", "../../etc/passwd"]:
        r = client.get("/files/read", headers=ENTETE, params={"path": chemin})
        assert r.status_code == 403, chemin


def test_enumeration_hors_du_bac_refusee(bus, tmp_path):
    """Même confinement pour /files/list : un répertoire frère, un lien vers
    l'extérieur et la remontée simple sont refusés ; la racine reste listable."""
    _, client, sandbox, _ = bus
    frere = tmp_path / "sandbox-prive"
    frere.mkdir()
    (sandbox / "lien-rep").symlink_to(frere, target_is_directory=True)
    (sandbox / "dedans").mkdir()
    for sous in ["../sandbox-prive", "lien-rep", "..", "/etc"]:
        r = client.get("/files/list", headers=ENTETE, params={"subdir": sous})
        assert r.status_code == 403, sous
    assert client.get("/files/list", headers=ENTETE).status_code == 200
    assert client.get("/files/list", headers=ENTETE, params={"subdir": "dedans"}).status_code == 200
    assert client.get("/files/list", headers=ENTETE, params={"subdir": "dedans/.."}).status_code == 200


def test_octet_nul_refuse_sans_erreur_500(bus):
    """Un octet nul fait lever le système de fichiers : le contrôle doit
    FERMER (403), pas laisser l'exception remonter en 500."""
    _, client, *_ = bus
    r = client.get("/files/read", headers=ENTETE, params={"path": "a\x00b"})
    assert r.status_code == 403


def test_lecture_bornee_et_troncature_exacte(bus):
    _, client, sandbox, _ = bus
    (sandbox / "pile.txt").write_text("x" * 64)        # EXACTEMENT le plafond
    (sandbox / "long.txt").write_text("y" * 500)
    pile = client.get("/files/read", headers=ENTETE, params={"path": "pile.txt"}).json()
    assert pile["truncated"] is False and pile["bytes_lus"] == 64
    long_ = client.get("/files/read", headers=ENTETE,
                       params={"path": "long.txt", "max_bytes": 10_000_000}).json()
    assert long_["truncated"] is True and long_["plafond_applique"] == 64


def test_fichier_binaire_refuse_en_415(bus):
    _, client, sandbox, _ = bus
    (sandbox / "image.bin").write_bytes(b"\xff\xfe\x00\x81")
    assert client.get("/files/read", headers=ENTETE, params={"path": "image.bin"}).status_code == 415


# --- Ingestion ----------------------------------------------------------------

def test_nom_de_fichier_assaini(bus):
    _, client, _, hotdir = bus
    r = client.post("/rag/ingest", headers=ENTETE,
                    files={"file": ("../../etc/passwd", b"contenu", "text/plain")})
    assert r.status_code == 200
    assert (hotdir / "passwd").read_bytes() == b"contenu"
    assert r.json()["filename"] == "passwd"


def test_envoi_trop_gros_refuse_sans_tout_lire(bus):
    _, client, *_ = bus
    r = client.post("/rag/ingest", headers=ENTETE,
                    files={"file": ("gros.bin", b"0" * (1024 * 1024 + 1), "application/octet-stream")})
    assert r.status_code == 413


# --- Recherche web --------------------------------------------------------------

def test_debit_de_recherche_web_borne(bus):
    """La seule sortie de la stack que LiteLLM ne borne pas."""
    _, client, *_ = bus
    with respx.mock() as mock:
        mock.get(f"{SEARXNG}/search").respond(200, json={"results": [{"title": "t", "url": "u"}]})
        codes = [client.get("/web/search", headers=ENTETE, params={"q": "x"}).status_code for _ in range(3)]
    assert codes == [200, 200, 429]


# --- Image ----------------------------------------------------------------------

def test_echec_comfyui_remonte_immediatement(bus, tmp_path, monkeypatch):
    module, client, *_ = bus
    gabarit = tmp_path / "default.json"
    gabarit.write_text(json.dumps({"3": {"inputs": {"text": "__PROMPT__", "seed": "__SEED__"}}}))
    original = module.Path

    def chemin(p, *a):
        return gabarit if str(p) == "/app/workflows/default.json" else original(p, *a)

    monkeypatch.setattr(module, "Path", chemin)
    with respx.mock() as mock:
        envoi = mock.post(f"{COMFY}/prompt").respond(200, json={"prompt_id": "p1"})
        mock.get(f"{COMFY}/history/p1").respond(200, json={"p1": {
            "status": {"status_str": "error", "completed": False,
                       "messages": [["execution_error", {"exception_message": "modèle absent"}]]},
            "outputs": {}}})
        r = client.post("/image/generate", headers=ENTETE, json={"prompt": "un chat", "seed": 7})
    assert r.status_code == 502 and "modèle absent" in r.json()["detail"]
    graphe = json.loads(envoi.calls.last.request.content)["prompt"]
    assert graphe["3"]["inputs"] == {"text": "un chat", "seed": 7}


# --- Santé ----------------------------------------------------------------------

def test_sante_signale_une_dimension_incoherente(bus):
    """Des vecteurs d'un autre modèle d'embedding donnent des résultats faux
    SANS erreur : c'est la panne que /health existe pour rendre visible."""
    _, client, *_ = bus
    with respx.mock(assert_all_called=False) as mock:
        mock.get(url__regex=r".*/(health/liveliness|healthz|system_stats)$").respond(200)
        route = mock.get(f"{QDRANT}/collections/aistack_documents").respond(200, json={"result": {
            "points_count": 12, "config": {"params": {"vectors": {"size": 768}}}}})
        corps = client.get("/health").json()
    assert route.calls.last.request.headers["api-key"] == "cle-qdrant"
    assert corps["collection"]["dim"] == 768
    assert "DIMENSION INCOHÉRENTE" in corps["collection"]["hint"]

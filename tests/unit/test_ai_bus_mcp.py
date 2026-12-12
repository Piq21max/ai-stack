# -*- coding: utf-8 -*-
"""
===============================================================================
 Tests de la FAÇADE MCP (services/ai-bus-mcp/server.py) — scénario B
===============================================================================

 La façade ne contient aucune logique métier : elle dérive ses outils du
 schéma OpenAPI du bus. Ce qui peut casser, c'est donc la DÉRIVATION — une
 montée de version de FastMCP qui change le nommage, l'exclusion des routes
 ou l'acheminement des appels — et le refus de démarrer à vide.

 Ces tests branchent la VRAIE bibliothèque FastMCP sur le VRAI bus (app.py),
 reliés en mémoire par un transport ASGI : aucun réseau, aucun conteneur, et
 pourtant un appel d'outil MCP traverse réellement la façade puis le bus.
===============================================================================
"""
from __future__ import annotations

import asyncio
import importlib
import sys

import httpx2
import pytest

JETON = "jeton-facade"


@pytest.fixture
def bus_app(depot, tmp_path, monkeypatch):
    sandbox = tmp_path / "sandbox"
    sandbox.mkdir()
    (sandbox / "rapport.txt").write_text("synthèse de l'agent")
    for k, v in {"AIBUS_API_KEY": JETON, "LITELLM_URL": "http://litellm.test",
                 "LITELLM_KEY": "sk-x", "QDRANT_URL": "http://qdrant.test",
                 "SANDBOX": str(sandbox), "HOTDIR": str(tmp_path)}.items():
        monkeypatch.setenv(k, v)
    monkeypatch.syspath_prepend(str(depot / "services" / "ai-bus"))
    sys.modules.pop("app", None)
    yield importlib.import_module("app").app
    sys.modules.pop("app", None)


def _charger_facade(depot, monkeypatch, bus_app, *, reponse_schema=None, cle=JETON):
    """Importe server.py avec un bus joint EN MÉMOIRE (transport ASGI)."""
    monkeypatch.setenv("AIBUS_URL", "http://ai-bus.test")
    monkeypatch.setenv("AIBUS_API_KEY", cle)
    monkeypatch.syspath_prepend(str(depot / "services" / "ai-bus-mcp"))

    def faux_get(url, headers=None, timeout=None):
        if reponse_schema is not None:
            return reponse_schema
        assert headers["Authorization"] == f"Bearer {cle}"
        return httpx2.Response(200, json=bus_app.openapi())

    vrai_client = httpx2.AsyncClient
    monkeypatch.setattr(httpx2, "get", faux_get)
    monkeypatch.setattr(httpx2, "AsyncClient", lambda **kw: vrai_client(
        transport=httpx2.ASGITransport(app=bus_app), **kw))
    sys.modules.pop("server", None)
    return importlib.import_module("server")


def test_outils_derives_du_schema_sans_la_route_de_sante(depot, monkeypatch, bus_app):
    serveur = _charger_facade(depot, monkeypatch, bus_app)
    from fastmcp import Client

    async def lister():
        async with Client(serveur.mcp) as client:
            return [t.name for t in await client.list_tools()]

    noms = asyncio.run(lister())
    assert noms, "aucun outil dérivé"
    assert not any("health" in n for n in noms), noms           # tag « système » exclu
    for attendu in ("rag_search", "files_list", "files_read", "web_search", "image_generate"):
        assert any(attendu in n for n in noms), (attendu, noms)


def test_appel_d_outil_traverse_la_facade_et_le_bus(depot, monkeypatch, bus_app):
    """Le jeton du bus est porté par la façade : un appel MCP doit lire le bac
    à sable À TRAVERS le bus, authentifié."""
    serveur = _charger_facade(depot, monkeypatch, bus_app)
    from fastmcp import Client

    async def lire():
        async with Client(serveur.mcp) as client:
            nom = next(t.name for t in await client.list_tools() if "files_read" in t.name)
            return await client.call_tool(nom, {"path": "rapport.txt"})

    resultat = asyncio.run(lire())
    assert "synthèse de l'agent" in str(resultat)


@pytest.mark.parametrize("cas, attendu", [
    ("injoignable", 69), ("refuse", 77), ("pas_json", 65), ("vide", 70), ("sans_cle", 78)])
def test_refus_de_demarrer_a_vide(depot, monkeypatch, bus_app, cas, attendu):
    """Une façade qui démarre sans outil est pire qu'une façade absente : la
    sonde de compose.librechat.yml ne vérifie que le port PARCE QUE ce refus
    existe. Ce test est l'autre moitié de ce contrat."""
    if cas == "injoignable":
        def boum(*a, **k):
            raise httpx2.ConnectError("refusé")
        monkeypatch.setattr(httpx2, "get", boum)
        reponse, cle = None, JETON
    else:
        reponse = {"refuse": httpx2.Response(401),
                   "pas_json": httpx2.Response(200, text="<html>proxy</html>"),
                   "vide": httpx2.Response(200, json={"openapi": "3.1.0", "paths": {}}),
                   "sans_cle": None}[cas]
        cle = "" if cas == "sans_cle" else JETON
    with pytest.raises(SystemExit) as sortie:
        if cas == "injoignable":
            monkeypatch.setenv("AIBUS_URL", "http://ai-bus.test")
            monkeypatch.setenv("AIBUS_API_KEY", cle)
            monkeypatch.syspath_prepend(str(depot / "services" / "ai-bus-mcp"))
            sys.modules.pop("server", None)
            importlib.import_module("server")
        else:
            _charger_facade(depot, monkeypatch, bus_app, reponse_schema=reponse, cle=cle)
    assert sortie.value.code == attendu
    sys.modules.pop("server", None)

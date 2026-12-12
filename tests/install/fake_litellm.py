#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
===============================================================================
 ai-stack — FAUX PROXY LiteLLM POUR LA SIMULATION
 Fichier : tests/install/fake_litellm.py
===============================================================================

 N'imite QUE l'API d'administration des clés virtuelles, avec la sémantique
 vérifiée sur LiteLLM 1.112 (key_management_endpoints.py) :

   POST /key/generate   alias nouveau      → 200 {"key": …}
                        alias déjà présent → 400 « Key with alias '…' already
                                             exists. Unique key aliases … »
   POST /key/update     clé connue         → 200, champs fusionnés
                        clé inconnue       → 404
   GET  /key/list                          → 200 {"keys": [...]}
   GET  /health/liveliness                 → 200

 Chaque requête est consignée (méthode, chemin, corps JSON) dans le fichier
 passé en second argument : le banc relit ce journal pour vérifier ce que
 `ai-manager.sh keys bootstrap` a réellement envoyé.

 Usage : fake_litellm.py <port> <journal.jsonl> <clé_maîtresse>
===============================================================================
"""
from __future__ import annotations

import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
JOURNAL = sys.argv[2]
MASTER = sys.argv[3]
CLES: dict[str, dict] = {}          # alias → état de la clé


class Gestionnaire(BaseHTTPRequestHandler):
    def log_message(self, *_):      # silence sur stderr
        pass

    def _repondre(self, code: int, corps: dict) -> None:
        donnees = json.dumps(corps).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(donnees)))
        self.end_headers()
        self.wfile.write(donnees)

    def _consigner(self, corps) -> None:
        with open(JOURNAL, "a", encoding="utf-8") as f:
            f.write(json.dumps({"methode": self.command, "chemin": self.path,
                                "corps": corps}) + "\n")

    def _autorise(self) -> bool:
        if self.headers.get("authorization") != f"Bearer {MASTER}":
            self._repondre(401, {"error": {"message": "Authentication Error"}})
            return False
        return True

    def do_GET(self):  # noqa: N802
        self._consigner(None)
        if self.path.startswith("/health"):
            return self._repondre(200, {"status": "healthy"})
        if not self._autorise():
            return None
        if self.path.startswith("/key/list"):
            return self._repondre(200, {"keys": [
                {"key_alias": a, "spend": 0, "max_budget": c.get("max_budget")}
                for a, c in CLES.items()]})
        return self._repondre(404, {"error": {"message": "inconnu"}})

    def do_POST(self):  # noqa: N802
        longueur = int(self.headers.get("content-length") or 0)
        brut = self.rfile.read(longueur) if longueur else b"{}"
        try:
            corps = json.loads(brut or b"{}")
        except ValueError:
            self._consigner(brut.decode(errors="replace"))
            return self._repondre(422, {"error": {"message": "JSON invalide"}})
        self._consigner(corps)
        if not self._autorise():
            return None

        if self.path == "/key/generate":
            alias = corps.get("key_alias")
            if alias in CLES:
                return self._repondre(400, {"error": {
                    "message": f"Key with alias '{alias}' already exists. "
                               "Unique key aliases across all keys are required.",
                    "param": "key_alias"}})
            CLES[alias] = dict(corps)
            return self._repondre(200, {"key": corps.get("key"), "key_alias": alias})

        if self.path == "/key/update":
            for etat in CLES.values():
                if etat.get("key") == corps.get("key"):
                    etat.update(corps)
                    return self._repondre(200, {"key": corps.get("key")})
            return self._repondre(404, {"error": {"message": "Key not found"}})

        if self.path == "/key/delete":
            return self._repondre(200, {"deleted_keys": corps.get("keys", [])})

        return self._repondre(404, {"error": {"message": "inconnu"}})


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Gestionnaire).serve_forever()

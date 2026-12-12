# -*- coding: utf-8 -*-
"""
ai-stack — configuration commune de la suite pytest.

Deux responsabilités seulement :
  · rendre la racine du dépôt connue de tous les tests (fixture `depot`) ;
  · fournir l'environnement de .env.example ÉVALUÉ PAR BASH (fixture
    `env_exemple`) — c'est-à-dire exactement ce que voient LiteLLM et les
    scripts : variables composées résolues (${LOOPBACK_ADDR}…), secrets
    factices remplacés par des valeurs de test.
"""
from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

DEPOT = Path(__file__).resolve().parent.parent

# Aucun test ne doit sortir sur le réseau : grille de prix LOCALE de LiteLLM,
# et pas de téléchargement de tokeniseur depuis Hugging Face.
os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
os.environ.setdefault("HF_HUB_OFFLINE", "1")


@pytest.fixture(scope="session")
def depot() -> Path:
    return DEPOT


@pytest.fixture(scope="session")
def env_exemple(tmp_path_factory) -> dict[str, str]:
    """.env.example évalué par Bash, comme le fait `ais_load_env`."""
    racine = tmp_path_factory.mktemp("racine")
    script = (
        'set -a; AI_STACK_ROOT="$1"; . "$2"; set +a; '
        'env -0'
    )
    brut = subprocess.run(
        ["bash", "-c", script, "_", str(racine), str(DEPOT / ".env.example")],
        check=True, capture_output=True, env={"PATH": os.environ["PATH"], "HOME": str(racine)},
    ).stdout.decode()
    env = dict(e.split("=", 1) for e in brut.split("\0") if "=" in e)
    # Les secrets factices (CHANGEME-…) suffisent à la plupart des tests ; les
    # clés LiteLLM doivent seulement commencer par « sk- », ce qu'elles font.
    return env

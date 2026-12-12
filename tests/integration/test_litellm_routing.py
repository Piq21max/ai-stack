# -*- coding: utf-8 -*-
"""
===============================================================================
 Tests d'intégration de la PASSERELLE (conf/litellm/config.yaml) contre la
 VERSION DE LiteLLM QUI SERA INSTALLÉE (celle de conf/python/litellm.lock.txt)
===============================================================================

 `doctor config` vérifie la cohérence des fichiers ENTRE EUX. Ces tests-ci
 vérifient leur cohérence avec la BIBLIOTHÈQUE : un réglage bien écrit mais
 que LiteLLM ne lit pas est exactement la panne « tous voyants au vert » que
 cette stack s'est donné pour règle de rendre impossible. La v1.8 en a trouvé
 trois d'un coup (retry_policy, disable_swagger_ui, salt_key) — d'où ces tests.

 Aucun appel réseau : les modèles répondent par `mock_response`, et OpenRouter
 est simulé par un petit serveur HTTP local.
===============================================================================
"""
from __future__ import annotations

import inspect
import json
import os
import pathlib
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest
import yaml

os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")   # aucune requête vers GitHub
import litellm  # noqa: E402
from litellm import Router  # noqa: E402


@pytest.fixture(scope="module")
def config(depot):
    return yaml.safe_load((depot / "conf/litellm/config.yaml").read_text(encoding="utf-8"))


@pytest.fixture(scope="module")
def source_proxy():
    """Source du proxy LiteLLM installé (hors interface web compilée)."""
    base = pathlib.Path(litellm.__file__).parent / "proxy"
    return "\n".join(p.read_text(errors="ignore") for p in base.rglob("*.py")
                     if "_experimental" not in p.parts)


@pytest.fixture
def routeur(config, env_exemple, monkeypatch):
    for k, v in env_exemple.items():
        monkeypatch.setenv(k, v)
    rs = config["router_settings"]
    return Router(model_list=config["model_list"], **rs)


# --- Chaque réglage est LU par la version installée ---------------------------

def test_reglages_du_routeur_sont_des_parametres_de_router(config):
    params = inspect.signature(Router.__init__).parameters
    inconnus = [k for k in config["router_settings"] if k not in params]
    assert not inconnus, f"router_settings que litellm.Router n'accepte pas : {inconnus}"


def test_reglages_generaux_lus_par_le_proxy(config, source_proxy):
    non_lus = []
    for cle in config["general_settings"]:
        motifs = (f'general_settings.get("{cle}"', f"general_settings.get('{cle}'",
                  f'"{cle}" in general_settings', f'general_settings["{cle}"]')
        if not any(m in source_proxy for m in motifs):
            non_lus.append(cle)
    assert not non_lus, f"general_settings qu'aucune ligne du proxy ne lit : {non_lus}"


def test_reglages_litellm_existent_dans_la_bibliotheque(config):
    # cache_params et callbacks sont traités à part par le proxy (initialisation
    # du cache, chargement des crochets) ; tout le reste devient litellm.<clé>.
    speciaux = {"cache_params", "callbacks"}
    inconnus = [k for k in config["litellm_settings"]
                if k not in speciaux and not hasattr(litellm, k)]
    assert not inconnus, f"litellm_settings sans attribut correspondant : {inconnus}"


# --- Le catalogue se charge, et les chaînes de repli sont saines ---------------

def test_catalogue_charge_par_le_vrai_routeur(routeur, config):
    attendus = {m["model_name"] for m in config["model_list"]}
    assert set(routeur.get_model_names()) >= attendus


def test_aucun_repli_ne_va_d_un_cloud_vers_un_cloud(config):
    """« La sortie de secours d'un modèle payant est toujours un modèle gratuit. »"""
    for bloc in ("fallbacks", "content_policy_fallbacks"):
        for regle in config["router_settings"][bloc]:
            ((source, cibles),) = regle.items()
            if source.startswith("cloud-"):
                assert all(not c.startswith("cloud-") for c in cibles), (bloc, source, cibles)


def test_toute_cible_de_repli_existe(config):
    alias = {m["model_name"] for m in config["model_list"]}
    for bloc in ("fallbacks", "context_window_fallbacks", "content_policy_fallbacks"):
        for regle in config["router_settings"][bloc]:
            ((source, cibles),) = regle.items()
            assert source in alias and set(cibles) <= alias, (bloc, source, cibles)


def test_appel_nominal_et_repli_de_panne(routeur):
    r = routeur.completion(model="local-chat", messages=[{"role": "user", "content": "x"}],
                           mock_response="bonjour")
    assert r.choices[0].message.content == "bonjour"
    # Panne simulée du modèle demandé : le routeur DOIT descendre la chaîne.
    r = routeur.completion(model="local-chat", messages=[{"role": "user", "content": "x"}],
                           mock_response="secours", mock_testing_fallbacks=True)
    assert r.choices[0].message.content == "secours"
    entetes = r._hidden_params.get("additional_headers") or {}
    # Premier palier de la chaîne : un autre modèle du MÊME Ollama (gratuit).
    assert entetes.get("x-litellm-model-group") == "local-moe", entetes
    assert entetes.get("x-litellm-attempted-fallbacks") == 1


def test_crochet_de_contexte_chargeable_par_le_proxy(depot):
    """Même chargeur que le proxy (get_instance_fn), même chemin relatif."""
    from litellm.proxy.types_utils.utils import get_instance_fn
    instance = get_instance_fn("hooks.context_guard.guard_instance",
                               config_file_path=str(depot / "conf/litellm/config.yaml"))
    assert hasattr(instance, "async_pre_call_hook")


# --- Coût OpenRouter : la doctrine de budget repose dessus ----------------------

class _FauxOpenRouter(BaseHTTPRequestHandler):
    COUT = 0.0123

    def log_message(self, *_):
        pass

    def do_POST(self):  # noqa: N802
        corps = json.loads(self.rfile.read(int(self.headers["content-length"])))
        usage = {"prompt_tokens": 100, "completion_tokens": 50, "total_tokens": 150, "cost": self.COUT}
        if corps.get("stream"):
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            base = {"id": "g", "object": "chat.completion.chunk", "created": 1, "model": corps["model"]}
            for morceau in ({"choices": [{"index": 0, "delta": {"role": "assistant", "content": "ok"},
                                          "finish_reason": "stop"}]},
                            {"choices": [], "usage": usage}):
                self.wfile.write(f"data: {json.dumps({**base, **morceau})}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        donnees = json.dumps({"id": "g", "object": "chat.completion", "created": 1, "model": corps["model"],
                              "choices": [{"index": 0, "finish_reason": "stop",
                                           "message": {"role": "assistant", "content": "ok"}}],
                              "usage": usage}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(donnees)))
        self.end_headers()
        self.wfile.write(donnees)


@pytest.fixture(scope="module")
def faux_openrouter():
    serveur = ThreadingHTTPServer(("127.0.0.1", 0), _FauxOpenRouter)
    threading.Thread(target=serveur.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{serveur.server_address[1]}/api/v1"
    serveur.shutdown()


@pytest.mark.parametrize("flux", [False, True], ids=["sans_streaming", "streaming"])
def test_cout_openrouter_compte_pour_les_modeles_de_la_stack(env_exemple, faux_openrouter, flux):
    """⚠ LE PRÉSUPPOSÉ DE TOUTE LA DOCTRINE DE COÛT.
    Les modèles OpenRouter de la stack ne figurent PAS dans la grille locale de
    LiteLLM. Si la dépense est comptée, c'est grâce au `usage.cost` renvoyé par
    OpenRouter. Une version de LiteLLM qui cesserait de le lire compterait 0 $ :
    enveloppes jamais épuisées, budget illimité, tableau de bord à 0,00 $."""
    for alias in ("SMART", "CHEAP", "LONGCTX", "VISION"):
        modele = env_exemple[f"LITELLM_TARGET_CLOUD_{alias}"]
        assert modele.startswith("openrouter/")
        args = dict(model=modele, api_base=faux_openrouter, api_key="x",
                    messages=[{"role": "user", "content": "x"}])
        if flux:
            morceaux = list(litellm.completion(stream=True, **args))
            reponse = litellm.stream_chunk_builder(morceaux)
        else:
            reponse = litellm.completion(**args)
        assert reponse._hidden_params.get("response_cost") == pytest.approx(_FauxOpenRouter.COUT), modele


def test_prix_declare_remplace_le_cout_reel(faux_openrouter):
    """Justifie la règle « pas de prix déclaré pour OpenRouter » : un prix écrit
    à la main REMPLACE le coût exact renvoyé par le fournisseur."""
    r = litellm.completion(model="openrouter/anthropic/claude-sonnet-5.5", api_base=faux_openrouter,
                           api_key="x", messages=[{"role": "user", "content": "x"}],
                           input_cost_per_token=1e-5, output_cost_per_token=5e-5)
    assert r._hidden_params["response_cost"] == pytest.approx(100 * 1e-5 + 50 * 5e-5)

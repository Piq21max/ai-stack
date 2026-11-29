#!/usr/bin/env python3
# =============================================================================
#  ai-stack — TESTS DE NON-RÉGRESSION DU GARDE-FOU DE CONTEXTE
#  Fichier : ~/ai-stack/scripts/test-context-guard.py
# =============================================================================
#
#  POURQUOI CE FICHIER EXISTE
#  --------------------------
#  `conf/litellm/hooks/context_guard.py` est le seul composant de la stack qui
#  RÉÉCRIT silencieusement les requêtes des utilisateurs. Cette position lui
#  donne un pouvoir de nuisance particulier : quand il se trompe, il ne lève
#  pas d'erreur — il livre une réponse plausible à une question amputée. Le
#  symptôme n'est pas une panne, c'est une baisse de qualité que personne
#  n'impute jamais au bon coupable.
#
#  Chacune des assertions ci-dessous correspond à un défaut RÉEL qui a été
#  livré dans une version antérieure de ce fichier. Aucune n'est décorative,
#  aucune n'est une hypothèse : ce sont des régressions constatées.
#
#      §1  Un message unique dépassant le plafond rendait `messages: []`.
#          Le fournisseur répondait 400. Cas NOMINAL du bus qui ingère un
#          document, ou d'une photo de 120 ko.
#
#      §2  La boucle de troncature SAUTAIT les messages trop gros et
#          continuait vers les plus anciens. La question de l'utilisateur
#          disparaissait au profit d'un historique périmé, et le modèle
#          répondait à la question précédente. Zéro erreur, zéro code HTTP
#          anormal.
#
#      §3  La coupe tombait entre un `assistant` porteur de `tool_calls` et
#          sa réponse `tool`. Toute API compatible OpenAI rejette : « messages
#          with role 'tool' must be a response to a preceding message with
#          'tool_calls' ». Les agents CrewAI échouaient en dur au bout d'une
#          dizaine d'appels d'outils — c'est-à-dire dès qu'ils travaillaient.
#
#      §4  La mesure était `len(str(m.get("content", "")))`, fausse dans les
#          DEUX sens : une image base64 de 30 ko comptait 40 000 caractères
#          (troncature d'une conversation de treize mots), un message de
#          60 ko de `tool_calls` comptait QUATRE caractères, car
#          `str(None) == "None"`.
#
#      §5  Le hook tronquait `cloud-longctx` — l'alias dont le contexte long
#          EST la raison d'être. On payait le tarif premium pour lire 500
#          pages, et le garde-fou en coupait les deux tiers avant l'envoi.
#
#      §6  `if len(messages) != before` ne détectait pas une troncature qui
#          n'avait porté que sur le CONTENU du dernier message.
#          `data["messages"]` n'était alors jamais réassigné : le travail
#          était calculé puis jeté, et le hook paraissait sain puisqu'il ne
#          journalisait rien.
#
#      §8  Le module appelait `json.dumps` sans `import json`. Le
#          `NameError` remontait jusqu'au `except Exception` du point
#          d'entrée, qui l'avalait. Résultat : garde-fou totalement inerte,
#          proxy en parfait état de marche, une ligne « ignoré (erreur ...) »
#          par requête dans un journal que personne ne lit. C'est le défaut
#          le plus grave de la série, et `python3 -m py_compile` ne le voit
#          PAS — d'où ce fichier.
#
#  UTILISATION
#  -----------
#      ai-manager.sh doctor guard          (chemin recommandé)
#      python3 scripts/test-context-guard.py
#
#  Le test s'exécute HORS LiteLLM : il fournit un `CustomLogger` factice, ce
#  qui lui permet de tourner sans proxy démarré, sans clé d'API et sans
#  dépendance réseau. C'est délibéré — un test qui exige que la stack tourne
#  n'est jamais lancé au moment où il servirait, c'est-à-dire avant de
#  démarrer.
#
#  Code de sortie : 0 si tout passe, 1 sinon (exploitable en CI ou en
#  pré-commit).
# =============================================================================

import asyncio
import contextlib
import importlib.util
import io
import os
import sys
import tempfile
import types

# -----------------------------------------------------------------------------
#  Localisation du hook — relative à CE fichier, jamais au répertoire courant.
# -----------------------------------------------------------------------------
#  On dérive le chemin de `__file__` plutôt que de lire AI_STACK_ROOT : le test
#  doit pouvoir tourner sur une copie du dépôt qui n'est pas encore installée
#  (revue de code, CI, clone jetable), donc avant qu'AI_STACK_ROOT n'existe.
_HERE = os.path.dirname(os.path.abspath(__file__))
_HOOK = os.path.join(_HERE, "..", "conf", "litellm", "hooks", "context_guard.py")
_HOOK = os.path.normpath(_HOOK)

if not os.path.isfile(_HOOK):
    print(f"[test-context-guard] introuvable : {_HOOK}", file=sys.stderr)
    sys.exit(2)


# -----------------------------------------------------------------------------
#  Faux `litellm.integrations.custom_logger` — injecté dans sys.modules
# -----------------------------------------------------------------------------
#  Le hook importe `CustomLogger` depuis litellm. Installer litellm juste pour
#  tester 200 lignes de manipulation de listes serait disproportionné, et
#  surtout rendrait le test dépendant d'une version amont qu'on ne contrôle
#  pas. On fournit donc la seule chose dont le hook a besoin : une classe de
#  base avec un `__init__` inoffensif.
#
#  ⚠ Si LiteLLM changeait la signature attendue d'un callback, CE TEST NE LE
#    VERRAIT PAS. Il vérifie la LOGIQUE du garde-fou, pas son contrat avec
#    l'amont — c'est `ai-manager.sh doctor config` (check n°9, préfixe
#    `hooks.`) et le démarrage réel du proxy qui couvrent ce risque-là.
def _install_litellm_stub() -> None:
    litellm = types.ModuleType("litellm")
    integrations = types.ModuleType("litellm.integrations")
    custom_logger = types.ModuleType("litellm.integrations.custom_logger")

    class CustomLogger:  # noqa: D401 — doublure minimale
        def __init__(self, *args, **kwargs) -> None:
            pass

    custom_logger.CustomLogger = CustomLogger
    integrations.custom_logger = custom_logger
    litellm.integrations = integrations
    sys.modules.setdefault("litellm", litellm)
    sys.modules.setdefault("litellm.integrations", integrations)
    sys.modules.setdefault("litellm.integrations.custom_logger", custom_logger)


def _load_guard():
    """
    Charge le hook comme un module isolé.

    ⚠ `importlib` EXÉCUTE le module, ce qui est exactement le point : c'est
      cette exécution qui aurait fait tomber le `import json` manquant si le
      défaut avait été à la portée du module. Il ne l'était pas — il était
      dans une méthode — d'où les tests de comportement de §8 en plus.
    """
    _install_litellm_stub()
    spec = importlib.util.spec_from_file_location("ais_context_guard", _HOOK)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# -----------------------------------------------------------------------------
#  Micro-harnais : pas de pytest, pas de dépendance.
# -----------------------------------------------------------------------------
#  La stack ne doit rien exiger de plus que le Python 3 du système pour se
#  vérifier elle-même. Ajouter pytest pour douze assertions ferait dépendre le
#  diagnostic d'un `pip install` — au pire moment, c'est-à-dire quand
#  l'environnement est déjà cassé.
class Harness:
    def __init__(self) -> None:
        self.ok = 0
        self.ko: list = []

    def section(self, title: str) -> None:
        print(f"\n\033[1m{title}\033[0m")

    def check(self, label: str, condition: bool, detail: object = "") -> None:
        if condition:
            self.ok += 1
            print(f"  \033[32m✓\033[0m {label}")
        else:
            self.ko.append(label)
            print(f"  \033[31m✗\033[0m {label}   \033[2m{detail}\033[0m")

    def crashed(self, exc: BaseException) -> None:
        """
        Une exception non rattrapée est un ÉCHEC, pas une fin de programme.

        ⚠ CE CHEMIN EST EXACTEMENT CELUI QU'A EMPRUNTÉ LE `import json`
          MANQUANT. Le défaut ne se manifestait qu'à l'exécution, dans une
          méthode ; le test mourait alors sur un `NameError` brut, sans
          rapport, sans compte des sections déjà passées — et, si la sortie
          était redirigée dans un tube (`| tail`, `| tee` en CI), le code de
          retour observé devenait celui du DERNIER maillon du tube, donc 0.
          Un test qui plante peut ainsi passer pour un test qui réussit.

          On rattrape donc, on explique ce que le plantage signifie EN
          PRODUCTION — le hook, lui, avale l'exception et laisse passer la
          requête, ce qui rend le garde-fou inerte sans aucun symptôme — et on
          conserve la trace pour le diagnostic.
        """
        import traceback
        self.ko.append("exception non rattrapée : %s" % type(exc).__name__)
        print(f"\n  \033[31m✗ EXCEPTION\033[0m {type(exc).__name__}: {exc}")
        print("\n\033[2m" + "".join(
            traceback.format_exception(type(exc), exc, exc.__traceback__)
        ).rstrip() + "\033[0m")
        print(
            "\n  \033[1mCe que cela signifie en production :\033[0m\n"
            "    Le point d'entrée du hook enveloppe tout dans `except\n"
            "    Exception`. La MÊME erreur n'y provoquerait donc aucune panne\n"
            "    visible : elle serait avalée, la requête partirait INCHANGÉE,\n"
            "    et le garde-fou serait inerte pour tous les appels — proxy en\n"
            "    parfait état, une ligne « ignoré (erreur ...) » par requête\n"
            "    dans un journal que personne ne lit, et la facture cloud pour\n"
            "    seul indicateur."
        )

    def report(self) -> int:
        total = self.ok + len(self.ko)
        if self.ko:
            print(f"\n\033[31m✗ {len(self.ko)}/{total} test(s) en échec :\033[0m")
            for label in self.ko:
                print(f"    · {label}")
            print(
                "\n  Le garde-fou est le seul composant qui réécrit les requêtes.\n"
                "  Un échec ici signifie que des réponses sont dégradées SANS\n"
                "  qu'aucune erreur ne soit levée nulle part. Ne pas déployer."
            )
            return 1
        print(f"\n\033[32m✓ {self.ok}/{total} tests passent.\033[0m")
        return 0


def main() -> int:
    t_outer = Harness()
    try:
        guard_module = _load_guard()
    except Exception as exc:               # noqa: BLE001 — diagnostic volontaire
        print("\033[1mai-stack — non-régression du garde-fou de contexte\033[0m")
        t_outer.crashed(exc)
        return t_outer.report()
    try:
        return _run(guard_module)
    except Exception as exc:               # noqa: BLE001 — diagnostic volontaire
        _HARNESS.crashed(exc)
        return _HARNESS.report()


#  Le harnais est un singleton de module : `_run` le remplit au fil des
#  sections, et `main` doit pouvoir en tirer un rapport PARTIEL si une
#  exception interrompt la série. Le remettre à zéro ici ferait perdre
#  précisément l'information utile — « les huit premières sections passaient ».
_HARNESS = Harness()


def _run(guard_module) -> int:
    guard = guard_module.guard_instance
    max_chars = guard_module.MAX_CONTEXT_CHARS
    t = _HARNESS

    print("\033[1mai-stack — non-régression du garde-fou de contexte\033[0m")
    print(f"  hook              {_HOOK}")
    print(f"  MAX_CONTEXT_CHARS {max_chars}")
    print(f"  MAX_HISTORY_MSG   {guard_module.MAX_HISTORY_MESSAGES}")
    print(f"  alias exemptés    {', '.join(guard_module.EXEMPT_MODELS) or '(aucun)'}")

    async def call(model: str, messages: list, call_type: str = "completion"):
        """Invoque le hook comme LiteLLM le ferait, et rend (data, retour)."""
        data = {"model": model, "messages": messages}
        result = await guard.async_pre_call_hook(None, None, data, call_type)
        return data, result

    # -------------------------------------------------------------------------
    t.section("§1  Un message unique surdimensionné ne doit JAMAIS vider la liste")
    # -------------------------------------------------------------------------
    #  Régression : le fournisseur recevait `"messages": []` → 400.
    #  On borne le message par des sentinelles pour vérifier que la troncature
    #  coupe bien par le MILIEU : l'en-tête d'un document porte le contexte,
    #  sa fin porte souvent la consigne (« ... résume l'article 12 »).
    messages = [
        {"role": "system", "content": "tu es un assistant utile"},
        {"role": "user", "content": "DEBUT" + ("A" * 300_000) + "FIN"},
    ]
    out = guard._trim_by_chars(messages)
    t.check("la liste n'est pas vide", len(out) >= 2, out)
    t.check("le message système survit", out[0].get("role") == "system")
    t.check("le dernier message reste celui de l'utilisateur",
            out[-1].get("role") == "user")
    content = out[-1].get("content", "")
    t.check("le DÉBUT du document est conservé", content.startswith("DEBUT"))
    t.check("la FIN du document est conservée", content.endswith("FIN"))
    t.check("le marqueur de troncature est visible pour le modèle",
            "contexte tronqué" in content)
    measured = sum(guard._size(m) for m in out)
    t.check("le total repasse sous le plafond", measured <= max_chars, measured)

    # -------------------------------------------------------------------------
    t.section("§2  La question posée survit à un historique volumineux")
    # -------------------------------------------------------------------------
    #  Régression : c'est la QUESTION qui disparaissait, et l'historique
    #  périmé qui était conservé. Le modèle répondait au tour précédent.
    messages = [
        {"role": "user", "content": "B" * 90_000},
        {"role": "assistant", "content": "C" * 90_000},
        {"role": "user", "content": "et pourquoi ?"},
    ]
    out = guard._trim_by_chars(messages)
    t.check("la dernière question est intacte",
            out[-1].get("content") == "et pourquoi ?",
            repr(out[-1].get("content"))[:60])

    # -------------------------------------------------------------------------
    t.section("§3  L'appariement tool_calls ↔ tool n'est jamais rompu")
    # -------------------------------------------------------------------------
    #  Régression : `rest[-keep:]` coupait à l'aveugle. Une conversation
    #  agentique alterne assistant(tool_calls) / tool, donc une coupe sur deux
    #  tombait au mauvais endroit.
    messages = [{"role": "system", "content": "s"}]
    for i in range(15):
        messages.append({
            "role": "assistant",
            "content": None,
            "tool_calls": [{
                "id": f"call_{i}",
                "type": "function",
                "function": {"name": "recherche", "arguments": "{}"},
            }],
        })
        messages.append({
            "role": "tool", "tool_call_id": f"call_{i}", "content": "résultat",
        })
    out = guard._trim_by_count(messages)
    non_system = [m for m in out if m.get("role") != "system"]
    t.check("l'historique ne commence pas par une réponse d'outil orpheline",
            bool(non_system) and non_system[0].get("role") != "tool",
            non_system[0].get("role") if non_system else "vide")
    declared = {
        tc.get("id")
        for m in out
        for tc in (m.get("tool_calls") or [])
    }
    orphans = [
        m for m in out
        if m.get("role") == "tool" and m.get("tool_call_id") not in declared
    ]
    t.check("aucune réponse d'outil sans son appel", not orphans,
            [m.get("tool_call_id") for m in orphans])

    # -------------------------------------------------------------------------
    t.section("§4  La mesure porte sur le message entier, pas sur son seul content")
    # -------------------------------------------------------------------------
    #  Régression double : `str()` d'une liste multimodale gonflait la mesure,
    #  `str(None)` d'un message à tool_calls l'effondrait.
    image = {
        "role": "user",
        "content": [{
            "type": "image_url",
            "image_url": {"url": "data:image/png;base64," + "Z" * 30_000},
        }],
    }
    tool_call = {
        "role": "assistant",
        "content": None,
        "tool_calls": [{
            "id": "x", "type": "function",
            "function": {"name": "f", "arguments": "Y" * 60_000},
        }],
    }
    size_image = guard._size(image)
    size_tool = guard._size(tool_call)
    t.check("une image de 30 ko est mesurée ~30 ko (et non ~40 000 car.)",
            30_000 <= size_image <= 31_500, size_image)
    t.check("60 ko de tool_calls sont mesurés ~60 ko (et non 4 car.)",
            size_tool >= 60_000, size_tool)

    # -------------------------------------------------------------------------
    t.section("§5  Les alias à contexte long sont exemptés du garde-fou")
    # -------------------------------------------------------------------------
    #  Régression : on payait le tarif premium d'un modèle 200k pour lui
    #  envoyer un document tronqué à 104 857 caractères.
    for alias in guard_module.EXEMPT_MODELS:
        payload = [{"role": "user", "content": "A" * 400_000}]
        data, result = asyncio.run(call(alias, payload))
        t.check(f"« {alias} » traverse le hook sans être touché",
                len(data["messages"][0]["content"]) == 400_000 and result is None,
                len(data["messages"][0]["content"]))

    # -------------------------------------------------------------------------
    t.section("§6  data['messages'] est réassigné même sans changement de compte")
    # -------------------------------------------------------------------------
    #  Régression : troncature calculée puis jetée, car le test de changement
    #  portait sur la LONGUEUR de la liste.
    data, result = asyncio.run(
        call("local-chat", [{"role": "user", "content": "A" * 400_000}])
    )
    t.check("le nombre de messages est bien resté à 1", len(data["messages"]) == 1)
    t.check("le contenu a bien été raccourci DANS data",
            len(data["messages"][0]["content"]) < 400_000,
            len(data["messages"][0]["content"]))
    t.check("le hook renvoie bien l'objet data modifié", result is data)

    # -------------------------------------------------------------------------
    t.section("§7  Le cas nominal ne modifie rien")
    # -------------------------------------------------------------------------
    #  Un garde-fou qui « corrige » une conversation saine est pire qu'absent.
    data, _ = asyncio.run(
        call("local-chat", [{"role": "user", "content": "bonjour"}])
    )
    t.check("une conversation courte traverse inchangée",
            data["messages"][0]["content"] == "bonjour")

    #  Les appels sans historique (embeddings, transcription) sont hors sujet.
    data, result = asyncio.run(
        call("local-embed", [{"role": "user", "content": "A" * 400_000}], "embedding")
    )
    t.check("un appel `embedding` n'est pas touché",
            result is None and len(data["messages"][0]["content"]) == 400_000)

    # -------------------------------------------------------------------------
    t.section("§8  Aucune exception n'est avalée en silence")
    # -------------------------------------------------------------------------
    #  LE TEST LE PLUS IMPORTANT DU FICHIER.
    #
    #  Le point d'entrée enveloppe tout dans `except Exception` — à raison :
    #  une exception dans le hook casserait les CINQ clients d'un coup. Mais
    #  ce filet transforme n'importe quelle faute de frappe en panne
    #  silencieuse : le proxy fonctionne, le garde-fou n'existe plus, et la
    #  seule trace est une ligne de journal.
    #
    #  C'est précisément ce qui s'est produit avec le `import json` manquant.
    #  `python3 -m py_compile` passait au vert.
    #
    #  On capture donc stdout et on refuse toute mention d'erreur.
    buffer = io.StringIO()
    with contextlib.redirect_stdout(buffer):
        asyncio.run(call("local-chat", [{"role": "user", "content": "A" * 300_000}]))
        asyncio.run(call("local-chat", [
            {"role": "system", "content": "s" * 5_000},
            {"role": "user", "content": "x"},
        ]))
        # Charge utile hostile : contenus non sérialisables, rôles inconnus,
        # champs manquants. Le hook doit s'en sortir sans lever.
        asyncio.run(call("local-chat", [
            {"role": "user"},
            {"content": "sans rôle"},
            {"role": "user", "content": {"objet": "inattendu"}},
            {"role": "user", "content": "fin"},
        ]))
    output = buffer.getvalue()
    t.check("aucune erreur rattrapée pendant les appels normaux",
            "ignoré (erreur" not in output,
            output.strip().splitlines()[:2])
    t.check("les troncatures réelles sont bien journalisées",
            "[context-guard]" in output,
            "aucune ligne [context-guard] émise")

    # -------------------------------------------------------------------------
    t.section("§9  Cohérence du seuil avec la fenêtre locale")
    # -------------------------------------------------------------------------
    #  Le garde-fou doit couper AVANT la fenêtre, sinon il ne freine rien : le
    #  dépassement part sur `cloud-longctx`, qui est payant. Coefficient 3,2
    #  caractères/jeton — le même que `ai-manager.sh context`, et c'est
    #  justement ce qu'on vérifie ici.
    window = int(os.environ.get("OLLAMA_CONTEXT_LENGTH", "32768"))
    guard_tokens = max_chars * 10 // 32
    t.check(f"le garde-fou (~{guard_tokens} jetons) coupe sous la fenêtre "
            f"({window} jetons)",
            guard_tokens < window,
            "→ ai-manager.sh context set %sk" % (window // 1024))

    return t.report()


if __name__ == "__main__":
    sys.exit(main())

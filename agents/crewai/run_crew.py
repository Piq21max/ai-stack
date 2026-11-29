#!/usr/bin/env python3
"""
===============================================================================
 ai-stack — EXÉCUTEUR D'AGENT CREWAI (modèle « serverless local »)
 Fichier : ~/ai-stack/agents/crewai/run_crew.py
 Appelé par : scripts/run-agent.sh, déclenché par WatchPaths (launchd)
===============================================================================

 PRINCIPE
 --------
 Ce script est lancé, fait son travail, puis SE TERMINE. Il ne tourne jamais en
 permanence. C'est le troisième orchestrateur de la stack, celui qui préserve
 le mieux la mémoire unifiée :

     dépôt d'un .json dans agents/inbox/  →  FSEvents  →  launchd
       →  run-agent.sh  →  CE SCRIPT  →  résultat dans agents/outbox/
       →  extinction, mémoire intégralement rendue

 Un démon Python équivalent immobiliserait 150 à 400 Mo en permanence rien que
 pour ses imports. Ici, l'empreinte au repos est nulle.

 FORMAT D'UNE TÂCHE
 ------------------
 Un fichier JSON déposé dans agents/inbox/ :

     {
       "name": "veille-concurrence",
       "goal": "Résumer les trois derniers billets du blog X",
       "backstory": "Analyste de veille, style factuel et concis",
       "task": "Produire un résumé de 200 mots, en français",
       "expected_output": "Un texte de 200 mots maximum",
       "model": "local-chat",
       "max_iterations": 5,
       "inputs": {"url": "https://exemple.fr/blog"}
     }

 Seuls `goal` et `task` sont obligatoires. Les autres champs ont des valeurs
 par défaut sûres.

 GARDE-FOUS APPLIQUÉS
 --------------------
 · Le modèle passe TOUJOURS par LiteLLM (jamais Ollama en direct) : c'est ce
   qui applique le plafond budgétaire du profil « agent » et la restriction
   aux modèles locaux.
 · `max_iterations` est plafonné : un agent autonome qui boucle est le risque
   principal de ce modèle d'exécution.
 · Les écritures sont confinées au bac à sable (voir SANDBOX ci-dessous).
===============================================================================
"""

import argparse
import base64
import json
import os
import sys
import time
import traceback
from datetime import datetime
from pathlib import Path

# -----------------------------------------------------------------------------
#  CONFIGURATION DEPUIS L'ENVIRONNEMENT
# -----------------------------------------------------------------------------
#  run-agent.sh a chargé .env et exporté toutes les variables : on les lit ici
#  plutôt que de coder quoi que ce soit en dur.
AI_STACK_ROOT = Path(os.environ.get("AI_STACK_ROOT", Path.home() / "ai-stack"))
LITELLM_BASE = os.environ.get("AGENTS_OPENAI_API_BASE", "http://127.0.0.1:4000/v1")
LITELLM_KEY = os.environ.get("LITELLM_KEY_AGENT", "")
SANDBOX = Path(os.environ.get("AGENTS_SANDBOX_ROOT", AI_STACK_ROOT / "sandbox"))

# Bus de capacités : la seule ouverture de l'agent sur le reste de la stack.
# Il n'a d'accès direct ni à Qdrant, ni à ComfyUI, ni au système de fichiers.
AIBUS_URL = os.environ.get("AIBUS_URL_FROM_HOST", "http://127.0.0.1:9100")
os.environ.setdefault("AIBUS_URL", AIBUS_URL)

# Plafond ABSOLU d'itérations, quelle que soit la valeur demandée dans le JSON.
# Un fichier de tâche est une entrée non fiable : il ne doit pas pouvoir
# desserrer une limite de sécurité.
MAX_ITERATIONS_HARD_LIMIT = 15

# -----------------------------------------------------------------------------
#  CONFIGURATION DU CLIENT LLM
# -----------------------------------------------------------------------------
#  CrewAI et LangChain lisent les variables standard OpenAI. En les pointant
#  vers LiteLLM, TOUT le trafic de l'agent passe par la passerelle : compté,
#  plafonné, journalisé, et restreint aux modèles autorisés pour ce profil.
os.environ["OPENAI_API_BASE"] = LITELLM_BASE
os.environ["OPENAI_BASE_URL"] = LITELLM_BASE
os.environ["OPENAI_API_KEY"] = LITELLM_KEY
# Empêche toute télémétrie sortante de CrewAI.
os.environ["CREWAI_TELEMETRY_OPT_OUT"] = "true"
os.environ["OTEL_SDK_DISABLED"] = "true"


def log(message: str) -> None:
    """Trace horodatée sur stdout — redirigé vers logs/agents/ par le wrapper."""
    print(f"[{datetime.now().isoformat(timespec='seconds')}] {message}", flush=True)


def load_task(path: Path) -> dict:
    """Charge et valide un fichier de tâche."""
    with open(path, encoding="utf-8") as handle:
        task = json.load(handle)

    # Validation explicite plutôt qu'un KeyError à mi-parcours : on veut
    # échouer AVANT d'avoir consommé du budget.
    for required in ("goal", "task"):
        if required not in task:
            raise ValueError(f"Champ obligatoire absent : « {required} »")

    return task


def build_tools(enabled: list[str]) -> list:
    """
    Câble les capacités du bus comme outils de l'agent.

    ⭐ C'EST CE QUI REND L'AGENT TRANSVERSE. Sans outils, un agent ne sait que
    produire du texte à partir de son prompt : il ne peut ni consulter le
    corpus documentaire, ni écouter un enregistrement, ni illustrer sa
    synthèse. Avec eux, « cherche dans mes contrats ce qui concerne
    l'arbitrage, puis résume-le » devient exécutable.

    Chaque outil est un appel HTTP au bus, donc :
      · la recherche passe par le MÊME pipeline vectoriel + reranking que
        l'interface documentaire — pas une réimplémentation approximative ;
      · tout ce que l'agent consomme est compté sur la clé du bus, avec son
        propre plafond ;
      · l'agent n'a AUCUN accès direct à Qdrant, à ComfyUI ni au système de
        fichiers : le bus est sa seule ouverture sur le reste de la stack.
    """
    from crewai.tools import tool

    bus = os.environ.get("AIBUS_URL", "http://127.0.0.1:9100")
    key = os.environ.get("AIBUS_API_KEY", "")
    headers = {"Authorization": f"Bearer {key}"}

    import httpx

    @tool("recherche_documentaire")
    def rag_search(question: str) -> str:
        """Cherche dans le corpus documentaire local et rend les passages les
        plus pertinents, déjà réordonnés par un cross-encodeur. À utiliser dès
        qu'une réponse dépend de documents personnels plutôt que de
        connaissances générales."""
        r = httpx.post(f"{bus}/rag/search", headers=headers, timeout=120,
                       json={"query": question})
        r.raise_for_status()
        passages = r.json()
        if not passages:
            return "Aucun passage pertinent trouvé dans le corpus."
        return "\n\n".join(
            f"[{i + 1}] (source : {p.get('source') or 'inconnue'}, "
            f"score {p.get('score', 0):.3f})\n{p['text']}"
            for i, p in enumerate(passages)
        )

    @tool("transcrire_audio")
    def transcribe(chemin: str) -> str:
        """Transcrit un fichier audio du bac à sable (réunion, note vocale,
        entretien) et rend le texte. Le chemin est relatif au bac à sable."""
        path = SANDBOX / chemin
        if not path.resolve().is_relative_to(SANDBOX.resolve()):
            return "Chemin hors du bac à sable : refusé."
        if not path.is_file():
            return f"Fichier introuvable : {chemin}"
        with open(path, "rb") as fh:
            r = httpx.post(f"{bus}/audio/transcribe", headers=headers, timeout=900,
                           files={"file": (path.name, fh)})
        r.raise_for_status()
        return r.json().get("text", "")

    @tool("generer_image")
    def generate_image(description: str) -> str:
        """Génère une image à partir d'une description et l'enregistre dans le
        bac à sable. Rend le chemin du fichier produit."""
        r = httpx.post(f"{bus}/image/generate", headers=headers, timeout=900,
                       json={"prompt": description})
        r.raise_for_status()
        payload = r.json()

        #  ⚠ LE NOM DE FICHIER VIENT DE COMFYUI, DONC D'AILLEURS.
        #    `SANDBOX / "out" / payload["filename"]` construisait un chemin à
        #    partir d'une valeur que cet agent n'a pas produite : elle traverse
        #    le bus, mais elle est fabriquée par ComfyUI, lui-même piloté par un
        #    workflow modifiable. Un nom contenant « ../../ » — ou un chemin
        #    absolu, que l'opérateur `/` de pathlib fait GAGNER sur toute la
        #    partie gauche — écrivait hors du bac à sable.
        #
        #    Le profil Seatbelt l'aurait refusé au niveau du noyau : c'est bien
        #    la barrière réelle, et elle tient. Mais elle ne tient QUE tant que
        #    l'agent tourne sous sandbox-exec. Un appel direct à ce script pour
        #    déboguer — le geste le plus naturel du monde — s'en passe. Et même
        #    sous confinement, l'échec se présente comme un refus de permission
        #    sans rapport apparent avec un nom de fichier.
        #
        #    `Path(...).name` supprime toute composante de répertoire et rend
        #    le nom seul. C'est gratuit, et cela transforme une évasion possible
        #    en un fichier au nom bizarre.
        brut = payload.get("filename") or ""
        safe = Path(str(brut)).name
        if safe in ("", ".", ".."):
            safe = f"image-{int(time.time())}.png"
        if safe != brut:
            log(f"Nom d'image assaini : {brut!r} → {safe!r}")

        donnees = payload.get("image_base64")
        if not donnees:
            return "Génération échouée : le bus n'a rendu aucune image."

        out = SANDBOX / "out" / safe
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(base64.b64decode(donnees))
        return f"Image enregistrée : {out.relative_to(SANDBOX)}"

    @tool("lire_fichier")
    def read_file(chemin: str) -> str:
        """Lit un fichier texte du bac à sable et rend son contenu."""
        r = httpx.get(f"{bus}/files/read", headers=headers, timeout=60,
                      params={"path": chemin})
        if r.status_code != 200:
            return f"Lecture impossible : {r.text[:200]}"
        return r.json().get("content", "")

    @tool("recherche_web")
    def web_search(requete: str) -> str:
        """Cherche sur le web via l'instance de métamoteur locale. À n'utiliser
        que si le corpus documentaire ne suffit pas."""
        r = httpx.get(f"{bus}/web/search", headers=headers, timeout=60,
                      params={"q": requete})
        if r.status_code != 200:
            return f"Recherche indisponible : {r.text[:200]}"
        return "\n".join(
            f"- {x['title']} — {x['url']}\n  {x.get('content', '')}"
            for x in r.json()
        )

    catalogue = {
        "rag": rag_search,
        "audio": transcribe,
        "image": generate_image,
        "fichiers": read_file,
        "web": web_search,
    }

    # La tâche déclare les capacités dont elle a besoin. Le principe du moindre
    # privilège s'applique aussi aux agents : un agent de synthèse documentaire
    # n'a aucune raison de pouvoir générer des images ni de sortir sur le web.
    #
    #  ⚠ UNE CAPACITÉ MAL ORTHOGRAPHIÉE ÉTAIT SIMPLEMENT IGNORÉE.
    #    `"capabilities": ["rag", "imag"]` produisait une ligne de journal et
    #    un agent privé de son outil d'image. L'agent ne signale pas qu'il lui
    #    manque un outil : il fait de son mieux sans, et rend un résultat
    #    plausible mais amputé. La tâche a consommé son budget, l'exécution est
    #    marquée « réussie », et le manque ne se voit qu'en relisant le
    #    résultat en détail.
    #
    #    Pire, et plus fréquent : `"capabilities": "rag"` — une chaîne au lieu
    #    d'une liste, l'erreur JSON la plus banale qui soit. `for name in "rag"`
    #    itère sur les CARACTÈRES : aucun outil n'est retenu, et le journal se
    #    remplit de « capacités inconnues : r, a, g ». L'agent tourne alors
    #    entièrement à l'aveugle, sans accès au corpus.
    #
    #    On refuse donc les deux cas. Échouer avant de consommer du budget est
    #    tout l'objet de la validation faite dans load_task ; ce contrôle-ci en
    #    est le prolongement naturel.
    if isinstance(enabled, str):
        raise ValueError(
            f"« capabilities » doit être une LISTE, pas une chaîne : reçu "
            f"{enabled!r}. Écrivez [\"{enabled}\"] et non \"{enabled}\" — sans "
            f"quoi la chaîne est parcourue caractère par caractère et l'agent "
            f"se retrouve sans aucun outil."
        )
    if not isinstance(enabled, list):
        raise ValueError(
            f"« capabilities » doit être une liste de chaînes, reçu "
            f"{type(enabled).__name__}."
        )

    unknown = [name for name in enabled if name not in catalogue]
    if unknown:
        raise ValueError(
            f"Capacité(s) inconnue(s) : {', '.join(map(str, unknown))}. "
            f"Valeurs acceptées : {', '.join(sorted(catalogue))}. "
            f"La tâche est refusée AVANT exécution : un agent privé d'un outil "
            f"qu'il croyait avoir rend un résultat plausible mais incomplet, "
            f"après avoir consommé son budget."
        )
    return [catalogue[name] for name in enabled]


def build_crew(task: dict):
    """
    Construit l'équipage CrewAI.

    L'import est fait ICI, et non en tête de fichier, volontairement :
    importer crewai coûte plusieurs centaines de mégaoctets et plusieurs
    secondes. Si la tâche est invalide, on aura échoué avant de les payer.
    """
    from crewai import Agent, Crew, Process, Task

    model_alias = task.get("model", "local-chat")

    # Plafond d'itérations : min() entre ce que demande la tâche et la limite
    # dure. Le fichier ne peut donc que RESTREINDRE, jamais élargir.
    max_iter = min(
        int(task.get("max_iterations", 5)),
        MAX_ITERATIONS_HARD_LIMIT,
    )

    log(f"Modèle : {model_alias} (via LiteLLM) — itérations max : {max_iter}")

    # Capacités demandées par la tâche. Par défaut : la recherche documentaire
    # seule — c'est le croisement le plus utile et le moins risqué.
    tools = build_tools(task.get("capabilities", ["rag"]))
    if tools:
        log(f"Capacités câblées : {', '.join(t.name for t in tools)}")

    agent = Agent(
        role=task.get("name", "agent-aistack"),
        goal=task["goal"],
        backstory=task.get(
            "backstory",
            "Assistant méthodique et factuel, qui répond en français.",
        ),
        # Le préfixe « openai/ » indique à LiteLLM (utilisé en interne par
        # CrewAI) de parler le protocole OpenAI vers notre passerelle.
        llm=f"openai/{model_alias}",
        # ⭐ Les outils du bus : c'est ce qui fait la différence entre un agent
        # qui rédige et un agent qui TRAVAILLE sur vos données.
        tools=tools,
        max_iter=max_iter,
        # `verbose` alimente le journal : indispensable pour comprendre a
        # posteriori ce qu'a fait un agent autonome.
        verbose=True,
        # Pas de délégation : un seul agent, pas de sous-agents qui
        # multiplieraient les appels de façon imprévisible.
        allow_delegation=False,
    )

    crew_task = Task(
        description=task["task"],
        expected_output=task.get(
            "expected_output", "Une réponse claire et directement exploitable."
        ),
        agent=agent,
    )

    return Crew(
        agents=[agent],
        tasks=[crew_task],
        process=Process.sequential,
        verbose=True,
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Exécute une tâche d'agent CrewAI définie en JSON."
    )
    parser.add_argument("--task", required=True, help="Fichier JSON de la tâche")
    parser.add_argument("--output", required=True, help="Répertoire de sortie")
    args = parser.parse_args()

    task_path = Path(args.task)
    output_dir = Path(args.output)
    output_dir.mkdir(parents=True, exist_ok=True)

    log(f"Tâche : {task_path.name}")

    # --- Vérification du bac à sable ----------------------------------------
    # Le confinement réel est assuré par sandbox-exec (profil Seatbelt) au
    # niveau du noyau. Ce contrôle-ci est une seconde barrière applicative :
    # il détecte une configuration incohérente avant l'exécution.
    if not SANDBOX.exists():
        SANDBOX.mkdir(parents=True, exist_ok=True)
    os.chdir(SANDBOX / "work" if (SANDBOX / "work").exists() else SANDBOX)
    log(f"Répertoire de travail confiné : {os.getcwd()}")

    if not LITELLM_KEY:
        log("ERREUR : LITELLM_KEY_AGENT non défini — impossible d'appeler la passerelle")
        return 78

    try:
        task = load_task(task_path)
    except (json.JSONDecodeError, ValueError) as error:
        log(f"ERREUR : tâche invalide — {error}")
        return 65

    started = datetime.now()
    try:
        crew = build_crew(task)
        log("Démarrage de l'exécution…")
        result = crew.kickoff(inputs=task.get("inputs", {}))
        status = "success"
        payload = str(result)
    except Exception as error:  # noqa: BLE001 — on veut TOUT capturer ici
        # Un agent qui plante ne doit jamais laisser le système sans trace :
        # on écrit un rapport d'échec exploitable plutôt que de mourir en
        # silence avec une pile d'appels dans un journal.
        status = "error"
        payload = f"{type(error).__name__}: {error}\n\n{traceback.format_exc()}"
        log(f"ERREUR d'exécution : {error}")

    duration = (datetime.now() - started).total_seconds()

    # --- Écriture du résultat ------------------------------------------------
    stamp = started.strftime("%Y%m%d-%H%M%S")
    base = task_path.stem
    report = {
        "task": base,
        "status": status,
        "model": task.get("model", "local-chat"),
        "started_at": started.isoformat(timespec="seconds"),
        "duration_seconds": round(duration, 1),
        "result": payload,
    }

    json_path = output_dir / f"{base}-{stamp}.json"
    with open(json_path, "w", encoding="utf-8") as handle:
        json.dump(report, handle, ensure_ascii=False, indent=2)

    # Version texte, plus commode à lire dans le Finder ou un éditeur.
    txt_path = output_dir / f"{base}-{stamp}.md"
    with open(txt_path, "w", encoding="utf-8") as handle:
        handle.write(f"# {base}\n\n")
        handle.write(f"- statut : {status}\n")
        handle.write(f"- modèle : {report['model']}\n")
        handle.write(f"- durée  : {report['duration_seconds']} s\n\n---\n\n")
        handle.write(payload)

    log(f"Résultat écrit : {json_path.name} et {txt_path.name}  ({duration:.1f} s)")
    return 0 if status == "success" else 1


if __name__ == "__main__":
    sys.exit(main())

# =============================================================================
#  ai-stack — GARDE-FOU DE CONTEXTE  (hook LiteLLM, exécuté avant chaque appel)
#  Fichier : ~/ai-stack/conf/litellm/hooks/context_guard.py
# =============================================================================
#
#  POURQUOI CE FICHIER EXISTE
#  --------------------------
#  Il remplace `pipelines/budget_guard_filter.py`, supprimé avec le conteneur
#  Open WebUI Pipelines (déprécié en amont — voir ADR-001).
#
#  Mais ce n'est PAS un simple portage. L'ancien filtre ne protégeait qu'un
#  seul client : Open WebUI. Or les clients qui accumulent du contexte sans
#  qu'un humain regarde sont précisément les autres — un agent CrewAI qui
#  boucle, un workflow n8n qui empile des documents, le bus qui ingère 500
#  pages. Le garde-fou était posé au seul endroit où quelqu'un pouvait fermer
#  l'onglet.
#
#  Ici, il s'applique aux CINQ clients à la fois, parce qu'il vit dans la
#  passerelle par laquelle tout le monde passe (principe n°2).
#
#  CE QU'IL EMPÊCHE, CONCRÈTEMENT
#  ------------------------------
#  La configuration déclare :
#
#      context_window_fallbacks:
#        - local-chat:  ["cloud-longctx"]      ← PAYANT
#
#  et les cinq modèles locaux partagent la MÊME fenêtre (32k par défaut).
#  Conséquence : tout dépassement de contexte part au cloud, sans exception et
#  sans repli local intermédiaire possible. Ce hook est le frein sur cet
#  escalier. Sans lui, une conversation qui s'allonge finit par se facturer.
#
#  CE QU'IL NE FAIT PAS, ET POURQUOI
#  ---------------------------------
#  L'ancien filtre rétrogradait les requêtes courtes vers un modèle rapide.
#  Cette fonction n'est PAS reprise : elle ne jugeait que la longueur du
#  DERNIER message. Dans une conversation, « et pourquoi ? » fait quinze
#  caractères et appelle le modèle le plus capable, pas le plus rapide. Elle
#  rétrogradait exactement sur les questions de relance — celles qui dépendent
#  le plus du contexte accumulé. Une heuristique qui se trompe précisément dans
#  le cas qui compte vaut mieux absente.
#
#  ⚠ RAYON D'ACTION = RAYON DE PANNE
#  ---------------------------------
#  Ce hook s'exécute sur CHAQUE appel de CHAQUE client. Une exception non
#  rattrapée ici casse toute la stack d'un coup, là où un filtre Open WebUI
#  défaillant n'en cassait qu'un client.
#  → D'où la règle absolue appliquée ci-dessous : TOUTE erreur est avalée et
#    journalisée, et la requête passe INCHANGÉE. Un garde-fou ne doit jamais
#    être une cause de panne. Mieux vaut un contexte trop long qu'un service
#    à l'arrêt.
#
#  ACTIVATION (déjà faite dans conf/litellm/config.yaml)
#  ----------------------------------------------------
#      litellm_settings:
#        callbacks: hooks.context_guard.guard_instance
#                   ^^^^^^
#  ⚠ LE PRÉFIXE `hooks.` N'EST PAS DÉCORATIF.
#    LiteLLM résout un callback personnalisé RELATIVEMENT AU RÉPERTOIRE DU
#    config.yaml — pas via le PYTHONPATH du processus, contrairement à ce que
#    la documentation amont laisse croire. Le fichier vivant dans
#    `conf/litellm/hooks/`, `callbacks: context_guard.guard_instance` lève un
#    ModuleNotFoundError au démarrage.
#
#    Et c'est un échec SILENCIEUX : LiteLLM journalise l'erreur d'import puis
#    démarre quand même, sans callback. Le proxy répond, les modèles marchent,
#    les tests passent — et le garde-fou n'existe pas. La facture cloud est le
#    seul indicateur. C'est pourquoi `ai-manager.sh doctor config` vérifie
#    désormais ce préfixe mécaniquement (check n°9).
# =============================================================================

import json
import os
from typing import Any, Dict, List, Optional

from litellm.integrations.custom_logger import CustomLogger


# -----------------------------------------------------------------------------
#  RÉGLAGES — lus dans l'environnement, donc dans .env (principe n°5)
# -----------------------------------------------------------------------------
def _int_env(name: str, default: int) -> int:
    """
    Lit un entier depuis l'environnement sans jamais lever d'exception.

    Une variable mal saisie (vide, texte, négative) ne doit pas empêcher
    LiteLLM de démarrer : on retombe silencieusement sur la valeur par défaut.
    C'est le même principe que le try/except du hook — la robustesse prime.
    """
    try:
        value = int(str(os.environ.get(name, default)).strip())
        return value if value > 0 else default
    except (TypeError, ValueError):
        return default


# Nombre maximal de messages conservés dans l'historique. Au-delà, on garde le
# ou les messages système et les échanges les PLUS RÉCENTS : dans une
# conversation, le contexte utile est presque toujours à la fin.
MAX_HISTORY_MESSAGES = _int_env("CONTEXT_GUARD_MAX_MESSAGES", 20)

# Second filet, en caractères. Vingt messages peuvent représenter 300 000
# caractères si l'utilisateur colle de gros documents : le compte de messages
# ne suffit pas.
#
# Pourquoi des caractères et non des jetons : compter les jetons exigerait de
# charger le tokenizer du modèle visé à chaque appel, dans le chemin critique.
# Le rapport caractères/jetons varie (≈ 3,5 à 4 en français), mais il suffit
# amplement pour un garde-fou — dont le rôle est d'éviter l'emballement, pas
# de calibrer au jeton près.
#
# LA VALEUR PAR DÉFAUT EST CALCULÉE, PAS CHOISIE — deux facteurs distincts :
#
#     32 768 jetons  ×  3,2 car./jeton  ×  0,9  =  94 371 caractères
#     └─ fenêtre        └─ borne          └─ marge
#        locale            pessimiste        de sécurité
#
#   a) 3,2 caractères par jeton est une BORNE, pas une moyenne. Le français
#      tourne entre 3,5 et 4 ; retenir 3,2 garantit qu'un seuil exprimé en
#      caractères ne vaudra jamais plus de jetons qu'annoncé. Se tromper vers
#      le bas fait tronquer un peu tôt — l'erreur inoffensive. Se tromper vers
#      le haut laisse passer le dépassement, donc l'escalade payante.
#
#   b) Le facteur 0,9 est la marge. Sans lui, le seuil vaut EXACTEMENT la
#      fenêtre dans le pire cas : le garde-fou couperait au jeton près où le
#      fournisseur refuse. Ce n'est plus un frein, c'est une course.
#
# ⚠ CE PRODUIT (2,88 car./jeton) EST RÉPLIQUÉ À TROIS ENDROITS :
#     · ici, comme valeur par défaut ;
#     · dans `.env.example`, comme valeur livrée ;
#     · dans `ai-manager.sh context set`, qui la recalcule à chaque
#       changement de fenêtre (`target * 288 / 100`).
#   Une divergence entre les trois ne casse RIEN DE VISIBLE : elle décale
#   simplement le seuil réel de celui qu'on affiche, et l'utilisateur se croit
#   protégé à 32k alors qu'il l'est à 26k. C'est exactement ce qui s'était
#   produit — trois valeurs, trois coefficients (3,2 / 4 / 4). D'où le
#   contrôle mécanique dans `ai-manager.sh doctor config`.
MAX_CONTEXT_CHARS = _int_env("CONTEXT_GUARD_MAX_CHARS", 94_371)

# -----------------------------------------------------------------------------
#  ALIAS EXEMPTÉS — le garde-fou ne doit pas saboter ce qu'on a payé pour faire
# -----------------------------------------------------------------------------
#  `cloud-longctx` existe POUR le contexte long : sa raison d'être est
#  d'encaisser les 200 000 jetons que le local refuse. Lui appliquer un plafond
#  de 104 857 caractères revient à amputer un document de 500 pages juste après
#  avoir choisi — et payé — le modèle capable de le lire en entier. L'appel
#  réussit, la facture est celle du modèle premium, et la réponse ne porte que
#  sur le premier tiers du document. Aucune erreur nulle part.
#
#  `cloud-lab` est la voie d'évaluation : on y compare des modèles sur des
#  entrées identiques. Un garde-fou qui tronque fausse la comparaison même.
#
#  Les deux sont donc exemptés. C'est un choix assumé : sur ces deux alias,
#  la protection budgétaire n'est plus le hook mais `max_budget` de LiteLLM,
#  qui est un plafond dur en dollars — la bonne unité pour un modèle dont
#  l'usage NORMAL est de coûter cher.
EXEMPT_MODELS = tuple(
    alias.strip()
    for alias in str(
        os.environ.get("CONTEXT_GUARD_EXEMPT_MODELS", "cloud-longctx,cloud-lab")
    ).split(",")
    if alias.strip()
)

# Interrupteur général. "false" désactive le hook sans le désinstaller.
ENABLED = str(os.environ.get("CONTEXT_GUARD_ENABLED", "true")).lower() == "true"


class ContextGuard(CustomLogger):
    """
    Garde-fou de contexte appliqué à tous les clients de la passerelle.

    Deux règles, dans cet ordre :
      1. l'historique est tronqué en nombre de messages ;
      2. ce qui reste est tronqué en volume de caractères.

    Les messages système sont préservés dans les deux cas : ils portent les
    instructions de comportement, et les perdre change la nature des réponses
    sans que personne ne comprenne pourquoi.
    """

    def __init__(self) -> None:
        super().__init__()
        # Compteurs d'observation. Ils répondent à la question qui décidera
        # s'il faut élargir la fenêtre locale (`ai-manager.sh context`) :
        # « combien de fois par mois frôle-t-on réellement le plafond ? »
        self.trimmed_by_count = 0
        self.trimmed_by_chars = 0

    # -------------------------------------------------------------------------
    #  Les deux opérations de troncature, isolées pour être testables seules
    # -------------------------------------------------------------------------
    @staticmethod
    def _split_system(messages: List[Dict[str, Any]]):
        system = [m for m in messages if m.get("role") == "system"]
        rest = [m for m in messages if m.get("role") != "system"]
        return system, rest

    @staticmethod
    def _size(message: Dict[str, Any]) -> int:
        """
        Taille d'un message, en caractères.

        ⚠ ON MESURE LE MESSAGE ENTIER, PAS SON SEUL `content`, ET C'EST LA
          CORRECTION D'UN BIAIS QUI FAUSSAIT LE GARDE-FOU DANS LES DEUX SENS.

          L'ancienne mesure était `len(str(m.get("content", "")))` :

            · CONTENU MULTIMODAL (une liste de blocs texte/image) — `str()`
              d'une liste Python rend sa *représentation*, guillemets, crochets
              et virgules compris. Une image en base64 de 30 ko était comptée
              40 000 caractères et faisait déclencher la troncature sur une
              conversation de treize mots ;

            · APPELS D'OUTILS — un message `assistant` porteur de 60 ko de
              `tool_calls` a `content: null`. `str(None)` fait QUATRE
              caractères. Le message le plus lourd d'une conversation agentique
              était donc compté comme le plus léger, et passait toujours.

          `json.dumps` mesure ce qui part réellement sur le réseau. C'est la
          seule grandeur qui corresponde à ce que le fournisseur facturera et
          à ce que sa fenêtre de contexte refusera.
        """
        try:
            return len(json.dumps(message, ensure_ascii=False))
        except (TypeError, ValueError):
            # Un objet non sérialisable ne doit pas faire échouer le hook :
            # on retombe sur une mesure grossière plutôt que de lever.
            return len(str(message))

    def _trim_by_count(self, messages: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        if len(messages) <= MAX_HISTORY_MESSAGES:
            return messages
        system, rest = self._split_system(messages)
        # Combien de messages non-système peut-on garder ?
        keep = MAX_HISTORY_MESSAGES - len(system)
        if keep <= 0:
            # Cas limite : plus de messages système que le plafond. On ne
            # sacrifie jamais un message système — on laisse passer.
            return messages
        self.trimmed_by_count += 1

        #  ⚠ NE JAMAIS COUPER ENTRE UN `tool_calls` ET SA RÉPONSE `tool`.
        #    `rest[-keep:]` coupait à l'aveugle. Sur une conversation
        #    agentique — la cible même de ce garde-fou — la coupe tombait
        #    régulièrement APRÈS un message `assistant` porteur de `tool_calls`
        #    et AVANT la réponse `tool` correspondante. Toute API compatible
        #    OpenAI rejette alors la requête :
        #      « messages with role 'tool' must be a response to a preceding
        #        message with 'tool_calls' »
        #    L'agent échouait en dur au bout d'une dizaine d'appels d'outils,
        #    c'est-à-dire exactement quand il commençait à travailler.
        #
        #    On avance donc le point de coupe jusqu'à un message qui peut
        #    légitimement ouvrir une conversation.
        start = len(rest) - keep
        while start < len(rest) and rest[start].get("role") == "tool":
            start += 1
        return system + rest[start:]

    def _trim_by_chars(self, messages: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        total = sum(self._size(m) for m in messages)
        if total <= MAX_CONTEXT_CHARS:
            return messages
        self.trimmed_by_chars += 1

        system, rest = self._split_system(messages)
        if not rest:
            return messages

        #  Les messages système sont sacrés, mais ils ne sont pas GRATUITS.
        #  Ils comptent dans la fenêtre du fournisseur exactement comme les
        #  autres. Les exclure du budget — ce que faisait la version
        #  précédente — produisait un dépassement silencieux dès qu'un client
        #  posait un gros prompt système : le bus en a un de 4 ko, un agent
        #  CrewAI peut en avoir 20. On soustrait donc leur poids d'abord, avec
        #  un plancher pour ne jamais rendre un budget négatif (auquel cas
        #  aucun message ne passerait et on retomberait sur la liste vide
        #  qu'on vient précisément d'éliminer).
        system_size = sum(self._size(m) for m in system)
        budget_total = max(MAX_CONTEXT_CHARS - system_size, MAX_CONTEXT_CHARS // 4)

        #  ⚠ LE DERNIER MESSAGE EST SACRÉ : C'EST LA QUESTION POSÉE.
        #
        #    L'ancienne boucle parcourait l'historique à l'envers et SAUTAIT
        #    tout message qui ne rentrait pas dans le budget — puis continuait,
        #    et insérait les messages plus anciens, plus petits. Conséquence :
        #    quand l'utilisateur collait un gros document, c'est SA QUESTION
        #    qui disparaissait, et l'historique périmé qui était conservé. Le
        #    modèle recevait une conversation dont le dernier tour était sa
        #    propre réponse précédente, et répondait à la question d'avant.
        #    Aucune erreur, aucun code HTTP anormal, une ligne de journal qui
        #    se lit comme un succès : la panne la plus difficile à imputer.
        #
        #    Et quand le dernier message dépassait À LUI SEUL le plafond — le
        #    cas NOMINAL du bus qui ingère 500 pages, ou d'une simple photo de
        #    120 ko — la liste rendue était VIDE. Le fournisseur recevait
        #    `"messages": []` et répondait 400.
        #
        #    On réserve donc le budget au dernier message d'abord, quitte à
        #    tronquer SON CONTENU, puis on remplit vers l'arrière.
        last = rest[-1]
        budget = budget_total
        last_size = self._size(last)
        if last_size > budget:
            last = self._truncate_content(last, budget)
            last_size = self._size(last)
        budget -= last_size

        kept: List[Dict[str, Any]] = []
        # On remonte l'historique tant qu'il reste du budget, et on s'ARRÊTE au
        # premier message trop gros — plutôt que de le sauter pour en prendre
        # un plus ancien, ce qui produirait un historique troué.
        for message in reversed(rest[:-1]):
            size = self._size(message)
            if size > budget:
                break
            kept.insert(0, message)
            budget -= size

        # Même protection que dans _trim_by_count : ne pas commencer par une
        # réponse d'outil orpheline.
        while kept and kept[0].get("role") == "tool":
            kept.pop(0)

        return system + kept + [last]

    @staticmethod
    def _truncate_content(message: Dict[str, Any], budget: int) -> Dict[str, Any]:
        """
        Tronque le CONTENU d'un message plutôt que de le supprimer.

        On coupe par le MILIEU en gardant le début et la fin : dans un document
        collé, l'en-tête porte le contexte et la fin porte souvent la question
        (« … Résume l'article 12 »). Couper la fin ferait perdre la demande
        elle-même — exactement le défaut qu'on vient de corriger un cran plus
        haut.
        """
        clone = dict(message)
        content = clone.get("content")
        if not isinstance(content, str):
            # Contenu multimodal : on ne tronque pas des blocs d'image à
            # l'aveugle, on laisse passer et le fournisseur tranchera avec un
            # message d'erreur explicite — préférable à une image corrompue.
            return clone
        marge = max(budget - 200, 500)
        if len(content) <= marge:
            return clone
        moitie = marge // 2
        clone["content"] = (
            content[:moitie]
            + "\n\n[… contexte tronqué par context_guard — "
              "élargissez la fenêtre : ai-manager.sh context set 64k …]\n\n"
            + content[-moitie:]
        )
        return clone

    # -------------------------------------------------------------------------
    #  POINT D'ENTRÉE LiteLLM
    # -------------------------------------------------------------------------
    #  Signature imposée par LiteLLM. `data` est la charge utile OpenAI
    #  complète : renvoyer un dictionnaire modifié suffit à changer l'appel.
    #  Renvoyer None laisse la requête inchangée.
    async def async_pre_call_hook(
        self,
        user_api_key_dict: Any,
        cache: Any,
        data: dict,
        call_type: str,
    ) -> Optional[dict]:
        if not ENABLED:
            return None

        # Le garde-fou ne concerne que les appels porteurs d'un historique.
        # Les embeddings, la transcription et la synthèse n'ont pas de
        # `messages` : les toucher n'aurait aucun sens.
        if call_type not in ("completion", "acompletion", "text_completion"):
            return None

        # Alias dont le contexte long EST la fonction : voir EXEMPT_MODELS.
        # On compare l'alias tel que le client l'a demandé (`data["model"]`),
        # c'est-à-dire le `model_name` de config.yaml — pas le modèle réel du
        # fournisseur, que le routeur n'a pas encore choisi à ce stade.
        if str(data.get("model", "")) in EXEMPT_MODELS:
            return None

        try:
            messages = data.get("messages")
            if not isinstance(messages, list) or not messages:
                return None

            original = messages
            before = len(messages)
            messages = self._trim_by_count(messages)
            messages = self._trim_by_chars(messages)

            #  ⚠ COMPARER LES OBJETS, PAS LEUR LONGUEUR.
            #    `if len(messages) != before` ratait le cas où la troncature a
            #    porté sur le CONTENU du dernier message sans changer le nombre
            #    de messages — précisément le cas nominal d'un document collé,
            #    ou du bus qui ingère 500 pages. `data["messages"]` n'était
            #    alors jamais réassigné : le travail du garde-fou était calculé
            #    puis jeté, et la requête partait entière. Le hook semblait
            #    fonctionner (il ne journalisait rien, donc « rien à tronquer »)
            #    tout en ne protégeant de rien.
            #
            #    Les deux méthodes de troncature renvoient l'objet REÇU quand
            #    elles n'ont rien changé, et une liste NEUVE sinon. L'identité
            #    est donc un test exact, et gratuit.
            if messages is not original:
                data["messages"] = messages
                # Mesure cohérente avec celle du garde-fou (_size), et non un
                # second calcul approximatif : un journal qui n'utilise pas la
                # même règle que le code qu'il décrit induit en erreur celui
                # qui l'analyse pour régler le seuil.
                chars = sum(self._size(m) for m in messages)
                # Journalisé sur la sortie standard de LiteLLM, donc capturé
                # par logs/litellm/ et soumis à la rotation newsyslog.
                print(
                    f"[context-guard] {data.get('model', '?')} : "
                    f"{before} → {len(messages)} messages, {chars} caractères "
                    f"(plafonds : {MAX_HISTORY_MESSAGES} msg / "
                    f"{MAX_CONTEXT_CHARS} car.)",
                    flush=True,
                )
            return data

        except Exception as exc:                      # noqa: BLE001 — voulu
            # VOIR L'AVERTISSEMENT EN TÊTE DE FICHIER.
            # On n'interrompt jamais un appel à cause du garde-fou.
            print(f"[context-guard] ignoré (erreur : {exc})", flush=True)
            return None


# LiteLLM attend une INSTANCE, pas une classe : c'est ce nom qui est référencé
# dans config.yaml sous `callbacks: context_guard.guard_instance`.
guard_instance = ContextGuard()

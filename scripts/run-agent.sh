#!/usr/bin/env bash
# =============================================================================
#  ai-stack — EXÉCUTEUR D'AGENTS DÉCLENCHÉ PAR ÉVÉNEMENT SYSTÈME
#  Fichier : ~/ai-stack/scripts/run-agent.sh
#  Déclenché par : conf/launchd/com.aistack.agent-watch.plist (WatchPaths)
# =============================================================================
#
#  TROISIÈME ORCHESTRATEUR DE LA STACK — LE MODÈLE « SERVERLESS LOCAL »
#  --------------------------------------------------------------------
#  Aucun processus d'agent ne tourne au repos. Le cycle complet :
#
#      dépôt d'un .json dans agents/inbox/
#          → FSEvents notifie launchd
#          → launchd exécute CE script
#          → le script lance l'agent CrewAI, écrit le résultat dans outbox/
#          → le script se termine, la mémoire est intégralement rendue
#
#  Comparé à un démon Python en attente permanente (150-400 Mo pour un import
#  de LangChain ou CrewAI), le gain est direct et permanent.
#
#  QUATRE CONTRAINTES IMPOSÉES PAR WatchPaths
#  ------------------------------------------
#  launchd notifie un CHANGEMENT DE RÉPERTOIRE, sans dire lequel, et fusionne
#  les changements rapprochés. Ce script doit donc :
#
#    1. LISTER lui-même le répertoire et traiter TOUS les fichiers en attente ;
#    2. être IDEMPOTENT (une double notification ne doit rien casser) ;
#    3. SORTIR les fichiers traités de inbox/ — sinon ils seraient retraités —
#       tout en sachant que ce déplacement est lui-même un changement, donc
#       une nouvelle notification : d'où le VERROU ci-dessous, sans lequel on
#       obtient une boucle infinie ;
#    4. TOLÉRER un fichier encore en cours d'écriture : la notification arrive
#       à la création, pas à la fermeture du descripteur.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly LOCK_DIR="${AI_STACK_RUNTIME}/agent-watch.lock"
readonly PROCESSED_DIR="${AGENTS_INBOX}/.processed"

mkdir -p "${AGENTS_INBOX}" "${AGENTS_OUTBOX}" "${PROCESSED_DIR}" \
         "${AI_STACK_LOGS}/agents"

# -----------------------------------------------------------------------------
#  VERROU D'EXCLUSION MUTUELLE
# -----------------------------------------------------------------------------
#  `mkdir` est ATOMIQUE au niveau du système de fichiers : soit il crée le
#  répertoire, soit il échoue. C'est la primitive de verrouillage la plus
#  portable en shell (bien plus sûre qu'un test `[ -f lock ]` suivi d'un
#  `touch`, qui laisse une fenêtre de concurrence entre les deux).
#
#  Sans ce verrou, le déplacement d'un fichier hors de inbox/ déclencherait
#  une nouvelle notification WatchPaths, qui relancerait ce script, qui
#  déplacerait un autre fichier… boucle infinie.
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  # Détection d'un verrou ABANDONNÉ : si le processus propriétaire n'existe
  # plus (crash, kill -9), le verrou resterait éternellement et bloquerait
  # toute exécution ultérieure.
  if [ -f "${LOCK_DIR}/pid" ]; then
    lock_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || echo '')"
    if [ -n "${lock_pid}" ] && ! kill -0 "${lock_pid}" 2>/dev/null; then
      ais_warn "Verrou abandonné par le PID ${lock_pid} — libération"
      rm -rf "${LOCK_DIR}"
      mkdir "${LOCK_DIR}"
    else
      ais_debug "Une exécution est déjà en cours (PID ${lock_pid}) — sortie"
      exit 0
    fi
  else
    ais_debug "Verrou présent sans PID — sortie prudente"
    exit 0
  fi
fi
printf '%s\n' "$$" > "${LOCK_DIR}/pid"

# `trap ... EXIT` garantit la libération du verrou QUOI QU'IL ARRIVE :
# fin normale, erreur (set -e), ou interruption.
cleanup() { rm -rf "${LOCK_DIR}"; }
trap cleanup EXIT INT TERM

# -----------------------------------------------------------------------------
#  PRÉ-REQUIS
# -----------------------------------------------------------------------------
[ -x "${AGENTS_VENV}/bin/python" ] || {
  ais_error "Environnement d'agents absent : ${AGENTS_VENV}
       → ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"
  exit 78
}

# L'agent parle à LiteLLM, jamais à Ollama en direct : c'est ce qui applique
# le plafond budgétaire et la restriction de modèles du profil « agent ».
if ! ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}"; then
  ais_error "LiteLLM injoignable — les tâches restent en attente dans inbox/"
  exit 69
fi

# -----------------------------------------------------------------------------
#  TRAITEMENT DE LA FILE
# -----------------------------------------------------------------------------
ais_info "Analyse de ${AGENTS_INBOX}"

processed=0
failed=0
reporte=0

# -----------------------------------------------------------------------------
#  ⚠ POURQUOI UNE BOUCLE EXTERNE : LA FILE EST RELUE APRÈS CHAQUE PASSE
# -----------------------------------------------------------------------------
#  `find` ne s'exécute QU'UNE FOIS, au moment où le heredoc est développé,
#  c'est-à-dire AVANT le premier tour de boucle. Le script travaillait donc sur
#  un instantané pris au démarrage.
#
#  Or une passe peut durer longtemps : AGENTS_TIMEOUT_SECONDS par tâche, et
#  autant de tâches qu'il y en avait au départ. Toute tâche déposée pendant ce
#  temps était invisible.
#
#  Et le verrou refermait le piège. L'agent est déclenché par `WatchPaths` sur
#  inbox/ : le dépôt d'un fichier PENDANT une exécution déclenche bien une
#  seconde instance — qui trouve le verrou, journalise « sortie prudente » et
#  s'arrête, comme elle le doit. Mais la notification est alors CONSOMMÉE.
#  Personne ne repassera tant qu'un AUTRE dépôt ne surviendra pas.
#
#  Conséquence : une tâche déposée au mauvais moment reste indéfiniment dans
#  inbox/ — pas en erreur, pas en attente déclarée, simplement ignorée. Le
#  bilan final annonce « 3 réussies, 0 en échec » sans la mentionner, et
#  l'utilisateur voit son fichier toujours là, sans la moindre explication.
#
#  On relit donc la file après chaque passe. La borne PASSES_MAX évite la
#  boucle sans fin si un producteur alimente inbox/ plus vite qu'on ne
#  consomme : mieux vaut rendre la main et laisser la prochaine notification
#  reprendre le travail que de tenir le verrou indéfiniment.
PASSES_MAX="${AGENTS_MAX_PASSES:-10}"
passe=0

while [ "${passe}" -lt "${PASSES_MAX}" ]; do
  passe=$(( passe + 1 ))
  restantes="$(find "${AGENTS_INBOX}" -maxdepth 1 -type f -name '*.json' 2>/dev/null | wc -l | tr -d ' ')"
  [ "${restantes}" -gt 0 ] || break
  [ "${passe}" -gt 1 ] && ais_debug "Passe ${passe} : ${restantes} tâche(s) apparue(s) en cours d'exécution"

# `find … -maxdepth 1` évite de descendre dans .processed/.
# On lit via un heredoc de substitution de commande plutôt qu'un pipe, afin
# que les compteurs modifiés dans la boucle restent visibles APRÈS (un pipe
# crée un sous-shell dont les variables sont perdues).
while IFS= read -r task_file; do
  [ -n "${task_file}" ] || continue
  [ -f "${task_file}" ] || continue

  task_name="$(basename "${task_file}")"

  # --- CONTRAINTE 4 : le fichier est-il complètement écrit ? ---
  # On compare la taille à 1 seconde d'intervalle. Une copie en cours donne
  # deux valeurs différentes : on repasse au tour suivant plutôt que de lire
  # un JSON tronqué. (ais_file_size gère la divergence stat BSD ↔ GNU.)
  size1="$(ais_file_size "${task_file}")"
  sleep 1
  size2="$(ais_file_size "${task_file}")"
  if [ "${size1}" != "${size2}" ] || [ "${size2}" = "0" ]; then
    ais_warn "${task_name} : écriture en cours — reporté à la prochaine passe"
    reporte=$(( reporte + 1 ))
    continue
  fi

  # --- Validation du JSON avant de lancer un agent ---
  # Un fichier malformé doit être écarté immédiatement, pas provoquer une
  # exception à mi-parcours d'une exécution facturée.
  if ! "${AGENTS_VENV}/bin/python" -c \
       "import json,sys; json.load(open(sys.argv[1]))" "${task_file}" 2>/dev/null; then
    ais_error "${task_name} : JSON invalide — déplacé vers outbox/ en erreur"
    mv "${task_file}" "${AGENTS_OUTBOX}/${task_name}.invalid"
    failed=$(( failed + 1 ))
    continue
  fi

  ais_info "Exécution de la tâche : ${task_name}"
  run_log="${AI_STACK_LOGS}/agents/${task_name%.json}-$(date +%Y%m%d-%H%M%S).log"

  # --- CONTRAINTE 3 : sortir le fichier de inbox/ AVANT l'exécution ---
  # Si l'agent plante ou dépasse son délai, la tâche ne doit pas être
  # relancée en boucle à la prochaine notification.
  staged="${PROCESSED_DIR}/${task_name}"
  mv "${task_file}" "${staged}"

  # --- Exécution sous contrainte de temps ---
  # Un agent autonome peut boucler. `timeout` vient de coreutils (gtimeout
  # sous Homebrew) ; on prévoit un repli si l'outil est absent.
  timeout_cmd=""
  if ais_has timeout;  then timeout_cmd="timeout"
  elif ais_has gtimeout; then timeout_cmd="gtimeout"
  fi

  # --- CONFINEMENT NOYAU (Seatbelt) ---------------------------------------
  #
  #  ⚠ CE BLOC EST LA BARRIÈRE DE SÉCURITÉ RÉELLE DE L'ARCHITECTURE.
  #
  #  Un agent autonome exécute du code décidé par un modèle de langage. La
  #  consigne « n'écris que dans sandbox/ » posée dans un prompt système n'est
  #  pas une barrière : c'est une suggestion, et un modèle peut s'en écarter
  #  sans intention malveillante. Le confinement doit venir du noyau.
  #
  #  `sandbox-exec` applique le profil conf/pf/agent-sandbox.sb : le processus
  #  ne peut PAS écrire hors du bac à sable, quelle que soit la logique qu'il
  #  exécute. C'est une garantie du noyau, pas une règle applicative.
  #
  #  POURQUOI UN REPLI, ET POURQUOI IL AVERTIT FORT
  #  ---------------------------------------------
  #  `sandbox-exec` est marqué déprécié par Apple depuis des années, sans
  #  remplacement grand public et sans retrait effectif. Il fonctionne, mais on
  #  ne peut pas parier qu'il fonctionnera sur toutes les versions.
  #
  #  Si l'outil est absent ou si le profil est refusé, on N'INTERROMPT PAS
  #  l'exécution — un agent qui ne tourne plus du tout après une mise à jour de
  #  macOS serait une régression pire que le risque couvert. Mais on le dit
  #  BRUYAMMENT, et le journal en garde trace : il ne doit jamais être possible
  #  de croire l'agent confiné alors qu'il ne l'est pas.
  #  → C'est précisément le défaut que ce bloc corrige : le profil existait,
  #    la documentation le présentait comme actif, et rien ne l'invoquait.
  sandbox_cmd=""
  if ais_has sandbox-exec && [ -f "${AGENT_SANDBOX_PROFILE}" ]; then
    #  ⚠ LE TEST À BLANC VALIDAIT LE PROFIL AVEC `/usr/bin/true`, ET C'EST
    #    EXACTEMENT POURQUOI IL N'A RIEN VU PENDANT DEUX VERSIONS.
    #
    #    `/usr/bin/true` ne lit aucun fichier sous l'arborescence de la stack.
    #    Le test réussissait donc même avec un profil qui refusait TOUT sous
    #    /Users — ce qui était le cas : deux règles `(deny … (subpath
    #    "/Users"))` placées APRÈS les autorisations les révoquaient toutes,
    #    la sémantique SBPL faisant gagner la DERNIÈRE règle qui correspond.
    #    Le script annonçait « Confinement Seatbelt actif » puis lançait un
    #    agent incapable de lire son propre interpréteur.
    #
    #    Le test lit désormais un fichier RÉEL de l'arborescence autorisée.
    #    Un profil qui se contredit échoue donc ici, avant l'agent, et non
    #    plus au milieu d'une tâche avec un message sans rapport apparent.
    #
    #    Les deux ports sont passés en paramètre : le profil n'ouvre plus tout
    #    le loopback, seulement la passerelle et le bus (voir agent-sandbox.sb).
    #  Pas de `local` : ce bloc n'est pas dans une fonction (shellcheck SC2168).
    sb_args="-D AI_STACK_ROOT=${AI_STACK_ROOT} -D LITELLM_PORT=${LITELLM_PORT} -D AIBUS_PORT=${AIBUS_PORT}"
    # shellcheck disable=SC2086
    if sandbox-exec -f "${AGENT_SANDBOX_PROFILE}" ${sb_args} \
         /bin/cat "${AI_STACK_ROOT}/.env" >/dev/null 2>&1; then
      sandbox_cmd="sandbox-exec -f ${AGENT_SANDBOX_PROFILE} ${sb_args}"
      ais_debug "Confinement Seatbelt actif et VÉRIFIÉ (${AGENT_SANDBOX_PROFILE})"
    else
      ais_warn "⚠ Profil Seatbelt refusé, OU il se contredit : le test à blanc
       a échoué à lire un fichier que le profil est censé autoriser.
       L'agent va s'exécuter SANS confinement noyau : il pourra écrire
       hors de ${AI_STACK_SANDBOX}.
       Reproduire :  sandbox-exec -f ${AGENT_SANDBOX_PROFILE} \\
                       ${sb_args} /bin/cat ${AI_STACK_ROOT}/.env
       Observer les refus :  log stream --predicate 'sender == \"Sandbox\"' --info"
    fi
  else
    ais_warn "⚠ sandbox-exec indisponible ou profil absent.
       L'agent va s'exécuter SANS confinement noyau. La seule barrière
       restante est applicative (run_crew.py), donc contournable par le
       code que le modèle décide d'exécuter."
  fi

  # ═════════════════════════════════════════════════════════════════════════
  #  ENVIRONNEMENT MINIMAL — LE CONFINEMENT NE S'ARRÊTE PAS AUX FICHIERS
  # ═════════════════════════════════════════════════════════════════════════
  #
  #  ⚠ L'AGENT HÉRITAIT DE TOUT LE .env, ET CELA ANNULAIT SON PLAFOND.
  #
  #    `ais_load_env` fait `set -a` puis source .env : TOUTES les variables
  #    étaient donc exportées dans le processus de l'agent, et lisibles par
  #    n'importe quel code que le modèle décide d'exécuter. Parmi elles :
  #      · LITELLM_MASTER_KEY  — administre le proxy et ÉMET des clés
  #      · POSTGRES_PASSWORD   — écrit dans la base des budgets
  #      · OPENROUTER_API_KEY  — la facturation directe du fournisseur
  #      · QDRANT_API_KEY      — le corpus vectoriel entier
  #
  #    Combiné au loopback grand ouvert que le profil Seatbelt autorisait,
  #    l'enveloppe de 3 $ de la clé « agent » — l'argument de sécurité central
  #    de toute l'architecture — se contournait en un appel : émettre une clé
  #    virtuelle sans budget via l'API d'administration. Ce n'était pas une
  #    faille à exploiter, c'était le comportement nominal.
  #
  #    `env -i` repart d'un environnement VIDE et ne recompose que le
  #    strict nécessaire. Le principe du moindre privilège vaut pour les
  #    variables d'environnement autant que pour les chemins : ce que le
  #    processus ne connaît pas, il ne peut pas en abuser.
  #
  #  ⚠ TOUTE VARIABLE AJOUTÉE ICI DOIT ÊTRE JUSTIFIÉE. La tentation, au
  #    premier « ça ne marche pas », est d'en rajouter une. Vérifiez d'abord
  #    que l'agent en a réellement besoin — pas la bibliothèque, l'agent.
  #  Pas de `local` : hors fonction ici également.
  agent_env="env -i
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    HOME=${AI_STACK_SANDBOX}
    LANG=${LANG:-en_US.UTF-8}
    TMPDIR=${AI_STACK_SANDBOX}/work
    AI_STACK_ROOT=${AI_STACK_ROOT}
    AI_STACK_SANDBOX=${AI_STACK_SANDBOX}
    LITELLM_KEY_AGENT=${LITELLM_KEY_AGENT}
    LITELLM_URL_FROM_HOST=http://${LITELLM_BIND}:${LITELLM_PORT}
    AIBUS_API_KEY=${AIBUS_API_KEY}
    AIBUS_URL_FROM_HOST=http://${AIBUS_BIND}:${AIBUS_PORT}
    AGENTS_MODEL_DEFAULT=${AGENTS_MODEL_DEFAULT:-local-chat}
    AGENTS_MAX_ITERATIONS=${AGENTS_MAX_ITERATIONS:-10}
    AGENTS_TIMEOUT_SECONDS=${AGENTS_TIMEOUT_SECONDS}"

  set +e   # on veut RÉCUPÉRER le code d'erreur, pas interrompre le script
  # ${sandbox_cmd} et ${agent_env} sont VOLONTAIREMENT non quotés : ce sont des
  # préfixes de commande composés de plusieurs mots. ${sandbox_cmd} est vide
  # quand le confinement est indisponible.
  # shellcheck disable=SC2086
  if [ -n "${timeout_cmd}" ]; then
    ${sandbox_cmd} ${agent_env} "${timeout_cmd}" "${AGENTS_TIMEOUT_SECONDS}" \
      "${AGENTS_VENV}/bin/python" "${AI_STACK_AGENTS}/crewai/run_crew.py" \
      --task "${staged}" \
      --output "${AGENTS_OUTBOX}" \
      >>"${run_log}" 2>&1
    rc=$?
  else
    ais_warn "timeout indisponible (brew install coreutils) — exécution sans limite de durée"
    # shellcheck disable=SC2086
    ${sandbox_cmd} ${agent_env} "${AGENTS_VENV}/bin/python" "${AI_STACK_AGENTS}/crewai/run_crew.py" \
      --task "${staged}" \
      --output "${AGENTS_OUTBOX}" \
      >>"${run_log}" 2>&1
    rc=$?
  fi
  set -e

  case "${rc}" in
    0)
      ais_ok "${task_name} terminée — résultat dans ${AGENTS_OUTBOX}"
      processed=$(( processed + 1 ))
      ;;
    124)
      # Code 124 = délai dépassé (convention de `timeout`).
      ais_error "${task_name} : délai de ${AGENTS_TIMEOUT_SECONDS}s dépassé — interrompue"
      mv "${staged}" "${AGENTS_OUTBOX}/${task_name}.timeout"
      failed=$(( failed + 1 ))
      ;;
    *)
      ais_error "${task_name} : échec (code ${rc}) — journal : ${run_log}"
      mv "${staged}" "${AGENTS_OUTBOX}/${task_name}.failed"
      failed=$(( failed + 1 ))
      ;;
  esac

done <<EOF
$(find "${AGENTS_INBOX}" -maxdepth 1 -type f -name '*.json' 2>/dev/null | sort)
EOF

  #  Une passe qui n'a RIEN consommé signifie que tout ce qui reste est ajourné
  #  (fichiers en cours d'écriture). Insister ferait tourner PASSES_MAX fois
  #  pour rien — une seconde de sommeil à chaque comparaison de taille — et
  #  retiendrait le verrou d'autant.
  if [ "${reporte}" -gt 0 ] && [ "${processed}" -eq 0 ] && [ "${failed}" -eq 0 ]; then
    ais_debug "Passe ${passe} : rien de consommable, on rend la main"
    break
  fi
done

#  Ce qui reste après la dernière passe n'est pas perdu, mais il faut le DIRE :
#  un fichier encore dans inbox/ sans aucune ligne de journal est indiscernable
#  d'un fichier oublié — et c'était exactement le symptôme du défaut corrigé
#  ci-dessus.
en_attente="$(find "${AGENTS_INBOX}" -maxdepth 1 -type f -name '*.json' 2>/dev/null | wc -l | tr -d ' ')"
if [ "${en_attente}" -gt 0 ]; then
  ais_warn "${en_attente} tâche(s) restent dans inbox/ après ${passe} passe(s).
       Elles ne sont pas perdues : elles seront reprises au prochain dépôt, ou
       immédiatement en relançant  ${AI_STACK_ROOT}/scripts/run-agent.sh"
fi

# -----------------------------------------------------------------------------
#  RÉTENTION DES TÂCHES TRAITÉES
# -----------------------------------------------------------------------------
#  .processed/ conserve les fichiers d'entrée pour pouvoir rejouer ou auditer.
#  Sans purge, ce répertoire grossirait indéfiniment.
find "${PROCESSED_DIR}" -type f -mtime "+${LOG_RETENTION_DAYS}" -delete 2>/dev/null || true

if [ "${processed}" -gt 0 ] || [ "${failed}" -gt 0 ]; then
  ais_info "Bilan : ${processed} réussie(s), ${failed} en échec"
  # Notification macOS : l'utilisateur n'a aucune raison de surveiller un
  # journal pour savoir qu'une tâche déposée est terminée.
  ais_notify "ai-stack — agents" "${processed} tâche(s) terminée(s), ${failed} en échec"
else
  ais_debug "Aucune tâche en attente"
fi

# Le script se termine ici. Empreinte mémoire : zéro jusqu'à la prochaine
# notification. C'est tout l'intérêt du modèle.
exit 0

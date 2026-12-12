#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE NATIF DE LITELLM PROXY (LA PASSERELLE UNIQUE)
#  Fichier : ~/ai-stack/scripts/start-litellm.sh
# =============================================================================
#
#  POURQUOI LITELLM EST EN BARE-METAL ALORS QUE C'EST UN SERVICE APPLICATIF
#  ------------------------------------------------------------------------
#  La règle générale de cette architecture est « inférence en natif, services
#  en conteneur ». LiteLLM est l'exception assumée, pour trois raisons :
#
#    1. DISPONIBILITÉ. C'est le point d'entrée unique de toute la stack. Il
#       doit rester joignable même quand la VM Colima est arrêtée pour libérer
#       de la mémoire unifiée (mode « minimal » : Ollama + LiteLLM seuls).
#    2. LATENCE. Il appelle Ollama sur 127.0.0.1. En conteneur, chaque appel
#       traverserait la frontière VM → hôte (NAT), sur des flux en streaming
#       token par token.
#    3. SIMPLICITÉ. C'est du Python pur, sans dépendance système : un venv
#       suffit, là où un conteneur ajouterait une couche sans bénéfice.
#
#  DÉPENDANCES DE DÉMARRAGE
#  ------------------------
#  LiteLLM a besoin de PostgreSQL (budgets, clés virtuelles) et de Valkey
#  (cache, protocole Redis), qui sont conteneurisés. L'ordre de démarrage correct est donc :
#      Colima → conteneurs core → Ollama → LiteLLM
#  `ai-manager.sh start all` l'applique. Ce script le vérifie et échoue avec
#  un message explicite si une dépendance manque.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="litellm"

# -----------------------------------------------------------------------------
#  PRÉ-REQUIS
# -----------------------------------------------------------------------------
ais_require_vars LITELLM_VENV LITELLM_CONFIG LITELLM_PORT LITELLM_BIND \
                 LITELLM_MASTER_KEY LITELLM_DATABASE_URL

# Refus de démarrer avec des secrets d'exemple : une master key connue
# publiquement donne l'administration du proxy à quiconque atteint le port.
ais_assert_no_placeholder LITELLM_MASTER_KEY LITELLM_SALT_KEY

[ -f "${LITELLM_CONFIG}" ] || ais_die 78 "Configuration introuvable : ${LITELLM_CONFIG}"
[ -x "${LITELLM_VENV}/bin/litellm" ] || ais_die 78 \
  "LiteLLM n'est pas installé dans ${LITELLM_VENV}
       → ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"

if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "LiteLLM tourne déjà (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

if ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}"; then
  ais_die 1 "Le port ${LITELLM_BIND}:${LITELLM_PORT} est déjà occupé."
fi

# -----------------------------------------------------------------------------
#  VÉRIFICATION DES DÉPENDANCES DE DONNÉES
# -----------------------------------------------------------------------------
#  Sans PostgreSQL, LiteLLM démarre mais perd budgets et clés virtuelles à
#  chaque redémarrage : le garde-fou financier disparaît silencieusement.
#  On préfère échouer bruyamment.
if ! ais_port_open "${LOOPBACK_ADDR}" "${POSTGRES_PORT}" ; then
  ais_die 69 "PostgreSQL injoignable sur ${LOOPBACK_ADDR}:${POSTGRES_PORT}.
       Sans base, les budgets et les clés virtuelles ne sont pas persistés.
       → ${AI_STACK_ROOT}/ai-manager.sh start containers"
fi

if ! ais_port_open "${LOOPBACK_ADDR}" "${VALKEY_PORT}" ; then
  # Valkey est un cache : son absence dégrade le coût, pas la fonction.
  # On avertit sans bloquer.
  ais_warn "Valkey injoignable sur ${LOOPBACK_ADDR}:${VALKEY_PORT} — cache désactivé,
       les appels cloud identiques seront refacturés."
fi

# Ollama absent = tous les modèles locaux en échec → LiteLLM basculerait
# immédiatement sur les replis cloud PAYANTS. Avertissement fort.
if ! ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}" ; then
  ais_warn "Ollama injoignable sur ${OLLAMA_HOST}.
       ⚠ Les alias local-* échoueront et déclencheront les replis cloud.
       → ${AI_STACK_ROOT}/ai-manager.sh start ollama"
fi

# -----------------------------------------------------------------------------
#  PRÉPARATION
# -----------------------------------------------------------------------------
mkdir -p "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}"
readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
#  Toutes les variables de .env sont DÉJÀ exportées (ais_load_env fait
#  `set -a`). C'est ce qui permet à conf/litellm/config.yaml de n'utiliser que
#  la syntaxe `os.environ/NOM` et de ne contenir aucune valeur en dur.
#
#  --num_workers 1 : un seul worker uvicorn. Avec plusieurs workers, chaque
#  processus tient son propre compteur de budget en mémoire avant flush en
#  base : le plafond peut être dépassé transitoirement. Sur une machine
#  mono-utilisateur, un worker suffit largement et garantit la cohérence.

# --- Hooks Python maison ------------------------------------------------------
#  `config.yaml` référence le garde-fou de contexte par un nom de module nu
#  (`callbacks: context_guard.guard_instance`). LiteLLM l'importe avec le
#  mécanisme d'import standard de Python : le répertoire qui le contient doit
#  donc figurer dans PYTHONPATH, sinon le démarrage échoue sur un
#  ModuleNotFoundError peu explicite.
#
#  On PRÉFIXE au lieu d'écraser : si l'utilisateur a déjà un PYTHONPATH, on ne
#  le lui retire pas.
LITELLM_HOOKS_DIR="${AI_STACK_CONF}/litellm/hooks"
if [ -d "${LITELLM_HOOKS_DIR}" ]; then
  PYTHONPATH="${LITELLM_HOOKS_DIR}${PYTHONPATH:+:${PYTHONPATH}}"
  export PYTHONPATH
  ais_debug "  hooks   : ${LITELLM_HOOKS_DIR}"
else
  ais_warn "Répertoire de hooks absent : ${LITELLM_HOOKS_DIR}
       Le garde-fou de contexte ne sera pas chargé — les dépassements de
       fenêtre partiront directement vers cloud-longctx, donc au payant.
       Vérifiez ensuite :  ai-manager.sh doctor llm"
fi

ais_info "Démarrage de LiteLLM sur ${LITELLM_BIND}:${LITELLM_PORT}"
ais_debug "  config  : ${LITELLM_CONFIG}"
ais_debug "  venv    : ${LITELLM_VENV}"
ais_debug "  base    : ${POSTGRES_DB}@${LOOPBACK_ADDR}:${POSTGRES_PORT}"
ais_debug "  journal : ${LOG_FILE}"

nohup "${LITELLM_VENV}/bin/litellm" \
  --config "${LITELLM_CONFIG}" \
  --host "${LITELLM_BIND}" \
  --port "${LITELLM_PORT}" \
  --num_workers "${LITELLM_NUM_WORKERS}" \
  >>"${LOG_FILE}" 2>&1 &
LITELLM_PID=$!

printf '%s\n' "${LITELLM_PID}" > "${PID_FILE}"

# -----------------------------------------------------------------------------
#  VÉRIFICATION D'AMORÇAGE
# -----------------------------------------------------------------------------
#  LiteLLM applique les migrations Prisma au premier démarrage : compter
#  jusqu'à 90 s, pas 10.
#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 90 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${LITELLM_BIND}" "${LITELLM_PORT}" 90 "${LITELLM_PID}" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  # Le port ouvert ne suffit pas : on interroge /health/liveliness, qui ne
  # répond qu'une fois l'application réellement initialisée.
  #
  #  ⚠ CE CONTRÔLE NE POUVAIT PAS ÉCHOUER — il n'était interrogé QU'UNE FOIS,
  #    immédiatement après l'ouverture du port, et son échec ne produisait
  #    qu'un `ais_warn`. Or l'ouverture du port précède TOUJOURS la fin de
  #    l'initialisation d'uvicorn : la sonde tombait donc régulièrement dans le
  #    « non » légitime des premières secondes. L'avertissement était le cas
  #    NORMAL, ce qui apprenait à l'ignorer — et le script sortait en 0 dans
  #    les deux cas, y compris quand l'application ne s'initialisait jamais
  #    (migration de base bloquée, config.yaml refusé).
  #
  #    Conséquence en chaîne : `ai-manager.sh start all` enchaînait sur la
  #    création des clés virtuelles, qui échouait contre un proxy pas encore
  #    prêt — et l'utilisateur reliait la panne aux clés, pas à LiteLLM.
  #
  #    On réessaie donc pendant une durée bornée, et l'absence de vie devient
  #    une VRAIE erreur. Le port, lui, est déjà ouvert : ce qui reste à
  #    attendre est l'initialisation applicative, jamais un téléchargement.
  ais_info "Port ouvert — attente de l'initialisation applicative…"
  live=0 waited=0
  while [ "${waited}" -lt "${LITELLM_LIVENESS_TIMEOUT:-60}" ]; do
    if ais_http_ok "http://${LITELLM_BIND}:${LITELLM_PORT}/health/liveliness"; then
      live=1
      break
    fi
    #  Même vigilance que pendant l'attente du port : inutile de sonder
    #  pendant une minute une application qui vient de rendre l'âme.
    if ! kill -0 "${LITELLM_PID}" 2>/dev/null; then
      ais_error "LiteLLM s'est ARRÊTÉ après avoir ouvert son port — l'application
       n'a jamais fini de s'initialiser. Causes usuelles : migration PostgreSQL
       impossible, config.yaml refusé, callback introuvable."
      ais_report_start_failure 2 "LiteLLM" \
        "${LITELLM_BIND}" "${LITELLM_PORT}" "${waited}" "${LOG_FILE}"
      exit 1
    fi
    sleep 2
    waited=$(( waited + 2 ))
  done

  if [ "${live}" -eq 1 ]; then
    ais_ok "LiteLLM opérationnel (vivant en ${waited} s) — PID ${LITELLM_PID}
       http://${LITELLM_BIND}:${LITELLM_PORT}"
    ais_info "Modèles exposés :  curl -s -H 'Authorization: Bearer \$LITELLM_MASTER_KEY' \\"
    ais_info "                     http://${LITELLM_BIND}:${LITELLM_PORT}/v1/models | jq -r '.data[].id'"
  else
    ais_error "Le port ${LITELLM_BIND}:${LITELLM_PORT} répond, mais
       /health/liveliness ne répond toujours pas après ${waited} s.
       Le proxy accepte les connexions SANS être initialisé : toute commande
       qui l'interroge maintenant (keys, budget, doctor llm) échouera avec un
       message sans rapport avec la cause réelle."
    ais_report_start_failure 1 "LiteLLM" \
      "${LITELLM_BIND}" "${LITELLM_PORT}" "${waited}" "${LOG_FILE}"
    ais_stop_pid "${SERVICE_NAME}" 5
    exit 1
  fi
else
  ais_report_start_failure "${ais_start_rc}" "LiteLLM" \
    "${LITELLM_BIND}" "${LITELLM_PORT}" 90 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

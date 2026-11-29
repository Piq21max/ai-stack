#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE NATIF DE COMFYUI (génération d'images, PyTorch MPS)
#  Fichier : ~/ai-stack/scripts/start-comfyui.sh
# =============================================================================
#
#  POURQUOI EN NATIF
#  -----------------
#  ComfyUI s'appuie sur PyTorch avec le backend MPS (Metal Performance
#  Shaders). MPS n'existe QUE sur macOS natif : dans un conteneur Linux, la
#  seule option serait le CPU. Une image qui prend 20 secondes sur le GPU du
#  M4 Pro en prendrait plusieurs minutes.
#
#  POURQUOI « À LA DEMANDE » ET NON EN PERMANENCE
#  ---------------------------------------------
#  ComfyUI charge les poids d'un modèle de diffusion (5 à 25 Go selon le
#  modèle et la précision) et les conserve. En mémoire unifiée, c'est autant
#  de moins pour les LLM. Le démarrer à la demande, et l'arrêter après usage,
#  est la clé de la stratégie « zero-waste ».
#      ai-manager.sh start comfyui
#      ai-manager.sh stop comfyui
#
#  ARBITRAGE MÉMOIRE RECOMMANDÉ
#  ----------------------------
#  Avant une session d'images, basculez sur le profil dédié :
#      ai-manager.sh profile image
#  Il décharge les LLM d'Ollama et ajuste le plafond Metal.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="comfyui"

ais_assert_macos_arm
ais_require_vars COMFYUI_SRC COMFYUI_VENV COMFYUI_PORT COMFYUI_BIND

[ -f "${COMFYUI_SRC}/main.py" ] || ais_die 78 \
  "ComfyUI absent de ${COMFYUI_SRC}
       → ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"
[ -x "${COMFYUI_VENV}/bin/python" ] || ais_die 78 \
  "Environnement Python absent : ${COMFYUI_VENV}"

if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "ComfyUI tourne déjà (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

if ais_port_open "${COMFYUI_BIND}" "${COMFYUI_PORT}"; then
  ais_die 1 "Le port ${COMFYUI_BIND}:${COMFYUI_PORT} est déjà occupé."
fi

mkdir -p "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}" \
         "${COMFYUI_HOME}/models" "${COMFYUI_HOME}/input" "${COMFYUI_HOME}/output"
readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

# -----------------------------------------------------------------------------
#  ENVIRONNEMENT PYTORCH / METAL
# -----------------------------------------------------------------------------

# Toutes les opérations PyTorch ne sont pas encore implémentées pour MPS.
# Sans ce fallback, l'opération manquante lève une exception et la génération
# est perdue. Avec, elle s'exécute sur CPU : plus lent, mais le résultat sort.
export PYTORCH_ENABLE_MPS_FALLBACK

# Ratio de mémoire GPU « haute priorité » que PyTorch peut réserver.
# 0.0 = pas de plafond imposé par PyTorch → c'est le plafond Metal global
# (iogpu.wired_limit_mb, voir ai-manager.sh vram) qui fait autorité. On évite
# ainsi deux limites concurrentes qui se contredisent.
export PYTORCH_MPS_HIGH_WATERMARK_RATIO

# Les poids, entrées et sorties vivent dans l'arborescence centralisée, pas
# dans le dépôt cloné : mettre à jour ComfyUI ne touche jamais aux données.
ais_info "Démarrage de ComfyUI sur ${COMFYUI_BIND}:${COMFYUI_PORT}"
ais_debug "  sources : ${COMFYUI_SRC}"
ais_debug "  données : ${COMFYUI_HOME}"
ais_debug "  journal : ${LOG_FILE}"

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
#  Options ComfyUI notables :
#    --listen / --port    : adresse d'écoute (loopback strict)
#    --output-directory   : images générées, hors du dépôt git
#    --input-directory    : images sources
#    --disable-auto-launch: n'ouvre pas de navigateur (on est peut-être en SSH)
#    --dont-print-server  : bannière moins verbeuse dans le journal
#
#  `cd` dans le dépôt : ComfyUI résout certains chemins relativement au
#  répertoire courant. On l'exécute dans un sous-shell pour ne pas modifier le
#  répertoire de travail du script.
(
  cd "${COMFYUI_SRC}" || exit 1
  nohup "${COMFYUI_VENV}/bin/python" main.py \
    --listen "${COMFYUI_BIND}" \
    --port "${COMFYUI_PORT}" \
    --output-directory "${COMFYUI_HOME}/output" \
    --input-directory "${COMFYUI_HOME}/input" \
    --disable-auto-launch \
    --dont-print-server \
    >>"${LOG_FILE}" 2>&1 &
  printf '%s\n' "$!" > "${PID_FILE}"
)

# -----------------------------------------------------------------------------
#  VÉRIFICATION D'AMORÇAGE
# -----------------------------------------------------------------------------
#  ComfyUI scanne ses nœuds personnalisés et importe torch au démarrage : sur
#  un premier lancement, cela peut dépasser une minute.
#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 120 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${COMFYUI_BIND}" "${COMFYUI_PORT}" 120 "$(cat "${PID_FILE}")" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  ais_ok "ComfyUI opérationnel — PID $(cat "${PID_FILE}") — http://${COMFYUI_BIND}:${COMFYUI_PORT}"
  ais_warn "Pensez à l'arrêter après usage :  ai-manager.sh stop comfyui"
else
  ais_report_start_failure "${ais_start_rc}" "ComfyUI" \
    "${COMFYUI_BIND}" "${COMFYUI_PORT}" 120 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

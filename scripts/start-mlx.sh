#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE NATIF DU SERVEUR MLX LM
#  Fichier : ~/ai-stack/scripts/start-mlx.sh
# =============================================================================
#
#  CE QU'EST MLX
#  -------------
#  MLX est le framework de calcul d'Apple, conçu pour la mémoire unifiée : il
#  n'y a ni copie CPU→GPU, ni transfert PCIe (il n'y a pas de PCIe). À
#  quantification équivalente, MLX est souvent plus rapide qu'Ollama sur
#  Apple Silicon, et gère des quantifications que llama.cpp n'a pas (2 bits,
#  quantification par groupe apprise…).
#
#  POURQUOI LES DEUX (OLLAMA *ET* MLX)
#  -----------------------------------
#    * Ollama = confort : catalogue, `pull`, gestion de modèles, stabilité.
#    * MLX    = performance et modèles au format Apple natif.
#    * Redondance : si Ollama tombe, LiteLLM bascule sur `mlx-fast` (local,
#      gratuit) AVANT d'escalader vers le cloud payant.
#
#  ⚠ CONFLIT DE PORT À CONNAÎTRE
#  -----------------------------
#  `mlx_lm.server` écoute sur 8080 PAR DÉFAUT — exactement le port d'Open
#  WebUI. On force donc MLX_PORT=8081 dans .env. Ne revenez pas à 8080.
#
#  MODE « À LA DEMANDE »
#  ---------------------
#  MLX_ENABLED=false par défaut : le serveur charge un modèle entier en
#  mémoire et l'y garde. On le démarre pour une session, on l'arrête après.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="mlx"

ais_assert_macos_arm
#  MLX_MAX_TOKENS figure ici alors qu'elle n'est utilisée que soixante
#  lignes plus bas : sans elle, `set -u` interrompt le script sur
#  « MLX_MAX_TOKENS: unbound variable » — exact, mais inexploitable pour
#  qui n'a pas le script sous les yeux. ais_require_vars nomme la clé et
#  renvoie vers .env.example. Le contrôle n°17 de verify-coherence.py
#  vérifie désormais mécaniquement que rien n'est lu sans être déclaré.
ais_require_vars MLX_VENV MLX_PORT MLX_BIND MLX_DEFAULT_MODEL MLX_HF_HOME \
                 MLX_MAX_TOKENS

[ -x "${MLX_VENV}/bin/mlx_lm.server" ] || ais_die 78 \
  "mlx-lm absent de ${MLX_VENV}
       → ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"

if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "MLX tourne déjà (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

if ais_port_open "${MLX_BIND}" "${MLX_PORT}"; then
  ais_die 1 "Le port ${MLX_BIND}:${MLX_PORT} est déjà occupé.
       Rappel : 8080 est réservé à Open WebUI, MLX doit rester sur 8081."
fi

mkdir -p "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}" "${MLX_HF_HOME}"
readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

# -----------------------------------------------------------------------------
#  CACHE HUGGING FACE CENTRALISÉ
# -----------------------------------------------------------------------------
#  Par défaut, les poids atterrissent dans ~/.cache/huggingface, hors de
#  l'arborescence. On redirige : un seul répertoire à sauvegarder ou à purger.
#  HF_HOME couvre le cache moderne ; HF_HUB_CACHE le précise explicitement.
export HF_HOME="${MLX_HF_HOME}"
export HF_HUB_CACHE="${MLX_HF_HOME}/hub"

# Modèle chargé au démarrage. Un premier lancement télécharge plusieurs Go :
# le message ci-dessous évite de croire à un blocage.
MLX_MODEL="${1:-${MLX_DEFAULT_MODEL}}"

ais_info "Démarrage de MLX LM sur ${MLX_BIND}:${MLX_PORT}"
ais_info "  modèle : ${MLX_MODEL}"
ais_info "  (premier lancement : téléchargement possible de plusieurs Go)"
ais_debug "  cache HF : ${HF_HOME}"
ais_debug "  journal  : ${LOG_FILE}"

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
#  --max-tokens : plafond de génération. Évite qu'un modèle parte en boucle
#                 et sature la mémoire de contexte.
nohup "${MLX_VENV}/bin/mlx_lm.server" \
  --model "${MLX_MODEL}" \
  --host "${MLX_BIND}" \
  --port "${MLX_PORT}" \
  --max-tokens "${MLX_MAX_TOKENS}" \
  >>"${LOG_FILE}" 2>&1 &
MLX_PID=$!

printf '%s\n' "${MLX_PID}" > "${PID_FILE}"

# Délai large : téléchargement éventuel + chargement des poids en mémoire.
#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 300 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${MLX_BIND}" "${MLX_PORT}" 300 "${MLX_PID}" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  ais_ok "MLX opérationnel — PID ${MLX_PID} — http://${MLX_BIND}:${MLX_PORT}/v1"
  ais_warn "Pensez à l'arrêter après usage :  ai-manager.sh stop mlx"
else
  ais_report_start_failure "${ais_start_rc}" "MLX" \
    "${MLX_BIND}" "${MLX_PORT}" 300 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

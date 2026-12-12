#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE DU SERVICE AUDIO (mlx-audio : STT + TTS sur Metal)
#  Fichier : ~/ai-stack/scripts/start-audio.sh
# =============================================================================
#
#  CE QU'IL APPORTE À LA STACK
#  ---------------------------
#  La modalité audio, dans les DEUX sens, avec un seul processus :
#
#      POST /v1/audio/transcriptions   audio → texte  (Whisper, Parakeet…)
#      POST /v1/audio/speech           texte → audio  (Kokoro, Qwen3-TTS…)
#
#  POURQUOI mlx-audio ET PAS whisper.cpp
#  -------------------------------------
#  Trois raisons, dans l'ordre d'importance :
#
#    1. API OPENAI NATIVE. whisper.cpp expose `/inference`, un endpoint qui
#       lui est propre : il aurait fallu écrire et maintenir un adaptateur
#       pour que LiteLLM, Open WebUI et les agents puissent l'appeler.
#       mlx-audio parle directement le protocole que toute la stack utilise
#       déjà — l'audio n'est donc PAS un cas particulier dans l'architecture.
#
#    2. BIDIRECTIONNEL. whisper.cpp ne fait que transcrire. Il aurait fallu un
#       second service pour la synthèse, donc deux processus, deux ports, deux
#       cycles de vie. Un seul service bidirectionnel vaut mieux que deux
#       moitiés à recoller.
#
#    3. NATIF MLX. Comme MLX LM, il exploite la mémoire unifiée sans copie.
#       Un whisper conteneurisé tournerait sur CPU, donc 10 à 20 fois plus
#       lentement.
#
#  ⚠ CONFLIT DE PORT
#  -----------------
#  mlx-audio écoute sur 8000 par défaut. On force AUDIO_PORT=8083 pour
#  l'aligner sur le bloc des moteurs natifs (8081 MLX LM, 8082 rerank,
#  8083 audio) et garder une carte des ports lisible.
#
#  MODE « À LA DEMANDE »
#  ---------------------
#  Le service charge les poids STT et TTS en mémoire unifiée. On le démarre
#  pour une session de travail audio, on l'arrête après.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="audio"

ais_assert_macos_arm
ais_require_vars AUDIO_VENV AUDIO_PORT AUDIO_BIND AUDIO_HF_HOME \
                 AUDIO_STT_MODEL AUDIO_TTS_MODEL

[ -x "${AUDIO_VENV}/bin/python" ] || ais_die 78 \
  "mlx-audio absent de ${AUDIO_VENV}
       → ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"

# ffmpeg est requis pour normaliser les formats d'entrée (m4a, mp3, ogg…).
# Sans lui, seul le WAV brut passe — et c'est rarement ce qu'on a sous la main.
ais_has ffmpeg || ais_warn "ffmpeg absent : seuls les WAV seront transcrits.
       → brew install ffmpeg"

if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "Service audio déjà démarré (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

if ais_port_open "${AUDIO_BIND}" "${AUDIO_PORT}"; then
  ais_die 1 "Le port ${AUDIO_BIND}:${AUDIO_PORT} est déjà occupé."
fi

mkdir -p "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}" "${AUDIO_HF_HOME}"
readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

# -----------------------------------------------------------------------------
#  CACHE DE POIDS CENTRALISÉ
# -----------------------------------------------------------------------------
export HF_HOME="${AUDIO_HF_HOME}"
export HF_HUB_CACHE="${AUDIO_HF_HOME}/hub"

ais_info "Démarrage du service audio sur ${AUDIO_BIND}:${AUDIO_PORT}"
ais_info "  transcription : ${AUDIO_STT_MODEL}"
ais_info "  synthèse      : ${AUDIO_TTS_MODEL}"
ais_info "  (premier lancement : téléchargement possible de plusieurs Go)"
ais_debug "  cache HF : ${HF_HOME}"

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
#  On lance le module `mlx_audio.server` via l'interpréteur du venv plutôt que
#  l'exécutable de console : c'est la forme la plus stable quand le nom du
#  point d'entrée change d'une version à l'autre.
#
#  ⚠ L'adresse d'écoute est EXPLICITE. Le défaut du projet amont est 0.0.0.0,
#    ce qui exposerait la transcription de vos enregistrements au réseau local.
#  --allowed-origins : mlx-audio accepte « * » par défaut, ce qui laisse
#    n'importe quelle page web ouverte sur la machine interroger le service et
#    lire ses réponses. Aucun navigateur n'a à l'appeler : loopback seulement.
#  --log-dir : sans lui, mlx-audio écrit ses journaux dans « ./logs » du
#    RÉPERTOIRE COURANT — c'est-à-dire là où l'on se trouvait en tapant la
#    commande, hors de l'arborescence et hors de la rotation newsyslog.
nohup "${AUDIO_VENV}/bin/python" -m mlx_audio.server \
  --host "${AUDIO_BIND}" \
  --port "${AUDIO_PORT}" \
  --allowed-origins "${AUDIO_ALLOWED_ORIGINS}" \
  --log-dir "${AI_STACK_LOGS}/${SERVICE_NAME}" \
  >>"${LOG_FILE}" 2>&1 &
AUDIO_PID=$!

printf '%s\n' "${AUDIO_PID}" > "${PID_FILE}"

# Délai large : téléchargement éventuel des deux modèles au premier lancement.
#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 300 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${AUDIO_BIND}" "${AUDIO_PORT}" 300 "${AUDIO_PID}" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  ais_ok "Service audio opérationnel — PID ${AUDIO_PID} — http://${AUDIO_BIND}:${AUDIO_PORT}/v1"
  cat <<AIDE

  DEUX SENS, UNE SEULE PORTE — les deux passent par LiteLLM :

    Transcrire            curl -s http://${LOOPBACK_ADDR}:${LITELLM_PORT}/v1/audio/transcriptions \\
                            -H "Authorization: Bearer \$LITELLM_KEY_CHAT" \\
                            -F model=local-stt -F file=@reunion.m4a

    Lire à voix haute     curl -s http://${LOOPBACK_ADDR}:${LITELLM_PORT}/v1/audio/speech \\
                            -H "Authorization: Bearer \$LITELLM_KEY_CHAT" \\
                            -H 'Content-Type: application/json' \\
                            -d '{"model":"local-tts","input":"Bonjour","voice":"${AUDIO_TTS_VOICE}"}' \\
                            --output reponse.wav

  Pensez à l'arrêter après usage :  ai-manager.sh stop audio

AIDE
else
  ais_report_start_failure "${ais_start_rc}" "Le service audio" \
    "${AUDIO_BIND}" "${AUDIO_PORT}" 300 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE DU SERVEUR DE RERANKING (llama.cpp sur Metal)
#  Fichier : ~/ai-stack/scripts/start-rerank.sh
# =============================================================================
#
#  POURQUOI UN RERANKER SÉPARÉ
#  ---------------------------
#  Un pipeline RAG a deux étages de sélection :
#
#    1. RECHERCHE VECTORIELLE (bi-encodeur, ex. bge-m3)
#       Le document et la question sont vectorisés SÉPARÉMENT, puis comparés
#       par similarité cosinus. C'est rapide (les vecteurs de documents sont
#       pré-calculés) mais grossier : le modèle n'a jamais « vu » la question
#       et le passage ensemble.
#
#    2. RERANKING (cross-encodeur, ex. bge-reranker-v2-m3)
#       La paire (question, passage) est passée ENSEMBLE dans le modèle, qui
#       produit un score de pertinence. Bien plus précis, mais impossible à
#       pré-calculer : il faut un passage par candidat.
#
#  Stratégie : récupérer large en vectoriel (top 30-50), puis reranker pour ne
#  garder que le top 4-6 réellement pertinent. C'est le meilleur rapport
#  qualité/effort de tout le pipeline RAG — souvent plus rentable que de
#  passer à un modèle de génération plus gros.
#
#  POURQUOI LLAMA.CPP ET PAS OLLAMA
#  --------------------------------
#  Ollama n'expose pas d'endpoint /rerank. llama.cpp, si : `llama-server` avec
#  l'option --reranking sert un cross-encodeur GGUF, accéléré Metal, avec une
#  empreinte mémoire très faible (le modèle bge-reranker-v2-m3 en Q8 pèse
#  moins de 700 Mo).
#
#  VALIDATION APRÈS INSTALLATION
#  -----------------------------
#      ai-manager.sh doctor rerank
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="rerank"

ais_assert_macos_arm
ais_require_cmd llama-server "Installez-le :  brew install llama.cpp"
ais_require_vars RERANK_MODEL_PATH RERANK_PORT RERANK_BIND RERANK_CTX_SIZE RERANK_NGL

[ -f "${RERANK_MODEL_PATH}" ] || ais_die 78 \
  "Modèle de reranking introuvable : ${RERANK_MODEL_PATH}
       Téléchargez un cross-encodeur GGUF, par exemple :
         mkdir -p \"\$(dirname \"${RERANK_MODEL_PATH}\")\"
         curl -L -o \"${RERANK_MODEL_PATH}\" <URL_DU_GGUF>
       (le nom attendu est défini par RERANK_MODEL_PATH dans .env)"

if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "Reranker déjà démarré (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

if ais_port_open "${RERANK_BIND}" "${RERANK_PORT}"; then
  ais_die 1 "Le port ${RERANK_BIND}:${RERANK_PORT} est déjà occupé."
fi

mkdir -p "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}"
readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

#  ⚠ `--log-disable` A ÉTÉ RETIRÉ EN v1.8, ET `--no-webui` AJOUTÉ.
#    · --log-disable coupait TOUTE sortie de llama-server. En cas d'échec au
#      démarrage (modèle introuvable, GGUF incompatible, Metal indisponible),
#      ais_report_start_failure renvoyait vers ${LOG_FILE}… qui était vide.
#      Un journal qu'on désigne comme source de diagnostic doit contenir le
#      diagnostic ; newsyslog en borne la taille.
#    · llama-server sert par défaut une interface web de conversation sur le
#      même port. Elle n'a aucun usage pour un reranker et élargit la surface :
#      on la coupe.
ais_info "Démarrage du reranker sur ${RERANK_BIND}:${RERANK_PORT}"
ais_debug "  modèle  : ${RERANK_MODEL_PATH}"
ais_debug "  couches GPU (ngl) : ${RERANK_NGL}"

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
#  --reranking     : active l'endpoint POST /rerank (mode cross-encodeur)
#  --n-gpu-layers  : 99 = toutes les couches sur le GPU Metal
#  --ctx-size      : longueur maximale d'une paire (question + passage)
#  --pooling rank  : requis par llama.cpp pour un modèle de reranking
nohup llama-server \
  --model "${RERANK_MODEL_PATH}" \
  --host "${RERANK_BIND}" \
  --port "${RERANK_PORT}" \
  --reranking \
  --pooling rank \
  --ctx-size "${RERANK_CTX_SIZE}" \
  --n-gpu-layers "${RERANK_NGL}" \
  --no-webui \
  >>"${LOG_FILE}" 2>&1 &
RERANK_PID=$!

printf '%s\n' "${RERANK_PID}" > "${PID_FILE}"

#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 60 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${RERANK_BIND}" "${RERANK_PORT}" 60 "${RERANK_PID}" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  ais_ok "Reranker opérationnel — PID ${RERANK_PID} — http://${RERANK_BIND}:${RERANK_PORT}"
else
  ais_report_start_failure "${ais_start_rc}" "Le reranker" \
    "${RERANK_BIND}" "${RERANK_PORT}" 60 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

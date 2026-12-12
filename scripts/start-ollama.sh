#!/usr/bin/env bash
# =============================================================================
#  ai-stack — DÉMARRAGE NATIF D'OLLAMA
#  Fichier : ~/ai-stack/scripts/start-ollama.sh
# =============================================================================
#
#  POURQUOI EN NATIF (BARE-METAL) ET PAS EN CONTENEUR
#  --------------------------------------------------
#  Sur Apple Silicon, un conteneur s'exécute dans une VM Linux (Colima/Lima).
#  Cette VM ne voit ni le GPU Metal, ni le Neural Engine, ni la mémoire
#  unifiée : elle ne dispose que de vCPU. Ollama conteneurisé sur Mac tourne
#  donc en pur CPU, soit typiquement 10 à 30 fois plus lentement.
#  → L'inférence reste en natif. Les conteneurs sont réservés aux services
#    applicatifs (voir compose/compose.yml).
#
#  POURQUOI CE SCRIPT PLUTÔT QUE L'APPLICATION OLLAMA.APP
#  -----------------------------------------------------
#  L'application de barre de menus est lancée par launchd avec un
#  environnement minimal : elle ne lit NI ~/.zshrc NI ~/.bashrc, et donc
#  aucune de nos variables. On lance le binaire nous-mêmes, avec un
#  environnement explicite et reproductible.
#  (L'alternative Apple serait `launchctl setenv`, mais elle pollue
#  l'environnement de TOUTES les applications de la session.)
#
#  APPEL
#  -----
#      ai-manager.sh start ollama      (recommandé)
#      ~/ai-stack/scripts/start-ollama.sh
#  Ou automatiquement au login, via conf/launchd/com.aistack.ollama.plist
# =============================================================================

# -----------------------------------------------------------------------------
#  MODE STRICT
# -----------------------------------------------------------------------------
#  -e            : arrêt immédiat sur une commande en échec
#  -u            : une variable non définie est une erreur (attrape les fautes
#                  de frappe dans les noms de variables)
#  -o pipefail   : le code de retour d'un pipeline est celui de la première
#                  commande en échec, pas de la dernière
set -euo pipefail

# -----------------------------------------------------------------------------
#  LOCALISATION DE LA RACINE
# -----------------------------------------------------------------------------
#  On ne suppose JAMAIS le répertoire de travail : launchd démarre les
#  processus dans `/`. On déduit la racine depuis l'emplacement du script.
#  `cd -P` résout les liens symboliques → chemin canonique.
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

# Nom logique du service (fichier PID, fichier de log, étiquettes).
readonly SERVICE_NAME="ollama"

# -----------------------------------------------------------------------------
#  PRÉ-REQUIS
# -----------------------------------------------------------------------------
ais_assert_macos_arm
ais_require_cmd ollama "Installez-le :  brew install ollama"
ais_require_vars OLLAMA_HOST OLLAMA_MODELS AI_STACK_LOGS AI_STACK_PID_DIR

# Idempotence : si le service tourne déjà, on ne fait rien et on sort en
# succès. Indispensable pour que `ai-manager.sh start all` soit rejouable.
if ais_is_running "${SERVICE_NAME}"; then
  ais_ok "Ollama tourne déjà (PID $(ais_pid_of "${SERVICE_NAME}"))"
  exit 0
fi

# Détection d'une instance concurrente non gérée par nous (Ollama.app, ou un
# `ollama serve` lancé à la main dans un terminal). Deux serveurs sur le même
# port, c'est un échec de bind au mieux, deux copies du modèle en mémoire au pire.
if ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}"; then
  ais_die 1 "Le port ${OLLAMA_BIND}:${OLLAMA_PORT} est déjà occupé.
       Une autre instance d'Ollama tourne probablement (Ollama.app ?).
       Quittez-la depuis la barre de menus, ou :  pkill -f 'ollama serve'"
fi

# -----------------------------------------------------------------------------
#  PRÉPARATION DES RÉPERTOIRES
# -----------------------------------------------------------------------------
#  Toute l'arborescence est centralisée sous AI_STACK_ROOT : les poids ne vont
#  PAS dans ~/.ollama. Bénéfice concret : un seul répertoire à exclure de
#  Time Machine (les poids sont retéléchargeables et pèsent des centaines de
#  gigaoctets), et un seul répertoire à sauvegarder pour tout le reste.
mkdir -p "${OLLAMA_MODELS}" "${AI_STACK_LOGS}/${SERVICE_NAME}" "${AI_STACK_PID_DIR}"

readonly LOG_FILE="${AI_STACK_LOGS}/${SERVICE_NAME}/${SERVICE_NAME}.log"
readonly PID_FILE="${AI_STACK_PID_DIR}/${SERVICE_NAME}.pid"

# -----------------------------------------------------------------------------
#  ENVIRONNEMENT D'EXÉCUTION D'OLLAMA
# -----------------------------------------------------------------------------
#  Chaque variable est exportée explicitement : Ollama ne lit aucun fichier de
#  configuration, tout passe par l'environnement du processus.
#  Les valeurs proviennent de .env — aucune n'est écrite en dur ici.

# Adresse et port d'écoute. Format « ip:port ».
# 127.0.0.1 : strictement local. Les conteneurs y accèdent via le pont
# host.docker.internal, jamais par le réseau.
export OLLAMA_HOST

# Emplacement des poids (blobs + manifestes).
export OLLAMA_MODELS

# Durée de résidence d'un modèle en mémoire après le dernier appel.
# Arbitrage « zero-waste » : trop court → on repaye le chargement (plusieurs
# secondes pour un 32B) ; trop long → des dizaines de Go restent immobilisés
# alors que ComfyUI ou un autre modèle en aurait besoin.
export OLLAMA_KEEP_ALIVE

# Nombre maximal de modèles simultanément résidents.
# 1 = garantie anti-OOM. Sur mémoire unifiée, deux gros modèles chargés en
# même temps provoquent du swap, et le swap sur un modèle d'inférence
# s'observe comme un effondrement brutal du débit (÷20 ou pire).
export OLLAMA_MAX_LOADED_MODELS

# Requêtes traitées en parallèle par modèle. Chaque requête concurrente a son
# propre cache KV : doubler cette valeur double la mémoire de contexte.
export OLLAMA_NUM_PARALLEL

# Taille de la file d'attente avant renvoi d'un 503.
export OLLAMA_MAX_QUEUE

# Flash Attention : algorithme d'attention économe en mémoire. Sur Metal, il
# réduit nettement l'empreinte du cache KV à contexte égal.
export OLLAMA_FLASH_ATTENTION

# Quantification du cache KV (f16 par défaut). `q8_0` divise environ par deux
# la mémoire de contexte pour une dégradation de qualité négligeable.
# ⚠ Nécessite OLLAMA_FLASH_ATTENTION=1.
export OLLAMA_KV_CACHE_TYPE

# Fenêtre de contexte par défaut, si le client n'en impose pas.
export OLLAMA_CONTEXT_LENGTH

# Origines autorisées pour les requêtes navigateur (CORS). On reste sur le
# loopback : aucun navigateur ne doit parler directement à Ollama — tout passe
# par LiteLLM.
export OLLAMA_ORIGINS

# Pas d'inférence distante par Ollama lui-même (modèles « :cloud ») : elle
# sortirait de la machine par la voie « locale », comptée à 0 $ par LiteLLM.
# Voir .env.example, OLLAMA_NO_CLOUD.
export OLLAMA_NO_CLOUD

# -----------------------------------------------------------------------------
#  VERSION MINIMALE D'OLLAMA
# -----------------------------------------------------------------------------
#  ⚠ Le catalogue v1.8 (Qwen3.5 / Qwen3.6) exige Ollama 0.30 ou plus. Homebrew
#    ne fige pas les versions : une machine installée avant 2026 peut avoir un
#    Ollama trop ancien, qui refuse ces modèles au chargement — avec un message
#    sur l'ARCHITECTURE du modèle, pas sur la version d'Ollama. On le dit avant.
ollama_version="$(ollama --version 2>/dev/null | sed -n 's/.*version is \([0-9][0-9.]*\).*/\1/p' | head -n1)"
if [ -n "${ollama_version}" ]; then
  if ! printf '%s\n%s\n' "${OLLAMA_MIN_VERSION}" "${ollama_version}" | sort -V -C 2>/dev/null; then
    ais_warn "Ollama ${ollama_version} est antérieur à ${OLLAMA_MIN_VERSION} : les modèles
       Qwen3.5 / Qwen3.6 du catalogue refuseront de se charger.
       → ai-manager.sh update ollama"
  fi
fi

# Journalisation détaillée uniquement si le CLI est en mode debug.
if [ "${AI_STACK_LOG_LEVEL:-info}" = "debug" ]; then
  export OLLAMA_DEBUG=1
fi

# -----------------------------------------------------------------------------
#  LANCEMENT
# -----------------------------------------------------------------------------
ais_info "Démarrage d'Ollama sur ${OLLAMA_HOST}"
ais_debug "  modèles      : ${OLLAMA_MODELS}"
ais_debug "  keep-alive   : ${OLLAMA_KEEP_ALIVE}"
ais_debug "  max chargés  : ${OLLAMA_MAX_LOADED_MODELS}"
ais_debug "  cache KV     : ${OLLAMA_KV_CACHE_TYPE} (flash-attn=${OLLAMA_FLASH_ATTENTION})"
ais_debug "  journal      : ${LOG_FILE}"

# `nohup` : le processus survit à la fermeture du terminal.
# `>>` : on APPEND, jamais `>` — sinon chaque redémarrage effacerait
#        l'historique, et newsyslog perdrait le fil de la rotation.
# `2>&1` : stderr fusionné dans le même fichier (Ollama y écrit l'essentiel).
# `&` : arrière-plan ; `$!` capture le PID du processus lancé.
nohup ollama serve >>"${LOG_FILE}" 2>&1 &
OLLAMA_PID=$!

# Le PID est écrit AVANT toute vérification : si le script est interrompu
# maintenant, `ai-manager.sh stop` doit tout de même pouvoir arrêter le
# processus. Un PID sans processus est nettoyé automatiquement par ais_pid_of.
printf '%s\n' "${OLLAMA_PID}" > "${PID_FILE}"

# -----------------------------------------------------------------------------
#  VÉRIFICATION D'AMORÇAGE
# -----------------------------------------------------------------------------
#  Un processus lancé n'est pas un service prêt. On attend que le port réponde
#  réellement, sinon les services démarrés ensuite (LiteLLM) échoueraient sur
#  leur premier appel.
#  ⚠ ON SURVEILLE LE PROCESSUS AUTANT QUE LE PORT.
#    `ais_wait_for_port` seul attendait le délai COMPLET même quand le
#    processus était mort depuis la deuxième seconde — un nom de modèle
#    mal orthographié coûtait 30 s de terminal figé, sans affichage,
#    avant un message d'erreur souvent arrivé après que l'utilisateur ait
#    supposé un blocage et interrompu au clavier.
#    `ais_wait_for_service` rend 2 dès la disparition du PID.
ais_start_rc=0
ais_wait_for_service "${OLLAMA_BIND}" "${OLLAMA_PORT}" 30 "${OLLAMA_PID}" || ais_start_rc=$?
if [ "${ais_start_rc}" -eq 0 ]; then
  ais_ok "Ollama opérationnel — PID ${OLLAMA_PID} — http://${OLLAMA_HOST}"
else
  ais_report_start_failure "${ais_start_rc}" "Ollama" \
    "${OLLAMA_BIND}" "${OLLAMA_PORT}" 30 "${LOG_FILE}"
  ais_stop_pid "${SERVICE_NAME}" 5
  exit 1
fi

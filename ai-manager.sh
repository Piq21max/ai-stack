#!/usr/bin/env bash
# =============================================================================
#
#      █████╗ ██╗      ███╗   ███╗ █████╗ ███╗   ██╗ █████╗  ██████╗ ███████╗██████╗
#     ██╔══██╗██║      ████╗ ████║██╔══██╗████╗  ██║██╔══██╗██╔════╝ ██╔════╝██╔══██╗
#     ███████║██║█████╗██╔████╔██║███████║██╔██╗ ██║███████║██║  ███╗█████╗  ██████╔╝
#     ██╔══██║██║╚════╝██║╚██╔╝██║██╔══██║██║╚██╗██║██╔══██║██║   ██║██╔══╝  ██╔══██╗
#     ██║  ██║██║      ██║ ╚═╝ ██║██║  ██║██║ ╚████║██║  ██║╚██████╔╝███████╗██║  ██║
#     ╚═╝  ╚═╝╚═╝      ╚═╝     ╚═╝╚═╝  ╚═╝╚═╝  ╚═══╝╚═╝  ╚═╝ ╚═════╝ ╚══════╝╚═╝  ╚═╝
#
#  TOUR DE CONTRÔLE UNIQUE DE LA STACK IA LOCALE
#  Fichier : ~/ai-stack/ai-manager.sh
# =============================================================================
#
#  RAISON D'ÊTRE
#  -------------
#  Cette stack mélange trois modes d'exécution : des processus natifs (Ollama,
#  LiteLLM, MLX, ComfyUI, llama.cpp), des conteneurs (Open WebUI, AnythingLLM,
#  Qdrant, Postgres, Valkey, n8n, SearXNG) et des tâches launchd. Sans point
#  d'entrée unique, l'administrateur doit jongler entre `docker compose`,
#  `launchctl`, `brew`, `sysctl`, `ollama` et `kill`. Ce script les unifie.
#
#  PRINCIPES DE CONCEPTION
#  -----------------------
#   1. AUCUNE VALEUR EN DUR. Tout vient de ~/ai-stack/.env.
#   2. IDEMPOTENCE. `start` sur un service déjà démarré n'est pas une erreur.
#   3. ÉCHEC BRUYANT. Une dépendance manquante est signalée avec la commande
#      exacte qui la répare, jamais par un plantage silencieux.
#   4. AUCUNE DESTRUCTION SANS CONFIRMATION. Toute commande qui efface des
#      données demande confirmation (contournable par --yes pour l'automation).
#   5. BASH, PAS ZSH. Portabilité vers launchd, cron et Linux.
#
#  POURQUOI BASH 3.2 EST LA CIBLE
#  ------------------------------
#  macOS livre Bash 3.2 (/bin/bash) pour des raisons de licence (Bash 4+ est
#  en GPLv3). Ce script évite donc les tableaux associatifs (`declare -A`), la
#  conversion de casse (`${var,,}`) et `readarray`. Il fonctionne aussi bien
#  avec le Bash 5 de Homebrew.
#
#  USAGE
#  -----
#      ./ai-manager.sh help
#      ./ai-manager.sh status
#      ./ai-manager.sh start all
#
#  Installez un lien symbolique pour l'appeler de partout :
#      ln -sf ~/ai-stack/ai-manager.sh /usr/local/bin/ai
#      ai status
#
# =============================================================================

# -----------------------------------------------------------------------------
#  MODE STRICT
# -----------------------------------------------------------------------------
#  -e  arrêt sur erreur          -u  variable non définie = erreur
#  -o pipefail  code de retour d'un pipeline = premier échec
set -euo pipefail

# Séparateur de champs restreint à la nouvelle ligne et à la tabulation.
# Par défaut, IFS contient l'espace : un chemin contenant un espace serait
# découpé en deux arguments. C'est LA source classique de bugs en Bash.
IFS=$'\n\t'

# -----------------------------------------------------------------------------
#  IDENTITÉ ET LOCALISATION
# -----------------------------------------------------------------------------
readonly AI_MANAGER_VERSION="1.8.0"

# Racine déduite de l'emplacement RÉEL du script, en suivant les liens
# symboliques : le lien /usr/local/bin/ai doit fonctionner comme l'appel direct.
_resolve_self() {
  local src="${BASH_SOURCE[0]}" dir
  while [ -L "${src}" ]; do
    dir="$(cd -P "$(dirname "${src}")" && pwd)"
    src="$(readlink "${src}")"
    # Un lien relatif se résout par rapport au répertoire du lien.
    case "${src}" in
      /*) : ;;
      *) src="${dir}/${src}" ;;
    esac
  done
  cd -P "$(dirname "${src}")" && pwd
}

# --- Pré-lecture de --root, AVANT tout chargement ---------------------------
#
#  ⚠ L'ORDRE COMPTE, ET IL N'EST PAS INTUITIF.
#  `--root` était traité dans main(), c'est-à-dire APRÈS le chargement de
#  bin/lib/common.sh et de .env — tous deux localisés via AI_STACK_ROOT. La
#  variable était donc bien exportée, mais trop tard : l'option n'avait aucun
#  effet sur ce qu'elle est censée déplacer. Une stack située ailleurs
#  chargeait la configuration de celle du script.
#
#  On balaie donc les arguments ici, sans les consommer : main() les reverra
#  et fera son propre traitement. Ce double passage est délibéré — c'est le
#  prix d'une option qui doit agir avant que quoi que ce soit ne soit lu.
_prescan_root() {
  local prev=""
  for arg in "$@"; do
    if [ "${prev}" = "--root" ]; then printf '%s' "${arg}"; return 0; fi
    prev="${arg}"
  done
  return 1
}
_cli_root="$(_prescan_root "$@" || true)"

if [ -n "${_cli_root}" ]; then
  AI_STACK_ROOT="${_cli_root}"
else
  AI_STACK_ROOT="${AI_STACK_ROOT:-$(_resolve_self)}"
fi
export AI_STACK_ROOT
unset _cli_root

# -----------------------------------------------------------------------------
#  CHARGEMENT DE LA BIBLIOTHÈQUE ET DE L'ENVIRONNEMENT
# -----------------------------------------------------------------------------
if [ ! -f "${AI_STACK_ROOT}/bin/lib/common.sh" ]; then
  printf 'ERREUR : bibliothèque introuvable (%s/bin/lib/common.sh).\n' "${AI_STACK_ROOT}" >&2
  printf 'AI_STACK_ROOT est-il correct ?\n' >&2
  exit 78
fi
# shellcheck source=bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"

# `secrets init` doit pouvoir tourner AVANT que .env existe : on charge
# l'environnement de façon conditionnelle, et les commandes qui en ont besoin
# le vérifient elles-mêmes.
if [ -f "${AI_STACK_ROOT}/.env" ]; then
  ais_load_env "${AI_STACK_ROOT}/.env"
fi

# -----------------------------------------------------------------------------
#  CATALOGUE DES SERVICES
# -----------------------------------------------------------------------------
#  Bash 3.2 n'a pas de tableau associatif : on décrit chaque service par une
#  ligne « nom|type|script|port_var|bind_var|description ».
#  type ∈ { native, container, runtime }
#
#  Ce catalogue est la SOURCE UNIQUE consultée par start/stop/status : ajouter
#  un service, c'est ajouter une ligne ici et rien d'autre.
readonly AIS_SERVICE_CATALOG="\
colima|runtime||||Machine virtuelle Linux hébergeant les conteneurs
ollama|native|start-ollama.sh|OLLAMA_PORT|OLLAMA_BIND|Moteur d'inférence local (LLM + embeddings)
litellm|native|start-litellm.sh|LITELLM_PORT|LITELLM_BIND|Passerelle unique (routage, coûts, secours)
mlx|native|start-mlx.sh|MLX_PORT|MLX_BIND|Serveur MLX (Apple Silicon natif)
rerank|native|start-rerank.sh|RERANK_PORT|RERANK_BIND|Reranker cross-encodeur (llama.cpp/Metal)
audio|native|start-audio.sh|AUDIO_PORT|AUDIO_BIND|Transcription et synthèse vocale (mlx-audio/Metal)
comfyui|native|start-comfyui.sh|COMFYUI_PORT|COMFYUI_BIND|Génération d'images (PyTorch MPS)
open-webui|container||OPENWEBUI_PORT|OPENWEBUI_BIND|Interface de chat — scénario A
librechat|container||LIBRECHAT_PORT|LIBRECHAT_BIND|Interface de chat — scénario B
mongodb|container||||Base de LibreChat (réseau dédié, scénario B)
ai-bus-mcp|container||||Façade MCP du bus pour LibreChat (scénario B)
meilisearch|container||||Recherche de conversations LibreChat (optionnel)
ai-bus|container||AIBUS_PORT|AIBUS_BIND|Bus de capacités : RAG, image, audio, fichiers
anythingllm|container||ANYTHINGLLM_PORT|ANYTHINGLLM_BIND|Gestion documentaire et RAG
qdrant|container||QDRANT_HTTP_PORT||Base vectorielle (réseau interne)
postgres|container||POSTGRES_PORT|LOOPBACK_ADDR|État de LiteLLM (budgets, clés)
valkey|container||VALKEY_PORT|LOOPBACK_ADDR|Cache de réponses LiteLLM (Valkey)
n8n|container||N8N_PORT|N8N_BIND|Orchestrateur de workflows (à la demande)
searxng|container||SEARXNG_PORT|SEARXNG_BIND|Métamoteur de recherche privé (à la demande)"

# Extrait un champ du catalogue pour un service donné.
# Usage : ais_service_field <nom> <index_champ_1_based>
ais_service_field() {
  local name="${1}" field="${2}" line
  line="$(printf '%s\n' "${AIS_SERVICE_CATALOG}" | grep "^${name}|" || true)"
  [ -n "${line}" ] || return 1
  printf '%s' "${line}" | cut -d'|' -f"${field}"
}

ais_service_type()  { ais_service_field "${1}" 2; }
ais_service_script(){ ais_service_field "${1}" 3; }
ais_service_desc()  { ais_service_field "${1}" 6; }

# Port effectif d'un service (résolution indirecte de la variable).
ais_service_port() {
  local var; var="$(ais_service_field "${1}" 4)" || return 1
  [ -n "${var}" ] || return 1
  printf '%s' "${!var:-}"
}

# Adresse d'écoute effective d'un service.
ais_service_bind() {
  local var; var="$(ais_service_field "${1}" 5)" || return 1
  [ -n "${var}" ] || { printf '%s' "${LOOPBACK_ADDR:-127.0.0.1}"; return 0; }
  printf '%s' "${!var:-127.0.0.1}"
}

# GROUPES DE SERVICES (référence documentaire — les boucles ci-dessous
# énumèrent les noms en clair plutôt que d'expanser une variable, car IFS a été
# restreint à \n\t : une expansion non protégée ne serait PAS découpée sur les
# espaces, et la boucle traiterait toute la liste comme un seul nom).
#
#   natifs permanents  : ollama litellm
#   natifs à la demande: mlx rerank audio comfyui
#   conteneurs core    : open-webui ai-bus anythingllm qdrant postgres valkey
#   conteneurs demande : n8n searxng


# =============================================================================
#  BLOC 1 — ENVELOPPE DOCKER COMPOSE
# =============================================================================
#  On n'appelle JAMAIS `docker compose` nu : il faut à chaque fois le bon
#  --project-name, le bon --env-file et le bon --file. Cette fonction les
#  injecte une fois pour toutes.
# =============================================================================

ais_compose() {
  ais_require_cmd docker "Installez le client :  brew install docker docker-compose"

  #  SUPERPOSITION DU SCÉNARIO B.
  #  AI_STACK_UI="librechat" ajoute compose.librechat.yml au jeu de fichiers.
  #  Le fichier de base reste INCHANGÉ dans les deux cas : les six briques
  #  partagées (Qdrant, PostgreSQL, Valkey, le bus, AnythingLLM) sont les mêmes,
  #  et basculer d'un scénario à l'autre ne réécrit rien.
  #  ais_ui_is_b (bin/lib/common.sh) valide AI_STACK_UI au passage : une valeur
  #  inconnue interrompt ICI avec le code 78, au lieu de retomber en silence
  #  sur le scénario A et de rendre les conteneurs de B invisibles à
  #  `logs`, `ps` et `restart`.
  local overlay=()
  if ais_ui_is_b; then
    local f="${AI_STACK_COMPOSE_DIR}/compose.librechat.yml"
    [ -f "${f}" ] || ais_die 66 "AI_STACK_UI=librechat mais ${f} est introuvable.
       La superposition du scénario B fait partie de la livraison : son absence
       signale une arborescence incomplète, pas un choix."
    overlay=(--file "${f}")
  fi

  # `docker compose` (plugin v2) est la seule forme supportée ; `docker-compose`
  # (v1, Python) est en fin de vie et ne gère pas correctement les profils.
  docker compose \
    --project-name "${AI_STACK_PROJECT}" \
    --env-file "${AI_STACK_ROOT}/.env" \
    --file "${AI_STACK_COMPOSE_DIR}/compose.yml" \
    "${overlay[@]+"${overlay[@]}"}" \
    "$@"
}

# -----------------------------------------------------------------------------
#  PROFIL D'INTERFACE — la fonction vit dans bin/lib/common.sh
# -----------------------------------------------------------------------------
#  `ais_ui_profile` et `ais_ui_is_b` sont définies dans bin/lib/common.sh et non
#  ici, parce que backup.sh en a besoin AUSSI (pour savoir s'il doit vidanger
#  MongoDB) et qu'une seconde copie serait une seconde façon de diverger.
#  Le raisonnement complet — pourquoi le CLI compose les profils lui-même, et
#  quels dégâts muets produisait la comparaison manuelle — est commenté là-bas.

# Vrai si le runtime de conteneurs répond.
ais_docker_up() {
  ais_has docker || return 1
  docker info >/dev/null 2>&1
}


# =============================================================================
#  BLOC 2 — CYCLE DE VIE DES SERVICES
# =============================================================================

# --- 2.1  Colima (VM Linux) ---------------------------------------------------
#  Colima est démarré avec des paramètres explicites plutôt qu'un fichier de
#  configuration caché dans ~/.colima : ce qui est lancé est visible ici.
ais_start_colima() {
  ais_require_cmd colima "Installez-le :  brew install colima"

  if colima status --profile "${COLIMA_PROFILE}" >/dev/null 2>&1; then
    ais_ok "Colima « ${COLIMA_PROFILE} » tourne déjà"
    return 0
  fi

  ais_info "Démarrage de Colima « ${COLIMA_PROFILE} » (${COLIMA_CPU} vCPU, ${COLIMA_MEMORY} Go, disque ${COLIMA_DISK} Go)"
  ais_debug "  type de VM : ${COLIMA_VM_TYPE}  |  montage : ${COLIMA_MOUNT_TYPE}  |  Rosetta : ${COLIMA_ROSETTA}"

  # Construction des arguments dans un tableau : c'est la seule façon sûre de
  # passer des arguments contenant potentiellement des espaces.
  local args
  args=(
    start
    --profile "${COLIMA_PROFILE}"
    --cpu "${COLIMA_CPU}"
    --memory "${COLIMA_MEMORY}"
    --disk "${COLIMA_DISK}"
    --vm-type "${COLIMA_VM_TYPE}"
    --mount-type "${COLIMA_MOUNT_TYPE}"
    # Monte l'arborescence de la stack EN ÉCRITURE dans la VM : indispensable
    # pour que les bind mounts de compose.yml fonctionnent.
    --mount "${COLIMA_MOUNT}"
  )
  # Rosetta ne s'active qu'avec vmType=vz. Le drapeau est donc conditionnel.
  if [ "${COLIMA_ROSETTA}" = "true" ] && [ "${COLIMA_VM_TYPE}" = "vz" ]; then
    args+=(--vz-rosetta)
  fi

  colima "${args[@]}" || ais_die 1 "Échec du démarrage de Colima"
  ais_ok "Colima opérationnel"
}

ais_stop_colima() {
  ais_has colima || return 0
  colima status --profile "${COLIMA_PROFILE}" >/dev/null 2>&1 || {
    ais_debug "Colima déjà arrêté"; return 0; }
  ais_info "Arrêt de Colima « ${COLIMA_PROFILE} » (libère ~${COLIMA_MEMORY} Go)"
  colima stop --profile "${COLIMA_PROFILE}"
  ais_ok "Colima arrêté"
}

# --- 2.2  Services natifs -----------------------------------------------------
ais_start_native() {
  local name="${1}" script
  script="$(ais_service_script "${name}")" || ais_die 64 "Service natif inconnu : ${name}"
  [ -n "${script}" ] || ais_die 64 "Aucun script de démarrage pour : ${name}"
  # `bash` explicite plutôt que dépendre du bit exécutable : le script
  # fonctionne même après un `git clone` qui aurait perdu les permissions.
  bash "${AI_STACK_SCRIPTS}/${script}" "${@:2}"
}

ais_stop_native() {
  local name="${1}"
  ais_stop_pid "${name}" 30
}

# --- 2.3  Conteneurs ----------------------------------------------------------
ais_start_containers() {
  local profile="${1:-core}"
  ais_docker_up || ais_start_colima

  #  Le profil `core` ne porte plus d'interface : celle-ci dépend du scénario
  #  choisi (ui-a ou ui-b). On ajoute donc le profil d'interface au profil
  #  demandé — et uniquement quand on démarre `core`, pour que
  #  `start containers ondemand` reste ce qu'il annonce.
  local ui_args=()
  if [ "${profile}" = "core" ]; then
    local ui; ui="$(ais_ui_profile)"
    ui_args=(--profile "${ui}")
    ais_info "Interface : ${AI_STACK_UI:-openwebui}  (profil Compose ${ui})"

    #  Meilisearch n'est demandé que si LibreChat déclare s'en servir. Les
    #  deux réglages doivent bouger ensemble : SEARCH=true sans le service
    #  fait journaliser une erreur de connexion à chaque message.
    if [ "${ui}" = "ui-b" ] && [ "${LIBRECHAT_SEARCH:-false}" = "true" ]; then
      ui_args+=(--profile ui-b-search)
      ais_info "Recherche de conversations activée — Meilisearch démarré (+120 Mo)"
    fi
  fi

  ais_info "Démarrage des conteneurs (profil Compose : ${profile})"
  ais_compose --profile "${profile}" "${ui_args[@]+"${ui_args[@]}"}" up -d --remove-orphans
  ais_ok "Conteneurs du profil « ${profile} » démarrés"
}

# shellcheck disable=SC2120  # l'argument « profil » est optionnel et utilisé
#                              par cmd_stop ; l'appel sans argument est légitime.
ais_stop_containers() {
  local profile="${1:-}"
  ais_docker_up || { ais_debug "Runtime de conteneurs arrêté — rien à faire"; return 0; }
  if [ -n "${profile}" ]; then
    ais_info "Arrêt des conteneurs du profil « ${profile} »"
    ais_compose --profile "${profile}" stop
  else
    #  ⚠ `stop` ET NON `down`. La version précédente faisait ici
    #    `down --remove-orphans`, ce qui ne met pas les conteneurs en pause :
    #    ça les SUPPRIME, avec les réseaux. Enchaîner `stop containers` puis
    #    `start containers` détruisait donc n8n et searxng (profil ondemand)
    #    sans jamais les recréer — `ais_start_containers core` ne recrée que
    #    `core`. Aucune confirmation n'était demandée, en contradiction avec
    #    le principe n°4 de l'en-tête de ce fichier.
    #
    #    `stop` arrête les deux profils et conserve les conteneurs : un
    #    `start` ultérieur les relance à l'identique. La destruction reste
    #    possible, mais elle est devenue explicite : `ai-manager.sh prune`.
    #  ⚠ LES PROFILS D'INTERFACE DOIVENT FIGURER ICI AUSSI.
    #    Compose n'agit que sur les services dont le profil est actif. Sans
    #    `ui-a`/`ui-b`, `stop all` laisserait tourner LibreChat, MongoDB et la
    #    façade MCP — soit ~860 Mo — en annonçant « tous les conteneurs
    #    arrêtés ». On liste donc les QUATRE profils, sans condition : arrêter
    #    un profil qui n'a aucun service actif est un no-op silencieux et sans
    #    risque, alors qu'en oublier un laisse de la mémoire immobilisée.
    ais_info "Arrêt de tous les conteneurs de la stack (conteneurs conservés)"
    ais_compose --profile core --profile ondemand \
                --profile ui-a --profile ui-b --profile ui-b-search stop
  fi
}

# Démarre/arrête un conteneur isolé (n8n, searxng…), sans toucher aux autres.
ais_start_one_container() {
  local name="${1}"
  ais_docker_up || ais_start_colima
  ais_info "Démarrage du conteneur ${name}"
  #  Tous les profils sont activés : Compose refuse de démarrer un service dont
  #  le profil est inactif, et l'utilisateur nomme ici un service précis — il a
  #  déjà exprimé son intention, il n'y a rien à filtrer.
  ais_compose --profile core --profile ondemand \
              --profile ui-a --profile ui-b --profile ui-b-search \
              up -d "${name}"
  ais_ok "${name} démarré"
}

ais_stop_one_container() {
  local name="${1}"
  ais_docker_up || return 0
  ais_info "Arrêt du conteneur ${name}"
  ais_compose --profile core --profile ondemand \
              --profile ui-a --profile ui-b --profile ui-b-search \
              stop "${name}"
  ais_ok "${name} arrêté"
}


# =============================================================================
#  BLOC 3 — COMMANDE : start
# =============================================================================

cmd_start() {
  local target="${1:-all}"
  case "${target}" in

    all)
      # ORDRE IMPOSÉ PAR LES DÉPENDANCES :
      #   1. Colima            → héberge les conteneurs
      #   2. conteneurs core   → Postgres et Valkey, exigés par LiteLLM
      #   3. Ollama            → moteur local, exigé par LiteLLM
      #   4. LiteLLM           → passerelle, exigée par tous les clients
      # Inverser 3 et 4 ferait démarrer LiteLLM sans backend local : tous les
      # appels basculeraient vers les replis CLOUD PAYANTS.
      ais_header "Démarrage complet de la stack"
      ais_start_colima
      ais_start_containers core
      ais_start_native ollama
      ais_start_native litellm

      # --- Modalités optionnelles ---------------------------------------------
      # Les moteurs de modalité (mlx, rerank, audio, comfyui) restent HORS de
      # `all` par principe : une stack multi-usage qui chargerait ses six
      # moteurs en permanence n'aurait plus de mémoire pour l'inférence.
      #
      # AUDIO_ENABLED est la seule exception configurable, et elle existe pour
      # un cas d'usage réel : quelqu'un qui dicte tous les jours n'a aucune
      # envie de taper `start audio` chaque matin. Il paie ~1,9 Go en
      # permanence, en connaissance de cause — d'où le défaut à "false" et le
      # rappel explicite ci-dessous.
      #
      # Pas d'équivalent pour le bus : il est dans le profil `core` de
      # compose.yml, donc déjà démarré. Le rendre optionnel n'aurait pas de
      # sens — sans lui, la stack redevient un assemblage d'outils cloisonnés
      # (§3.1 de la documentation d'architecture).
      if [ "${AUDIO_ENABLED:-false}" = "true" ]; then
        ais_info "AUDIO_ENABLED=true → démarrage du moteur audio (~1,9 Go)"
        ais_start_native audio
      fi

      ais_ok "Stack démarrée. Vue d'ensemble :  ai-manager.sh status"
      if [ "${AUDIO_ENABLED:-false}" != "true" ]; then
        ais_info "Modalités à la demande, non démarrées :
       audio (voix)      → ai-manager.sh start audio
       rerank (RAG fin)  → ai-manager.sh start rerank
       comfyui (images)  → ai-manager.sh start comfyui"
      fi
      ;;

    minimal)
      # Mode « zero-waste » maximal : uniquement le strict nécessaire pour
      # servir des complétions. Aucune VM, aucun conteneur, aucune interface.
      # Utile en déplacement, sur batterie, ou pendant une session ComfyUI.
      # ⚠ Sans Postgres, LiteLLM perd la persistance des budgets : ce mode est
      #   prévu pour du ponctuel, pas pour un fonctionnement permanent.
      ais_header "Démarrage minimal (Ollama + LiteLLM)"
      ais_warn "Postgres est absent en mode minimal : budgets non persistés."
      ais_start_native ollama
      ais_start_native litellm
      ;;

    native)
      #  ⚠ CETTE CIBLE EXISTAIT DANS `stop` ET PAS DANS `start`.
      #    Conséquence : `restart native` éteignait les six moteurs natifs
      #    puis mourait sur « Cible inconnue » — Ollama et LiteLLM restaient à
      #    terre. Les cinq clients perdaient leur passerelle, et selon la
      #    configuration, leurs appels partaient sur les replis CLOUD PAYANTS.
      #    Une commande de redémarrage qui n'éteint que la moitié du cycle est
      #    pire qu'une commande absente : on croit avoir redémarré.
      #
      #  Symétrie assumée mais NON stricte : `stop native` arrête les six
      #  moteurs, `start native` n'en démarre que DEUX. C'est volontaire et
      #  cohérent avec le principe n°3 — mlx, rerank, audio et comfyui sont des
      #  moteurs À LA DEMANDE : les rallumer automatiquement immobiliserait
      #  plusieurs gigaoctets de mémoire unifiée que personne n'a réclamés.
      ais_header "Démarrage des moteurs natifs permanents"
      ais_start_native ollama
      ais_start_native litellm
      ais_info "Moteurs à la demande NON démarrés (mémoire unifiée préservée) :
       mlx · rerank · audio · comfyui  →  ai-manager.sh start <nom>"
      ;;

    core)        ais_start_containers core ;;
    containers)  ais_start_containers core ;;
    ondemand)    ais_start_containers ondemand ;;
    colima)      ais_start_colima ;;

    ollama|litellm|mlx|rerank|audio|comfyui)
      ais_start_native "${target}" "${@:2}"
      ;;

    n8n|searxng|open-webui|ai-bus|anythingllm|qdrant|postgres|valkey|\
    librechat|mongodb|ai-bus-mcp|meilisearch)
      ais_start_one_container "${target}"
      ;;

    *)
      ais_die 64 "Cible inconnue (start) : ${target}
       Cibles valides : all native minimal core containers ondemand colima
                        ollama litellm mlx rerank audio comfyui
                        open-webui ai-bus anythingllm qdrant
                        postgres valkey n8n searxng"
      ;;
  esac
}


# =============================================================================
#  BLOC 4 — COMMANDE : stop
# =============================================================================

cmd_stop() {
  local target="${1:-all}"
  case "${target}" in

    all)
      # Ordre INVERSE du démarrage : on coupe d'abord ce qui consomme, on
      # libère la VM en dernier.
      ais_header "Arrêt complet de la stack"
      ais_stop_native comfyui
      ais_stop_native audio
      ais_stop_native mlx
      ais_stop_native rerank
      ais_stop_native litellm
      ais_stop_native ollama
      ais_stop_containers
      ais_stop_colima
      ais_ok "Stack arrêtée — toute la mémoire unifiée est rendue au système"
      ;;

    native)
      local svc
      for svc in comfyui audio mlx rerank litellm ollama; do
        ais_stop_native "${svc}"
      done
      ;;

    containers) ais_stop_containers ;;

    #  Ces trois cibles n'existaient que côté `start`. Leur absence ici faisait
    #  mourir `restart core` (et `minimal`, et `ondemand`) sur un message
    #  d'erreur nommant `stop` alors que l'utilisateur avait tapé `restart` —
    #  et sans que rien ne soit fait.
    minimal)
      ais_header "Arrêt du mode minimal"
      ais_stop_native litellm
      ais_stop_native ollama
      ;;
    core)      ais_stop_containers core ;;
    ondemand)  ais_stop_containers ondemand ;;

    colima)     ais_stop_colima ;;

    ollama|litellm|mlx|rerank|audio|comfyui)
      ais_stop_native "${target}"
      ;;

    n8n|searxng|open-webui|ai-bus|anythingllm|qdrant|postgres|valkey|\
    librechat|mongodb|ai-bus-mcp|meilisearch)
      ais_stop_one_container "${target}"
      ;;

    *) ais_die 64 "Cible inconnue (stop) : ${target}
       Cibles valides : all native minimal core containers ondemand colima
                        ollama litellm mlx rerank audio comfyui
                        open-webui ai-bus anythingllm qdrant
                        postgres valkey n8n searxng
                        librechat mongodb ai-bus-mcp meilisearch  (scénario B)" ;;
  esac
}


# =============================================================================
#  BLOC 5 — COMMANDE : restart
# =============================================================================

cmd_restart() {
  local target="${1:-all}"

  #  ⚠ VALIDER LA CIBLE AVANT TOUTE ACTION.
  #    Le code précédent faisait `cmd_stop "${target}" || true`, en comptant
  #    sur le `|| true` pour absorber l'échec d'un service déjà arrêté. Ce
  #    `|| true` n'a JAMAIS rien absorbé : `ais_die` appelle `exit`, pas
  #    `return`, et `exit` ne s'intercepte pas avec `||`. Une cible connue de
  #    `stop` mais pas de `start` (c'était le cas de `native`) produisait donc
  #    l'enchaînement le plus nuisible possible : arrêt effectué, redémarrage
  #    jamais atteint, et un message d'erreur nommant `stop` alors que
  #    l'utilisateur avait tapé `restart`.
  #
  #    On vérifie donc que la cible est acceptée par les DEUX commandes avant
  #    d'éteindre quoi que ce soit. Un redémarrage doit être atomique du point
  #    de vue de l'utilisateur : soit il a lieu, soit rien ne bouge.
  #  ⚠ CETTE LISTE DOIT COUVRIR start ∩ stop, ET LE CONTRÔLE 8 LE VÉRIFIE.
  #    Les quatre services du scénario B y manquaient : `start librechat` et
  #    `stop librechat` marchaient, `restart librechat` répondait « Cible
  #    inconnue ». Le contrôle 8 ne comparait alors que stop \ start — il ne
  #    pouvait pas voir ce trou-là. Une troisième liste écrite à la main est
  #    une troisième occasion de diverger : elle est désormais contrainte.
  case "${target}" in
    all|native|minimal|core|containers|ondemand|colima|\
    ollama|litellm|mlx|rerank|audio|comfyui|\
    open-webui|ai-bus|anythingllm|qdrant|postgres|valkey|n8n|searxng|\
    librechat|mongodb|ai-bus-mcp|meilisearch) : ;;
    *) ais_die 64 "Cible inconnue (restart) : ${target}
       Rien n'a été arrêté.  Cibles valides :  ai-manager.sh help" ;;
  esac

  ais_header "Redémarrage : ${target}"
  # Ici seulement, `|| true` a un sens : il couvre le cas d'un service
  # légitimement déjà à l'arrêt, dont l'arrêt rend un code non nul.
  cmd_stop "${target}" || true
  sleep 2
  cmd_start "${target}"
}


# =============================================================================
#  BLOC 6 — COMMANDE : status  (tableau de bord)
# =============================================================================

# Détermine l'état d'un service et l'affiche sur une ligne de tableau.
ais_status_line() {
  local name="${1}" type port bind desc state color detail=''

  # ⚠ TOUTE ERREUR ICI EST RATTRAPÉE, ET CE N'EST PAS DE LA PRUDENCE DÉCORATIVE.
  #
  #  Le script tourne sous `set -euo pipefail`. Une affectation par substitution
  #  de commande dont la commande échoue fait sortir le SHELL ENTIER, sans un
  #  mot. Concrètement : si cette boucle rencontre un service absent du
  #  catalogue, `status` s'arrête au milieu du tableau — les services suivants,
  #  les modèles chargés et les points d'accès ne s'affichent jamais, et
  #  l'utilisateur croit simplement qu'il n'y en a pas.
  #
  #  C'est exactement ce qui est arrivé après le retrait de Pipelines : le nom
  #  restait dans la boucle d'appel, le catalogue ne le connaissait plus, et la
  #  commande la plus utilisée de l'outil tronquait sa sortie en silence.
  #
  #  Le `|| true` transforme donc une panne muette en une ligne « INCONNU »
  #  visible. Un tableau de bord doit signaler ce qu'il ne comprend pas, jamais
  #  s'interrompre dessus.
  type="$(ais_service_type "${name}" 2>/dev/null || true)"
  desc="$(ais_service_desc "${name}" 2>/dev/null || true)"

  if [ -z "${type}" ]; then
    ais_row "${name}" "INCONNU" "${C_YELLOW}" \
      "absent du catalogue de services — incohérence interne du CLI"
    return 0
  fi

  #  ⚠ INITIALISATION OBLIGATOIRE, et le garde ci-dessus ne suffisait pas.
  #    Il ne teste que le type VIDE. Un type non vide mais hors des trois
  #    valeurs gérées — une faute de frappe dans le catalogue, « contaner »
  #    pour « container » — ne correspondait à aucune branche du `case` plus
  #    bas : `state` et `color` restaient déclarés sans valeur, et sous
  #    `set -u` la ligne d'affichage sortait sur « state: unbound variable ».
  #    Le tableau s'arrêtait au milieu, sans modèles ni points d'accès.
  #    Or l'en-tête du catalogue promet qu'ajouter un service se fait « en
  #    ajoutant une ligne, et rien d'autre » : une faute de frappe dans cette
  #    ligne doit produire un avertissement, pas l'arrêt du diagnostic.
  #    ⚠ ET `detail` RESTE VIDE ICI — la version précédente y plaçait déjà le
  #      message « type non géré », en comptant sur les branches du `case` pour
  #      l'écraser. Elles ne l'écrasaient que dans le cas ACTIF : tout service
  #      simplement ARRÊTÉ s'affichait avec « type « container » non géré —
  #      corrigez le catalogue », c'est-à-dire un diagnostic FAUX, sur la
  #      commande la plus utilisée de l'outil, pour l'état le plus courant.
  #      Le message accusait le catalogue alors que le catalogue était juste.
  #      Le diagnostic appartient donc à la branche `*)` du `case`, la seule
  #      où il est vrai.
  state='INCONNU'
  color="${C_YELLOW}"
  detail=''
  port="$(ais_service_port "${name}" 2>/dev/null || true)"
  bind="$(ais_service_bind "${name}" 2>/dev/null || true)"

  case "${type}" in
    runtime)
      if colima status --profile "${COLIMA_PROFILE}" >/dev/null 2>&1; then
        state="ACTIF"; color="${C_GREEN}"
        detail="${COLIMA_CPU} vCPU / ${COLIMA_MEMORY} Go"
      else
        state="ARRÊTÉ"; color="${C_DIM}"
      fi
      ;;

    native)
      if ais_is_running "${name}"; then
        state="ACTIF"; color="${C_GREEN}"
        detail="PID $(ais_pid_of "${name}")  ${bind}:${port}"
      elif [ -n "${port}" ] && ais_port_open "${bind}" "${port}"; then
        # Le port répond mais aucun PID connu : processus lancé hors du CLI.
        state="EXTERNE"; color="${C_YELLOW}"
        detail="port ${bind}:${port} occupé par un processus non géré"
      else
        state="ARRÊTÉ"; color="${C_DIM}"
      fi
      ;;

    container)
      #  `grep … < <(cmd)` et non `cmd | grep -q` : sous pipefail, grep -q
      #  s'arrête à la première ligne trouvée, la commande en amont reçoit
      #  SIGPIPE (141) et le tuyau entier « échoue » alors que le motif EST
      #  présent (SC2337). Un conteneur actif s'afficherait arrêté, au hasard.
      if ais_docker_up && grep -q "^${AI_STACK_PROJECT}-${name}$" \
           < <(docker ps --format '{{.Names}}' 2>/dev/null); then
        state="ACTIF"; color="${C_GREEN}"
        # État de santé issu du healthcheck déclaré dans compose.yml.
        local health
        health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}-{{end}}' \
                  "${AI_STACK_PROJECT}-${name}" 2>/dev/null || echo '-')"
        detail="santé:${health}"
        [ -n "${port}" ] && detail="${detail}  ${bind}:${port}"
        [ "${health}" = "unhealthy" ] && { state="DÉGRADÉ"; color="${C_YELLOW}"; }
      else
        state="ARRÊTÉ"; color="${C_DIM}"
      fi
      ;;

    #  Type absent des trois valeurs gérées : faute de frappe dans le
    #  catalogue. C'est le SEUL cas où le message ci-dessous est vrai.
    *)
      detail="type « ${type} » non géré — corrigez le catalogue (BLOC 2)"
      ;;
  esac

  #  `detail` vide → on affiche la description du service. Un service arrêté
  #  montre donc ce qu'il fait, ce qui est l'information utile à cet instant.
  ais_row "${name}" "${state}" "${color}" "${detail:-${desc}}"
}

cmd_status() {
  ais_header "État de la stack — $(hostname -s) — $(date '+%d/%m/%Y %H:%M')"

  printf '\n%s  RUNTIME ET MOTEURS D'\''INFÉRENCE (natif, accès Metal)%s\n' "${C_BOLD}" "${C_RESET}"
  local svc
  for svc in colima ollama litellm mlx rerank audio comfyui; do
    ais_status_line "${svc}"
  done

  #  ⚠ LE TABLEAU DE BORD DOIT MONTRER LE SCÉNARIO RÉELLEMENT ACTIF.
  #    Cette boucle était figée sur les huit conteneurs du scénario A. En
  #    scénario B, `status` — la commande la plus utilisée de l'outil —
  #    n'affichait donc AUCUNE ligne pour LibreChat, MongoDB ni la façade MCP :
  #    l'interface que l'utilisateur a sous les yeux était absente de son
  #    propre tableau de bord. Pire, il y lisait « open-webui  ARRÊTÉ », ce qui
  #    est le comportement NORMAL du scénario B mais se lit comme une panne.
  #    Un tableau de bord qui omet le service principal et signale en jaune
  #    celui qu'on a délibérément éteint désinforme deux fois.
  #
  #    La liste est donc construite à partir du scénario, exactement comme
  #    `ais_start_containers` construit ses profils — Meilisearch inclus
  #    seulement quand LIBRECHAT_SEARCH le demande, sans quoi on afficherait
  #    une ligne « ARRÊTÉ » permanente pour un service jamais demandé.
  local conteneurs=(ai-bus anythingllm qdrant postgres valkey n8n searxng)
  local entete_ui
  if ais_ui_is_b; then
    local bloc_b=(librechat mongodb ai-bus-mcp)
    #  Meilisearch reste dans le bloc B et non à la fin du tableau : un service
    #  affiché loin de ceux dont il dépend se lit comme un service isolé.
    [ "${LIBRECHAT_SEARCH:-false}" = "true" ] && bloc_b+=(meilisearch)
    conteneurs=("${bloc_b[@]}" "${conteneurs[@]}")
    entete_ui="scénario B — LibreChat"
  else
    conteneurs=(open-webui "${conteneurs[@]}")
    entete_ui="scénario A — Open WebUI"
  fi

  printf '\n%s  SERVICES APPLICATIFS (conteneurs) — %s%s\n' \
    "${C_BOLD}" "${entete_ui}" "${C_RESET}"
  for svc in "${conteneurs[@]}"; do
    ais_status_line "${svc}"
  done

  # --- Modèles actuellement résidents en mémoire ---
  printf '\n%s  MODÈLES CHARGÉS EN MÉMOIRE UNIFIÉE%s\n' "${C_BOLD}" "${C_RESET}"
  if ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}"; then
    local loaded
    loaded="$(OLLAMA_HOST="${OLLAMA_HOST}" ollama ps 2>/dev/null | tail -n +2 || true)"
    if [ -n "${loaded}" ]; then
      printf '%s\n' "${loaded}" | while IFS= read -r line; do
        printf '  %s\n' "${line}"
      done
    else
      printf '  %sAucun modèle résident (mémoire rendue au système)%s\n' "${C_DIM}" "${C_RESET}"
    fi
  else
    printf '  %sOllama arrêté%s\n' "${C_DIM}" "${C_RESET}"
  fi

  # --- Rappel des accès ---
  #  ⚠ L'ADRESSE DU CHAT DÉPEND DU SCÉNARIO — c'est la ligne que l'utilisateur
  #    copie-colle. Elle était figée sur OPENWEBUI_BIND/PORT : en scénario B,
  #    `status` envoyait vers un port où RIEN n'écoute (LibreChat écoute sur
  #    LIBRECHAT_PORT), et l'URL Tailscale « accès distant » était fausse de la
  #    même façon. L'utilisateur en conclut que la stack ne marche pas, alors
  #    qu'elle marche et que c'est le tableau de bord qui se trompe d'adresse.
  local ui_bind ui_port ui_nom
  if ais_ui_is_b; then
    ui_bind="${LIBRECHAT_BIND}"; ui_port="${LIBRECHAT_PORT}"; ui_nom='LibreChat'
  else
    ui_bind="${OPENWEBUI_BIND}"; ui_port="${OPENWEBUI_PORT}"; ui_nom='Open WebUI'
  fi

  printf '\n%s  POINTS D'\''ACCÈS%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  Chat quotidien      http://%s:%s   %s(%s)%s\n' \
    "${ui_bind}" "${ui_port}" "${C_DIM}" "${ui_nom}" "${C_RESET}"
  printf '  RAG documentaire    http://%s:%s\n'  "${ANYTHINGLLM_BIND}" "${ANYTHINGLLM_PORT}"
  printf '  Passerelle LLM      http://%s:%s/v1\n' "${LITELLM_BIND}" "${LITELLM_PORT}"
  local ts_ip
  ts_ip="$(ais_tailscale_ip || true)"
  if [ -n "${ts_ip}" ]; then
    printf '  Accès distant       http://%s:%s  %s(via Tailscale)%s\n' \
      "${ts_ip}" "${ui_port}" "${C_DIM}" "${C_RESET}"
  else
    printf '  Accès distant       %snon configuré (voir : ai-manager.sh net)%s\n' \
      "${C_DIM}" "${C_RESET}"
  fi
  printf '\n'
}


# =============================================================================
#  BLOC 7 — COMMANDE : models  (Ollama + MLX)
# =============================================================================
#
#  Unifie la gestion des poids des deux moteurs locaux. Ollama a son propre
#  registre et sa CLI ; MLX s'appuie sur le cache Hugging Face. Les deux sont
#  présentés sous une interface commune.
# =============================================================================

# Garantit que l'environnement d'Ollama est correct AVANT tout appel : sans
# OLLAMA_MODELS, la CLI lirait/écrirait dans ~/.ollama, hors de l'arborescence.
ais_ollama_env() {
  export OLLAMA_HOST OLLAMA_MODELS
}

cmd_models() {
  local action="${1:-list}"
  shift || true

  case "${action}" in

    # ---- Inventaire ---------------------------------------------------------
    list|ls)
      ais_header "Modèles Ollama installés"
      ais_ollama_env
      if ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}"; then
        ollama list
      else
        ais_warn "Ollama arrêté — lecture directe du disque"
        # Les manifestes décrivent chaque modèle : on les liste hors ligne.
        find "${OLLAMA_MODELS}/manifests" -type f 2>/dev/null \
          | sed "s|${OLLAMA_MODELS}/manifests/||" || ais_info "Aucun modèle"
      fi

      ais_header "Modèles MLX en cache (Hugging Face)"
      if [ -d "${MLX_HF_HOME}/hub" ]; then
        # Les dépôts sont nommés « models--org--nom » : on reconstruit l'ID.
        find "${MLX_HF_HOME}/hub" -maxdepth 1 -type d -name 'models--*' 2>/dev/null \
          | sed 's|.*/models--||; s|--|/|g' \
          | while IFS= read -r m; do printf '  %s\n' "${m}"; done
      else
        ais_info "Aucun modèle MLX en cache"
      fi

      ais_header "Occupation disque"
      printf '  Ollama : %s\n' "$(du -sh "${OLLAMA_MODELS}" 2>/dev/null | cut -f1 || echo 'n/a')"
      printf '  MLX    : %s\n' "$(du -sh "${MLX_HF_HOME}" 2>/dev/null | cut -f1 || echo 'n/a')"
      ;;

    # ---- Modèles actuellement en mémoire ------------------------------------
    ps|loaded)
      ais_ollama_env
      ais_header "Modèles résidents en mémoire unifiée"
      ollama ps
      ais_info "Colonne UNTIL : instant de libération automatique (OLLAMA_KEEP_ALIVE=${OLLAMA_KEEP_ALIVE})"
      ;;

    # ---- Téléchargement -----------------------------------------------------
    pull|add)
      [ $# -ge 1 ] || ais_die 64 "Usage : ai-manager.sh models pull <modèle> [--mlx]
       Exemples :
         ai-manager.sh models pull qwen3.5:9b
         ai-manager.sh models pull mlx-community/Qwen3.6-35B-A3B-4bit-DWQ --mlx"
      local model="${1}" engine="ollama"
      [ "${2:-}" = "--mlx" ] && engine="mlx"

      if [ "${engine}" = "ollama" ]; then
        ais_ollama_env
        ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}" \
          || ais_die 69 "Ollama doit tourner pour un pull.  → ai-manager.sh start ollama"
        ais_info "Téléchargement Ollama : ${model}"
        ollama pull "${model}"
        ais_ok "${model} disponible"
        ais_info "Pour l'exposer via LiteLLM, affectez-le à un alias dans .env
       (OLLAMA_MODEL_CHAT, OLLAMA_MODEL_SMART…) puis :  ai-manager.sh restart litellm"
      else
        # MLX télécharge via huggingface_hub, dans le cache centralisé.
        [ -x "${MLX_VENV}/bin/python" ] || ais_die 78 "venv MLX absent"
        ais_info "Téléchargement MLX : ${model}"
        HF_HOME="${MLX_HF_HOME}" HF_HUB_CACHE="${MLX_HF_HOME}/hub" \
          "${MLX_VENV}/bin/python" -c \
          "import sys; from huggingface_hub import snapshot_download; snapshot_download(sys.argv[1])" \
          "${model}"
        ais_ok "${model} en cache"
      fi
      ;;

    # ---- Suppression --------------------------------------------------------
    rm|remove|delete)
      [ $# -ge 1 ] || ais_die 64 "Usage : ai-manager.sh models rm <modèle> [--mlx]"
      local model="${1}" engine="ollama"
      [ "${2:-}" = "--mlx" ] && engine="mlx"

      ais_confirm "Supprimer définitivement « ${model} » (${engine}) ?" || {
        ais_info "Annulé"; return 0; }

      if [ "${engine}" = "ollama" ]; then
        ais_ollama_env
        ollama rm "${model}"
      else
        # Traduction ID Hugging Face → nom de répertoire du cache.
        #
        #  ⚠ L'ORDRE DES DEUX TRANSFORMATIONS ÉTAIT INVERSÉ, ET AUCUN MODÈLE
        #    MLX N'ÉTAIT SUPPRIMABLE. Le code faisait `tr '/' '-'` puis
        #    `sed 's/-/--/g'` : le second doublait TOUS les tirets, y compris
        #    ceux du nom d'origine.
        #      demandé  : mlx-community/Qwen3-30B-A3B-4bit
        #      produit  : models--mlx--community--Qwen3--30B--A3B--4bit   ✗
        #      attendu  : models--mlx-community--Qwen3-30B-A3B-4bit       ✓
        #    Tout identifiant MLX contenant un tiret — c'est-à-dire tous —
        #    échouait sur « Introuvable dans le cache ». Pire : `models list`
        #    affichait le nom correct, donc l'utilisateur recopiait exactement
        #    ce que l'outil venait d'imprimer et se faisait répondre non.
        #    La convention Hugging Face est simple : SEUL le `/` devient `--`.
        local dir
        dir="${MLX_HF_HOME}/hub/models--$(printf '%s' "${model}" | sed 's|/|--|g')"
        [ -d "${dir}" ] || ais_die 66 "Introuvable dans le cache : ${dir}"
        rm -rf "${dir}"
      fi
      ais_ok "${model} supprimé"
      ;;

    # ---- Mise à jour --------------------------------------------------------
    update|upgrade)
      # « Mettre à jour » un modèle = refaire un pull : le registre renvoie les
      # nouvelles couches si le tag a bougé, rien sinon.
      ais_ollama_env
      ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}" \
        || ais_die 69 "Ollama doit tourner.  → ai-manager.sh start ollama"
      ais_header "Mise à jour de tous les modèles Ollama"
      # `tail -n +2` saute l'en-tête ; `awk` prend la 1re colonne (NAME:TAG).
      ollama list | tail -n +2 | awk '{print $1}' | while IFS= read -r m; do
        [ -n "${m}" ] || continue
        ais_info "→ ${m}"
        ollama pull "${m}" || ais_warn "Échec sur ${m} (tag retiré du registre ?)"
      done
      ais_ok "Modèles à jour"
      ;;

    # ---- Déchargement immédiat ----------------------------------------------
    unload|free)
      # Libère la mémoire unifiée sans attendre l'expiration de keep-alive.
      # Mécanisme : une requête avec keep_alive=0 demande à Ollama de décharger
      # le modèle dès la fin de l'appel.
      ais_ollama_env
      ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}" || {
        ais_info "Ollama arrêté — rien à décharger"; return 0; }
      ais_header "Déchargement des modèles résidents"
      ollama ps | tail -n +2 | awk '{print $1}' | while IFS= read -r m; do
        [ -n "${m}" ] || continue
        ais_info "Déchargement de ${m}"
        curl -sS "http://${OLLAMA_HOST}/api/generate" \
          -d "{\"model\":\"${m}\",\"keep_alive\":0}" >/dev/null || true
      done
      sleep 2
      ais_ok "Mémoire unifiée libérée"
      ollama ps
      ;;

    # ---- Aide contextuelle ---------------------------------------------------
    *)
      ais_die 64 "Action inconnue : ${action}
       Actions : list | ps | pull <m> [--mlx] | rm <m> [--mlx] | update | unload"
      ;;
  esac
}


# =============================================================================
#  BLOC 8 — COMMANDE : update  (mises à jour de la stack)
# =============================================================================

cmd_update() {
  local target="${1:-all}"
  shift || true

  case "${target}" in

    all)
      cmd_update brew
      cmd_update containers
      cmd_update venvs
      cmd_update models
      ais_ok "Mise à jour complète terminée"
      ais_warn "Redémarrez pour appliquer :  ai-manager.sh restart all"
      ;;

    # ---- Paquets système Homebrew -------------------------------------------
    brew)
      ais_require_cmd brew "https://brew.sh"
      ais_header "Mise à jour Homebrew"
      brew update
      # On liste AVANT de mettre à jour : savoir ce qui va changer permet de
      # relier une régression à une version précise.
      ais_info "Paquets obsolètes :"
      brew outdated || true
      ais_confirm "Lancer brew upgrade ?" || { ais_info "Annulé"; return 0; }
      brew upgrade
      # `cleanup` récupère l'espace des anciennes versions : sur un Mac Mini,
      # le cache Homebrew atteint facilement plusieurs gigaoctets.
      brew cleanup --prune=7
      ais_ok "Homebrew à jour"
      ;;

    # ---- Images de conteneurs ------------------------------------------------
    containers|images)
      ais_docker_up || ais_start_colima
      ais_header "Mise à jour des images de conteneurs"
      ais_warn "Les images sont ÉPINGLÉES dans .env (pas de tag « latest »).
       Un pull ne récupère donc que les re-publications du MÊME tag.
       Pour passer à une version supérieure, éditez <SERVICE>_IMAGE dans .env."
      #  ⚠ LES PROFILS SONT CEUX DU SCÉNARIO ACTIF, PAS UNE LISTE FIGÉE.
      #    Jusqu'en v1.7 cette commande tirait `--profile core --profile
      #    ondemand`, puis recréait `--profile core`. Or l'interface vit dans
      #    `ui-a` (Open WebUI) ou `ui-b` (LibreChat) depuis l'introduction du
      #    scénario B : elle n'était NI tirée NI recréée. `update containers`
      #    se terminait en vert et laissait l'interface — le composant le plus
      #    exposé — sur son ancienne image, indéfiniment.
      local ui; ui="$(ais_ui_profile)"
      local profiles=(--profile core --profile ondemand --profile "${ui}")
      [ "${ui}" = "ui-b" ] && profiles+=(--profile ui-b-search)
      ais_compose "${profiles[@]}" pull --ignore-buildable
      #  ai-bus et ai-bus-mcp sont CONSTRUITS ici, pas tirés : sans `build`,
      #  un verrou de dépendances régénéré (scripts/lock-deps.sh) n'entrerait
      #  jamais dans l'image.
      ais_compose "${profiles[@]}" build --pull
      ais_confirm "Recréer les conteneurs avec les nouvelles images ?" || {
        ais_info "Images prêtes, conteneurs inchangés"; return 0; }
      ais_start_containers core
      ais_ok "Conteneurs recréés"
      ais_info "Espace récupérable :  ai-manager.sh prune"
      ;;

    # ---- Environnements Python -----------------------------------------------
    #  ⚠ DEPUIS v1.8 : RÉINSTALLATION DEPUIS LES VERROUS, JAMAIS « --upgrade ».
    #    L'ancienne version appelait `${venv}/bin/pip install --upgrade` sur
    #    une liste sans versions. Deux défauts superposés :
    #      · les venvs créés par `uv venv` (le chemin recommandé) n'ont PAS de
    #        pip : chaque venv était sauté avec « pip absent, ignoré », et la
    #        commande se concluait sans erreur — rien n'était jamais mis à jour ;
    #      · là où pip existait, `--upgrade` prenait la dernière version publiée,
    #        y compris une version compromise publiée une heure plus tôt.
    #    Mettre à jour = régénérer les verrous (`update lock`, avec délai de
    #    carence), relire le diff, puis appliquer ici.
    venvs|python)
      "${AI_STACK_SCRIPTS}/20-setup-python-venvs.sh"
      ;;

    # ---- Verrous de dépendances ----------------------------------------------
    lock|locks)
      "${AI_STACK_SCRIPTS}/lock-deps.sh" "$@"
      ;;

    # ---- Poids de modèles ----------------------------------------------------
    models)
      cmd_models update
      ;;

    # ---- Ollama lui-même -----------------------------------------------------
    ollama)
      ais_require_cmd brew
      ais_header "Mise à jour du binaire Ollama"
      ais_info "Le service va être redémarré."
      ais_stop_native ollama
      brew upgrade ollama || ais_warn "Ollama était déjà à jour"
      ais_start_native ollama
      ;;

    *) ais_die 64 "Cible inconnue : ${target}
       Cibles : all | brew | containers | venvs | lock | models | ollama" ;;
  esac
}


# =============================================================================
#  BLOC 9 — COMMANDE : resources  (RAM unifiée, VRAM Metal, CPU)
# =============================================================================

cmd_resources() {
  ais_header "Ressources matérielles"

  # --- Mémoire physique totale ---
  local mem_bytes mem_gb
  mem_bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
  mem_gb=$(( mem_bytes / 1073741824 ))

  printf '\n%s  MÉMOIRE UNIFIÉE%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  Installée              %s Go\n' "${mem_gb}"

  # --- Pression mémoire ---
  # `memory_pressure` est l'indicateur d'Apple : bien plus fiable que « RAM
  # libre », qui est trompeur sur macOS (le cache disque occupe tout le reste).
  if ais_has memory_pressure; then
    local pressure
    pressure="$(memory_pressure 2>/dev/null | grep -i 'System-wide memory free percentage' | tr -d ' ' | cut -d: -f2 || true)"
    [ -n "${pressure}" ] && printf '  Libre (pression)       %s\n' "${pressure}"
  fi

  # --- Détail via vm_stat ---
  # vm_stat compte en PAGES ; la taille de page est de 16 Ko sur Apple Silicon
  # (et non 4 Ko comme sur x86) : on la lit plutôt que de la supposer.
  if ais_has vm_stat; then
    local page_size wired_pages compressed_pages wired_gb comp_gb
    page_size="$(sysctl -n hw.pagesize 2>/dev/null || echo 16384)"
    wired_pages="$(vm_stat | awk '/Pages wired down/ {gsub(/\./,"",$4); print $4}')"
    compressed_pages="$(vm_stat | awk '/Pages occupied by compressor/ {gsub(/\./,"",$5); print $5}')"
    wired_gb="$(echo "scale=1; ${wired_pages:-0} * ${page_size} / 1073741824" | bc)"
    comp_gb="$(echo "scale=1; ${compressed_pages:-0} * ${page_size} / 1073741824" | bc)"
    printf '  Verrouillée (wired)    %s Go   %s← inclut les poids chargés sur GPU%s\n' \
      "${wired_gb}" "${C_DIM}" "${C_RESET}"
    printf '  Compressée             %s Go   %s← si >2 Go, la machine manque de RAM%s\n' \
      "${comp_gb}" "${C_DIM}" "${C_RESET}"
  fi

  # --- Fichier d'échange (swap) : l'indicateur qui compte vraiment ---
  # Sur une machine d'inférence, du swap actif signifie que des poids sont
  # partis sur SSD : le débit s'effondre (÷20 ou pire).
  if ais_has sysctl; then
    local swap
    swap="$(sysctl -n vm.swapusage 2>/dev/null || true)"
    if [ -n "${swap}" ]; then
      printf '  Swap                   %s\n' "${swap}"
      case "${swap}" in
        *'used = 0.00M'*) : ;;
        *) ais_warn "Swap actif : réduisez METAL_WIRED_LIMIT_MB ou déchargez un modèle
       → ai-manager.sh models unload" ;;
      esac
    fi
  fi

  # --- Plafond Metal ---
  printf '\n%s  PLAFOND METAL (mémoire réservable par le GPU)%s\n' "${C_BOLD}" "${C_RESET}"
  #  ⚠ `|| true` : `ais_vram_show` rend 1 quand aucune clé sysctl Metal
  #    n'existe (Mac Intel, macOS ancien, variable mal renseignée). Sous
  #    `set -e`, l'appel nu tronquait `resources` juste après le plafond
  #    Metal : processeur, processus de la stack, conteneurs et occupation
  #    disque n'étaient jamais affichés, sur un simple avertissement.
  ais_vram_show || true

  # --- CPU ---
  printf '\n%s  PROCESSEUR%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  Modèle                 %s\n' "$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo 'n/a')"
  printf '  Cœurs physiques        %s\n' "$(sysctl -n hw.physicalcpu 2>/dev/null || echo 'n/a')"
  printf '  Cœurs logiques         %s\n' "$(sysctl -n hw.logicalcpu 2>/dev/null || echo 'n/a')"
  # `uptime` donne la charge moyenne 1/5/15 min.
  printf '  Charge moyenne         %s\n' "$(uptime | sed 's/.*load averages*: //')"

  # --- Consommation par processus de la stack ---
  printf '\n%s  PROCESSUS DE LA STACK%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  %-12s %8s %7s %7s\n' 'SERVICE' 'PID' '%CPU' 'RSS'
  local svc pid
  for svc in ollama litellm mlx rerank audio comfyui; do
    pid="$(ais_pid_of "${svc}" || true)"
    if [ -n "${pid}" ]; then
      # `ps -o rss=` renvoie la mémoire résidente en Ko (l'entête est supprimé
      # par le `=` collé au nom de colonne).
      # ⚠ IFS ayant été restreint à \n\t, on NE PEUT PAS utiliser l'éclatement
      #   de mots par défaut ici : on force un IFS local à l'espace, le temps
      #   de la lecture.
      local pcpu rss
      IFS=' ' read -r pcpu rss <<EOF
$(ps -p "${pid}" -o %cpu=,rss= 2>/dev/null || printf '0 0')
EOF
      printf '  %-12s %8s %6s%% %6s Go\n' "${svc}" "${pid}" "${pcpu:-0}" \
        "$(echo "scale=1; ${rss:-0}/1048576" | bc)"
    else
      printf '  %-12s %8s\n' "${svc}" '-'
    fi
  done

  # --- Conteneurs ---
  if ais_docker_up; then
    printf '\n%s  CONTENEURS (empreinte dans la VM Colima)%s\n' "${C_BOLD}" "${C_RESET}"
    docker stats --no-stream --format \
      '  {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}' 2>/dev/null \
      | sed "s/${AI_STACK_PROJECT}-//" || true
  fi

  # --- Disque ---
  printf '\n%s  OCCUPATION DISQUE DE LA STACK%s\n' "${C_BOLD}" "${C_RESET}"
  local d
  for d in data logs backups venvs; do
    [ -d "${AI_STACK_ROOT}/${d}" ] || continue
    printf '  %-10s %s\n' "${d}/" "$(du -sh "${AI_STACK_ROOT}/${d}" 2>/dev/null | cut -f1)"
  done
  printf '  %-10s %s\n' 'TOTAL' "$(du -sh "${AI_STACK_ROOT}" 2>/dev/null | cut -f1)"
  printf '\n'
}


# =============================================================================
#  BLOC 10 — COMMANDE : vram  (plafond mémoire Metal)
# =============================================================================
#
#  CE QUE FAIT RÉELLEMENT CE RÉGLAGE
#  ---------------------------------
#  Sur Apple Silicon, CPU et GPU partagent la même mémoire physique. macOS
#  limite néanmoins la part que Metal peut « verrouiller » (wired), pour
#  garantir que le système reste réactif. Par défaut, cette part est prudente :
#  sur une machine dédiée à l'inférence, on peut la relever.
#
#  ⚠ NOM EXACT DE LA CLÉ SYSCTL — POINT D'ERREUR FRÉQUENT
#  ------------------------------------------------------
#    macOS récent (26+)  →  iogpu.wired_limit_mb     valeur en MÉGAOCTETS
#    macOS antérieur     →  debug.iogpu.wired_limit  valeur en OCTETS
#  La clé souvent citée « iogpu.wired_mem_limit » N'EXISTE PAS. Cette fonction
#  détecte la clé réellement disponible et convertit l'unité si nécessaire.
#
#  ⚠ NON PERSISTANT
#  ----------------
#  Le réglage retombe à 0 (défaut) à chaque redémarrage. Le LaunchDaemon
#  conf/launchd/com.aistack.vram.plist le réapplique au boot.
# =============================================================================

# Détermine la clé sysctl utilisable sur cette machine.
ais_vram_key() {
  if sysctl -n "${METAL_SYSCTL_KEY_MODERN}" >/dev/null 2>&1; then
    printf '%s' "${METAL_SYSCTL_KEY_MODERN}"
  elif sysctl -n "${METAL_SYSCTL_KEY_LEGACY}" >/dev/null 2>&1; then
    printf '%s' "${METAL_SYSCTL_KEY_LEGACY}"
  else
    return 1
  fi
}

ais_vram_show() {
  local key value mem_bytes mem_mb
  key="$(ais_vram_key)" || {
    ais_warn "Aucune clé sysctl de plafond Metal détectée sur ce système"
    return 1; }

  value="$(sysctl -n "${key}" 2>/dev/null || echo 0)"
  mem_bytes="$(sysctl -n hw.memsize)"
  mem_mb=$(( mem_bytes / 1048576 ))

  printf '  Clé sysctl             %s\n' "${key}"
  if [ "${value}" = "0" ]; then
    printf '  Valeur actuelle        0 %s(défaut Apple — plafond conservateur)%s\n' \
      "${C_DIM}" "${C_RESET}"
  else
    # La clé « legacy » s'exprime en octets : on convertit pour l'affichage.
    local shown_mb="${value}"
    [ "${key}" = "${METAL_SYSCTL_KEY_LEGACY}" ] && shown_mb=$(( value / 1048576 ))
    printf '  Valeur actuelle        %s Mo  (%s%% de la mémoire installée)\n' \
      "${shown_mb}" "$(( shown_mb * 100 / mem_mb ))"
  fi
  printf '  Profil actif           %s → %s Mo\n' \
    "${AI_STACK_PROFILE}" "$(ais_vram_target_for "${AI_STACK_PROFILE}")"
}

# Valeur cible en Mo pour un profil donné.
ais_vram_target_for() {
  case "${1}" in
    chat)  printf '%s' "${METAL_WIRED_LIMIT_MB_CHAT}" ;;
    heavy) printf '%s' "${METAL_WIRED_LIMIT_MB_HEAVY}" ;;
    image) printf '%s' "${METAL_WIRED_LIMIT_MB_IMAGE}" ;;
    *)     printf '%s' "${METAL_WIRED_LIMIT_MB_CHAT}" ;;
  esac
}

ais_vram_set() {
  local target_mb="${1}" key mem_mb value
  key="$(ais_vram_key)" || ais_die 1 "Clé sysctl Metal introuvable"

  mem_mb=$(( $(sysctl -n hw.memsize) / 1048576 ))

  # GARDE-FOU : ne jamais réserver plus de 85 % de la mémoire installée.
  # Au-delà, macOS n'a plus de quoi faire tourner le système ; le symptôme est
  # un gel de l'interface, pas un message d'erreur.
  local max_safe=$(( mem_mb * 85 / 100 ))
  if [ "${target_mb}" -gt "${max_safe}" ]; then
    ais_die 1 "Refus : ${target_mb} Mo dépasse 85 % de la mémoire installée (${mem_mb} Mo).
       Plafond de sécurité : ${max_safe} Mo."
  fi

  # Conversion d'unité pour la clé historique.
  value="${target_mb}"
  [ "${key}" = "${METAL_SYSCTL_KEY_LEGACY}" ] && value=$(( target_mb * 1048576 ))

  ais_info "Application de ${key}=${value}  (${target_mb} Mo)"
  ais_warn "sudo est nécessaire : ce réglage est global au système."
  sudo sysctl -w "${key}=${value}" >/dev/null \
    || ais_die 1 "Échec de l'application (SIP ? version de macOS ?)"
  ais_ok "Plafond Metal porté à ${target_mb} Mo"
  ais_info "Non persistant : réappliqué au boot par com.aistack.vram
       → ai-manager.sh install-launchd"
}

cmd_vram() {
  local action="${1:-show}"
  case "${action}" in
    show)  ais_header "Plafond mémoire Metal"; ais_vram_show ;;
    set)
      # Argument : soit un profil connu, soit une valeur explicite en Mo.
      local arg="${2:-${AI_STACK_PROFILE}}" target
      case "${arg}" in
        chat|heavy|image) target="$(ais_vram_target_for "${arg}")" ;;
        ''|*[!0-9]*) ais_die 64 "Usage : ai-manager.sh vram set [chat|heavy|image|<Mo>]" ;;
        *) target="${arg}" ;;
      esac
      ais_vram_set "${target}"
      ;;
    reset)
      local key; key="$(ais_vram_key)" || ais_die 1 "Clé introuvable"
      ais_info "Rétablissement du comportement par défaut d'Apple"
      sudo sysctl -w "${key}=0" >/dev/null
      ais_ok "Plafond Metal réinitialisé"
      ;;
    *) ais_die 64 "Usage : ai-manager.sh vram [show|set <profil|Mo>|reset]" ;;
  esac
}


# =============================================================================
#  BLOC 11 — COMMANDE : profile  (arbitrage global de la mémoire)
# =============================================================================
#
#  Un profil est un ARBITRAGE, pas un réglage isolé : sur mémoire unifiée,
#  augmenter la part de Metal, c'est mécaniquement réduire celle de la VM
#  Colima et du système. Les trois leviers bougent ensemble.
# =============================================================================

cmd_profile() {
  local action="${1:-show}"

  case "${action}" in
    show)
      ais_header "Profil de ressources"
      printf '  Profil actif : %s%s%s\n\n' "${C_BOLD}" "${AI_STACK_PROFILE}" "${C_RESET}"
      printf '  %-8s %-14s %-12s %s\n' 'PROFIL' 'METAL (Mo)' 'COLIMA (Go)' 'USAGE VISÉ'
      printf '  %-8s %-14s %-12s %s\n' 'chat'  "${METAL_WIRED_LIMIT_MB_CHAT}"  '8' "quotidien : LLM 14B-32B Q4 + toutes les interfaces"
      printf '  %-8s %-14s %-12s %s\n' 'heavy' "${METAL_WIRED_LIMIT_MB_HEAVY}" '4' "gros modèle : 70B Q4 ou 32B Q8, interfaces réduites"
      printf '  %-8s %-14s %-12s %s\n' 'image' "${METAL_WIRED_LIMIT_MB_IMAGE}" '6' "ComfyUI prioritaire, LLM déchargés"
      printf '\n  Changer :  ai-manager.sh profile chat|heavy|image\n\n'
      ;;

    chat|heavy|image)
      local target colima_mem
      target="$(ais_vram_target_for "${action}")"
      case "${action}" in
        chat)  colima_mem=8 ;;
        heavy) colima_mem=4 ;;
        image) colima_mem=6 ;;
      esac

      ais_header "Bascule vers le profil « ${action} »"

      # 1. Décharger les modèles résidents : indispensable AVANT de changer le
      #    plafond, sinon un modèle déjà chargé occupe une mémoire que le
      #    nouveau plafond ne prévoit plus.
      cmd_models unload || true

      # 2. En profil image, on va plus loin : Ollama est arrêté pour rendre
      #    la totalité de son empreinte.
      if [ "${action}" = "image" ]; then
        ais_info "Profil image : arrêt d'Ollama pour libérer la mémoire"
        ais_stop_native ollama || true
      fi

      # 3. Ajuster le plafond Metal.
      ais_vram_set "${target}"

      # 4. Ajuster la VM Colima. Colima ne redimensionne pas à chaud : il faut
      #    la redémarrer. On ne le fait que si la valeur change réellement.
      #
      #  ⚠ ON RETIENT SI LE REDÉMARRAGE A RÉELLEMENT EU LIEU.
      #    Sans ce drapeau, l'étape 5 écrivait la nouvelle valeur dans .env
      #    MÊME QUAND L'UTILISATEUR VENAIT DE REFUSER le redémarrage. Le
      #    fichier annonçait alors 4 Go pendant que la VM en avait 8, et la
      #    divergence s'auto-entretenait : au passage suivant, le test
      #    `${COLIMA_MEMORY} != ${colima_mem}` comparait la valeur ÉCRITE à la
      #    valeur VOULUE, les trouvait égales, et sautait le redémarrage. La VM
      #    restait à 8 Go indéfiniment, `status` affichait 4, et plus rien dans
      #    la stack ne pouvait révéler l'écart : refuser une fois suffisait à
      #    rendre la commande définitivement inopérante sur ce levier.
      local colima_applique=1
      if [ "${COLIMA_MEMORY}" != "${colima_mem}" ]; then
        ais_info "Mémoire Colima : ${COLIMA_MEMORY} Go → ${colima_mem} Go (redémarrage requis)"
        if ais_confirm "Redémarrer Colima maintenant ?"; then
          ais_stop_colima
          COLIMA_MEMORY="${colima_mem}"
          export COLIMA_MEMORY
          ais_start_colima
        else
          colima_applique=0
          ais_warn "Colima reste à ${COLIMA_MEMORY} Go — la bascule est PARTIELLE.
       .env n'est volontairement pas modifié sur ce point : il doit continuer
       de décrire la VM telle qu'elle tourne réellement, sans quoi la
       prochaine bascule croirait n'avoir rien à faire.
       → Pour terminer plus tard :  ai-manager.sh profile ${action}"
        fi
      fi

      # 5. Persister le choix dans .env, pour que le profil survive au reboot.
      #    `sed -i ''` est la syntaxe BSD/macOS (GNU sed s'écrit `sed -i`).
      #    L'enchaînement `|| sed -i` couvre les deux, dans cet ordre : sur
      #    macOS la première forme réussit, sur GNU elle échoue proprement
      #    (« '' » y est lu comme un script vide et le motif comme un nom de
      #    fichier) et la seconde prend le relais.
      ais_sed_inplace "s|^AI_STACK_PROFILE=.*|AI_STACK_PROFILE=\"${action}\"|" \
        "${AI_STACK_ROOT}/.env"

      #  On n'enregistre la mémoire Colima QUE si elle a été appliquée :
      #  .env décrit l'état réel, pas l'intention.
      if [ "${colima_applique}" -eq 1 ]; then
        ais_sed_inplace "s|^COLIMA_MEMORY=.*|COLIMA_MEMORY=\"${colima_mem}\"|" \
          "${AI_STACK_ROOT}/.env"
        ais_ok "Profil « ${action} » appliqué et enregistré"
      else
        ais_ok "Profil « ${action} » enregistré — plafond Metal appliqué."
        ais_warn "Mémoire Colima NON appliquée : la bascule reste à terminer."
      fi
      ;;

    *) ais_die 64 "Usage : ai-manager.sh profile [show|chat|heavy|image]" ;;
  esac
}



# =============================================================================
#  BLOC 12bis — COMMANDE : context  (fenêtre de contexte locale)
# =============================================================================
#
#  POURQUOI CETTE COMMANDE EXISTE
#  ------------------------------
#  La fenêtre de contexte locale est le seul réglage de la stack qui arbitre
#  DIRECTEMENT entre mémoire unifiée et facture cloud :
#
#      fenêtre trop petite  →  dépassement  →  context_window_fallbacks
#                           →  cloud-longctx  →  PAYANT
#      fenêtre plus grande  →  pas de dépassement  →  0 €
#                           →  mais du KV cache en plus, pris sur Metal
#
#  Sans outil, changer ce réglage demande d'éditer DEUX fichiers (.env pour
#  Ollama, config.yaml pour les cinq déclarations `max_input_tokens`), de ne
#  pas oublier le seuil du garde-fou de contexte qui doit rester en dessous,
#  puis de redémarrer les deux services. Quatre occasions de se tromper, dont
#  trois échouent SILENCIEUSEMENT : la stack continue de tourner avec des
#  valeurs incohérentes, et l'incohérence ne se voit que sur la facture.
#
#  Cette commande fait les quatre d'un coup, et chiffre le coût avant.
#
#  ⚠ POURQUOI ON RÉÉCRIT config.yaml AU LIEU D'Y METTRE os.environ/
#  ---------------------------------------------------------------
#  `max_input_tokens` doit être un ENTIER. La substitution `os.environ/NOM` de
#  LiteLLM produit une chaîne. Plutôt que de parier sur une conversion
#  implicite qui pourrait changer d'une version à l'autre, on réécrit
#  franchement le littéral — et config.yaml porte un avertissement disant que
#  ces lignes sont générées.
# =============================================================================

# --- Conversion « 64k » / « 65536 » → nombre de jetons ------------------------
#  Accepter les deux formes n'est pas de la coquetterie : on raisonne en « 64k »
#  et on écrit 65536. Refuser l'un des deux garantit une erreur de saisie.
ais_parse_context() {
  local raw="${1}" num
  # Bash 3.2 n'a pas ${var,,} : on passe par tr.
  raw="$(printf '%s' "${raw}" | tr '[:upper:]' '[:lower:]')"
  case "${raw}" in
    *k) num="${raw%k}"
        case "${num}" in ''|*[!0-9]*) return 1 ;; esac
        printf '%s' "$(( num * 1024 ))" ;;
    *)  case "${raw}" in ''|*[!0-9]*) return 1 ;; esac
        printf '%s' "${raw}" ;;
  esac
}

# --- Coût du KV cache, par modèle et par taille de fenêtre --------------------
#  MÉTHODE, ET SES LIMITES.
#  Le KV cache croît LINÉAIREMENT avec la longueur de contexte : c'est exact,
#  pas une approximation. Ce qui l'est moins, c'est la constante par modèle,
#  qui dépend du nombre de couches et de la GQA. On part donc de mesures
#  connues à 32k (table §2.6 de la documentation) et on interpole par taille de
#  modèle. L'ordre de grandeur est fiable ; le chiffre exact ne l'est pas.
#  → La vérité de terrain reste `ai-manager.sh models ps`, qui montre
#    l'occupation réelle des modèles chargés.
#
#  Table de référence : Go de KV à 32 768 jetons en q8_0 (1 octet/élément).
readonly AIS_KV_TABLE="\
4|1.2
8|2.4
14|2.7
24|3.3
32|4.3
70|5.1"

# Extrait le nombre de milliards de paramètres d'un tag Ollama.
#   qwen3.6:35b-a3b → 35    qwen3.6:27b-coding → 27     bge-m3 → (vide)
ais_model_params() {
  printf '%s' "${1}" | tr '[:upper:]' '[:lower:]' \
    | sed -n 's/.*[:-]\([0-9][0-9]*\)b.*/\1/p' | head -n1
}

# Fraction du KV cache réellement conservée par une famille de modèles.
#  ⚠ AJOUTÉ EN v1.8, AVEC LE PASSAGE À QWEN3.5 / QWEN3.6.
#    La table ci-dessus décrit des modèles à attention COMPLÈTE : chaque couche
#    garde ses clés et ses valeurs. Qwen3.5, Qwen3.6 et Qwen3-Next utilisent une
#    attention HYBRIDE (Gated DeltaNet) où une couche sur QUATRE seulement tient
#    un cache. Sans ce facteur, `context show` annoncerait un coût mémoire 4 fois
#    trop élevé, et dissuaderait d'élargir une fenêtre qui ne coûte presque rien
#    — c'est-à-dire pousserait vers le cloud payant pour une mauvaise raison.
#  Facteur 1 pour toute autre famille : dans le doute, on surestime.
ais_kv_family_factor() {
  case "$(printf '%s' "${1}" | tr '[:upper:]' '[:lower:]')" in
    qwen3.5*|qwen3.6*|qwen3-next*) printf '0.25' ;;
    *) printf '1' ;;
  esac
}

# Coût KV en Go pour <params_en_milliards> <jetons> [<tag du modèle>].
# Interpolation linéaire entre les deux points encadrants de la table.
ais_kv_cost() {
  local params="${1}" ctx="${2}" model="${3:-}"
  [ -z "${params}" ] && return 0
  # Facteur lié au type de cache : q8_0 = 1 octet, f16/f32 = 2 octets — puis
  # à l'architecture d'attention de la famille.
  local factor=1
  case "${OLLAMA_KV_CACHE_TYPE:-q8_0}" in
    f16|f32|fp16) factor=2 ;;
  esac
  factor="$(awk -v a="${factor}" -v b="$(ais_kv_family_factor "${model}")" 'BEGIN{print a*b}')"
  printf '%s\n' "${AIS_KV_TABLE}" | awk -F'|' -v p="${params}" -v c="${ctx}" -v f="${factor}" '
    { sz[NR]=$1; gb[NR]=$2; n=NR }
    END {
      if (p <= sz[1])  { base = gb[1] * p / sz[1] }
      else if (p >= sz[n]) { base = gb[n] * p / sz[n] }
      else {
        for (i=1; i<n; i++)
          if (p >= sz[i] && p <= sz[i+1]) {
            r = (p - sz[i]) / (sz[i+1] - sz[i])
            base = gb[i] + r * (gb[i+1] - gb[i])
            break
          }
      }
      printf "%.1f", base * (c / 32768) * f
    }'
}

# --- Tableau du coût, pour une taille de fenêtre donnée -----------------------
ais_context_table() {
  local ctx="${1}" total=0
  printf '  %-14s %-22s %11s\n' 'ALIAS' 'MODÈLE' 'KV CACHE'
  printf '  %s\n' "$(ais_repeat '─' 48)"
  local pair alias model params cost
  for pair in "fast:${OLLAMA_MODEL_FAST}" "chat:${OLLAMA_MODEL_CHAT}" \
              "smart:${OLLAMA_MODEL_SMART}" "moe:${OLLAMA_MODEL_MOE}" \
              "code:${OLLAMA_MODEL_CODE}" "vision:${OLLAMA_MODEL_VISION}"; do
    alias="local-${pair%%:*}"
    model="${pair#*:}"
    params="$(ais_model_params "${model}")"
    if [ -z "${params}" ]; then
      printf '  %-14s %-22s %10s\n' "${alias}" "${model}" '—'
      continue
    fi
    cost="$(ais_kv_cost "${params}" "${ctx}" "${model}")"
    printf '  %-14s %-22s %8s Go\n' "${alias}" "${model}" "${cost}"
    total="$(awk -v a="${total}" -v b="${cost}" 'BEGIN{printf "%.1f", a+b}')"
  done
  printf '  %s\n' "$(ais_repeat '─' 48)"
  # ⚠ La somme est un MAJORANT théorique : ces modèles ne sont jamais tous
  #   chargés en même temps (OLLAMA_MAX_LOADED_MODELS les limite). Elle sert à
  #   dimensionner le pire cas, pas à prédire l'usage courant.
  printf '  %-14s %-22s %8s Go   (si TOUS chargés — jamais le cas)\n' \
    'total' '' "${total}"
}

# Somme seule, sans affichage.
#  ⚠ SÉPARATION VOLONTAIRE de ais_context_table. Une fonction qui affiche un
#  tableau ET renvoie une valeur sur la même sortie standard oblige l'appelant
#  à choisir entre voir le tableau et lire le nombre : rediriger vers /dev/null
#  pour récupérer la valeur fait disparaître l'affichage, et l'inverse pollue
#  la valeur. Deux fonctions, deux responsabilités.
ais_context_total() {
  local ctx="${1}" total=0 pair model params cost
  for pair in "${OLLAMA_MODEL_FAST}" "${OLLAMA_MODEL_CHAT}" "${OLLAMA_MODEL_SMART}" \
              "${OLLAMA_MODEL_MOE}" "${OLLAMA_MODEL_CODE}" "${OLLAMA_MODEL_VISION}"; do
    params="$(ais_model_params "${pair}")"
    [ -z "${params}" ] && continue
    cost="$(ais_kv_cost "${params}" "${ctx}" "${pair}")"
    total="$(awk -v a="${total}" -v b="${cost}" 'BEGIN{printf "%.1f", a+b}')"
  done
  printf '%s' "${total}"
}

cmd_context() {
  local action="${1:-show}"

  case "${action}" in

    # -------------------------------------------------------------------------
    show)
      ais_header "Fenêtre de contexte locale"
      local ctx="${OLLAMA_CONTEXT_LENGTH:-32768}"
      printf '  Fenêtre courante       %s jetons  (%s k)\n' \
        "${ctx}" "$(( ctx / 1024 ))"
      printf '  Type de cache KV       %s\n' "${OLLAMA_KV_CACHE_TYPE:-q8_0}"
      #  ⚠ ON CONVERTIT AVEC LE COEFFICIENT PESSIMISTE (3,2), PAS AVEC LA
      #    MOYENNE (4). La question posée ici n'est pas « combien de jetons
      #    cela fera-t-il en général ? » mais « ce seuil peut-il, dans le pire
      #    cas, dépasser la fenêtre ? ». Diviser par 4 répondait à la première
      #    question et affichait donc un nombre RASSURANT — 26 214 jetons pour
      #    un seuil qui, sur du texte dense, en vaut 32 767.
      printf '  Seuil du garde-fou     %s caractères  (≤ %s jetons, pire cas)\n' \
        "${CONTEXT_GUARD_MAX_CHARS:-?}" \
        "$(( ${CONTEXT_GUARD_MAX_CHARS:-0} * 10 / 32 ))"
      printf '\n'
      ais_context_table "${ctx}"
      printf '\n'

      # --- Cohérence garde-fou / fenêtre --------------------------------------
      #  Le garde-fou doit couper AVANT la fenêtre, sinon il ne sert à rien.
      #
      #  ⚠ CE CONTRÔLE ÉTAIT STRUCTURELLEMENT INCAPABLE D'ÉCHOUER.
      #    Il convertissait avec le coefficient 4 (`chars / 4`) alors que
      #    `context set` écrit le seuil avec le coefficient 3,2
      #    (`target * 32 / 10`). Déclencher l'alerte aurait donc exigé
      #    CONTEXT_GUARD_MAX_CHARS ≥ 4 × fenêtre, quand la commande qui
      #    l'écrit ne dépasse jamais 3,2 × fenêtre. Autrement dit : après
      #    n'importe quel `context set`, la branche d'alerte était morte et
      #    seul le `ais_ok` pouvait s'afficher. Un voyant vert soudé au vert.
      #
      #    Les deux conversions utilisent désormais le MÊME coefficient
      #    pessimiste (3,2), et `context set` vise 90 % de la fenêtre — ce que
      #    son message annonçait déjà sans le faire. L'alerte redevient
      #    atteignable : elle se déclenche si quelqu'un relève le seuil à la
      #    main dans .env sans toucher à la fenêtre, ce qui est exactement le
      #    scénario qu'elle est censée détecter.
      local guard_tokens=$(( ${CONTEXT_GUARD_MAX_CHARS:-0} * 10 / 32 ))
      if [ "${guard_tokens}" -ge "${ctx}" ]; then
        ais_warn "Le garde-fou (~${guard_tokens} jetons) coupe APRÈS la fenêtre (${ctx}).
       Il ne protège donc de rien : les dépassements partiront sur
       cloud-longctx, qui est payant.
       → ai-manager.sh context set $(( ctx / 1024 ))k    (réaligne les deux)"
      else
        ais_ok "Garde-fou cohérent : il coupe à ~${guard_tokens} jetons, sous la fenêtre"
      fi

      # --- Mesure : ce que le garde-fou a réellement évité ---------------------
      #  C'est le chiffre qui décide s'il faut élargir la fenêtre. Sans lui,
      #  l'arbitrage mémoire/facture se fait au doigt mouillé.
      #
      #  ⚠ ON COMPTE DEUX CHOSES SÉPARÉMENT, ET C'EST TOUT L'ENJEU.
      #    Le hook écrit sur la même sortie deux lignes de sens OPPOSÉ :
      #
      #      [context-guard] local-chat : 34 → 20 messages, 91 032 caractères
      #      [context-guard] ignoré (erreur : name 'json' is not defined)
      #
      #    La première dit « j'ai fait mon travail ». La seconde dit « je n'ai
      #    RIEN fait, et j'ai avalé la raison ». Un `grep -c context-guard`
      #    additionnait les deux.
      #
      #    Conséquence, vécue : le jour où le hook devenait inerte — une faute
      #    d'import suffit, son point d'entrée avale toute exception pour ne
      #    jamais casser les cinq clients — il émettait UNE ligne d'erreur PAR
      #    REQUÊTE. Le compteur explosait, et cette page annonçait des
      #    milliers de « troncatures observées » avec le conseil d'élargir la
      #    fenêtre. L'indicateur atteignait son maximum au moment précis où la
      #    protection n'existait plus, et poussait à dépenser de la mémoire
      #    pour résoudre un problème qui n'était pas celui-là.
      #
      #    On distingue donc les deux motifs, et une seule erreur suffit à
      #    déclencher une alerte : elle vaut panne, pas statistique.
      local logdir="${AI_STACK_LOGS}/litellm" hits=0 errs=0
      if [ -d "${logdir}" ]; then
        hits="$(grep -ch 'context-guard.*messages,' "${logdir}"/*.log 2>/dev/null \
                 | awk '{s+=$1} END{print s+0}')"
        errs="$(grep -ch 'context-guard. ignoré' "${logdir}"/*.log 2>/dev/null \
                 | awk '{s+=$1} END{print s+0}')"
      fi
      printf '\n  Troncatures observées  %s\n' "${hits}"
      printf '  Erreurs avalées        %s\n' "${errs}"

      if [ "${errs}" -gt 0 ]; then
        ais_error "Le garde-fou a rencontré ${errs} erreur(s) et les a AVALÉES.
       Il ne protège donc plus rien : chaque requête part entière, et tout
       dépassement de fenêtre s'en va sur cloud-longctx, qui est payant.
       Rien d'autre ne le signalera — le proxy répond, les modèles marchent.
       → Diagnostic :  ai-manager.sh doctor guard
       → Cause exacte : grep 'context-guard. ignoré' ${logdir}/*.log | tail -1"
      fi

      if [ "${hits}" -gt 0 ]; then
        ais_info "Chaque troncature est un dépassement de fenêtre — donc un
       appel cloud-longctx — qui n'a PAS eu lieu.
       Au-delà d'une vingtaine par mois, élargir la fenêtre devient
       moins cher que de payer les escalades :
           ai-manager.sh context cost 64k"
      elif [ "${errs}" -eq 0 ]; then
        #  Zéro des deux côtés n'est pas forcément une bonne nouvelle : c'est
        #  aussi ce qu'affiche un proxy qui n'a jamais tourné, ou dont les
        #  journaux viennent d'être tournés par newsyslog. On le dit, plutôt
        #  que de laisser lire « tout va bien » dans une absence de données.
        ais_info "Aucune trace dans ${logdir}.
       Soit aucun dépassement n'a eu lieu, soit le proxy n'a pas encore
       tourné, soit les journaux ont été tournés (newsyslog).
       Pour lever le doute :  ai-manager.sh doctor guard"
      fi
      ;;

    # -------------------------------------------------------------------------
    cost)
      local target
      target="$(ais_parse_context "${2:-}")" \
        || ais_die 64 "Taille invalide : « ${2:-} ». Attendu : 32768 ou 32k."
      ais_header "Simulation — fenêtre de ${target} jetons"
      local cur="${OLLAMA_CONTEXT_LENGTH:-32768}"
      printf '  Actuelle : %s jetons        Simulée : %s jetons\n\n' "${cur}" "${target}"
      ais_context_table "${target}"
      printf '\n'

      # Comparaison chiffrée avec l'existant, modèle de conversation en tête :
      # c'est celui qui est chargé en permanence.
      local p_chat c_now c_new delta
      p_chat="$(ais_model_params "${OLLAMA_MODEL_CHAT}")"
      if [ -n "${p_chat}" ]; then
        c_now="$(ais_kv_cost "${p_chat}" "${cur}" "${OLLAMA_MODEL_CHAT}")"
        c_new="$(ais_kv_cost "${p_chat}" "${target}" "${OLLAMA_MODEL_CHAT}")"
        delta="$(awk -v a="${c_new}" -v b="${c_now}" 'BEGIN{printf "%+.1f", a-b}')"
        ais_info "Sur ${OLLAMA_MODEL_CHAT} (chargé en permanence) :
       ${c_now} Go → ${c_new} Go, soit ${delta} Go de mémoire unifiée."
      fi
      printf '  Application :  ai-manager.sh context set %s\n' "${2}"
      ;;

    # -------------------------------------------------------------------------
    set)
      local target
      target="$(ais_parse_context "${2:-}")" \
        || ais_die 64 "Taille invalide : « ${2:-} ». Attendu : 32768 ou 32k."

      # Bornes de bon sens. En dessous de 4k un modèle instruit ne tient pas sa
      # consigne système ; au-delà de 256k on est hors de portée de cette
      # machine quel que soit le modèle.
      [ "${target}" -lt 4096 ] \
        && ais_die 64 "Fenêtre trop petite (${target}). Minimum raisonnable : 4096."
      [ "${target}" -gt 262144 ] \
        && ais_die 64 "Fenêtre trop grande (${target}) pour 64 Go de mémoire unifiée."

      local cur="${OLLAMA_CONTEXT_LENGTH:-32768}"
      ais_header "Fenêtre de contexte : ${cur} → ${target} jetons"
      ais_context_table "${target}"
      printf '\n'

      # --- Contrôle mémoire : la nouvelle fenêtre tient-elle sous Metal ? -----
      # ⚠ METAL_WIRED_LIMIT_MB n'existe pas : .env ne définit que les trois
      #  variantes par profil. Lire la variable inexistante affichait toujours
      #  40 Go, y compris en profil `heavy` (50 Go) — un chiffre faux dans une
      #  commande dont le seul but est d'aider à arbitrer la mémoire.
      local metal_var metal_mb
      metal_var="METAL_WIRED_LIMIT_MB_$(printf '%s' "${AI_STACK_PROFILE:-chat}" \
                  | tr '[:lower:]' '[:upper:]')"
      eval "metal_mb=\"\${${metal_var}:-40960}\""
      local metal_gb=$(( metal_mb / 1024 ))
      local biggest
      biggest="$(ais_kv_cost "$(ais_model_params "${OLLAMA_MODEL_SMART}")" "${target}" "${OLLAMA_MODEL_SMART}")"
      ais_info "Plafond Metal du profil « ${AI_STACK_PROFILE:-chat} » : ${metal_gb} Go.
       KV du plus gros modèle à cette fenêtre : ${biggest} Go
       (à ajouter aux poids du modèle, pas à la place)."

      if ! ais_confirm "Appliquer la fenêtre de ${target} jetons ?"; then
        ais_info "Annulé — rien n'a été modifié."
        return 0
      fi

      # --- 1. Ollama, via .env ------------------------------------------------
      ais_set_env_var OLLAMA_CONTEXT_LENGTH "${target}" "${AI_STACK_ROOT}/.env"
      ais_ok ".env : OLLAMA_CONTEXT_LENGTH = ${target}"

      # --- 2. Le garde-fou doit rester SOUS la fenêtre ------------------------
      #  DEUX FACTEURS DISTINCTS, ET C'EST IMPORTANT DE NE PAS LES CONFONDRE :
      #
      #    a) 3,2 caractères par jeton — la BORNE PESSIMISTE. Le français
      #       tourne entre 3,5 et 4 ; retenir 3,2 garantit que le seuil en
      #       caractères ne vaudra jamais PLUS de jetons que prévu. Sous-
      #       estimer fait tronquer un peu tôt : l'erreur inoffensive. Sur-
      #       estimer laisserait passer le dépassement, donc l'escalade
      #       payante vers cloud-longctx.
      #
      #    b) × 0,9 — la MARGE. Sans elle, le seuil vaut exactement la
      #       fenêtre dans le pire cas : le garde-fou couperait au jeton près
      #       où le modèle refuse, ce qui n'est pas un frein mais une course.
      #       C'est aussi ce que le message ci-dessous promettait déjà
      #       (« ≈ 90 % de la fenêtre ») sans le calculer — la marge existait
      #       dans la documentation et nulle part ailleurs.
      #
      #  3,2 × 0,9 = 2,88 caractères par jeton, soit `target * 288 / 100`.
      #  Ce même produit est la valeur par défaut de CONTEXT_GUARD_MAX_CHARS
      #  dans .env.example ET dans context_guard.py : 32768 × 2,88 = 94 371.
      #  Les trois doivent bouger ensemble — `doctor config` le vérifie.
      local guard_chars=$(( target * 288 / 100 ))
      ais_set_env_var CONTEXT_GUARD_MAX_CHARS "${guard_chars}" "${AI_STACK_ROOT}/.env"
      ais_ok ".env : CONTEXT_GUARD_MAX_CHARS = ${guard_chars} caractères
       soit ≤ $(( guard_chars * 10 / 32 )) jetons dans le pire cas, contre une
       fenêtre de ${target} — 10 % de marge, comme prévu."

      # --- 3. Les cinq déclarations de LiteLLM --------------------------------
      local cfg="${AI_STACK_CONF}/litellm/config.yaml" n
      n="$(grep -c '^      max_input_tokens: ' "${cfg}" 2>/dev/null || echo 0)"
      if [ "${n}" -eq 0 ]; then
        ais_warn "Aucune ligne max_input_tokens trouvée dans ${cfg}.
       LiteLLM continuera d'annoncer l'ancienne fenêtre aux clients, et
       enable_pre_call_checks écartera des backends à tort."
      else
        #  `_opt` (et non `ais_sed_inplace`) : réappliquer la fenêtre déjà en
        #  place est légitime et ne doit pas échouer. Le cas « aucune ligne
        #  trouvée » est déjà couvert par le test `n -eq 0` ci-dessus, qui est
        #  le vrai garde-fou ici.
        ais_sed_inplace_opt \
          "s|^      max_input_tokens: .*|      max_input_tokens: ${target}|" "${cfg}"

        #  Relecture — même principe que pour .env : on ne fait pas confiance
        #  au code de retour de sed, on vérifie que les ${n} lignes portent
        #  bien la nouvelle valeur. Une seule ligne restée en arrière suffirait
        #  à ce que LiteLLM annonce deux fenêtres différentes selon l'alias, et
        #  que `enable_pre_call_checks` écarte des backends sans explication.
        local restantes
        restantes="$(grep -c "^      max_input_tokens: ${target}\$" "${cfg}" || printf 0)"
        if [ "${restantes}" -ne "${n}" ]; then
          ais_die 65 "config.yaml : ${restantes}/${n} déclarations portent ${target}.
       Les autres sont restées à l'ancienne valeur : LiteLLM annoncerait des
       fenêtres différentes selon l'alias, et écarterait des backends au
       hasard via enable_pre_call_checks.
       → grep -n 'max_input_tokens' ${cfg}"
        fi
        ais_ok "config.yaml : ${n} déclarations max_input_tokens mises à jour"
      fi

      # --- 4. Ce qui doit redémarrer ------------------------------------------
      #  Les modèles déjà chargés gardent LEUR fenêtre : elle est fixée à
      #  l'allocation du KV cache. Sans déchargement, le nouveau réglage ne
      #  s'applique qu'au prochain chargement — donc « ça n'a rien changé ».
      ais_info "Pour que ce soit effectif :
       ai-manager.sh models unload      ← indispensable : un modèle déjà
                                          chargé garde son ancienne fenêtre
       ai-manager.sh restart ollama
       ai-manager.sh restart litellm"

      if ais_confirm "Enchaîner maintenant (déchargement + redémarrages) ?"; then
        cmd_models unload || true
        cmd_restart ollama || true
        cmd_restart litellm || true
        ais_ok "Fenêtre de ${target} jetons active."
      fi
      ;;

    *)
      ais_die 64 "Usage : ai-manager.sh context [show|cost <taille>|set <taille>]

  show          état courant, coût mémoire, cohérence du garde-fou
  cost <taille> simule sans appliquer      (ex : cost 64k)
  set  <taille> applique .env + config.yaml + garde-fou, puis propose
                de décharger et redémarrer   (ex : set 64k)

  La taille s'écrit indifféremment « 65536 » ou « 64k »."
      ;;
  esac
}

# =============================================================================
#  BLOC 12 — COMMANDE : net  (réseau, IP virtuelle, ports)
# =============================================================================

cmd_net() {
  local action="${1:-status}"

  case "${action}" in
    status)
      ais_header "Topologie réseau"

      # --- Mesh VPN ---
      printf '\n%s  MESH VPN (Tailscale)%s\n' "${C_BOLD}" "${C_RESET}"
      if ais_has tailscale; then
        local ts_ip ts_status
        ts_ip="$(ais_tailscale_ip || true)"
        if [ -n "${ts_ip}" ]; then
          printf '  IP virtuelle           %s%s%s\n' "${C_GREEN}" "${ts_ip}" "${C_RESET}"
          printf '  Nom MagicDNS           %s\n' "${TAILSCALE_HOSTNAME:-non renseigné dans .env}"
          # `tailscale status` liste les pairs joignables.
          ts_status="$(tailscale status --peers=false 2>/dev/null | head -n1 || true)"
          [ -n "${ts_status}" ] && printf '  État                   %s\n' "${ts_status}"
          if [ "${ts_ip}" != "${TAILSCALE_IP:-}" ]; then
            ais_warn "TAILSCALE_IP dans .env (${TAILSCALE_IP:-vide}) ≠ IP réelle (${ts_ip}).
       Corrigez .env puis :  ai-manager.sh restart containers"
          fi
        else
          ais_warn "Tailscale installé mais non connecté  →  sudo tailscale up"
        fi
      else
        ais_warn "Tailscale absent  →  brew install tailscale
       Sans mesh VPN, aucun accès distant n'est possible sans ouvrir de port."
      fi

      # --- VPN commercial sortant ---
      printf '\n%s  VPN COMMERCIAL SORTANT%s\n' "${C_BOLD}" "${C_RESET}"
      #  Les clients VPN créent des interfaces utun.
      #
      #  ⚠ LE NOMBRE D'INTERFACES NE DIT RIEN — c'est la ROUTE qui compte.
      #    Ce bloc alertait dès qu'il voyait plus de deux utun. Or macOS en
      #    crée déjà plusieurs de lui-même (relais privé iCloud, services
      #    système), et Tailscale en ajoute une : un Mac parfaitement sain,
      #    sans le moindre VPN commercial, en affiche couramment quatre.
      #    L'avertissement se déclenchait donc TOUJOURS. Un message qui
      #    s'affiche toujours n'apprend rien et, pire, apprend à ne plus lire
      #    les messages — c'est le voyant qu'on finit par masquer avec du
      #    ruban adhésif.
      #
      #    La vraie question est : « un tunnel capte-t-il le trafic sortant, au
      #    point de router aussi la plage Tailscale ? » Elle se lit sur la
      #    route par défaut, pas dans un décompte d'interfaces.
      local utuns route_if
      utuns="$(ifconfig -l 2>/dev/null | tr ' ' '\n' | grep -c '^utun' || true)"
      route_if="$(route -n get default 2>/dev/null \
                   | awk '/interface:/ {print $2}' || true)"
      printf '  Interfaces utun        %s   %s\n' "${utuns:-0}" \
        "$([ "${utuns:-0}" -gt 0 ] && printf '(macOS en crée plusieurs seul)' || printf '')"
      printf '  Route par défaut       %s\n' "${route_if:-n/a}"

      case "${route_if}" in
        utun*)
          ais_warn "Le trafic sortant part par ${route_if} : un tunnel capte TOUT.
       Si c'est un VPN commercial, vérifiez que la plage Tailscale
       100.64.0.0/10 est exclue du tunnel (split tunneling), sans quoi
       l'accès distant à cette machine passera par le fournisseur VPN —
       ou ne passera pas du tout."
          ;;
        '')
          ais_warn "Aucune route par défaut : la machine n'a pas d'accès réseau
       sortant. Les fournisseurs cloud et les téléchargements de modèles
       échoueront." ;;
      esac

      # --- Ports en écoute ---
      cmd_net ports
      ;;

    ports)
      printf '\n%s  PORTS EN ÉCOUTE (services de la stack)%s\n' "${C_BOLD}" "${C_RESET}"
      printf '  %-14s %-22s %-9s %s\n' 'SERVICE' 'ADRESSE' 'ÉTAT' 'EXPOSITION'
      local svc port bind state color exposure
      for svc in ollama litellm mlx rerank audio comfyui open-webui \
                 ai-bus anythingllm postgres valkey n8n searxng; do
        port="$(ais_service_port "${svc}" 2>/dev/null || true)"
        [ -n "${port}" ] || continue
        bind="$(ais_service_bind "${svc}" 2>/dev/null || true)"
        if ais_port_open "${bind}" "${port}" ; then
          state='OUVERT'; color="${C_GREEN}"
        else
          state='fermé';  color="${C_DIM}"
        fi
        # Analyse de l'exposition : c'est le contrôle de sécurité clé.
        case "${bind}" in
          127.0.0.1|localhost) exposure='local uniquement' ;;
          100.*)               exposure='mesh VPN' ;;
          0.0.0.0|'')          exposure="${C_RED}TOUTES INTERFACES — À CORRIGER${C_RESET}" ;;
          *)                   exposure="${bind}" ;;
        esac
        printf '  %-14s %-22s %b%-9s%b %b\n' \
          "${svc}" "${bind}:${port}" "${color}" "${state}" "${C_RESET}" "${exposure}"
      done

      # --- Contrôle indépendant : que voit réellement le système ? ---
      # `lsof` révèle un service qui écouterait sur 0.0.0.0 sans qu'on l'ait
      # demandé (mauvaise configuration, application tierce).
      printf '\n%s  VÉRIFICATION INDÉPENDANTE (lsof)%s\n' "${C_BOLD}" "${C_RESET}"
      #  ⚠ PORTÉE RÉELLE DE CE CONTRÔLE — il faut la dire, sinon il rassure
      #    plus qu'il ne vérifie.
      #    Sans privilèges, `lsof` ne montre que les processus de
      #    L'UTILISATEUR COURANT. Un démon système ou un service installé par
      #    un autre compte qui écouterait sur 0.0.0.0 n'apparaîtrait PAS. La
      #    formulation précédente — « Aucun service n'écoute sur 0.0.0.0,
      #    posture Zero-Trust respectée » — affirmait donc bien davantage que
      #    ce que la commande avait regardé.
      #
      #    On énonce désormais le périmètre dans le message lui-même, et on
      #    indique comment élargir. Un contrôle honnête sur son propre champ
      #    vaut mieux qu'un satisfecit global.
      if ais_has lsof; then
        local wide
        wide="$(lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null \
                 | awk '$9 ~ /^\*:/ {print "  " $1 "  " $9}' | sort -u || true)"
        if [ -n "${wide}" ]; then
          ais_warn "Processus écoutant sur TOUTES les interfaces :"
          printf '%s\n' "${wide}"
          ais_info "Chacun est joignable depuis le réseau local, donc hors du
       mesh VPN. Reliez-les à 127.0.0.1 ou à l'IP Tailscale."
        else
          #  ⚠ PAS D'APOSTROPHE DANS UN ${VAR:-défaut} — bash la lit comme une
          #    OUVERTURE de chaîne simple, même à l'intérieur de guillemets
          #    doubles, et avale le reste du fichier jusqu'à la prochaine
          #    apostrophe. L'erreur de syntaxe se signale alors des dizaines
          #    de lignes plus loin, sur une ligne parfaitement correcte.
          ais_ok "Aucun processus du compte ${USER:-courant} n'écoute sur 0.0.0.0."
          ais_info "Portée : lsof sans privilèges ne voit QUE vos propres
       processus. Un démon système exposé n'apparaîtrait pas ici.
       → Contrôle complet :  sudo lsof -nP -iTCP -sTCP:LISTEN"
        fi
      else
        #  Sans cette branche, l'absence de lsof faisait afficher le titre de
        #  section puis... rien. Une section vide se lit comme « rien à
        #  signaler », alors qu'elle signifie « je n'ai pas regardé ».
        ais_warn "lsof absent : le contrôle indépendant d'exposition n'a PAS eu lieu.
       Le tableau ci-dessus ne reflète que ce que .env DÉCLARE, pas ce que le
       système fait réellement.  →  brew install lsof"
      fi
      printf '\n'
      ;;

    *) ais_die 64 "Usage : ai-manager.sh net [status|ports]" ;;
  esac
}


# =============================================================================
#  BLOC 13 — COMMANDE : logs  (consultation, rotation, purge)
# =============================================================================
#
#  STRATÉGIE ANTI-EXPLOSION DES JOURNAUX — TROIS NIVEAUX
#  ----------------------------------------------------
#   1. CONTENEURS   : log-opts max-size/max-file dans compose.yml
#                     → borne DURE, appliquée par le démon Docker.
#   2. BARE-METAL   : newsyslog (natif macOS), configuré par
#                     conf/newsyslog/ai-stack.conf
#                     → rotation + compression toutes les 30 min.
#   3. FILET DE SÉCURITÉ : `logs purge` ci-dessous, déclenché par launchd,
#                     qui applique une rétention en JOURS et un quota global
#                     en Mo — cas que newsyslog ne couvre pas (répertoires qui
#                     grossissent par NOMBRE de fichiers).
# =============================================================================

cmd_logs() {
  local action="${1:-list}"
  shift || true

  case "${action}" in

    # ---- Inventaire et volumétrie -------------------------------------------
    list|size)
      ais_header "Journaux de la stack"
      printf '  %-14s %10s  %s\n' 'SERVICE' 'TAILLE' 'FICHIER'
      local dir svc size
      for dir in "${AI_STACK_LOGS}"/*; do
        [ -d "${dir}" ] || continue
        svc="$(basename "${dir}")"
        size="$(du -sh "${dir}" 2>/dev/null | cut -f1)"
        printf '  %-14s %10s  %s\n' "${svc}" "${size}" "${dir}"
      done
      printf '\n  %-14s %10s\n' 'TOTAL' "$(du -sh "${AI_STACK_LOGS}" 2>/dev/null | cut -f1)"
      printf '  Quota configuré : %s Mo  |  Rétention : %s jours\n\n' \
        "${LOG_TOTAL_QUOTA_MB}" "${LOG_RETENTION_DAYS}"
      ;;

    # ---- Consultation --------------------------------------------------------
    show|tail|cat)
      local svc="${1:-}"
      [ -n "${svc}" ] || ais_die 64 "Usage : ai-manager.sh logs show <service> [-f]"
      shift || true
      local follow=0
      [ "${1:-}" = "-f" ] && follow=1

      local type
      type="$(ais_service_type "${svc}" 2>/dev/null || true)"

      if [ "${type}" = "container" ]; then
        # Journaux de conteneur : lus via le démon, jamais dans un fichier.
        ais_docker_up || ais_die 69 "Runtime de conteneurs arrêté"
        if [ "${follow}" -eq 1 ]; then
          ais_compose logs -f --tail=100 "${svc}"
        else
          ais_compose logs --tail=200 "${svc}"
        fi
      else
        local file="${AI_STACK_LOGS}/${svc}/${svc}.log"
        [ -f "${file}" ] || ais_die 66 "Journal introuvable : ${file}"
        if [ "${follow}" -eq 1 ]; then
          tail -f "${file}"
        else
          tail -n 200 "${file}"
        fi
      fi
      ;;

    # ---- Rotation manuelle ---------------------------------------------------
    rotate)
      ais_header "Rotation des journaux"
      # On demande à newsyslog d'appliquer NOTRE configuration immédiatement,
      # sans attendre son cycle de 30 minutes.
      # -v : verbeux   -f : fichier de configuration explicite
      if [ -f /etc/newsyslog.d/ai-stack.conf ]; then
        ais_info "Application de /etc/newsyslog.d/ai-stack.conf"
        sudo newsyslog -v -f /etc/newsyslog.d/ai-stack.conf || true
        ais_ok "Rotation effectuée"
      else
        ais_warn "Configuration newsyslog non installée
       → ai-manager.sh install-logrotate"
      fi
      ;;

    # ---- Purge (rétention + quota) -------------------------------------------
    purge|clean)
      ais_header "Purge des journaux"

      #  ═══════════════════════════════════════════════════════════════════
      #   GARDE-FOUS PRÉALABLES — cette commande SUPPRIME et TRONQUE.
      #  ═══════════════════════════════════════════════════════════════════
      #
      #  DÉFAUT CORRIGÉ ICI : les trois seuils venaient de .env sans qu'aucun
      #  ne soit vérifié, et les trois `find` étaient suffixés de
      #  `2>/dev/null`. Une variable vide donnait donc :
      #
      #      find … -mtime "+"        → find refuse l'expression
      #      2>/dev/null              → le refus est masqué
      #      removed reste à 0        → « Archives supprimées : 0 »
      #      ais_ok "Purge terminée"  → succès annoncé
      #
      #  La commande ne purgeait RIEN et le disait « terminée ». Or c'est le
      #  troisième et dernier filet contre l'explosion des journaux : quand il
      #  ne fonctionne pas, personne ne l'apprend avant que le disque soit
      #  plein. Un no-op silencieux est ici la pire issue possible — pire
      #  qu'une erreur, qui aurait au moins alerté.
      #
      #  On échoue donc bruyamment sur toute variable manquante, AVANT de
      #  toucher au moindre fichier.
      ais_require_vars AI_STACK_LOGS LOG_RETENTION_DAYS \
                       LOG_TOTAL_QUOTA_MB NEWSYSLOG_MAX_SIZE_KB

      #  Les trois seuils doivent être des ENTIERS. « 7 jours » ou « 500Mo »
      #  passeraient ais_require_vars (non vides) et feraient échouer find de
      #  la même façon silencieuse.
      local seuil
      for seuil in LOG_RETENTION_DAYS LOG_TOTAL_QUOTA_MB NEWSYSLOG_MAX_SIZE_KB; do
        case "${!seuil}" in
          ''|*[!0-9]*)
            ais_die 78 "${seuil} vaut « ${!seuil} » : un nombre entier est attendu.
       find rejetterait l'expression, et la purge n'effacerait rien tout en
       annonçant avoir réussi." ;;
        esac
      done

      #  ⚠ ON REFUSE DE PURGER UNE RACINE DANGEREUSE.
      #    AI_STACK_LOGS vaut « ${AI_STACK_ROOT}/logs ». Si AI_STACK_ROOT est
      #    vide — .env incomplet, variable exportée à tort ailleurs — la valeur
      #    devient « /logs ». Les chemins ci-dessous sont refusés non parce
      #    qu'ils sont probables, mais parce que le coût d'une erreur y est
      #    sans commune mesure avec celui d'un contrôle de trois lignes.
      case "${AI_STACK_LOGS}" in
        /|/logs|"${HOME}"|"${HOME}/"|/var|/var/log|/tmp|/Users|/Users/*/|'')
          ais_die 78 "AI_STACK_LOGS vaut « ${AI_STACK_LOGS} » — purge REFUSÉE.
       Ce chemin est hors du périmètre de la stack. Vérifiez AI_STACK_ROOT
       dans .env : il doit désigner la racine de l'écosystème (ex. ~/ai-stack)." ;;
      esac
      [ -d "${AI_STACK_LOGS}" ] || ais_die 66 \
        "Répertoire de journaux introuvable : ${AI_STACK_LOGS}"

      #  Point de comparaison : sans mesure AVANT, « Purge terminée — total :
      #  380 Mo » ne dit pas si l'on vient de libérer 300 Mo ou zéro.
      local mb_avant
      mb_avant="$(du -sm "${AI_STACK_LOGS}" 2>/dev/null | cut -f1)"
      mb_avant="${mb_avant:-0}"

      # 1. Suppression par ÂGE. On ne touche qu'aux archives (.gz, .bz2, .0,
      #    .1…), jamais aux journaux actifs : supprimer un fichier ouvert ne
      #    libère pas l'espace tant que le processus tient le descripteur.
      local removed=0
      while IFS= read -r f; do
        [ -n "${f}" ] || continue
        rm -f "${f}" && removed=$(( removed + 1 ))
      done <<EOF
$(find "${AI_STACK_LOGS}" -type f \( -name '*.gz' -o -name '*.bz2' -o -name '*.[0-9]' \) \
   -mtime "+${LOG_RETENTION_DAYS}" 2>/dev/null)
EOF
      ais_info "Archives supprimées (> ${LOG_RETENTION_DAYS} jours) : ${removed}"

      # 1bis. JOURNAUX D'EXÉCUTION DATÉS.
      #
      #  ⚠ LE TROU QUE LES TROIS NIVEAUX LAISSAIENT OUVERT.
      #    `run-agent.sh` crée un fichier PAR EXÉCUTION :
      #        logs/agents/<tâche>-20260902-121500.log
      #    Aucun des trois niveaux ne les enlevait :
      #      · niveau 1 (Docker)   → ne concerne que les conteneurs ;
      #      · niveau 2 (newsyslog)→ fait tourner chaque *.log à son seuil, mais
      #        un fichier de 6 octets ne tourne jamais, et newsyslog ne
      #        SUPPRIME jamais le fichier actif — seulement ses archives ;
      #      · niveau 3 (ci-dessus)→ ne supprime que .gz, .bz2 et .N, et ne fait
      #        que TRONQUER les .log, à condition qu'ils soient volumineux.
      #
      #    Quatre cents exécutions laissaient donc quatre cents fichiers, quel
      #    que soit leur âge. Le volume reste modeste — c'est le NOMBRE qui
      #    gêne : `logs list` devient illisible, et retrouver l'exécution qui a
      #    échoué relève de l'archéologie.
      #
      #    Le plus gênant est que la documentation annonçait explicitement que
      #    le niveau 3 couvrait « les répertoires qui grossissent par NOMBRE de
      #    fichiers ». C'était exactement le cas qu'il ne couvrait pas.
      #
      #  PRUDENCE : on ne touche JAMAIS au journal canonique d'un service,
      #  c'est-à-dire logs/<svc>/<svc>.log — celui dans lequel un processus
      #  écrit peut-être en ce moment. Le test `basename != dirname.log` est
      #  la seule distinction fiable ; `-mtime` ne suffirait pas, un service
      #  arrêté depuis trois semaines ayant un journal ancien mais légitime.
      local dated=0 svc_dir base
      while IFS= read -r f; do
        [ -n "${f}" ] || continue
        svc_dir="$(basename "$(dirname "${f}")")"
        base="$(basename "${f}")"
        [ "${base}" = "${svc_dir}.log" ] && continue      # journal canonique
        rm -f "${f}" && dated=$(( dated + 1 ))
      done <<EOF
$(find "${AI_STACK_LOGS}" -type f -name '*.log' -mtime "+${LOG_RETENTION_DAYS}" 2>/dev/null)
EOF
      ais_info "Journaux d'exécution datés supprimés (> ${LOG_RETENTION_DAYS} jours) : ${dated}"

      # 2. Application du QUOTA GLOBAL. Tant que le total dépasse le quota, on
      #    supprime l'archive la plus ancienne. Boucle bornée pour ne jamais
      #    tourner indéfiniment.
      local total_mb guard=0
      total_mb="$(du -sm "${AI_STACK_LOGS}" 2>/dev/null | cut -f1)"
      while [ "${total_mb}" -gt "${LOG_TOTAL_QUOTA_MB}" ] && [ "${guard}" -lt 500 ]; do
        local oldest
        # `ls -t` trie par date de modification ; `tail -1` prend le plus vieux.
        oldest="$(find "${AI_STACK_LOGS}" -type f \( -name '*.gz' -o -name '*.[0-9]' \) \
                  -exec ls -t {} + 2>/dev/null | tail -1)"
        [ -n "${oldest}" ] || break
        ais_debug "Quota dépassé (${total_mb} Mo) — suppression de ${oldest}"
        rm -f "${oldest}"
        total_mb="$(du -sm "${AI_STACK_LOGS}" 2>/dev/null | cut -f1)"
        guard=$(( guard + 1 ))
      done

      # 3. Troncature des journaux ACTIFS devenus énormes entre deux rotations.
      #    `: > fichier` vide le fichier SANS le supprimer : le descripteur du
      #    processus reste valide, il continue d'écrire à partir de zéro.
      #    (Un `rm` obligerait à redémarrer le service pour récupérer l'espace.)
      local big
      while IFS= read -r big; do
        [ -n "${big}" ] || continue
        ais_warn "Troncature du journal actif volumineux : ${big}"
        : > "${big}"
      done <<EOF
$(find "${AI_STACK_LOGS}" -type f -name '*.log' -size "+${NEWSYSLOG_MAX_SIZE_KB}k" 2>/dev/null)
EOF

      #  Bilan CHIFFRÉ plutôt qu'un simple « terminée ». La question que se
      #  pose celui qui lance cette commande est « ai-je récupéré de la
      #  place ? », pas « la commande est-elle allée au bout ? ».
      local mb_apres libere
      mb_apres="$(du -sm "${AI_STACK_LOGS}" 2>/dev/null | cut -f1)"
      mb_apres="${mb_apres:-0}"
      libere=$(( mb_avant - mb_apres ))
      ais_ok "Purge terminée — ${mb_avant} Mo → ${mb_apres} Mo (${libere} Mo libérés)"

      #  Zéro octet libéré n'est pas forcément anormal (journaux déjà propres),
      #  mais c'est AUSSI le symptôme d'une purge qui ne fait rien. On lève le
      #  doute au lieu de laisser lire un succès dans une absence d'effet.
      if [ "${libere}" -le 0 ] && [ "${mb_apres}" -gt "${LOG_TOTAL_QUOTA_MB}" ]; then
        ais_warn "Rien n'a été libéré alors que le total (${mb_apres} Mo) dépasse
       toujours le quota (${LOG_TOTAL_QUOTA_MB} Mo).
       Les fichiers volumineux ne sont donc ni des archives (.gz, .N) ni des
       journaux actifs (.log) — les seuls motifs que cette purge connaît.
       → Inventaire :  du -sh ${AI_STACK_LOGS}/* | sort -h | tail"
      fi
      ;;

    *) ais_die 64 "Usage : ai-manager.sh logs [list|show <svc> [-f]|rotate|purge]" ;;
  esac
}


# =============================================================================
#  BLOC 14 — COMMANDE : prune  (récupération d'espace SSD)
# =============================================================================

cmd_prune() {
  ais_header "Nettoyage des ressources inutilisées"

  # --- Ressources de conteneurs ---
  if ais_docker_up; then
    printf '\n%s  AVANT NETTOYAGE%s\n' "${C_BOLD}" "${C_RESET}"
    docker system df

    #  ⚠ « -a » NE VEUT PAS DIRE « IMAGES INUTILISÉES ».
    #    Il veut dire « images qu'aucun conteneur EN COURS D'EXÉCUTION
    #    n'utilise ». La nuance est décisive dans cette stack, qui range
    #    délibérément la moitié de ses services dans le profil `ondemand` :
    #    n8n et SearXNG sont arrêtés la plupart du temps, donc leurs images
    #    partent à chaque purge, et reviennent en plusieurs centaines de Mo
    #    au prochain démarrage.
    #
    #    Le cas le plus coûteux est `ai-bus` : cette image est CONSTRUITE
    #    localement, elle ne se retélécharge pas. Compose la reconstruira
    #    automatiquement — mais cela suppose du réseau, plusieurs minutes de
    #    `pip install`, et cela échoue si le poste est hors-ligne au mauvais
    #    moment. L'ancien message — « images sans conteneur associé » —
    #    laissait croire qu'on ne retirait que du superflu.
    #
    #    On ÉNUMÈRE donc ce qui va réellement disparaître, avec les tailles,
    #    avant de demander confirmation. Un avertissement générique se
    #    survole ; une liste nominative se lit.
    local running_images menacees
    running_images="$(docker ps --format '{{.Image}}' 2>/dev/null | sort -u || true)"
    menacees="$(docker image ls --format '{{.Repository}}:{{.Tag}}|{{.Size}}' 2>/dev/null \
                | grep -v '^<none>' \
                | while IFS='|' read -r img size; do
                    grep -qxF "${img}" <<< "${running_images}" \
                      || printf '       · %-46s %s\n' "${img}" "${size}"
                  done || true)"

    ais_warn "Vont être supprimés : conteneurs arrêtés, réseaux orphelins,
       cache de construction, ET TOUTE IMAGE QU'AUCUN CONTENEUR EN COURS
       N'UTILISE — y compris celles des services « ondemand » simplement
       arrêtés.
       Les VOLUMES sont préservés (option --volumes NON utilisée) :
       vos données Qdrant, Postgres et AnythingLLM ne risquent rien."

    if [ -n "${menacees}" ]; then
      printf '\n%s  IMAGES QUI SERONT SUPPRIMÉES%s\n' "${C_BOLD}" "${C_RESET}"
      printf '%s\n' "${menacees}"
      if grep -q "${AI_STACK_PROJECT}/ai-bus" <<< "${menacees}"; then
        ais_warn "L'image ai-bus est CONSTRUITE localement : elle ne se
       retélécharge pas. Compose la reconstruira au prochain démarrage, ce qui
       exige du réseau et quelques minutes. Pour l'éviter, démarrez le bus
       avant de purger :  ai-manager.sh start core"
      fi
    else
      ais_info "Aucune image de la stack ne serait supprimée (tout tourne)."
    fi

    if ais_confirm "Lancer docker system prune ?"; then
      # `-a` retire aussi les images non utilisées par un conteneur ACTIF.
      # Nos images étant épinglées dans .env, elles seront retéléchargées si
      # nécessaire — sans surprise de version.
      docker system prune -af
      printf '\n%s  APRÈS NETTOYAGE%s\n' "${C_BOLD}" "${C_RESET}"
      docker system df
    fi
  else
    ais_info "Runtime de conteneurs arrêté — nettoyage Docker ignoré"
  fi

  # --- Journaux ---
  cmd_logs purge

  # --- Caches Python ---
  # Le cache pip peut atteindre plusieurs gigaoctets après quelques
  # installations de torch.
  if [ -d "${HOME}/Library/Caches/pip" ]; then
    local pip_size
    pip_size="$(du -sh "${HOME}/Library/Caches/pip" 2>/dev/null | cut -f1)"
    if ais_confirm "Vider le cache pip (${pip_size}) ?"; then
      rm -rf "${HOME}/Library/Caches/pip"
      ais_ok "Cache pip vidé"
    fi
  fi

  # --- Blobs Ollama orphelins ---
  # Après plusieurs `ollama rm`, des blobs peuvent rester sans manifeste.
  # On se contente de SIGNALER : la suppression manuelle d'un blob encore
  # référencé casserait un modèle.
  if [ -d "${OLLAMA_MODELS}/blobs" ]; then
    printf '\n  Blobs Ollama : %s dans %s\n' \
      "$(du -sh "${OLLAMA_MODELS}/blobs" 2>/dev/null | cut -f1)" "${OLLAMA_MODELS}/blobs"
    ais_info "Pour repartir propre : supprimez les modèles inutiles
       (ai-manager.sh models rm <modèle>), ce qui libère leurs blobs."
  fi

  # --- Sorties ComfyUI ---
  if [ -d "${COMFYUI_HOME}/output" ]; then
    local n
    n="$(find "${COMFYUI_HOME}/output" -type f 2>/dev/null | wc -l | tr -d ' ')"
    printf '  Images ComfyUI : %s fichiers (%s)\n' "${n}" \
      "$(du -sh "${COMFYUI_HOME}/output" 2>/dev/null | cut -f1)"
  fi

  ais_ok "Nettoyage terminé"
}


# =============================================================================
#  BLOC 15 — COMMANDE : keys  (clés virtuelles LiteLLM)
# =============================================================================
#
#  Les clés virtuelles sont le mécanisme de SÉGRÉGATION par profil d'agent :
#  chacune a sa liste de modèles autorisés et son plafond budgétaire. Elles
#  vivent en base PostgreSQL et se créent par appel API.
# =============================================================================

# Appel authentifié à l'API d'administration de LiteLLM.
#  ⚠ CETTE FONCTION REND LE CORPS *ET* LE CODE HTTP, ET C'EST DÉLIBÉRÉ.
#
#  Auparavant elle ne rendait que le corps. Les appelants devaient donc juger
#  du succès en cherchant des sous-chaînes dans du JSON — « contient-il "key" ?
#  contient-il "already" ? ». Cette méthode ne distingue pas une création
#  réussie d'un message d'erreur qui mentionne les mêmes mots, et elle ignore
#  totalement le code de retour : un 401 (clé maîtresse fausse) et un 500
#  (base injoignable) rendent un corps qui ne contient aucun des motifs
#  attendus, donc tombent dans la branche « réponse inattendue » — un
#  AVERTISSEMENT, pas une erreur. La commande continuait, et concluait par
#  « Clés virtuelles en place » alors qu'aucune clé n'existait.
#
#  Le contrat est donc : DERNIÈRE LIGNE = code HTTP, le reste = corps.
#  `ais_http_body` et `ais_http_code` découpent les deux.
ais_litellm_api() {
  local method="${1}" path="${2}" payload="${3:-}"
  local url="http://${LITELLM_BIND}:${LITELLM_PORT}${path}"
  #  -w écrit le code sur stdout APRÈS le corps ; le \n garantit qu'il occupe
  #  sa propre ligne même si le corps ne se termine pas par un retour ligne.
  #  --max-time borne l'attente : sans lui, un proxy qui accepte la connexion
  #  puis ne répond jamais fige la commande indéfiniment.
  if [ -n "${payload}" ]; then
    curl -sS -X "${method}" "${url}" \
      -H "Authorization: Bearer ${LITELLM_MASTER_KEY}" \
      -H "Content-Type: application/json" \
      --max-time "${LITELLM_API_TIMEOUT:-30}" \
      -w '\n%{http_code}' \
      -d "${payload}" 2>/dev/null || printf '\n000'
  else
    curl -sS -X "${method}" "${url}" \
      -H "Authorization: Bearer ${LITELLM_MASTER_KEY}" \
      --max-time "${LITELLM_API_TIMEOUT:-30}" \
      -w '\n%{http_code}' 2>/dev/null || printf '\n000'
  fi
}

# Corps de la réponse (tout sauf la dernière ligne).
ais_http_body() { printf '%s' "${1}" | sed '$d'; }
# Code HTTP (dernière ligne). « 000 » = curl n'a pas pu joindre le service.
ais_http_code() { printf '%s' "${1}" | tail -n1; }

# Construit une entrée `model_max_budget` : enveloppe d'UN modèle cloud pour
# UN client. Forme attendue par LiteLLM :
#     "cloud-smart": {"budget_limit": 6.0, "time_period": "30d"}
ais_model_budget() {
  printf '"%s": {"budget_limit": %s, "time_period": "%s"}' \
    "${1}" "${2}" "${LITELLM_BUDGET_DURATION}"
}

# Crée (ou recrée) une clé virtuelle avec une valeur IMPOSÉE, afin qu'elle
# corresponde exactement à celle inscrite dans .env et injectée aux clients.
#
# Usage : ais_create_key <profil> <clé> <modèles> <total> <enveloppes> <replis> <rpm>
#
#   <modèles>     liste JSON des alias autorisés — locaux ET cloud
#   <total>       plafond global de la clé (filet, pas le pilote)
#   <enveloppes>  corps JSON de `model_max_budget` : LE PILOTE réel du coût,
#                 une enveloppe par modèle cloud
#   <replis>      corps JSON de `budget_fallbacks` : vers quel modèle LOCAL
#                 basculer quand l'enveloppe cloud correspondante est épuisée
#   <rpm>         requêtes/minute (0 = illimité) — protège de l'emballement
#                 AVANT même que le budget n'entre en jeu
#   <tpm>         jetons/minute (0 = illimité) — LE plafond qui suit le coût
#
#  POURQUOI LES DEUX. `rpm` compte des requêtes, `tpm` compte des jetons. Une
#  requête n'a pas un prix fixe : un agent bridé à 30 requêtes/minute qui envoie
#  100 000 jetons à chaque fois reste ruineux. Les deux se cumulent et couvrent
#  deux pannes distinctes :
#     · rpm arrête une BOUCLE       (beaucoup d'appels, chacun petit)
#     · tpm arrête une FUITE        (peu d'appels, chacun énorme)
ais_create_key() {
  local alias="${1}" key_value="${2}" models="${3}" budget="${4}"
  local model_budgets="${5}" budget_fallbacks="${6}" rpm="${7:-0}" tpm="${8:-0}"

  ais_info "Clé « ${alias} » — plafond total ${budget} \$ / ${LITELLM_BUDGET_DURATION}"
  ais_debug "  modèles     : ${models}"
  ais_debug "  enveloppes  : ${model_budgets}"
  ais_debug "  dégradation : ${budget_fallbacks}"
  ais_debug "  débit       : ${rpm} req/min · ${tpm} jetons/min (0 = illimité)"

  # La limite de débit n'est envoyée que si elle est réellement fixée : LiteLLM
  # interprète 0 comme « zéro requête autorisée », pas comme « illimité ».
  local rpm_field="" tpm_field=""
  [ "${rpm}" != "0" ] && rpm_field="\"rpm_limit\": ${rpm},"
  [ "${tpm}" != "0" ] && tpm_field="\"tpm_limit\": ${tpm},"

  local payload
  payload=$(cat <<JSON
{
  "key": "${key_value}",
  "key_alias": "${alias}",
  "models": [${models}],
  "max_budget": ${budget},
  "budget_duration": "${LITELLM_BUDGET_DURATION}",
  ${rpm_field}
  ${tpm_field}
  "model_max_budget": {${model_budgets}},
  "budget_fallbacks": {${budget_fallbacks}},
  "metadata": {"owner": "ai-stack", "profile": "${alias}"}
}
JSON
)
  #  ⚠ ON JUGE SUR LE CODE HTTP D'ABORD, SUR LE CORPS ENSUITE.
  #    L'ordre inverse — chercher « "key" » dans le corps — confondait une
  #    création réussie avec n'importe quel message d'erreur contenant ce mot,
  #    et surtout ne voyait pas du tout les 401 / 500 / timeouts.
  #
  #    Et cette fonction RETOURNE désormais un code : sans lui, `keys
  #    bootstrap` ne pouvait pas savoir que ses cinq créations avaient échoué,
  #    et concluait par « Clés virtuelles en place » sur une base vide. Les
  #    clients recevaient alors des clés inconnues du proxy : chaque appel
  #    répondait 401, sans qu'aucune commande de diagnostic ne l'explique.
  local raw response http
  raw="$(ais_litellm_api POST /key/generate "${payload}")"
  response="$(ais_http_body "${raw}")"
  http="$(ais_http_code "${raw}")"

  case "${http}" in
    000)
      ais_error "  → LiteLLM injoignable (délai dépassé ou connexion refusée).
       Vérifiez :  ai-manager.sh status litellm"
      return 1 ;;
    401|403)
      ais_error "  → refusé (HTTP ${http}) : LITELLM_MASTER_KEY est incorrecte.
       C'est la clé du .env qui doit correspondre à celle avec laquelle le
       proxy a démarré. Après un changement, LiteLLM doit redémarrer :
           ai-manager.sh restart litellm"
      return 1 ;;
    5*)
      ais_error "  → erreur serveur (HTTP ${http}). LiteLLM répond mais échoue :
       base PostgreSQL injoignable, le plus souvent.
       → ai-manager.sh doctor llm
       Réponse : ${response}"
      return 1 ;;
  esac

  case "${response}" in
    *'already'*)
      #  ⚠ « EXISTE DÉJÀ » NE VEUT PAS DIRE « À JOUR » — ET C'ÉTAIT TRAITÉ COMME TEL.
      #    Jusqu'en v1.7, ce cas affichait « existe déjà (inchangée) » et
      #    s'arrêtait là. La doctrine de coût dit pourtant : « pour dépenser
      #    moins, baissez les BUDGET_*_CLOUD_* dans .env ». L'opérateur le
      #    faisait, relançait `keys bootstrap`, lisait une ligne d'information
      #    sans alarme… et les ANCIENS plafonds restaient en base. Les
      #    enveloppes affichées dans .env ne correspondaient plus à rien, sans
      #    qu'aucun message ne le signale.
      #
      #    La commande CONVERGE désormais : la clé existante reçoit exactement
      #    la matrice de .env via /key/update. Relancer `keys bootstrap` après
      #    toute modification des budgets, des débits ou des modèles est donc
      #    LA façon de les appliquer — et c'est vérifiable par `budget`.
      local raw_up http_up
      raw_up="$(ais_litellm_api POST /key/update "${payload}")"
      http_up="$(ais_http_code "${raw_up}")"
      if [ "${http_up}" = "200" ]; then
        ais_ok "  → existait déjà : plafonds, débits et modèles RÉALIGNÉS sur .env"
      else
        ais_error "  → existe déjà mais la mise à jour a échoué (HTTP ${http_up}) :
       les plafonds en base ne correspondent PAS à .env.
       Cause fréquente : l'alias « ${alias} » appartient à une AUTRE clé que
       celle inscrite dans .env (valeur régénérée à la main). Révoquez
       l'ancienne :  ai-manager.sh keys revoke ${alias}  puis relancez.
       Réponse : $(ais_http_body "${raw_up}")"
        return 1
      fi ;;
    *'"key"'*)      ais_ok "  → créée" ;;
    *'budget_fallbacks'*|*'model_max_budget'*)
      # Ces deux champs sont relativement récents dans LiteLLM. Si la version
      # installée ne les connaît pas, on le dit clairement plutôt que de
      # laisser croire que le plafond par client est en place.
      ais_warn "  → cette version de LiteLLM ne semble pas accepter
       model_max_budget / budget_fallbacks. Le plafond total de la clé
       (max_budget) reste appliqué, mais SANS enveloppe par modèle ni
       dégradation automatique vers le local.
       → mettez LiteLLM à jour :  ai-manager.sh update venvs
       Réponse brute : ${response}"
      return 1 ;;
    *)
      ais_error "  → réponse inattendue (HTTP ${http}) : ${response}"
      return 1 ;;
  esac
  return 0
}

cmd_keys() {
  local action="${1:-list}"
  shift || true

  ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}" \
    || ais_die 69 "LiteLLM doit tourner.  → ai-manager.sh start litellm"

  case "${action}" in

    # ---- Création idempotente de toutes les clés de la matrice --------------
    #
    #  DOCTRINE : le cloud est une VOIE COMPLÉMENTAIRE, pas un secours.
    #  Chaque client reçoit donc un accès cloud réel — mais borné par SON
    #  enveloppe (`model_max_budget`) et adossé à SA règle de dégradation
    #  (`budget_fallbacks`) vers l'équivalent local. Épuiser son enveloppe ne
    #  provoque jamais une erreur : cela ramène silencieusement au 100 % local.
    bootstrap|init)
      ais_header "Création des clés virtuelles par profil"
      ais_assert_no_placeholder LITELLM_KEY_CHAT LITELLM_KEY_RAG \
                                LITELLM_KEY_AGENT LITELLM_KEY_AUTOMATION \
                                LITELLM_KEY_BUS

      #  Compteur d'échecs. Chaque ais_create_key est suivi de
      #  `|| key_failures=$(( key_failures + 1 ))` — et NON d'un `|| true`,
      #  qui perdrait précisément l'information dont le verdict final a besoin.
      #
      #  On ne s'arrête pas à la première erreur : les cinq profils sont
      #  indépendants, et connaître d'un coup lesquels ont échoué vaut mieux
      #  que de les découvrir un par un, en relançant cinq fois.
      local key_failures=0

      # --- CHAT (Open WebUI) --------------------------------------------------
      # Piloté par un humain qui voit ce qui se passe en direct. C'est le SEUL
      # profil à recevoir LES HUIT voies cloud : le siège de l'exploration,
      # le seul poste où comparer deux fournisseurs, essayer un modèle publié
      # le matin même ou tester un dérivé de niche est un usage légitime.
      # C'est aussi pour cela qu'il porte l'enveloppe la plus large.
      ais_create_key chat "${LITELLM_KEY_CHAT}" \
        '"local-fast","local-chat","local-smart","local-moe","local-code","local-vision","local-embed","local-rerank","local-stt","local-tts","mlx-fast","cloud-smart","cloud-cheap","cloud-vision","cloud-longctx","cloud-turbo","cloud-open","cloud-lab","cloud-enterprise"' \
        "${LITELLM_BUDGET_CHAT}" \
        "$(ais_model_budget cloud-smart      "${BUDGET_CHAT_CLOUD_SMART}"),
          $(ais_model_budget cloud-cheap      "${BUDGET_CHAT_CLOUD_CHEAP}"),
          $(ais_model_budget cloud-longctx    "${BUDGET_CHAT_CLOUD_LONGCTX}"),
          $(ais_model_budget cloud-vision     "${BUDGET_CHAT_CLOUD_VISION}"),
          $(ais_model_budget cloud-turbo      "${BUDGET_CHAT_CLOUD_TURBO}"),
          $(ais_model_budget cloud-open       "${BUDGET_CHAT_CLOUD_OPEN}"),
          $(ais_model_budget cloud-lab        "${BUDGET_CHAT_CLOUD_LAB}"),
          $(ais_model_budget cloud-enterprise "${BUDGET_CHAT_CLOUD_ENTERPRISE}")" \
        '"cloud-smart": ["local-smart","local-moe"],
          "cloud-cheap": ["local-chat"],
          "cloud-longctx": ["local-moe"],
          "cloud-vision": ["local-vision"],
          "cloud-turbo": ["local-fast","local-chat"],
          "cloud-open": ["local-chat"],
          "cloud-lab": ["local-chat"],
          "cloud-enterprise": ["local-smart","local-moe"]' \
        "${RPM_LIMIT_CHAT}" \
        "${TPM_LIMIT_CHAT}" \
        || key_failures=$(( key_failures + 1 ))

      # --- BUS DE CAPACITÉS (ai-bus) -----------------------------------------
      # Le bus travaille pour TOUS les autres : il porte les embeddings de
      # chaque ingestion, le reranking de chaque recherche, la transcription
      # de chaque enregistrement. Volume très élevé, mais presque exclusivement
      # local — d'où un débit large et une enveloppe cloud minime, réservée au
      # long contexte (résumer d'un coup un document que le local ne peut pas
      # ingérer entièrement).
      # Voie `cloud-turbo` ajoutée en v1.4 : le bus fait beaucoup d'appels
      # minuscules (titres, classement, routage, découpage) où seul le DÉBIT
      # compte. Il n'a en revanche accès ni à `cloud-lab` ni à
      # `cloud-enterprise` : un composant d'infrastructure dont le
      # comportement change parce qu'un modèle expérimental a été mis à jour
      # en amont est un composant dont on ne peut plus interpréter les sorties.
      ais_create_key bus "${LITELLM_KEY_BUS}" \
        '"local-fast","local-chat","local-embed","local-rerank","local-vision","local-stt","local-tts","cloud-longctx","cloud-turbo"' \
        "${LITELLM_BUDGET_BUS}" \
        "$(ais_model_budget cloud-longctx "${BUDGET_BUS_CLOUD_LONGCTX}"),
          $(ais_model_budget cloud-turbo   "${BUDGET_BUS_CLOUD_TURBO}")" \
        '"cloud-longctx": ["local-chat"],
          "cloud-turbo": ["local-fast"]' \
        "${RPM_LIMIT_BUS}" \
        "${TPM_LIMIT_BUS}" \
        || key_failures=$(( key_failures + 1 ))

      # --- RAG (AnythingLLM) --------------------------------------------------
      # Le long contexte cloud est sa vraie valeur ajoutée : analyser 200 pages
      # d'un coup, hors de portée des modèles locaux de cette machine. D'où la
      # plus grosse enveloppe long-contexte de toute la matrice.
      # Voie `cloud-open` ajoutée en v1.4 : les dérivés open-source affinés
      # pour l'extraction et le résumé sont exactement son travail de fond, à
      # un coût qui autorise le volume.
      # Pas de `cloud-turbo` : une ingestion documentaire n'attend personne.
      # Pas de `cloud-lab` : une chaîne RAG doit être REPRODUCTIBLE —
      # réindexer le même corpus dans deux mois doit donner le même résultat,
      # ce qu'un modèle expérimental ne garantit pas.
      ais_create_key rag "${LITELLM_KEY_RAG}" \
        '"local-chat","local-moe","local-embed","local-rerank","local-vision","local-stt","cloud-longctx","cloud-smart","cloud-open"' \
        "${LITELLM_BUDGET_RAG}" \
        "$(ais_model_budget cloud-longctx "${BUDGET_RAG_CLOUD_LONGCTX}"),
          $(ais_model_budget cloud-smart   "${BUDGET_RAG_CLOUD_SMART}"),
          $(ais_model_budget cloud-open    "${BUDGET_RAG_CLOUD_OPEN}")" \
        '"cloud-longctx": ["local-moe"],
          "cloud-smart": ["local-chat"],
          "cloud-open": ["local-chat"]' \
        "${RPM_LIMIT_RAG}" \
        "${TPM_LIMIT_RAG}" \
        || key_failures=$(( key_failures + 1 ))

      # --- AGENT (CrewAI / LangChain) ----------------------------------------
      # Accès cloud RÉEL, contrairement à une approche « aucun cloud pour les
      # agents ». La protection n'est pas l'interdiction, c'est la combinaison :
      #   · enveloppe serrée (1,5 $ par voie) ;
      #   · dégradation automatique vers le local à l'épuisement ;
      #   · limite de débit qui arrête l'emballement AVANT toute dépense.
      # Une boucle folle consomme son enveloppe en quelques minutes, puis
      # l'agent continue de tourner en local — sans facture, sans erreur.
      # Voie `cloud-turbo` ajoutée en v1.4, et ce n'est pas un confort : un
      # agent enchaîne 30 à 40 appels pour UNE tâche. À 30 jetons/seconde il
      # est inutilisable ; à 500, il devient interactif. Pour lui, la vitesse
      # est une capacité.
      # Il n'a délibérément accès NI à `cloud-lab` NI à `cloud-enterprise` :
      # personne ne le regarde travailler, et un processus non surveillé ne
      # doit ni explorer des modèles instables, ni consommer les tarifs les
      # plus élevés du catalogue.
      ais_create_key agent "${LITELLM_KEY_AGENT}" \
        '"local-fast","local-chat","local-code","local-embed","local-rerank","local-vision","local-stt","local-tts","cloud-cheap","cloud-smart","cloud-turbo"' \
        "${LITELLM_BUDGET_AGENT}" \
        "$(ais_model_budget cloud-cheap "${BUDGET_AGENT_CLOUD_CHEAP}"),
          $(ais_model_budget cloud-smart "${BUDGET_AGENT_CLOUD_SMART}"),
          $(ais_model_budget cloud-turbo "${BUDGET_AGENT_CLOUD_TURBO}")" \
        '"cloud-cheap": ["local-chat"],
          "cloud-smart": ["local-code","local-chat"],
          "cloud-turbo": ["local-fast"]' \
        "${RPM_LIMIT_AGENT}" \
        "${TPM_LIMIT_AGENT}" \
        || key_failures=$(( key_failures + 1 ))

      # --- AUTOMATION (n8n) ---------------------------------------------------
      # Volumes réguliers, tâches simples : le modèle économique est exactement
      # ce qu'il lui faut, avec une enveloppe confortable.
      # Voie `cloud-turbo` ajoutée en v1.4 pour une raison propre à n8n : un
      # workflow déclenché par un webhook fait ATTENDRE quelque chose à
      # l'autre bout. Sa latence est visible de l'extérieur, contrairement à
      # celle d'une ingestion documentaire.
      ais_create_key automation "${LITELLM_KEY_AUTOMATION}" \
        '"local-fast","local-chat","local-embed","local-rerank","local-stt","cloud-cheap","cloud-turbo"' \
        "${LITELLM_BUDGET_AUTOMATION}" \
        "$(ais_model_budget cloud-cheap "${BUDGET_AUTOMATION_CLOUD_CHEAP}"),
          $(ais_model_budget cloud-turbo "${BUDGET_AUTOMATION_CLOUD_TURBO}")" \
        '"cloud-cheap": ["local-chat"],
          "cloud-turbo": ["local-fast"]' \
        "${RPM_LIMIT_AUTOMATION}" \
        "${TPM_LIMIT_AUTOMATION}" \
        || key_failures=$(( key_failures + 1 ))

      #  ⚠ CE MESSAGE NE DOIT S'AFFICHER QUE SI LES CINQ CLÉS EXISTENT.
      #    Auparavant il s'affichait toujours : ais_create_key se contentait
      #    d'avertir, la boucle continuait, et la commande sortait en 0. Un
      #    opérateur qui voyait « Clés virtuelles en place » sur une base vide
      #    distribuait ensuite à ses cinq clients des clés que le proxy ne
      #    connaissait pas. Chaque appel répondait 401, et rien dans la stack
      #    ne reliait ce 401 à un bootstrap qui s'était pourtant déclaré réussi.
      if [ "${key_failures}" -gt 0 ]; then
        ais_die 69 "${key_failures} clé(s) sur 5 n'ont PAS été créées (détail ci-dessus).
       Les clients associés recevront des 401 à chaque appel.
       Corrigez la cause, puis relancez :  ai-manager.sh keys bootstrap
       (l'opération est idempotente : une clé déjà en place est réalignée sur .env)"
      fi
      ais_ok "Clés virtuelles en place — chaque client porte son propre plafond"
      ais_info "Vérification :  ai-manager.sh keys list
       Détail des enveloppes :  ai-manager.sh budget"
      ;;

    # ---- Inventaire ---------------------------------------------------------
    list|ls)
      ais_header "Clés virtuelles"
      local json
      #  ais_litellm_api ajoute le code HTTP en dernière ligne : il faut le
      #  retirer AVANT de passer le corps à jq, qui refuserait le « 200 »
      #  surnuméraire — et refuserait en silence si l'appelant redirige stderr.
      local raw_list http_list
      raw_list="$(ais_litellm_api GET '/key/list?return_full_object=true')"
      http_list="$(ais_http_code "${raw_list}")"
      [ "${http_list}" = "200" ] || ais_die 69 \
        "LiteLLM a répondu HTTP ${http_list} à la liste des clés.
       000 = injoignable · 401 = LITELLM_MASTER_KEY incorrecte
       → ai-manager.sh doctor llm"
      json="$(ais_http_body "${raw_list}")"
      if ais_has jq; then
        printf '%s' "${json}" | jq -r '
          .keys[]? |
          "  \(.key_alias // "sans-alias")   dépensé: \(.spend // 0 | tostring) $   plafond: \(.max_budget // "∞" | tostring) $"
        ' 2>/dev/null || printf '%s\n' "${json}"
      else
        ais_warn "jq absent (brew install jq) — sortie brute :"
        printf '%s\n' "${json}"
      fi
      ;;

    # ---- Révocation d'urgence ------------------------------------------------
    revoke|delete)
      local alias="${1:-}"
      [ -n "${alias}" ] || ais_die 64 "Usage : ai-manager.sh keys revoke <chat|bus|rag|agent|automation>"
      # Résolution du profil vers la valeur de clé stockée dans .env.
      local var key
      case "${alias}" in
        chat)       var="LITELLM_KEY_CHAT" ;;
        rag)        var="LITELLM_KEY_RAG" ;;
        agent)      var="LITELLM_KEY_AGENT" ;;
        automation) var="LITELLM_KEY_AUTOMATION" ;;
        bus)        var="LITELLM_KEY_BUS" ;;
        *) ais_die 64 "Profil inconnu : ${alias}" ;;
      esac
      key="${!var}"

      ais_confirm "Révoquer la clé « ${alias} » ? Le service correspondant sera coupé." \
        || { ais_info "Annulé"; return 0; }
      #  On vérifie la suppression : sans contrôle, une clé restée en base
      #  continue d'autoriser des appels — et de les facturer — alors que
      #  l'opérateur la croit révoquée. C'est le seul endroit de la stack où
      #  un faux positif a une conséquence de sécurité.
      local raw_del http_del
      raw_del="$(ais_litellm_api POST /key/delete "{\"keys\":[\"${key}\"]}")"
      http_del="$(ais_http_code "${raw_del}")"
      [ "${http_del}" = "200" ] || ais_die 69 \
        "Suppression REFUSÉE (HTTP ${http_del}) — la clé est TOUJOURS VALIDE.
       $(ais_http_body "${raw_del}")"
      ais_ok "Clé « ${alias} » révoquée"
      ais_warn "Générez-en une nouvelle valeur dans .env, puis :
       ai-manager.sh keys bootstrap && ai-manager.sh restart containers"
      ;;

    *) ais_die 64 "Usage : ai-manager.sh keys [bootstrap|list|revoke <profil>]" ;;
  esac
}


# =============================================================================
#  BLOC 16 — COMMANDE : budget  (garde-fou financier)
# =============================================================================

cmd_budget() {
  # MODE « --check » : destiné à launchd, pas à un humain.
  #
  #  Sans lui, on n'apprend sa dépense qu'en tapant la commande — c'est-à-dire
  #  en y pensant. Un budget qu'il faut penser à consulter n'est pas surveillé :
  #  il est constaté, généralement trop tard.
  #
  #  Ce mode ne produit AUCUNE sortie tant que tout va bien. C'est délibéré :
  #  une tâche quotidienne qui écrit chaque jour finit par être ignorée, et la
  #  seule fois où elle avait quelque chose à dire passe inaperçue. Ici, du
  #  silence tant que rien ne dépasse, une notification macOS sinon.
  local quiet=0
  if [ "${1:-}" = "--check" ]; then
    quiet=1
    shift
  fi

  if [ "${quiet}" -eq 1 ]; then
    # En mode silencieux, LiteLLM à l'arrêt n'est pas une erreur : la stack
    # peut être volontairement éteinte. On sort sans bruit.
    ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}" || return 0
  else
    ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}" \
      || ais_die 69 "LiteLLM doit tourner.  → ai-manager.sh start litellm"
  fi

  [ "${quiet}" -eq 0 ] && ais_header "Dépenses et plafonds"

  # Museler l'affichage sans museler les alertes.
  #  Le tableau s'écrit sur la sortie standard ; ais_warn et ais_notify passent
  #  par la sortie d'erreur (voir ais_log dans bin/lib/common.sh). Rediriger
  #  la seule sortie standard suffit donc à obtenir un mode silencieux SANS
  #  dupliquer la logique d'alerte — qui doit rester unique, sous peine de
  #  diverger entre les deux modes.
  if [ "${quiet}" -eq 1 ]; then
    exec 3>&1 1>/dev/null
  fi

  local json
  local raw_budget http_budget
  raw_budget="$(ais_litellm_api GET '/key/list?return_full_object=true')"
  http_budget="$(ais_http_code "${raw_budget}")"
  [ "${http_budget}" = "200" ] || ais_die 69 \
    "LiteLLM a répondu HTTP ${http_budget} — dépenses indisponibles.
       ⚠ Ne concluez PAS que la dépense est nulle : elle est INCONNUE.
       → ai-manager.sh doctor llm"
  json="$(ais_http_body "${raw_budget}")"

  if ! ais_has jq; then
    # ⚠ RESTAURER LA SORTIE AVANT DE PARTIR.
    #  En mode --check, la sortie standard est redirigée vers /dev/null plus
    #  haut. Sortir d'ici sans annuler la redirection laisse le descripteur 3
    #  ouvert et fait disparaître tout ce que le processus écrira ensuite.
    [ "${quiet}" -eq 1 ] && exec 1>&3 3>&-
    ais_warn "jq absent (brew install jq) — sortie brute :"
    printf '%s\n' "${json}"
    return 0
  fi

  printf '\n%s  PLAFOND TOTAL PAR CLIENT%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  %-12s %12s %12s %8s\n' 'PROFIL' 'DÉPENSÉ ($)' 'PLAFOND ($)' 'UTILISÉ'
  printf '  %s\n' "$(ais_repeat '-' 48)"

  # Calcul de la part consommée par clé, et alerte au franchissement des
  # seuils définis dans .env.
  printf '%s' "${json}" | jq -r '
    .keys[]? |
    [ (.key_alias // "?"), (.spend // 0), (.max_budget // 0) ] | @tsv
  ' 2>/dev/null | while IFS=$'\t' read -r alias spend maxb; do
    local pct='n/a'
    if [ "$(echo "${maxb} > 0" | bc)" = "1" ]; then
      pct="$(echo "scale=0; ${spend} * 100 / ${maxb}" | bc)%"
    fi
    printf '  %-12s %12.4f %12.2f %8s\n' "${alias}" "${spend}" "${maxb}" "${pct}"
  done

  # --- Enveloppes par modèle cloud ---
  #  C'est LE tableau qui compte : le plafond réel n'est pas le total de la
  #  clé, c'est l'enveloppe de chaque modèle cloud pour chaque client. Quand
  #  une enveloppe est épuisée, `budget_fallbacks` renvoie vers le modèle local
  #  équivalent — le service continue, la dépense s'arrête.
  printf '\n%s  ENVELOPPES PAR MODÈLE CLOUD (le pilote réel du coût)%s\n' \
    "${C_BOLD}" "${C_RESET}"
  local envelopes
  envelopes="$(printf '%s' "${json}" | jq -r '
    .keys[]? as $k |
    ($k.model_max_budget // {}) | to_entries[]? |
    [ ($k.key_alias // "?"), .key, (.value.budget_limit // 0), (.value.time_period // "?") ] | @tsv
  ' 2>/dev/null || true)"

  if [ -n "${envelopes}" ]; then
    printf '  %-12s %-16s %12s %8s\n' 'PROFIL' 'MODÈLE' 'ENVELOPPE ($)' 'PÉRIODE'
    printf '  %s\n' "$(ais_repeat '-' 52)"
    printf '%s\n' "${envelopes}" | while IFS=$'\t' read -r alias model limit period; do
      printf '  %-12s %-16s %12.2f %8s\n' "${alias}" "${model}" "${limit}" "${period}"
    done
  else
    ais_warn "Aucune enveloppe par modèle trouvée.
       Soit les clés n'ont pas encore été créées (ai-manager.sh keys bootstrap),
       soit cette version de LiteLLM ne gère pas model_max_budget — dans ce cas
       seul le plafond total de chaque clé s'applique."
  fi

  # --- Total global ---
  local total
  total="$(printf '%s' "${json}" | jq -r '[.keys[]?.spend // 0] | add // 0')"
  printf '\n%s  GARDE-FOU GLOBAL (disjoncteur, pas thermostat)%s\n' "${C_BOLD}" "${C_RESET}"
  printf '  %-12s %12.4f %12.2f\n' 'TOTAL' "${total}" "${LITELLM_GLOBAL_MAX_BUDGET}"

  # --- Cohérence de la matrice : la somme des plafonds vs le garde-fou -------
  #
  #  C'est la seule incohérence du dispositif financier qui ne se voit pas à
  #  l'œil nu. Si la somme des plafonds par clé DÉPASSE le garde-fou global,
  #  celui-ci se déclenche avant que la moindre enveloppe soit épuisée : la
  #  logique par client devient illisible, et les enveloppes ne veulent plus
  #  rien dire — sans qu'aucun message ne l'annonce.
  #
  #  La documentation (§4.5) promet que cette commande le vérifie. Elle le fait
  #  désormais réellement.
  local sum_caps
  sum_caps="$(printf '%s' "${json}" | jq -r '
    [ (.keys // .data // [])[]? | (.max_budget // 0) ] | add // 0' 2>/dev/null || echo 0)"
  if [ -n "${sum_caps}" ] && [ "${sum_caps}" != "0" ] && [ "${sum_caps}" != "null" ]; then
    if [ "$(echo "${sum_caps} >= ${LITELLM_GLOBAL_MAX_BUDGET}" | bc 2>/dev/null || echo 0)" = "1" ]; then
      ais_warn "⚠ INCOHÉRENCE DE LA MATRICE BUDGÉTAIRE
       Somme des plafonds par clé : ${sum_caps} \$
       Garde-fou global           : ${LITELLM_GLOBAL_MAX_BUDGET} \$
       Le garde-fou se déclenchera AVANT qu'une seule enveloppe soit épuisée.
       Les enveloppes par client deviennent alors décoratives.
       → Corrigez les BUDGET_*_CLOUD_* dans .env, PAS le garde-fou."
    else
      [ "${quiet}" -eq 0 ] && ais_ok \
        "Matrice cohérente : ${sum_caps} \$ de plafonds sous un garde-fou de ${LITELLM_GLOBAL_MAX_BUDGET} \$"
    fi
  fi

  # --- Alerte ---
  # `bc` est utilisé car Bash ne fait pas d'arithmétique flottante.
  local ratio soft_pct
  ratio="$(echo "scale=4; ${total} / ${LITELLM_GLOBAL_MAX_BUDGET}" | bc)"
  # Le pourcentage annoncé dans la notification est DÉRIVÉ du seuil configuré.
  # Il était écrit « 75 % » en dur : changer LITELLM_ALERT_THRESHOLD_SOFT dans
  # .env produisait alors une alerte qui annonçait un chiffre faux.
  soft_pct="$(echo "${LITELLM_ALERT_THRESHOLD_SOFT} * 100" | bc | cut -d. -f1)"
  if [ "$(echo "${ratio} >= ${LITELLM_ALERT_THRESHOLD_HARD}" | bc)" = "1" ]; then
    ais_error "Seuil critique franchi ($(echo "${ratio}*100" | bc | cut -d. -f1) %) — le garde-fou global va couper le cloud"
    ais_notify "ai-stack — budget critique" "Garde-fou global presque atteint"
  elif [ "$(echo "${ratio} >= ${LITELLM_ALERT_THRESHOLD_SOFT}" | bc)" = "1" ]; then
    ais_warn "Seuil d'alerte franchi ($(echo "${ratio}*100" | bc | cut -d. -f1) %)"
    ais_notify "ai-stack — budget" "${soft_pct} % du garde-fou global consommé"
  elif [ "${quiet}" -eq 1 ]; then
    # Rien à signaler : la tâche quotidienne se tait. Voir le commentaire en
    # tête de fonction — une alerte quotidienne systématique n'est plus une
    # alerte, c'est du bruit.
    :
  else
    ais_ok "Consommation sous contrôle"
  fi

  cat <<AIDE

  Période : ${LITELLM_BUDGET_DURATION}   |   réinitialisation automatique par LiteLLM

  COMMENT LIRE CE TABLEAU DE BORD
    · Une ligne à 0,00 \$ est un calcul LOCAL ; toute ligne positive est une
      sortie cloud. La lecture est immédiate, sans interprétation.
    · Épuiser une enveloppe cloud n'interrompt RIEN : budget_fallbacks renvoie
      vers le modèle local équivalent. Le service se dégrade en capacité, pas
      en disponibilité.
    · Le garde-fou global ne devrait jamais se déclencher. S'il se déclenche,
      c'est que les enveloppes par client sont mal dimensionnées — corrigez
      les variables BUDGET_*_CLOUD_* dans .env, pas le garde-fou.

AIDE
  # Rendre la sortie standard, sinon tout ce qui suit dans le même processus
  # écrirait dans le vide — piège classique d'un `exec 1>/dev/null` non annulé.
  if [ "${quiet}" -eq 1 ]; then
    exec 1>&3 3>&-
  fi
}


# =============================================================================
#  BLOC 17 — COMMANDE : secrets  (génération des valeurs sensibles)
# =============================================================================

#  LA LISTE DES SECRETS INTERNES — UNE SEULE, pour `init` ET pour `show`.
#  ⚠ Jusqu'en v1.7 il y en avait deux : `init` en générait 21, `show` n'en
#    contrôlait que 15. Les six secrets du scénario B (LibreChat, MongoDB,
#    Meilisearch) étaient générés mais jamais vérifiés : un CHANGEME resté là
#    ne se voyait que par l'échec du service, des semaines plus tard.
#  ⚠ UN NOM PAR LIGNE : IFS est restreint à retour-ligne + tabulation dans ce
#    script (voir l'en-tête) ; des noms séparés par des espaces formeraient
#    UN seul élément et la boucle chercherait une variable au nom impossible.
readonly AIS_SECRET_VARS="LITELLM_MASTER_KEY
LITELLM_SALT_KEY
LITELLM_KEY_CHAT
LITELLM_KEY_RAG
LITELLM_KEY_AGENT
LITELLM_KEY_AUTOMATION
LITELLM_KEY_BUS
OPENWEBUI_SECRET_KEY
AIBUS_API_KEY
ANYTHINGLLM_JWT_SECRET
ANYTHINGLLM_SIG_KEY
ANYTHINGLLM_SIG_SALT
QDRANT_API_KEY
POSTGRES_PASSWORD
VALKEY_PASSWORD
N8N_ENCRYPTION_KEY
SEARXNG_SECRET
LIBRECHAT_JWT_SECRET
LIBRECHAT_JWT_REFRESH_SECRET
LIBRECHAT_CREDS_KEY
LIBRECHAT_CREDS_IV
MONGO_PASSWORD
MEILI_MASTER_KEY"

cmd_secrets() {
  local action="${1:-show}"

  case "${action}" in
    init)
      ais_header "Initialisation des secrets"
      local env_file="${AI_STACK_ROOT}/.env"

      # Création depuis le modèle si nécessaire.
      if [ ! -f "${env_file}" ]; then
        cp "${AI_STACK_ROOT}/.env.example" "${env_file}"
        chmod 600 "${env_file}"
        ais_ok "Créé : ${env_file}"
      fi

      #  ⚠ CHARGER L'ENVIRONNEMENT ICI, ET NON SEULEMENT AU DÉMARRAGE DU CLI.
      #    L'en-tête de ce fichier annonce que `secrets init` doit pouvoir
      #    tourner AVANT que .env existe — c'est même son unique raison d'être
      #    au premier lancement. Le chargement d'environnement du CLI est donc
      #    conditionnel : pas de .env, pas de variables.
      #
      #    Mais la suite de CETTE commande en utilise une — AI_STACK_CONF, pour
      #    aller substituer le marqueur de SearXNG. Sous `set -u`, l'exécution
      #    s'arrêtait donc là, sur un « AI_STACK_CONF: unbound variable », APRÈS
      #    avoir généré les 21 secrets et AVANT de substituer le marqueur.
      #    Conséquences, sur le tout premier lancement d'une installation :
      #      · `__SEARXNG_SECRET__` restait le secret réel de SearXNG — le
      #        littéral, identique sur toutes les installations de cette stack,
      #        c'est-à-dire publiquement connu. C'est exactement la faille que
      #        le bloc de substitution, cinquante lignes plus bas, existe pour
      #        empêcher, et son commentaire la décrit mot pour mot ;
      #      · l'avertissement « SAUVEGARDEZ .env HORS DE LA MACHINE » et la
      #        liste des valeurs à saisir à la main n'étaient jamais affichés ;
      #      · le tout après une colonne de lignes vertes « généré ».
      #
      #    Le fichier vient d'être créé (ou existait déjà) : on le charge, et
      #    la commande dispose des chemins dérivés dont elle a besoin. Recharger
      #    un .env déjà chargé au démarrage est sans effet de bord.
      ais_load_env "${env_file}"

      # Remplacement de chaque placeholder par une valeur aléatoire.
      # `openssl rand -hex 32` = 256 bits d'entropie, sortie hexadécimale sans
      # caractère spécial (donc sans risque d'échappement dans YAML/URL).
      local var value
      # shellcheck disable=SC2086  # découpage voulu de la liste
      for var in ${AIS_SECRET_VARS}; do
        #  N8N_BASIC_AUTH_PASSWORD a été RETIRÉE de cette liste : n8n 1.x
        #  ignore l'authentification basique (supprimée en 1.0). Générer ce
        #  secret entretenait l'illusion d'une protection — voir ADR-004.

        # On ne régénère PAS une valeur déjà personnalisée : relancer
        # `secrets init` ne doit jamais casser une installation en service.
        grep -q "^${var}=.*CHANGEME" "${env_file}" || continue

        #  ⚠ CERTAINS SECRETS ONT UNE LONGUEUR IMPOSÉE PAR LEUR CONSOMMATEUR.
        #    Les clés LiteLLM doivent commencer par « sk- » (contrainte du
        #    proxy). Et LibreChat exige des longueurs EXACTES pour le couple
        #    qui chiffre les identifiants stockés :
        #
        #        CREDS_KEY  32 octets → 64 caractères hexadécimaux
        #        CREDS_IV   16 octets → 32 caractères hexadécimaux
        #
        #    Une longueur fausse ne bloque PAS le démarrage de LibreChat : elle
        #    fait échouer le déchiffrement au moment où l'utilisateur enregistre
        #    ou relit un identifiant, avec un message qui ne nomme ni l'une ni
        #    l'autre de ces variables. Les générer à la bonne taille ici est le
        #    seul endroit où l'erreur est encore facile à éviter.
        case "${var}" in
          LITELLM_MASTER_KEY|LITELLM_KEY_*) value="sk-$(openssl rand -hex 24)" ;;
          LIBRECHAT_CREDS_KEY)              value="$(openssl rand -hex 32)" ;;  # 64 car.
          LIBRECHAT_CREDS_IV)               value="$(openssl rand -hex 16)" ;;  # 32 car.
          *)                                value="$(openssl rand -hex 24)" ;;
        esac

        #  ais_set_env_var relit la valeur après écriture : un secret qui
        #  n'aurait pas été posé — clé absente, doublon, caractère mal
        #  échappé — arrête la commande ici, au lieu de laisser démarrer une
        #  stack dont un service refusera la connexion sans dire pourquoi.
        ais_set_env_var "${var}" "${value}" "${env_file}"
        ais_ok "  ${var} généré"
      done

      chmod 600 "${env_file}"

      # --- Substitution du marqueur dans settings.yml de SearXNG -------------
      #  SearXNG lit son secret dans son fichier de configuration, pas dans
      #  l'environnement de façon garantie selon les versions. Le fichier livré
      #  contient le marqueur littéral __SEARXNG_SECRET__ ; sans cette
      #  substitution, ce marqueur DEVIENT le secret — une valeur publique,
      #  identique sur toutes les installations, et qui n'a l'air de rien.
      #  C'est la définition d'une faille silencieuse : rien ne casse.
      local sx_conf="${AI_STACK_CONF}/searxng/settings.yml"
      if [ -f "${sx_conf}" ] && grep -q '__SEARXNG_SECRET__' "${sx_conf}" 2>/dev/null; then
        local sx_secret
        #  ⚠ DEUX PIÈGES SUR CETTE SEULE LIGNE, TOUS DEUX DÉJÀ LIVRÉS.
        #   1. `|| true` est OBLIGATOIRE : sous `set -euo pipefail`, un grep
        #      sans correspondance rend 1, l'affectation rend 1, et le SHELL
        #      ENTIER sort — ici, juste avant la substitution du marqueur.
        #      `secrets init` s'arrêtait alors en silence, laissant
        #      `__SEARXNG_SECRET__` faire office de secret : une valeur
        #      publique, identique sur toutes les installations.
        #   2. `cut -d'"'` rendait la LIGNE ENTIÈRE quand la valeur n'était pas
        #      entre guillemets (`SEARXNG_SECRET=abc` est une syntaxe .env
        #      valide) → on injectait « SEARXNG_SECRET=abc » comme secret, en
        #      affichant « secret injecté ». `sed` extrait la valeur quel que
        #      soit le style de guillemets.
        sx_secret="$(sed -n 's/^SEARXNG_SECRET=["'"'"']\{0,1\}\([^"'"'"']*\).*/\1/p' \
                     "${env_file}" 2>/dev/null || true)"
        if [ -n "${sx_secret}" ] && [ "${sx_secret}" != "CHANGEME-searxng" ]; then
          #  `_opt` : relancer `secrets init` sur une installation déjà
          #  initialisée ne trouve plus le marqueur, et c'est normal.
          ais_sed_inplace_opt "s|__SEARXNG_SECRET__|${sx_secret}|g" "${sx_conf}"

          #  Ce qui compte n'est pas que sed ait tourné, c'est qu'il ne reste
          #  AUCUN marqueur. Un marqueur oublié devient le secret réel de
          #  SearXNG : la chaîne littérale « __SEARXNG_SECRET__ », identique
          #  sur toute installation de cette stack, donc publiquement connue.
          if grep -q '__SEARXNG_SECRET__' "${sx_conf}" 2>/dev/null; then
            ais_die 65 "Marqueur __SEARXNG_SECRET__ encore présent dans ${sx_conf}.
       SearXNG démarrerait avec ce littéral pour secret — une valeur identique
       sur toutes les installations de cette stack, donc sans aucune valeur
       de secret."
          fi
          ais_ok "  secret injecté dans conf/searxng/settings.yml"
        else
          ais_warn "SEARXNG_SECRET absent ou non généré : le marqueur
       __SEARXNG_SECRET__ reste dans conf/searxng/settings.yml et servirait
       de secret. Relancez : ai-manager.sh secrets init"
        fi
      fi

      ais_ok "Secrets initialisés"
      ais_warn "SAUVEGARDEZ ${env_file} HORS DE LA MACHINE.
       Perdre N8N_ENCRYPTION_KEY rend les workflows n8n illisibles ;
       perdre LITELLM_SALT_KEY impose de re-saisir tous les credentials."
      # ⚠ Les identifiants des fournisseurs cloud NE SONT PAS générés ici, et
      #   ne peuvent pas l'être : ce sont des comptes chez des tiers. Cette
      #   commande crée les secrets INTERNES à la stack ; les clés externes se
      #   saisissent à la main, une fois le compte ouvert.
      ais_info "Reste à renseigner à la main :
         · TAILSCALE_IP                (accès distant Zero-Trust)
         · les clés des fournisseurs cloud que vous utilisez — aucune n'est
           obligatoire, la stack fonctionne intégralement sans.
           Inventaire et état :  ai-manager.sh cloud list"
      ;;

    show|check)
      ais_header "État des secrets"
      local env_file="${AI_STACK_ROOT}/.env" var
      [ -f "${env_file}" ] || ais_die 66 "Absent : ${env_file}"
      # shellcheck disable=SC2086  # découpage voulu de la liste
      for var in ${AIS_SECRET_VARS}; do
        local v="${!var:-}"
        if [ -z "${v}" ]; then
          ais_row "${var}" "VIDE" "${C_YELLOW}"
        elif case "${v}" in *CHANGEME*) true ;; *) false ;; esac; then
          ais_row "${var}" "PAR DÉFAUT" "${C_RED}" "à régénérer"
        else
          #  On n'affiche JAMAIS la valeur, ni même un morceau.
          #  ⚠ Jusqu'en v1.7 on montrait ses six DERNIERS caractères : 24 bits
          #    du secret réel, à l'écran et dans tout historique de terminal ou
          #    capture partagée. Une empreinte SHA-256 tronquée suffit à
          #    vérifier qu'une valeur a changé, et ne révèle rien d'elle.
          ais_row "${var}" "DÉFINI" "${C_GREEN}" \
            "sha256 $(printf '%s' "${v}" | ais_sha256 /dev/stdin | cut -c1-8)"
        fi
      done
      printf '\n'
      # Les identifiants des fournisseurs cloud relèvent d'une autre logique :
      # ils ne sont pas générés mais SAISIS, et aucun n'est obligatoire. Les
      # afficher ici les ferait passer pour des secrets manquants alors qu'ils
      # sont simplement optionnels. `cloud list` les présente correctement,
      # avec le rôle de chaque fournisseur et ce que coûte son absence.
      ais_info "Identifiants des fournisseurs cloud (optionnels, saisis à la
       main, non générés) :  ai-manager.sh cloud list"
      ;;

    *) ais_die 64 "Usage : ai-manager.sh secrets [init|show]" ;;
  esac
}


# =============================================================================
#  BLOC 17bis — COMMANDE : cloud  (les portes d'entrée vers les modèles payants)
# =============================================================================
#
#  POURQUOI CETTE COMMANDE EXISTE
#  ------------------------------
#  La stack peut désormais parler à neuf fournisseurs cloud à travers huit
#  alias fonctionnels. Cette richesse crée trois angles morts que rien
#  d'autre ne couvre, et qui ont tous la même signature : ILS NE CASSENT RIEN.
#
#    1. « QU'EST-CE QUI EST RÉELLEMENT ACTIF ? »
#       Un fournisseur sans clé n'échoue pas bruyamment : il répond 401,
#       LiteLLM passe au pair du groupe, et tout continue. On peut donc vivre
#       des mois en croyant utiliser Cerebras alors que sa clé est vide.
#
#    2. « EST-CE QUE LA DÉPENSE EST COMPTÉE ? »
#       C'est le risque MAJEUR de l'ouverture multi-fournisseurs. LiteLLM ne
#       connaît pas la grille tarifaire de la plupart de ces fournisseurs. Un
#       déploiement sans prix déclaré voit sa dépense enregistrée à ZÉRO :
#       l'enveloppe ne descend jamais, la dégradation vers le local ne se
#       déclenche jamais, le garde-fou n'est jamais atteint — et
#       `ai-manager.sh budget` affiche 0,00 $ pendant que le fournisseur
#       facture. Aucune alerte, aucune erreur, aucun symptôme.
#
#    3. « EST-CE QUE ÇA MARCHE VRAIMENT ? »
#       Un identifiant de modèle mal orthographié (`llama-3.3-70b` au lieu de
#       `llama3.3-70b` chez Cerebras) ne se voit qu'à l'appel, et se manifeste
#       par un repli silencieux vers le local — c'est-à-dire par rien.
#
#  Les trois sous-commandes répondent à ces trois questions, dans cet ordre.
# =============================================================================

#  CATALOGUE DES FOURNISSEURS
#  --------------------------
#  Même forme que le catalogue des services (BLOC 2) et pour la même raison :
#  Bash 3.2 — la version livrée par Apple — n'a pas de tableau associatif.
#  Une table à séparateur explicite est la structure la plus proche qui reste
#  lisible, greppable et modifiable sans code.
#
#  Champs :  1 identifiant | 2 nom affiché | 3 variable d'identifiant
#            4 nature (key = variable non vide, file = fichier existant)
#            5 alias servi(s) | 6 rôle | 7 variable(s) de cible
AIS_CLOUD_CATALOG="openrouter|OpenRouter|OPENROUTER_API_KEY|key|cloud-smart cloud-cheap cloud-longctx cloud-vision|Courtier principal : le catalogue le plus large, une seule facture|LITELLM_TARGET_CLOUD_SMART LITELLM_TARGET_CLOUD_CHEAP LITELLM_TARGET_CLOUD_LONGCTX LITELLM_TARGET_CLOUD_VISION
aiml|AI/ML API|AIML_API_KEY|key|cloud-smart cloud-cheap cloud-longctx cloud-vision|Second courtier : redondance et alternative tarifaire|LITELLM_TARGET_AIML_SMART LITELLM_TARGET_AIML_CHEAP LITELLM_TARGET_AIML_LONGCTX LITELLM_TARGET_AIML_VISION
groq|Groq|GROQ_API_KEY|key|cloud-turbo|Vitesse extrême : silicium LPU dédié à l'inférence|LITELLM_TARGET_TURBO_GROQ
cerebras|Cerebras|CEREBRAS_API_KEY|key|cloud-turbo|Vitesse extrême : Wafer-Scale Engine, pair de Groq|LITELLM_TARGET_TURBO_CEREBRAS
together|Together AI|TOGETHERAI_API_KEY|key|cloud-open|Profondeur du catalogue open-source et de ses dérivés|LITELLM_TARGET_OPEN_TOGETHER
deepinfra|DeepInfra|DEEPINFRA_API_KEY|key|cloud-open|Même profondeur, autre grille tarifaire|LITELLM_TARGET_OPEN_DEEPINFRA
huggingface|Hugging Face|HF_TOKEN|key|cloud-lab|Fraîcheur : le modèle du jour, le jour de sa publication|LITELLM_TARGET_LAB_HF
bedrock|AWS Bedrock|AWS_ACCESS_KEY_ID|key|cloud-enterprise|Gammes exclusives d'Amazon (Nova, Titan)|LITELLM_TARGET_ENTERPRISE_BEDROCK
vertex|Google Vertex AI|GOOGLE_APPLICATION_CREDENTIALS|file|cloud-enterprise|Versions professionnelles de Gemini|LITELLM_TARGET_ENTERPRISE_VERTEX"

# Extrait un champ du catalogue cloud.  Usage : ais_cloud_field <id> <n>
ais_cloud_field() {
  local id="${1}" field="${2}" line
  line="$(printf '%s\n' "${AIS_CLOUD_CATALOG}" | grep "^${id}|" || true)"
  [ -n "${line}" ] || return 1
  printf '%s' "${line}" | cut -d'|' -f"${field}"
}

# Vrai si un prix déclaré est INUTILISABLE comme prix de modèle payant.
#
#  ⚠ « - » (non déclaré) N'EST PAS LE SEUL CAS DANGEREUX. Un prix de 0 en est
#    un autre, et il est plus insidieux : il ressemble à une déclaration
#    volontaire. Or les onze modèles LOCAUX sont déclarés à `0.0` — copier un
#    de leurs blocs pour ajouter un fournisseur payant, changer `base_model:
#    local` en `cloud` et oublier les deux zéros produit exactement l'état que
#    ce contrôle existe pour détecter : une dépense comptée à zéro, une
#    enveloppe qui ne descend jamais, un budget illimité silencieux.
#    Le tableau vert homologuerait alors la panne elle-même.
ais_price_missing() {
  case "${1:-}" in
    -|''|0|0.|0.0|0.00|0.000|0.0000|0.00000|0.000000|0.0000000|0.00000000) return 0 ;;
    *) return 1 ;;
  esac
}

# Vrai si le fournisseur est configuré (clé renseignée / fichier présent).
#
# ⚠ Une variable VIDE et une variable contenant encore « CHANGEME » sont deux
#   situations différentes mais un seul et même résultat : le fournisseur ne
#   répondra pas. On les traite donc ensemble ici, et on les distingue à
#   l'affichage — parce que le remède n'est pas le même (renseigner vs
#   régénérer).
ais_cloud_configured() {
  local id="${1}" var kind value
  var="$(ais_cloud_field "${id}" 3 2>/dev/null || true)"
  kind="$(ais_cloud_field "${id}" 4 2>/dev/null || true)"
  [ -n "${var}" ] || return 1
  eval "value=\"\${${var}:-}\""
  [ -n "${value}" ] || return 1
  case "${value}" in *CHANGEME*) return 1 ;; esac
  if [ "${kind}" = "file" ]; then
    [ -r "${value}" ] || return 1
  fi
  #  ⚠ DEUX FOURNISSEURS EXIGENT DES VARIABLES COMPAGNES. Se contenter de la
  #    variable principale les déclarait « CONFIGURÉ » en vert alors que tout
  #    appel échouait — et repliait silencieusement sur le local, donnant à
  #    l'exploitant l'illusion de consommer Bedrock ou Vertex.
  case "${id}" in
    # Vertex : le fichier de compte de service ne suffit pas — sans projet
    # Google, l'appel ne sait pas à qui il est facturé.
    vertex)
      [ -n "${VERTEXAI_PROJECT:-}" ] || return 1 ;;
    # Bedrock : .env l'annonce explicitement — « TROIS conditions, pas une ».
    # La troisième (activation du modèle dans la console AWS de la région) ne
    # peut se vérifier qu'à l'appel : c'est `cloud test` qui la couvre.
    bedrock)
      [ -n "${AWS_SECRET_ACCESS_KEY:-}" ] || return 1
      [ -n "${AWS_REGION_NAME:-}" ]       || return 1 ;;
  esac
  return 0
}

# Vrai si l'administrateur a manifesté l'INTENTION d'utiliser ce fournisseur
# sans y être parvenu — c'est ce qui distingue « pas encore branché » (normal,
# jaune) de « mal branché » (anormal, rouge).
#
#  Sans cette nuance, Vertex apparaîtrait en ROUGE sur toute installation
#  neuve : .env fournit un chemin par défaut pour le fichier de compte de
#  service, et ce fichier n'existe évidemment pas tant qu'on ne l'a pas
#  téléchargé. Un diagnostic qui crie sur l'état par défaut apprend surtout à
#  ignorer ses propres alertes.
ais_cloud_attempted() {
  local id="${1}"
  case "${id}" in
    vertex) [ -n "${VERTEXAI_PROJECT:-}" ] ;;
    *)      return 1 ;;
  esac
}

# -----------------------------------------------------------------------------
#  Lecture des prix déclarés dans config.yaml
# -----------------------------------------------------------------------------
#  On lit le FICHIER, pas l'API de LiteLLM, et c'est délibéré : cette
#  vérification doit fonctionner PROXY ÉTEINT. Le moment où l'on veut savoir
#  si un prix manque, c'est en éditant la configuration — pas après avoir
#  redémarré et laissé passer les premiers appels.
#
#  Sortie TSV :  alias <TAB> variable_de_cible <TAB> prix_entrée <TAB> prix_sortie
#                <TAB> base_model
#  Un prix non déclaré est émis comme « - », JAMAIS comme un champ vide.
#
#  ⚠ CE « - » N'EST PAS COSMÉTIQUE, ET L'OUBLIER A DÉJÀ CASSÉ CE CONTRÔLE.
#    `IFS=$'\t' read` fusionne les tabulations consécutives : la tabulation
#    reste un caractère d'espacement au sens d'IFS, et Bash traite toute
#    séquence d'espacement comme UN SEUL séparateur. Un champ vide disparaît
#    donc, et tous les champs suivants glissent d'une colonne.
#
#    Ici, l'effet était pire qu'une simple erreur d'affichage : les seuls
#    déploiements à avoir deux champs vides sont EXACTEMENT ceux qui n'ont pas
#    de prix — c'est-à-dire les seuls que ce contrôle existe pour détecter.
#    Ils étaient décalés, leur `base_model` arrivait vide, la ligne était
#    ignorée, et la vérification concluait « tout va bien ». Un garde-fou qui
#    ne peut jamais échouer ne garde rien.
ais_cloud_prices() {
  local cfg="${AI_STACK_CONF}/litellm/config.yaml"
  [ -f "${cfg}" ] || return 1
  awk '
    function out(v) { return (v == "" ? "-" : v) }
    function flush() {
      if (alias != "")
        print alias "\t" out(target) "\t" out(cin) "\t" out(cout) "\t" out(base)
    }
    # Nouveau déploiement : on écrit le précédent puis on repart à zéro.
    /^  - model_name: / {
      flush()
      alias = $3; target = ""; cin = ""; cout = ""; base = ""
      next
    }
    /^      model: os\.environ\// { target = $2; sub(/^os\.environ\//, "", target); next }
    /^      input_cost_per_token: /  { cin  = $2; next }
    /^      output_cost_per_token: / { cout = $2; next }
    /^      ais_tier: /              { base = $2; next }
    END { flush() }
  ' "${cfg}"
}

cmd_cloud() {
  local action="${1:-list}"
  shift || true

  case "${action}" in

    # ---- Inventaire : qu'est-ce qui est RÉELLEMENT actif ? -----------------
    list|ls)
      ais_header "Portes d'entrée cloud"
      cat <<'INTRO'
  Aucun de ces fournisseurs n'est obligatoire. Un fournisseur non configuré
  répond 401 ; LiteLLM n'insiste pas, bascule sur le pair du groupe et le met
  en quarantaine 60 s. Le coût réel d'une ligne « ABSENT » ci-dessous est donc
  un aller-retour HTTP par minute — pas une panne.

INTRO
      local line id label var kind aliases role targets active=0 total=0
      printf '%s\n' "${AIS_CLOUD_CATALOG}" | while IFS='|' read -r id label var kind aliases role targets; do
        [ -n "${id}" ] || continue
        local value=''
        eval "value=\"\${${var}:-}\""
        if ais_cloud_configured "${id}"; then
          ais_row "${label}" "CONFIGURÉ" "${C_GREEN}" "→ ${aliases}"
        elif [ -z "${value}" ]; then
          ais_row "${label}" "ABSENT" "${C_YELLOW}" "${var} vide dans .env"
        elif [ "${kind}" = "file" ] && ais_cloud_attempted "${id}"; then
          # Projet renseigné mais fichier absent : intention manifeste,
          # configuration incomplète. C'est une vraie anomalie.
          ais_row "${label}" "INCOMPLET" "${C_RED}" "fichier introuvable : ${value}"
        elif [ "${kind}" = "file" ]; then
          ais_row "${label}" "ABSENT" "${C_YELLOW}" "VERTEXAI_PROJECT vide dans .env"
        else
          ais_row "${label}" "PAR DÉFAUT" "${C_RED}" "${var} : valeur d'exemple"
        fi
        printf '      %s\n' "${role}"

        # Quels modèles ce fournisseur sert-il RÉELLEMENT ? C'est l'information
        # que l'on cherche quand un alias regroupe deux fournisseurs : savoir
        # lequel des deux répond, et avec quel modèle. On ne l'affiche que pour
        # les fournisseurs actifs — pour les autres, ce serait du bruit.
        if ais_cloud_configured "${id}"; then
          # ⚠ IFS EST VOLONTAIREMENT RESTREINT À $'\n\t' EN TÊTE DE CE SCRIPT
          #   (idiome de sécurité : un nom de fichier contenant une espace ne
          #   doit jamais se scinder tout seul). Conséquence directe ici :
          #   `for tvar in ${targets}` ne découpe PAS sur les espaces, et la
          #   liste entière serait traitée comme UN nom de variable.
          #   On rétablit donc l'espace le temps de cette boucle, et on remet
          #   la valeur d'origine juste après — jamais une valeur « par
          #   défaut » supposée, qui ferait perdre la protection.
          local tvar tval _ifs_saved="${IFS}"
          IFS=' '
          for tvar in ${targets}; do
            IFS="${_ifs_saved}"
            eval "tval=\"\${${tvar}:-}\""
            [ -n "${tval}" ] && printf '        %s\n' "${tval}"
            IFS=' '
          done
          IFS="${_ifs_saved}"
        fi
      done

      # ⚠ Le `while` ci-dessus tourne dans un SOUS-SHELL (il est au bout d'un
      #   tube) : tout compteur qu'on y incrémenterait serait perdu au retour.
      #   C'est un classique de Bash, et une source d'erreurs silencieuses.
      #   On recompte donc ici, dans le shell courant.
      active=0; total=0
      for id in $(printf '%s\n' "${AIS_CLOUD_CATALOG}" | cut -d'|' -f1); do
        total=$(( total + 1 ))
        ais_cloud_configured "${id}" && active=$(( active + 1 ))
      done
      printf '\n'
      if [ "${active}" -eq 0 ]; then
        ais_warn "Aucun fournisseur cloud configuré : la stack fonctionne en
       100 % local. Ce n'est pas une panne — c'est un mode de fonctionnement
       parfaitement valide, et le moins cher de tous."
      else
        ais_ok "${active} fournisseur(s) actif(s) sur ${total}"
      fi
      ais_info "Renseigner une clé :  éditez ${AI_STACK_ROOT}/.env (section 5ter)
       Vérifier une voie   :  ai-manager.sh cloud test cloud-turbo
       Tarifs déclarés     :  ai-manager.sh cloud pricing
       Après modification  :  ai-manager.sh restart litellm"
      ;;

    # ---- Tarifs : la dépense est-elle réellement comptée ? -----------------
    pricing|prices|tarifs)
      ais_header "Tarifs déclarés par déploiement"
      cat <<'INTRO'
  Rappel de mécanique — c'est le point le plus important de cette commande :
  quand LiteLLM ne connaît pas le prix d'un modèle, il n'échoue pas. Il compte
  la dépense à ZÉRO. L'enveloppe du client ne descend alors jamais, la
  dégradation vers le local ne se déclenche jamais, et le compteur affiche
  0,00 $ pendant que le fournisseur facture.

  Un prix manquant n'est donc pas une imprécision comptable : c'est un budget
  illimité, sans le moindre symptôme.

  SEULE EXCEPTION LÉGITIME : OpenRouter. LiteLLM connaît sa grille et calcule
  la dépense réelle par appel — y déclarer un prix à la main dégraderait une
  information exacte.

INTRO
      ais_has awk || ais_die 127 "awk est requis"
      printf '  %-18s %-46s %13s %13s\n' 'ALIAS' 'CIBLE' 'ENTRÉE ($/j)' 'SORTIE ($/j)'
      printf '  %s\n' "$(ais_repeat '-' 94)"

      local prices missing=0
      prices="$(ais_cloud_prices || true)"
      [ -n "${prices}" ] || ais_die 66 "Illisible : ${AI_STACK_CONF}/litellm/config.yaml"

      # Fichier temporaire : le tube créerait un sous-shell et ferait perdre
      # le compteur (même piège que plus haut).
      local tmp; tmp="$(mktemp)"
      printf '%s\n' "${prices}" > "${tmp}"

      local alias target cin cout base resolved
      while IFS=$'\t' read -r alias target cin cout base; do
        #  ⚠ NE JAMAIS IGNORER UN DÉPLOIEMENT DONT `base_model` MANQUE.
        #    Le critère d'inclusion de ce contrôle était `base_model = cloud` —
        #    c'est-à-dire un champ du bloc `model_info` DONT L'ABSENCE EST
        #    PRÉCISÉMENT LA PANNE RECHERCHÉE. Un déploiement ajouté par
        #    copier-coller puis élagué de son `model_info` disparaissait des
        #    deux commandes : il ne s'affichait pas dans le tableau et ne
        #    comptait pas comme anomalie. Le contrôle validait en félicitant.
        case "${base}" in
          cloud) : ;;
          local) continue ;;
          *)     printf '  %b%-18s %-46s %13s %13s%b\n' "${C_RED}" \
                   "${alias}" "${target}" 'SANS' 'ais_tier' "${C_RESET}"
                 missing=$(( missing + 1 )); continue ;;
        esac
        eval "resolved=\"\${${target}:-${target}}\""
        # Un identifiant de modèle peut être très long (Together AI et
        # Hugging Face imbriquent org + modèle). On tronque par la GAUCHE :
        # la fin d'un identifiant est ce qui le distingue, le début est le
        # préfixe de fournisseur, déjà connu par la colonne ALIAS.
        if [ "${#resolved}" -gt 46 ]; then
          resolved="…${resolved: -45}"
        fi
        case "${resolved}" in
          openrouter/*)
            printf '  %-18s %-46s %13s %13s\n' \
              "${alias}" "${resolved}" 'grille amont' 'grille amont' ;;
          *)
            if ais_price_missing "${cin}" || ais_price_missing "${cout}"; then
              printf '  %b%-18s %-46s %13s %13s%b\n' "${C_RED}" \
                "${alias}" "${resolved}" 'MANQUANT' 'MANQUANT' "${C_RESET}"
              missing=$(( missing + 1 ))
            else
              printf '  %-18s %-46s %13s %13s\n' "${alias}" "${resolved}" "${cin}" "${cout}"
            fi ;;
        esac
      done < "${tmp}"
      rm -f "${tmp}"

      printf '\n'
      if [ "${missing}" -gt 0 ]; then
        ais_error "${missing} déploiement(s) payant(s) SANS PRIX DÉCLARÉ.
       Leur dépense est comptée à 0,00 \$ : leur enveloppe ne s'épuisera
       jamais et la dégradation vers le local ne se déclenchera jamais.
       → Ajoutez input_cost_per_token / output_cost_per_token dans
         model_info, conf/litellm/config.yaml (valeurs LITTÉRALES : la
         substitution os.environ/ n'opère PAS dans model_info)."
        return 1
      fi
      ais_ok "Tout déploiement payant porte un prix : la comptabilité tient."
      ais_info "Ces prix sont des BORNES HAUTES prudentes. Après un mois d'usage,
       comparez le relevé du fournisseur au compteur de la stack :
         ai-manager.sh budget
       puis ajustez conf/litellm/config.yaml. Surestimer fait basculer en
       local trop tôt (gratuit, visible) ; sous-estimer fait dépenser sans
       le voir (invisible jusqu'à la facture)."
      ;;

    # ---- Sonde : est-ce que ça marche vraiment ? ---------------------------
    test|probe)
      local alias="${1:-cloud-turbo}"
      ais_port_open "${LITELLM_BIND}" "${LITELLM_PORT}" \
        || ais_die 69 "LiteLLM doit tourner.  → ai-manager.sh start litellm"

      ais_header "Sonde : ${alias}"
      ais_info "Une complétion minimale (5 jetons au plus) via la passerelle.
       Coût : négligeable. Ce test valide la chaîne ENTIÈRE — clé virtuelle,
       alias, routage, identifiant de modèle, identifiants du fournisseur."

      #  ⚠ ON RÉCUPÈRE LE CODE HTTP SÉPARÉMENT DU CORPS.
      #    La version précédente filtrait le corps brut avec des motifs comme
      #    `*'403'*` : trois caractères, n'importe où. Un identifiant de requête
      #    ordinaire (« gen-1756403912-xyz ») suffisait à faire diagnostiquer un
      #    droit d'accès AWS sur une voie qui n'a rien à voir avec Bedrock,
      #    pendant que la vraie cause — une clé invalide — était ignorée.
      local raw code resp
      raw="$(curl -sS --max-time 120 -w '\n%{http_code}' \
        "http://${LITELLM_BIND}:${LITELLM_PORT}/v1/chat/completions" \
        -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
        -H "Content-Type: application/json" \
        -d "{\"model\":\"${alias}\",\"messages\":[{\"role\":\"user\",\"content\":\"Réponds uniquement: OK\"}],\"max_tokens\":5}" \
        2>/dev/null || true)"
      code="$(printf '%s' "${raw}" | tail -n 1)"
      resp="$(printf '%s' "${raw}" | sed '$d')"

      case "${code}" in
        200)
          #  ⚠ UN 200 NE PROUVE PAS QUE LA VOIE CLOUD FONCTIONNE.
          #    C'est le défaut le plus trompeur qu'avait cette commande : les
          #    replis (`fallbacks` en cas de panne, `budget_fallbacks` en cas
          #    d'enveloppe épuisée) renvoient une réponse 200 parfaitement
          #    valide, produite par un modèle LOCAL. Les trois situations —
          #    cloud opérationnel, clé morte, enveloppe épuisée — donnaient donc
          #    le même « Voie fonctionnelle » en vert. La sonde censée lever
          #    l'angle mort du repli silencieux en était elle-même victime.
          #
          #    On compare donc le modèle qui a RÉPONDU aux cibles déclarées
          #    pour cet alias.
          local used=''
          if ais_has jq; then
            used="$(printf '%s' "${resp}" | jq -r '.model // empty' 2>/dev/null || true)"
          fi
          if [ -z "${used}" ]; then
            ais_warn "Réponse 200 reçue, mais le champ « model » est absent :
       impossible de vérifier QUI a répondu. Installez jq (brew install jq)
       pour que cette sonde distingue le cloud d'un repli local."
            return 0
          fi
          case "${used}" in
            ollama*|*qwen*|*mlx-community*|*llama.cpp*)
              ais_error "REPLI LOCAL DÉTECTÉ — la voie cloud NE fonctionne PAS.
       Modèle ayant répondu : ${used}
       LiteLLM a basculé sur un modèle local, ce qui produit une réponse
       valide et masque la panne. Deux causes possibles :
         · identifiants du fournisseur absents ou refusés
             → ai-manager.sh cloud list
         · enveloppe de cette voie épuisée pour la clé « chat »
             → ai-manager.sh budget"
              return 1 ;;
            *)
              ais_ok "Voie fonctionnelle — réponse produite par un modèle distant."
              ais_info "Modèle ayant répondu : ${used}"
              return 0 ;;
          esac ;;
        400)
          ais_error "Requête refusée (400).
       Cause fréquente : le modèle n'accepte pas un paramètre envoyé, ou la
       requête dépasse sa fenêtre de contexte.
       Réponse : ${resp}"
          return 1 ;;
        401|403)
          case "${resp}" in
            *AccessDenied*|*'not authorized'*)
              ais_error "Accès refusé (${code}) — identifiants valides, DROIT manquant.
       Cause la plus fréquente sur AWS Bedrock : le modèle existe mais n'est
       pas ACTIVÉ dans la console Bedrock de la région ${AWS_REGION_NAME:-?}.
       Ce n'est pas une erreur de nom de modèle." ;;
            *)
              ais_error "Authentification refusée (${code}) : clé absente, invalide
       ou expirée.  Vérifiez la ligne correspondante :
         ai-manager.sh cloud list" ;;
          esac
          return 1 ;;
        404)
          ais_error "Modèle inconnu du fournisseur (404).
       L'identifiant est presque toujours en cause : chaque fournisseur a sa
       propre convention (« llama3.3-70b » chez Cerebras contre
       « llama-3.3-70b-versatile » chez Groq, pour le MÊME modèle).
       → Corrigez le *_MODEL_* correspondant dans .env, puis :
           ai-manager.sh restart litellm"
          return 1 ;;
        429)
          ais_error "Quota ou débit dépassé (429) chez le fournisseur.
       Réessayez plus tard, ou vérifiez les limites de votre compte."
          return 1 ;;
        000)
          ais_error "Aucune réponse de la passerelle (délai dépassé ou connexion
       refusée). LiteLLM est-il réellement en service ?
         ai-manager.sh doctor llm"
          return 1 ;;
        *)
          case "${resp}" in
            *budget*|*Budget*)
              ais_warn "Enveloppe épuisée pour cette voie — ce n'est PAS une panne.
       Le service continue en local via budget_fallbacks.
       Détail :  ai-manager.sh budget"
              return 0 ;;
            *)
              ais_error "Échec non reconnu (HTTP ${code}). Réponse brute :"
              printf '%s\n' "${resp}"
              return 1 ;;
          esac ;;
      esac
      ;;

    *) ais_die 64 "Usage : ai-manager.sh cloud [list|pricing|test <alias>]" ;;
  esac
}


# =============================================================================
#  BLOC 18 — COMMANDE : doctor  (diagnostic de bout en bout)
# =============================================================================
#
#  Vérifie les hypothèses SILENCIEUSES de l'architecture — celles qui, quand
#  elles sont fausses, produisent une panne difficile à interpréter.
# =============================================================================

cmd_doctor() {
  local scope="${1:-all}"
  local failures=0

  #  ⚠ VALIDER LA PORTÉE AVANT TOUT. Sans ce garde, une portée non reconnue
  #    n'exécutait AUCUN bloc, laissait `failures` à 0, et le verdict final
  #    annonçait « aucun problème détecté » avec un code de sortie 0.
  #    Le cas n'est pas théorique : les options globales doivent précéder la
  #    sous-commande, donc `ai-manager.sh doctor --debug` fait de « --debug »
  #    la portée. Un diagnostic qui félicite parce qu'il n'a rien regardé est
  #    pire que pas de diagnostic du tout.
  case "${scope}" in
    all|deps|net|llm|bus|audio|rerank|mem|cloud|config|guard|storage|librechat) : ;;
    *) ais_die 64 "Portée de diagnostic inconnue : « ${scope} »
       Portées valides : all deps net llm bus audio rerank mem cloud config
                         guard storage librechat
       ⚠ Les options globales se placent AVANT la commande :
           ai-manager.sh --debug doctor        (et non : doctor --debug)" ;;
  esac

  #  ⚠ ET LE SECOND ARGUMENT, POUR LA MÊME RAISON.
  #    La portée était validée, pas ce qui la suit. `doctor librechat --dep`
  #    — une lettre en moins — était donc accepté SANS un mot : les
  #    vérifications de machine réelle ne tournaient pas, le diagnostic se
  #    terminait en vert, et l'utilisateur croyait les avoir passées. C'est le
  #    même défaut que la portée non validée corrigée juste au-dessus, un cran
  #    plus loin dans la ligne de commande.
  case "${2:-}" in
    ''|--deep) : ;;
    *) ais_die 64 "Option inconnue après « doctor ${scope} » : « ${2} »
       Seule option acceptée : --deep  (portées librechat et all)
       ⚠ Les options globales se placent AVANT la commande :
           ai-manager.sh --debug doctor" ;;
  esac

  # --- Cohérence des fichiers, PROXY ÉTEINT ---------------------------------
  #  Cette portée est la seule qui ne demande RIEN d'allumé. Elle confronte les
  #  quatre sources de vérité entre elles — .env.example, config.yaml,
  #  compose.yml, ai-manager.sh — et attrape la famille de pannes qui laisse
  #  tous les voyants au vert : un conteneur sur aucun réseau, un déploiement
  #  payant sans prix, un `restart` qui éteint sans rallumer.
  #  C'est le contrôle à passer AVANT de démarrer, et après toute édition.
  if [ "${scope}" = "all" ] || [ "${scope}" = "config" ]; then
    ais_header "Cohérence des fichiers de configuration"
    local checker="${AI_STACK_SCRIPTS}/verify-coherence.py" py_yaml=""
    #  ⚠ PAS `python3` : le contrôle lit le YAML, et sur un Mac python3 n'a
    #    pas PyYAML (voir ais_python_yaml dans bin/lib/common.sh).
    py_yaml="$(ais_python_yaml)" || py_yaml=""
    if [ ! -f "${checker}" ]; then
      ais_warn "Absent : ${checker} — contrôle de cohérence ignoré."
    elif [ -z "${py_yaml}" ]; then
      ais_warn "Contrôle de cohérence NON exécuté : aucun Python avec PyYAML
       (ni ${AI_STACK_VENVS:-venvs}/litellm, ni python3). Avant l'installation :
       ai-manager.sh test coherence   (crée son propre environnement)."
    elif ( cd "${AI_STACK_ROOT}" && "${py_yaml}" "${checker}" ); then
      ais_ok "Les quatre sources de vérité concordent."
    else
      ais_error "Incohérence entre les fichiers de configuration (détail ci-dessus).
       Ces écarts ne se voient PAS à l'exécution : la stack démarre et se
       contente de ne pas faire son travail."
      failures=$(( failures + 1 ))
    fi
  fi

  # --- Garde-fou de contexte, hors LiteLLM ----------------------------------
  #  POURQUOI UNE PORTÉE À PART ALORS QUE `config` LANCE DÉJÀ CES TESTS
  #  ------------------------------------------------------------------
  #  Parce que ce composant est le seul de la stack qui RÉÉCRIT les requêtes
  #  des utilisateurs. Quand il se trompe, il ne lève pas d'erreur : il livre
  #  une réponse plausible à une question amputée. Le symptôme n'est pas une
  #  panne, c'est une baisse de qualité que personne n'impute jamais au bon
  #  coupable — on soupçonne le modèle, on change de fournisseur, on paie plus.
  #
  #  Il mérite donc d'être interrogeable SEUL, en deux secondes, sans dérouler
  #  les quinze contrôles de cohérence. C'est le premier geste quand quelqu'un
  #  signale « les réponses se sont dégradées » sans autre indice.
  #
  #  Les tests tournent avec une doublure de `CustomLogger` : ni proxy démarré,
  #  ni clé d'API, ni réseau. Délibéré — un test qui exige que la stack tourne
  #  n'est jamais lancé au moment où il servirait, c'est-à-dire avant de
  #  démarrer.
  if [ "${scope}" = "guard" ]; then
    ais_header "Garde-fou de contexte (non-régression)"
    local guard_test="${AI_STACK_SCRIPTS}/test-context-guard.py"
    if [ ! -f "${guard_test}" ]; then
      ais_warn "Absent : ${guard_test} — tests ignorés."
    elif ! ais_has python3; then
      ais_warn "python3 absent — tests ignorés."
    elif ( cd "${AI_STACK_ROOT}" && python3 "${guard_test}" ); then
      ais_ok "Le garde-fou tronque correctement (22 contrôles)."
    else
      ais_error "Le garde-fou de contexte est défaillant (détail ci-dessus).
       ⚠ Rappel : le hook avale ses propres exceptions pour ne jamais casser
         les cinq clients. Une défaillance ici est donc INVISIBLE en
         production — le proxy répond, les modèles marchent, et les requêtes
         partent soit non protégées (facture cloud), soit amputées (qualité)."
      failures=$(( failures + 1 ))
    fi
  fi

  # --- Scénario B : LibreChat ------------------------------------------------
  #  Cette portée n'est PAS dans `all` : elle n'a de sens que si AI_STACK_UI
  #  vaut "librechat", et l'inclure inconditionnellement produirait cinq lignes
  #  « non applicable » à chaque diagnostic du scénario A. Elle est incluse
  #  dans `all` UNIQUEMENT quand le scénario B est actif — ce qui est la bonne
  #  définition de « tout vérifier ».
  if [ "${scope}" = "librechat" ] || \
     { [ "${scope}" = "all" ] && ais_ui_is_b; }; then
    ais_header "Scénario B — LibreChat"

    #  1. LONGUEURS IMPOSÉES DES SECRETS DE CHIFFREMENT.
    #     LibreChat exige exactement 64 et 32 caractères hexadécimaux. Une
    #     longueur fausse ne l'empêche PAS de démarrer : elle fait échouer le
    #     déchiffrement au moment où l'utilisateur enregistre ou relit un
    #     identifiant, avec un message qui ne nomme aucune des deux variables.
    #     C'est exactement le genre de panne différée qu'un contrôle statique
    #     attrape en une seconde.
    local k="${LIBRECHAT_CREDS_KEY:-}" iv="${LIBRECHAT_CREDS_IV:-}"
    if [ "${#k}" -ne 64 ]; then
      ais_error "LIBRECHAT_CREDS_KEY fait ${#k} caractères, il en faut EXACTEMENT 64
       (32 octets en hexadécimal). LibreChat démarrera quand même, et échouera
       plus tard au chiffrement des identifiants, sans nommer cette variable.
       → ai-manager.sh secrets init   (la régénère à la bonne longueur)"
      failures=$(( failures + 1 ))
    else
      ais_ok "LIBRECHAT_CREDS_KEY : 64 caractères"
    fi
    if [ "${#iv}" -ne 32 ]; then
      ais_error "LIBRECHAT_CREDS_IV fait ${#iv} caractères, il en faut EXACTEMENT 32
       (16 octets en hexadécimal).  → ai-manager.sh secrets init"
      failures=$(( failures + 1 ))
    else
      ais_ok "LIBRECHAT_CREDS_IV : 32 caractères"
    fi

    #  2. INSCRIPTION ENCORE OUVERTE ?
    #     LibreChat n'a pas de compte par défaut : le premier visiteur
    #     s'inscrit et devient administrateur. Laisser l'inscription ouverte
    #     après la création du compte propriétaire revient à publier un
    #     formulaire de création d'administrateur sur le mesh VPN.
    if [ "${LIBRECHAT_ALLOW_REGISTRATION:-true}" = "true" ]; then
      ais_warn "L'inscription est OUVERTE (LIBRECHAT_ALLOW_REGISTRATION=true).
       Normal juste après l'installation, le temps de créer le compte
       propriétaire. À refermer ensuite : tout visiteur du mesh VPN peut sinon
       se créer un compte.
       → LIBRECHAT_ALLOW_REGISTRATION=\"false\" puis restart containers"
    else
      ais_ok "Inscription fermée"
    fi

    #  3. COHÉRENCE SEARCH ↔ MEILISEARCH.
    #     Les deux réglages doivent bouger ensemble : SEARCH=true sans le
    #     service fait journaliser une erreur de connexion à CHAQUE message,
    #     ce qui noie les vraies erreurs.
    local meili_up=0
    ais_docker_up && grep -qx "${AI_STACK_PROJECT}-meilisearch" \
      < <(docker ps --format '{{.Names}}' 2>/dev/null) && meili_up=1
    if [ "${LIBRECHAT_SEARCH:-false}" = "true" ] && [ "${meili_up}" -eq 0 ]; then
      ais_error "LIBRECHAT_SEARCH=true mais Meilisearch ne tourne pas.
       LibreChat journalisera une erreur de connexion à chaque message.
       → ai-manager.sh start meilisearch   (ou LIBRECHAT_SEARCH=\"false\")"
      failures=$(( failures + 1 ))
    elif [ "${LIBRECHAT_SEARCH:-false}" != "true" ] && [ "${meili_up}" -eq 1 ]; then
      ais_warn "Meilisearch tourne mais LIBRECHAT_SEARCH=false : 120 Mo
       immobilisés pour un service que LibreChat n'interroge pas.
       → ai-manager.sh stop meilisearch   (ou LIBRECHAT_SEARCH=\"true\")"
    else
      ais_ok "Recherche de conversations : cohérente (SEARCH=${LIBRECHAT_SEARCH:-false})"
    fi

    #  4. LE PIPELINE RAG DE LibreChat NE DOIT PAS ÊTRE ACTIVÉ (ADR-006).
    #     Le renseigner déploierait une seconde base vectorielle et un second
    #     corpus, invisible d'AnythingLLM, des agents et de n8n.
    local rag_url
    rag_url="$(grep -E '^\s+RAG_API_URL:' "${AI_STACK_COMPOSE_DIR}/compose.librechat.yml" 2>/dev/null \
               | sed 's/.*: *//; s/"//g' | tr -d ' ')"
    if [ -n "${rag_url}" ]; then
      ais_error "RAG_API_URL est renseignée (« ${rag_url} ») dans la superposition.
       Cela active le pipeline RAG propre à LibreChat, avec sa base pgvector :
       la stack aurait DEUX corpus documentaires sans recouvrement, et les
       documents déposés dans LibreChat seraient invisibles d'AnythingLLM, des
       agents et de n8n. Voir ADR-006."
      failures=$(( failures + 1 ))
    else
      ais_ok "Pipeline RAG natif de LibreChat désactivé — le corpus reste unique"
    fi

    #  5. LA FAÇADE MCP RÉPOND-ELLE, ET EXPOSE-T-ELLE DES OUTILS ?
    #     Une façade qui démarre sans outil est le pire cas : LibreChat s'y
    #     connecte, n'affiche rien, et l'utilisateur ne sait pas lequel des
    #     deux services interroger.
    if ais_docker_up && grep -qx "${AI_STACK_PROJECT}-ai-bus-mcp" \
         < <(docker ps --format '{{.Names}}' 2>/dev/null); then
      local outils
      outils="$(docker logs "${AI_STACK_PROJECT}-ai-bus-mcp" 2>&1 \
                | grep -o 'Schéma du bus lu : [0-9]* routes' | tail -n1 || true)"
      if [ -n "${outils}" ]; then
        ais_ok "Façade MCP : ${outils} exposées comme outils"
      else
        ais_error "La façade MCP tourne mais n'a jamais journalisé de lecture du
       schéma du bus. LibreChat affichera une liste d'outils VIDE, sans dire
       pourquoi.
       → docker logs ${AI_STACK_PROJECT}-ai-bus-mcp | tail -20"
        failures=$(( failures + 1 ))
      fi
    else
      ais_warn "Façade MCP non démarrée — les capacités du bus (RAG, image,
       audio, fichiers, web) ne seront PAS disponibles dans LibreChat.
       → ai-manager.sh start ai-bus-mcp"
    fi

    #  6. VÉRIFICATIONS DE MACHINE RÉELLE, SUR DEMANDE.
    #     Les cinq contrôles ci-dessus lisent des fichiers et l'état des
    #     conteneurs. Trois choses leur échappent par construction : qu'une
    #     version épinglée EXISTE, que l'image de la façade se CONSTRUISE, et
    #     qu'un healthcheck écrit à la main s'EXÉCUTE. Elles exigent PyPI, les
    #     registres et un démon Docker.
    #
    #     Le scénario B ayant été conçu dans un environnement qui n'avait aucun
    #     des trois, ce sont exactement les points restés non testés — et un
    #     épinglage inventé y a déjà été trouvé. D'où un script à part, lancé
    #     explicitement, qui prend du temps et du réseau.
    #  Seul le SECOND argument est examiné : le premier est la portée, et la
    #  validation ci-dessus a déjà refusé tout ce qui n'est pas une portée
    #  connue — `doctor --deep` n'atteint jamais cette ligne. Tester `${1}`
    #  ici, comme le faisait la version précédente, était du code mort qui
    #  laissait croire à une syntaxe acceptée.
    if [ "${2:-}" = "--deep" ]; then
      local deep="${AI_STACK_SCRIPTS}/verify-scenario-b.sh"
      if [ -x "${deep}" ]; then
        printf '\n'
        ( cd "${AI_STACK_ROOT}" && bash "${deep}" ) || failures=$(( failures + 1 ))
      else
        ais_warn "Absent ou non exécutable : ${deep}"
      fi
    else
      ais_info "Vérifications de machine réelle NON effectuées (construction de
       l'image, existence des tags, healthchecks). Elles exigent du réseau et
       quelques minutes :
           ai-manager.sh doctor librechat --deep"
    fi
  fi

  # --- Droits d'écriture sur les montages liés ------------------------------
  #  ⚠ POURQUOI CETTE SONDE EXISTE — LE POINT DE DIVERGENCE AVEC DOCKER DESKTOP.
  #
  #  Les six services à état écrivent dans des répertoires de l'hôte montés en
  #  « bind » (data/postgres, data/qdrant, data/n8n…). Chaque image tourne sous
  #  son propre UID : 999 pour PostgreSQL, 1000 pour Qdrant et n8n, root pour
  #  Open WebUI. Or ces répertoires appartiennent, côté macOS, à l'utilisateur
  #  (UID 501 typiquement).
  #
  #  Docker Desktop masquait entièrement le problème : son partage de fichiers
  #  REMAPPE les opérations vers l'utilisateur hôte, quel que soit l'UID du
  #  conteneur. Colima ne le fait PAS — c'est le prix, assumé, de son absence
  #  de licence propriétaire (ADR-003).
  #
  #  Le symptôme est déroutant, parce qu'il ne ressemble pas à un problème de
  #  droits : PostgreSQL refuse de démarrer en se plaignant de son répertoire
  #  de données, Qdrant démarre puis échoue à la première écriture, n8n perd
  #  ses workflows à chaque redémarrage. Trois messages différents, une seule
  #  cause — et `docker ps` peut afficher « healthy » entre-temps.
  #
  #  On teste donc CE QUI COMPTE : le conteneur peut-il réellement écrire ?
  #  Pas « les UID correspondent-ils », qui serait une approximation.
  if [ "${scope}" = "all" ] || [ "${scope}" = "storage" ]; then
    ais_header "Droits d'écriture sur les montages liés"
    if ! ais_docker_up; then
      ais_warn "Runtime de conteneurs arrêté — contrôle NON effectué.
       C'est une absence de mesure, pas un succès : lancez
       « ai-manager.sh start containers » puis relancez ce diagnostic."
    else
      local svc cname mnt probe rc_w checked=0
      for svc in postgres qdrant valkey n8n open-webui anythingllm; do
        cname="${AI_STACK_PROJECT}-${svc}"
        grep -qx "${cname}" < <(docker ps --format '{{.Names}}' 2>/dev/null) || {
          ais_row "${svc}" "arrêté" "${C_DIM}" "non vérifié"
          continue
        }
        # Premier point de montage inscriptible déclaré par le conteneur.
        mnt="$(docker inspect -f \
              '{{range .Mounts}}{{if and (eq .Type "bind") .RW}}{{.Destination}}{{"\n"}}{{end}}{{end}}' \
              "${cname}" 2>/dev/null | head -n1)"
        [ -n "${mnt}" ] || { ais_row "${svc}" "—" "${C_DIM}" "aucun montage lié inscriptible"; continue; }

        probe=".ais-write-probe.$$"
        rc_w=0
        docker exec "${cname}" sh -c \
          "touch '${mnt}/${probe}' && rm -f '${mnt}/${probe}'" >/dev/null 2>&1 || rc_w=$?
        checked=$(( checked + 1 ))
        if [ "${rc_w}" -eq 0 ]; then
          ais_row "${svc}" "OK" "${C_GREEN}" "écrit dans ${mnt}"
        else
          ais_row "${svc}" "REFUSÉ" "${C_RED}" "ne peut pas écrire dans ${mnt}"
          ais_error "${svc} ne peut PAS écrire dans son montage lié ${mnt}.
       Cause quasi certaine : Colima ne remappe pas les UID, contrairement à
       Docker Desktop. Le conteneur écrit sous son propre UID, le répertoire
       appartient à votre compte macOS.
       → Remède immédiat, depuis l'hôte :
             sudo chown -R \$(docker inspect -f '{{.Config.User}}' ${cname} \
                                | cut -d: -f1):staff \\
                  ${AI_STACK_DATA}/${svc}
       → Détail et alternatives : ADR-003."
          failures=$(( failures + 1 ))
        fi
      done
      #  `if` explicite et non `A && B || C` : dans cette dernière forme, C
      #  s'exécute aussi quand A est vrai mais que B échoue. Ici B est un
      #  simple affichage, donc sans conséquence — mais l'idiome est une
      #  fausse alternative, et il finit toujours par piéger quelqu'un.
      if [ "${checked}" -gt 0 ]; then
        ais_ok "${checked} service(s) à état vérifiés en écriture RÉELLE"
      else
        ais_warn "Aucun conteneur à état en cours d'exécution — rien n'a été
       vérifié. Une section vide se lit comme « rien à signaler » ; ici elle
       signifie « je n'ai pas regardé »."
      fi
    fi
  fi

  # --- Outils requis -------------------------------------------------------
  if [ "${scope}" = "all" ] || [ "${scope}" = "deps" ]; then
    ais_header "Dépendances"
    local tool
    for tool in bash curl docker colima ollama jq openssl python3; do
      if ais_has "${tool}"; then
        ais_row "${tool}" "PRÉSENT" "${C_GREEN}" "$(command -v "${tool}")"
      else
        ais_row "${tool}" "ABSENT" "${C_RED}" "brew install ${tool}"
        failures=$(( failures + 1 ))
      fi
    done
    # Bash 3.2 suffit pour ce script, mais on informe l'administrateur.
    ais_info "Version de Bash exécutant ce script : ${BASH_VERSION}"

    #  ⚠ VENVS RESTÉS SUR UN ANCIEN VERROU (ADR-007).
    #    Après un `git pull` qui modifie conf/python/*.lock.txt, les venvs
    #    continuent de tourner sur les anciennes versions tant qu'on n'a pas
    #    lancé `update venvs`. Rien ne casse — c'est précisément le problème :
    #    un correctif de sécurité « appliqué » dans le dépôt ne l'est pas sur la
    #    machine. Chaque venv porte l'empreinte du verrou installé
    #    (.ai-stack-lock) ; on la compare à celle du dépôt.
    local v lock_f attendu present
    for v in litellm mlx audio agents comfyui; do
      lock_f="${AI_STACK_CONF}/python/${v}.lock.txt"
      [ -d "${AI_STACK_VENVS}/${v}" ] || { ais_row "venv ${v}" "ABSENT" "${C_DIM}" "scripts/20-setup-python-venvs.sh"; continue; }
      attendu="$(ais_lock_fingerprint "${lock_f}" 2>/dev/null || true)"
      present="$(cat "${AI_STACK_VENVS}/${v}/.ai-stack-lock" 2>/dev/null || true)"
      if [ -n "${attendu}" ] && [ "${attendu}" = "${present}" ]; then
        ais_row "venv ${v}" "À JOUR" "${C_GREEN}" "verrou appliqué"
      else
        ais_row "venv ${v}" "PÉRIMÉ" "${C_YELLOW}" "verrou modifié depuis l'installation → update venvs"
        failures=$(( failures + 1 ))
      fi
    done
  fi

  # --- Pont conteneurs → hôte ----------------------------------------------
  #  C'EST LE TEST LE PLUS IMPORTANT DE TOUTE LA STACK.
  #  Les conteneurs vivent dans la VM Linux ; LiteLLM et Ollama écoutent sur le
  #  loopback de macOS. Si le pont ne fonctionne pas, Open WebUI et AnythingLLM
  #  affichent « aucun modèle disponible » sans autre explication.
  if [ "${scope}" = "all" ] || [ "${scope}" = "net" ]; then
    ais_header "Pont conteneurs → hôte (${CONTAINER_HOST_GATEWAY})"
    if ais_docker_up; then
      ais_info "Test depuis un conteneur jetable vers LiteLLM sur l'hôte…"
      # Conteneur minimal, supprimé automatiquement (--rm), avec l'entrée
      # /etc/hosts que compose.yml déclare pour tous les services.
      if docker run --rm \
           --add-host "${CONTAINER_HOST_GATEWAY}:host-gateway" \
           "${DOCTOR_CURL_IMAGE:-curlimages/curl:8.24.0}" \
           -sS --max-time 8 \
           "http://${CONTAINER_HOST_GATEWAY}:${LITELLM_PORT}/health/liveliness" \
           >/dev/null 2>&1; then
        ais_ok "Le pont fonctionne : les conteneurs joignent l'hôte."
      else
        ais_error "LE PONT NE FONCTIONNE PAS."
        cat <<'REMEDE'

    CONSÉQUENCE : Open WebUI et AnythingLLM ne verront aucun modèle.

    CAUSE PROBABLE : selon le type de VM (vz / qemu) et la version de Lima, un
    service lié STRICTEMENT à 127.0.0.1 sur macOS peut n'être pas atteignable
    depuis l'invité.

    DEUX REMÈDES, du plus propre au plus universel :

    1) RELAIS LOCAL (recommandé — préserve le « loopback strict »)
         ~/ai-stack/scripts/host-bridge-relay.sh start
       Démarre un relais socat qui écoute sur l'interface du pont Colima et
       redirige vers 127.0.0.1. Les services eux-mêmes restent en loopback.

    2) BASCULE SUR L'IP DU PONT
       Relevez l'adresse hôte du réseau Colima :
         colima status --profile "$COLIMA_PROFILE"
       puis dans .env, remplacez CONTAINER_HOST_GATEWAY par cette adresse.

    Après correction :  ai-manager.sh doctor net

REMEDE
        failures=$(( failures + 1 ))
      fi
    else
      ais_warn "Runtime de conteneurs arrêté — test impossible"
    fi

    # --- Exposition réseau ---
    ais_header "Exposition réseau"
    local svc bind
    for svc in ollama litellm open-webui anythingllm; do
      bind="$(ais_service_bind "${svc}")"
      case "${bind}" in
        127.0.0.1) ais_row "${svc}" "LOOPBACK" "${C_GREEN}" "conforme au Zero-Trust" ;;
        100.*)     ais_row "${svc}" "MESH VPN" "${C_GREEN}" "${bind}" ;;
        0.0.0.0)   ais_row "${svc}" "EXPOSÉ" "${C_RED}" "écoute sur toutes les interfaces !"
                   failures=$(( failures + 1 )) ;;
        *)         ais_row "${svc}" "AUTRE" "${C_YELLOW}" "${bind}" ;;
      esac
    done
  fi

  # --- Chaîne LLM de bout en bout -------------------------------------------
  if [ "${scope}" = "all" ] || [ "${scope}" = "llm" ]; then
    ais_header "Chaîne d'inférence"
    if ais_port_open "${OLLAMA_BIND}" "${OLLAMA_PORT}"; then
      ais_row "ollama" "JOIGNABLE" "${C_GREEN}" "${OLLAMA_HOST}"
    else
      ais_row "ollama" "INJOIGNABLE" "${C_RED}" "ai-manager.sh start ollama"
      failures=$(( failures + 1 ))
    fi

    if ais_http_ok "http://${LITELLM_BIND}:${LITELLM_PORT}/health/liveliness"; then
      ais_row "litellm" "JOIGNABLE" "${C_GREEN}"
      # Test fonctionnel réel : une complétion minimale à travers la passerelle.
      # C'est le seul test qui valide TOUTE la chaîne (clé, routage, backend).
      ais_info "Test de complétion via la passerelle…"
      local resp
      resp="$(curl -sS --max-time 120 \
        "http://${LITELLM_BIND}:${LITELLM_PORT}/v1/chat/completions" \
        -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
        -H "Content-Type: application/json" \
        -d '{"model":"local-fast","messages":[{"role":"user","content":"Réponds uniquement: OK"}],"max_tokens":5}' \
        2>/dev/null || true)"
      case "${resp}" in
        *'"choices"'*) ais_ok "Complétion de bout en bout réussie" ;;
        *'budget'*)    ais_error "Budget dépassé — voir : ai-manager.sh budget"
                       failures=$(( failures + 1 )) ;;
        *)             ais_error "Échec. Réponse : ${resp}"
                       failures=$(( failures + 1 )) ;;
      esac
    else
      ais_row "litellm" "INJOIGNABLE" "${C_RED}" "ai-manager.sh start litellm"
      failures=$(( failures + 1 ))
    fi
  fi

  # --- Bus de capacités : le test de transversalité ---------------------------
  #  C'est le pendant de `doctor net` pour les CAPACITÉS. Un bus vivant mais
  #  dont le RAG est injoignable est une panne silencieuse : les agents
  #  rendraient des réponses sans jamais consulter le corpus, sans erreur
  #  visible. On interroge donc ses dépendances une par une.
  if [ "${scope}" = "all" ] || [ "${scope}" = "bus" ]; then
    ais_header "Bus de capacités"
    if ais_http_ok "http://${AIBUS_BIND}:${AIBUS_PORT}/health"; then
      ais_row "ai-bus" "JOIGNABLE" "${C_GREEN}" "${AIBUS_BIND}:${AIBUS_PORT}"
      local bus_health
      bus_health="$(curl -sS --max-time 10 "http://${AIBUS_BIND}:${AIBUS_PORT}/health" 2>/dev/null || true)"
      #  ⚠ CE BLOC A ÉTÉ LIVRÉ MORT, ET C'EST INSTRUCTIF.
      #    Le contrôle de la collection vectorielle se trouvait à l'intérieur
      #    du `else` de `if ais_has jq` : il ne s'exécutait donc QUE lorsque
      #    `jq` était ABSENT — alors qu'il utilise `jq` à chaque ligne. Il ne
      #    pouvait donc fonctionner dans aucun des deux cas. Le seul contrôle
      #    capable de nommer la panne la plus silencieuse de la stack (une
      #    collection absente, vide, ou de dimension incohérente) n'a jamais
      #    rien contrôlé.
      if ! ais_has jq; then
        ais_warn "jq absent : diagnostic du bus dégradé (brew install jq).
       Réponse brute ci-dessous."
        printf '  %s\n' "${bus_health}"
      else
        # ---- État de chaque dépendance vue DEPUIS le conteneur -------------
        #  ⚠ Pas de tube ici : un `while` en bout de tube s'exécute dans un
        #    SOUS-SHELL, où l'incrément de `failures` serait perdu au retour.
        #    C'est ce qui faisait que `doctor bus` rendait « aucun problème
        #    détecté » avec Qdrant à l'arrêt.
        local deps_tmp
        deps_tmp="$(mktemp)"
        printf '%s' "${bus_health}" \
          | jq -r '.dependencies | to_entries[] | "\(.key)\t\(.value)"' \
          > "${deps_tmp}" 2>/dev/null || true
        local dep state
        while IFS=$'\t' read -r dep state; do
          [ -n "${dep}" ] || continue
          case "${state}" in
            ok)              ais_row "  └ ${dep}" "OK" "${C_GREEN}" ;;
            "non configuré") ais_row "  └ ${dep}" "ABSENT" "${C_DIM}" "service à la demande" ;;
            *)               ais_row "  └ ${dep}" "KO" "${C_RED}" "${state}"
                             failures=$(( failures + 1 )) ;;
          esac
        done < "${deps_tmp}"
        rm -f "${deps_tmp}"

        # ---- État de la collection vectorielle : le point le plus silencieux
        #  Une recherche qui ne renvoie jamais rien ressemble à « le corpus ne
        #  contient pas la réponse ». C'est souvent une collection absente,
        #  vide, ou construite avec un autre modèle d'embedding.
        local coll_state coll_hint coll_pts
        coll_state="$(printf '%s' "${bus_health}" | jq -r '.collection.state // "?"' 2>/dev/null || true)"
        coll_pts="$(printf '%s' "${bus_health}" | jq -r '.collection.points // "?"' 2>/dev/null || true)"
        coll_hint="$(printf '%s' "${bus_health}" | jq -r '.collection.hint // ""' 2>/dev/null || true)"
        case "${coll_state}" in
          ok)      ais_row "  └ collection" "OK" "${C_GREEN}" "${coll_pts} passages indexés" ;;
          ABSENTE) ais_row "  └ collection" "ABSENTE" "${C_YELLOW}" "corpus jamais ingéré ?"
                   failures=$(( failures + 1 )) ;;
          *)       ais_row "  └ collection" "${coll_state:-?}" "${C_YELLOW}" "état non concluant"
                   failures=$(( failures + 1 )) ;;
        esac
        if [ -n "${coll_hint}" ]; then
          ais_warn "${coll_hint}"
        fi
      fi
      # Test fonctionnel réel : une recherche documentaire de bout en bout.
      # C'est le seul contrôle qui valide la chaîne complète
      # embeddings → Qdrant → reranking.
      ais_info "Test d'une recherche documentaire…"
      local rag
      rag="$(curl -sS --max-time 60 -X POST \
        "http://${AIBUS_BIND}:${AIBUS_PORT}/rag/search" \
        -H "Authorization: Bearer ${AIBUS_API_KEY}" \
        -H 'Content-Type: application/json' \
        -d '{"query":"test de disponibilite","top_n":1}' 2>/dev/null || true)"
      #  ⚠ L'ORDRE DES MOTIFS EST SIGNIFIANT, et shellcheck l'a rappelé ici :
      #    `[*` engloberait `[]`. Le cas « tableau vide » doit donc être testé
      #    AVANT le cas « tableau non vide », sinon sa branche est morte.
      case "${rag}" in
        "[]"|"[ ]")   ais_warn "Recherche exécutée mais corpus VIDE (aucun passage).
       Ce n'est pas une panne : rien n'a encore été ingéré." ;;
        \[*)          ais_ok "Chaîne RAG fonctionnelle (recherche exécutée)" ;;
        *"401"*|*"Jeton"*)
                      ais_error "Jeton du bus refusé — AIBUS_API_KEY désynchronisé.
       → ai-manager.sh restart containers"
                      failures=$(( failures + 1 )) ;;
        *)            ais_error "Chaîne RAG en échec — ce n'est PAS un corpus vide.
       Une réponse qui n'est pas un tableau JSON signale une dépendance morte
       (Qdrant, embeddings, reranker), pas une absence de résultat.
       Réponse : ${rag}"
                      failures=$(( failures + 1 )) ;;
      esac
    else
      ais_row "ai-bus" "INJOIGNABLE" "${C_RED}" "ai-manager.sh start ai-bus"
      ais_warn "Sans le bus, la stack reste cloisonnée : les agents ne peuvent ni
       chercher dans le corpus, ni transcrire, ni générer d'image."
      failures=$(( failures + 1 ))
    fi
  fi

  # --- Audio -------------------------------------------------------------------
  #  ALLER-RETOUR COMPLET, pas une simple sonde de port.
  #
  #  Pourquoi : un moteur audio qui écoute sur son port mais renvoie une erreur
  #  (poids absents, voix inconnue, venv cassé) est le pire cas à diagnostiquer.
  #  Le symptôme apparaît alors très loin de la cause — dans Open WebUI qui
  #  « ne dicte plus », ou dans un agent qui échoue sans message clair.
  #
  #  Le test enchaîne donc les DEUX sens, via LiteLLM (donc en éprouvant du même
  #  coup la déclaration des alias local-tts / local-stt et la clé virtuelle) :
  #      1. TTS : une phrase connue  →  un fichier audio
  #      2. STT : ce même fichier    →  du texte
  #  On ne compare pas le texte obtenu à la phrase d'origine : un modèle de
  #  transcription peut légitimement ponctuer ou capitaliser autrement. On
  #  vérifie qu'il produit du texte NON VIDE — ce qui suffit à prouver que la
  #  chaîne complète fonctionne.
  if [ "${scope}" = "all" ] || [ "${scope}" = "audio" ]; then
    ais_header "Audio"
    if ais_port_open "${AUDIO_BIND}" "${AUDIO_PORT}"; then
      ais_row "mlx-audio" "JOIGNABLE" "${C_GREEN}" "${AUDIO_BIND}:${AUDIO_PORT}"

      # Fichier temporaire pour l'échantillon synthétisé. `mktemp` évite toute
      # collision si deux diagnostics tournent en parallèle ; le trap nettoie
      # même en cas d'interruption.
      local wav
      wav="$(mktemp "${TMPDIR:-/tmp}/aistack-doctor-XXXXXX.wav")"

      # --- Sens 1 : synthèse (texte → audio) ---------------------------------
      local tts_code
      tts_code="$(curl -sS --max-time 120 -o "${wav}" -w '%{http_code}' \
        "http://${LITELLM_BIND}:${LITELLM_PORT}/v1/audio/speech" \
        -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
        -H 'Content-Type: application/json' \
        -d "{\"model\":\"local-tts\",\"input\":\"Diagnostic de la stack.\",\"voice\":\"${AUDIO_TTS_VOICE}\"}" \
        2>/dev/null || echo '000')"

      # Un octet unique suffirait à passer un test naïf : on exige une taille
      # plausible pour un fichier audio (> 1 Ko), ce qui écarte les réponses
      # d'erreur JSON écrites dans le fichier de sortie.
      local wav_size
      wav_size="$(ais_file_size "${wav}")"

      if [ "${tts_code}" = "200" ] && [ "${wav_size}" -gt 1024 ]; then
        ais_ok "Synthèse vocale (TTS) fonctionnelle — ${wav_size} octets produits"

        # --- Sens 2 : transcription (audio → texte) --------------------------
        # On réinjecte l'échantillon qu'on vient de produire : aucun fichier
        # externe n'est nécessaire, le test est autonome.
        local stt_out
        stt_out="$(curl -sS --max-time 120 \
          "http://${LITELLM_BIND}:${LITELLM_PORT}/v1/audio/transcriptions" \
          -H "Authorization: Bearer ${LITELLM_KEY_CHAT}" \
          -F "model=local-stt" -F "file=@${wav}" 2>/dev/null || true)"

        case "${stt_out}" in
          *'"text"'*)
            # Extraction du texte pour l'afficher : voir ce que la machine a
            # compris vaut mieux qu'un « OK » abstrait.
            local heard
            #  ⚠ `|| true` : sans lui, l'absence de `jq` (127) remonte par
            #    `pipefail` et fait sortir tout `doctor` en silence, après
            #    avoir affiché le succès du TTS et avant le verdict.
            if ais_has jq; then
              heard="$(printf '%s' "${stt_out}" | jq -r '.text // ""' 2>/dev/null | tr -d '\n' || true)"
            else
              heard="$(printf '%s' "${stt_out}" | sed -n 's/.*"text"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' || true)"
            fi
            if [ -n "${heard}" ]; then
              ais_ok "Transcription (STT) fonctionnelle — entendu : « ${heard} »"
            else
              ais_warn "Le STT répond mais renvoie un texte vide.
       Vérifiez AUDIO_STT_MODEL et les poids dans ${AUDIO_HF_HOME}."
              failures=$(( failures + 1 ))
            fi
            ;;
          *)
            ais_error "Transcription en échec.
       Réponse : ${stt_out}
       → Vérifiez l'alias local-stt dans conf/litellm/config.yaml,
         puis les journaux :  ai-manager.sh logs audio"
            failures=$(( failures + 1 ))
            ;;
        esac
      else
        ais_error "Synthèse vocale en échec (HTTP ${tts_code}, ${wav_size} octets).
       Causes fréquentes, par ordre de probabilité :
         1. voix inconnue — AUDIO_TTS_VOICE=\"${AUDIO_TTS_VOICE}\" ;
         2. poids absents — premier appel : le téléchargement peut dépasser
            le délai de 120 s. Relancez une fois.
         3. alias local-tts absent de conf/litellm/config.yaml.
       Journaux :  ai-manager.sh logs audio"
        failures=$(( failures + 1 ))
      fi

      rm -f "${wav}"
    else
      ais_info "Service audio arrêté (normal : c'est un service à la demande).
       Les alias local-stt et local-tts échoueront tant qu'il ne tourne pas —
       ils n'ont volontairement AUCUN repli cloud, pour qu'un enregistrement
       vocal ne parte jamais chez un tiers.
       → ai-manager.sh start audio"
    fi
  fi

  # --- Reranker --------------------------------------------------------------
  if [ "${scope}" = "all" ] || [ "${scope}" = "rerank" ]; then
    ais_header "Reranker"
    if ais_port_open "${RERANK_BIND}" "${RERANK_PORT}"; then
      local rr
      rr="$(curl -sS --max-time 30 "http://${RERANK_BIND}:${RERANK_PORT}/rerank" \
        -H 'Content-Type: application/json' \
        -d '{"query":"capitale de la France","documents":["Paris est la capitale.","Le chat dort."],"top_n":2}' \
        2>/dev/null || true)"
      case "${rr}" in
        *'relevance_score'*|*'results'*) ais_ok "Endpoint /rerank fonctionnel" ;;
        *) ais_warn "Réponse inattendue de /rerank : ${rr}
       → Retirez l'entrée « local-rerank » de conf/litellm/config.yaml et
         appelez llama-server directement depuis la couche RAG." ;;
      esac
    else
      ais_info "Reranker arrêté (normal : service à la demande)"
    fi
  fi

  # --- Mémoire ---------------------------------------------------------------
  if [ "${scope}" = "all" ] || [ "${scope}" = "mem" ]; then
    ais_header "Mémoire"
    #  ⚠ `|| ais_warn` obligatoire : `ais_vram_show` rend 1 quand aucune clé
    #    sysctl Metal n'existe (Mac Intel, macOS ancien, banc de test). Sous
    #    `set -e`, l'appel nu faisait sortir `doctor all` AVANT la portée
    #    `cloud` — c'est-à-dire avant le seul contrôle qui détecte la dépense
    #    non comptabilisée. Une condition bénigne supprimait le contrôle le
    #    plus important.
    ais_vram_show || ais_warn "Plafond Metal illisible sur ce système — contrôle ignoré."
    local swap_used
    swap_used="$(sysctl -n vm.swapusage 2>/dev/null | sed 's/.*used = \([0-9.]*\)M.*/\1/' || echo 0)"
    if [ "$(echo "${swap_used:-0} > 1024" | bc 2>/dev/null || echo 0)" = "1" ]; then
      ais_error "Swap > 1 Go : les performances d'inférence sont dégradées.
       → ai-manager.sh models unload   ou   ai-manager.sh profile chat"
      failures=$(( failures + 1 ))
    else
      ais_ok "Pas de pression mémoire anormale"
    fi
  fi

  # --- Portes d'entrée cloud -------------------------------------------------
  #  Ce contrôle ne cherche PAS une panne. Il cherche les deux situations qui
  #  n'en produisent aucune :
  #
  #    · un fournisseur déclaré mais sans identifiants — on croit l'utiliser,
  #      il répond 401, LiteLLM bascule sur le pair, et rien ne le signale ;
  #    · un déploiement payant sans prix déclaré — sa dépense est comptée à
  #      zéro, donc son enveloppe ne s'épuise jamais et la dégradation vers le
  #      local ne se déclenche jamais. C'est la seule façon, dans cette
  #      architecture, de dépenser sans limite. Elle est silencieuse.
  #
  #  Le second point est traité comme un ÉCHEC de diagnostic, pas comme un
  #  avertissement : une comptabilité fausse rend décoratif tout le dispositif
  #  budgétaire de la SECTION 5 de config.yaml.
  if [ "${scope}" = "all" ] || [ "${scope}" = "cloud" ]; then
    ais_header "Portes d'entrée cloud"

    local cid active_p=0 total_p=0
    for cid in $(printf '%s\n' "${AIS_CLOUD_CATALOG}" | cut -d'|' -f1); do
      total_p=$(( total_p + 1 ))
      if ais_cloud_configured "${cid}"; then
        active_p=$(( active_p + 1 ))
      fi
    done

    if [ "${active_p}" -eq 0 ]; then
      ais_row "fournisseurs" "AUCUN" "${C_YELLOW}" "stack 100 % locale"
      ais_info "Ce n'est pas une anomalie : la stack fonctionne intégralement
       sans cloud. Les alias cloud-* échoueront et replieront sur leur
       équivalent local, ce qui est le comportement prévu.
       Pour en activer un :  ai-manager.sh cloud list"
    else
      ais_row "fournisseurs" "${active_p}/${total_p}" "${C_GREEN}" "configuré(s)"
    fi

    # --- Le contrôle qui compte : chaque déploiement payant a-t-il un prix ? --
    if ais_has awk; then
      local missing_price=0 dalias dtarget dcin dcout dbase dresolved dtmp
      dtmp="$(mktemp)"
      ais_cloud_prices > "${dtmp}" 2>/dev/null || true
      while IFS=$'\t' read -r dalias dtarget dcin dcout dbase; do
        #  ⚠ NE JAMAIS IGNORER UN DÉPLOIEMENT DONT `base_model` MANQUE.
        #    Le critère d'inclusion de ce contrôle était `base_model = cloud` —
        #    c'est-à-dire un champ du bloc `model_info` DONT L'ABSENCE EST
        #    PRÉCISÉMENT LA PANNE RECHERCHÉE. Un déploiement ajouté par
        #    copier-coller puis élagué de son `model_info` disparaissait des
        #    deux commandes : il ne s'affichait pas dans le tableau et ne
        #    comptait pas comme anomalie. Le contrôle validait en félicitant.
        case "${dbase}" in
          cloud) : ;;
          local) continue ;;
          *)     ais_row "${dalias}" "SANS ais_tier" "${C_RED}" "${dtarget}"
                 missing_price=$(( missing_price + 1 )); continue ;;
        esac
        eval "dresolved=\"\${${dtarget}:-${dtarget}}\""
        # OpenRouter est la seule exception légitime : LiteLLM connaît sa
        # grille tarifaire et calcule la dépense réelle par appel.
        case "${dresolved}" in openrouter/*) continue ;; esac
        if ais_price_missing "${dcin}" || ais_price_missing "${dcout}"; then
          ais_row "${dalias}" "SANS PRIX" "${C_RED}" "${dresolved}"
          missing_price=$(( missing_price + 1 ))
        fi
      done < "${dtmp}"
      rm -f "${dtmp}"

      if [ "${missing_price}" -gt 0 ]; then
        ais_error "${missing_price} déploiement(s) payant(s) sans prix déclaré.
       Leur dépense est enregistrée à 0,00 \$ — l'enveloppe du client ne
       descendra jamais et budget_fallbacks ne se déclenchera jamais.
       → conf/litellm/config.yaml : ajoutez input_cost_per_token et
         output_cost_per_token sous model_info, en valeurs LITTÉRALES.
         (La substitution os.environ/ n'opère PAS dans model_info : elle y
          déposerait la chaîne « os.environ/… » dans un champ numérique.)
       Détail :  ai-manager.sh cloud pricing"
        failures=$(( failures + 1 ))
      else
        ais_ok "Tout déploiement payant porte un prix : la comptabilité tient."
      fi
    fi

    # --- Cohérence entre les alias déclarés et ceux distribués aux clés -------
    #  Une clé peut se voir accorder un alias qui n'existe pas dans
    #  config.yaml : LiteLLM accepte la clé, et l'erreur ne se manifeste qu'au
    #  premier appel du client concerné — parfois des semaines plus tard.
    local cfg="${AI_STACK_CONF}/litellm/config.yaml" declared
    if [ -f "${cfg}" ]; then
      #  ⚠ `|| true` : un config.yaml vide, reformaté ou en cours de migration
      #    ferait rendre 1 à grep, donc à l'affectation, donc sortir le shell —
      #    supprimant justement le contrôle de cohérence dans le seul cas où
      #    il aurait quelque chose à dire.
      declared="$(grep -E '^  - model_name: ' "${cfg}" | awk '{print $3}' | sort -u || true)"
      if [ -z "${declared}" ]; then
        ais_error "Aucun alias lisible dans ${cfg} — configuration illisible ou vide."
        failures=$(( failures + 1 ))
      fi
      local a
      for a in cloud-smart cloud-cheap cloud-longctx cloud-vision \
               cloud-turbo cloud-open cloud-lab cloud-enterprise; do
        if ! grep -qx "${a}" <<< "${declared}"; then
          ais_row "${a}" "NON DÉCLARÉ" "${C_RED}" "absent de config.yaml"
          failures=$(( failures + 1 ))
        fi
      done
    fi
  fi

  # --- Verdict ---------------------------------------------------------------
  printf '\n'
  if [ "${failures}" -eq 0 ]; then
    ais_ok "Diagnostic terminé — aucun problème détecté"
  else
    ais_error "Diagnostic terminé — ${failures} problème(s) détecté(s)"
    return 1
  fi
}


# =============================================================================
#  BLOC 19 — COMMANDES D'INSTALLATION (launchd, rotation de logs)
# =============================================================================

cmd_install_launchd() {
  ais_header "Installation des tâches launchd"
  bash "${AI_STACK_SCRIPTS}/30-setup-launchd.sh"
}

cmd_install_logrotate() {
  ais_header "Installation de la rotation des journaux"
  bash "${AI_STACK_SCRIPTS}/40-setup-logrotate.sh"
}

cmd_backup() {
  ais_header "Sauvegarde de la configuration et de l'état"
  bash "${AI_STACK_SCRIPTS}/backup.sh" "$@"
}


# =============================================================================
#  BLOC 20 — COMMANDE : compose  (passe-plat vers docker compose)
# =============================================================================
#  Permet d'utiliser n'importe quelle sous-commande de Compose avec les bons
#  paramètres, sans les retaper.
#  Exemples :  ai-manager.sh compose config      (voir les variables résolues)
#              ai-manager.sh compose ps
cmd_compose() { ais_compose "$@"; }


# =============================================================================
#  BLOC 20bis — COMMANDE : test  (la suite de tests automatiques)
# =============================================================================
#  Délègue à tests/run.sh, qui ne demande NI .env NI stack démarrée : la suite
#  tourne sur un dépôt fraîchement cloné, avant même l'installation — c'est son
#  intérêt. Familles : statique coherence unitaires integration installation
#  compose (toutes par défaut). Détail : tests/README.md et ADR-008.
cmd_test() { bash "${AI_STACK_ROOT}/tests/run.sh" "$@"; }


# =============================================================================
#  BLOC 21 — AIDE
# =============================================================================

cmd_help() {
  cat <<HELP

${C_BOLD}ai-manager${C_RESET} ${AI_MANAGER_VERSION} — tour de contrôle de la stack IA locale
Racine : ${AI_STACK_ROOT}

${C_BOLD}CONTRÔLE DES SERVICES${C_RESET}
  start   [cible]        Démarre. Cibles : all, minimal, core, containers,
                         ondemand, colima, ollama, litellm, mlx, rerank,
                         audio, comfyui, open-webui, ai-bus, anythingllm,
                         n8n, searxng…
  stop    [cible]        Arrête (mêmes cibles ; « native » = tous les natifs)
  restart [cible]        Arrêt puis démarrage
  status                 Tableau de bord complet

  ${C_DIM}all      = Colima + conteneurs core + Ollama + LiteLLM
  minimal  = Ollama + LiteLLM seuls (empreinte mémoire minimale)${C_RESET}

${C_BOLD}MODÈLES LOCAUX${C_RESET}
  models list            Inventaire Ollama + MLX et occupation disque
  models ps              Modèles actuellement résidents en mémoire
  models pull <m>        Télécharge un modèle Ollama  (--mlx pour MLX)
  models rm <m>          Supprime un modèle           (--mlx pour MLX)
  models update          Rafraîchit tous les modèles Ollama
  models unload          Libère immédiatement la mémoire unifiée

${C_BOLD}MISES À JOUR${C_RESET}
  update all             brew + images + venvs + modèles
  update brew            Paquets Homebrew (avec cleanup)
  update containers      Images de conteneurs du scénario actif (tags épinglés
                         dans .env) + reconstruction d'ai-bus et ai-bus-mcp
  update venvs           Réinstalle les venvs DEPUIS LEURS VERROUS (empreintes)
  update lock [cible…]   Recalcule les verrous, délai de carence de 7 jours
  update ollama          Binaire Ollama (avec redémarrage du service)

${C_BOLD}RESSOURCES ET MÉMOIRE${C_RESET}
  resources              RAM unifiée, swap, plafond Metal, CPU, disque
  vram show|set|reset    Plafond mémoire Metal (sysctl)
  profile [chat|heavy|image]
                         Arbitrage global Metal / Colima / modèles
  context show           Fenêtre de contexte locale, coût KV, troncatures
  context cost <taille>  Simule le coût mémoire sans rien appliquer
  context set <taille>   Modifie .env + config.yaml + seuil du garde-fou
                         Taille : « 65536 » ou « 64k »

${C_BOLD}RÉSEAU${C_RESET}
  net status             IP virtuelle Tailscale, VPN, routes, ports
  net ports              Table des ports et analyse d'exposition

${C_BOLD}JOURNAUX ET ESPACE DISQUE${C_RESET}
  logs list              Volumétrie par service
  logs show <svc> [-f]   Consultation (natif ou conteneur)
  logs rotate            Force une rotation newsyslog
  logs purge             Rétention + quota + troncature des journaux actifs
  prune                  Nettoyage Docker, caches, journaux

${C_BOLD}PASSERELLE ET BUDGET${C_RESET}
  keys bootstrap         Crée les clés virtuelles par profil d'agent
  keys list              État et dépense de chaque clé
  keys revoke <profil>   Révocation d'urgence
  budget                 Dépenses, plafonds, cohérence de la matrice
  budget --check         Mode silencieux (launchd) : ne parle qu'au dépassement
  cloud list             Quels fournisseurs cloud sont réellement configurés
  cloud pricing          Tarifs déclarés — et alerte si un prix manque, car
                         un modèle sans prix est un budget illimité silencieux
  cloud test <alias>     Sonde une voie de bout en bout (coût négligeable)

${C_BOLD}INSTALLATION ET DIAGNOSTIC${C_RESET}
  secrets init           Génère tous les secrets manquants
  secrets show           Vérifie qu'aucun secret n'est resté par défaut
  install-launchd        Installe les services launchd (démarrage auto)
  install-logrotate      Installe la configuration newsyslog
  doctor [all|deps|net|llm|bus|audio|rerank|mem|cloud|config|guard]
                         Diagnostic de bout en bout
  doctor config          35 contrôles de cohérence, PROXY ÉTEINT — attrape la
                         famille de pannes qui laisse tous les voyants au vert
  doctor guard           22 tests du garde-fou de contexte, hors LiteLLM.
                         Premier geste quand « les réponses se sont dégradées »
  doctor storage         écriture RÉELLE de chaque service à état dans son
                         montage lié — attrape le non-remappage d'UID (ADR-003)
  doctor librechat       scénario B : longueurs de secrets imposées, cohérence
                         SEARCH/Meilisearch, façade MCP, corpus unique
  doctor librechat --deep  ajoute ce que seule la machine réelle peut faire :
                         existence des tags, construction de l'image, outils
                         des healthchecks, mongodump
  backup                 Sauvegarde configuration + état
  compose <args…>        Passe-plat vers docker compose

TESTS AUTOMATIQUES (sans .env ni stack démarrée)
  test                   Toute la suite : statique, cohérence, unitaires,
                         intégration, installation simulée, compose
  test installation      00-bootstrap.sh rejoué dans un macOS simulé
  test unitaires         Bus de capacités et façade MCP
  test integration       config.yaml contre la vraie bibliothèque LiteLLM

${C_BOLD}OPTIONS GLOBALES${C_RESET}
  --yes, -y              Confirme automatiquement (usage non interactif)
  --debug                Journalisation détaillée
  --quiet                N'affiche que les avertissements et les erreurs
  --no-color             Désactive les couleurs
  --root <chemin>        Racine de la stack (par défaut : déduite du script)

${C_BOLD}EXEMPLES${C_RESET}
  ai-manager.sh start all
  ai-manager.sh models pull qwen3.5:9b
  ai-manager.sh profile heavy
  ai-manager.sh context cost 64k
  ai-manager.sh doctor net
  ai-manager.sh logs show litellm -f
  ai-manager.sh --yes prune

HELP
}


# =============================================================================
#  BLOC 22 — POINT D'ENTRÉE ET AIGUILLAGE
# =============================================================================

main() {
  # --- Options globales, traitées avant la sous-commande -------------------
  while [ $# -gt 0 ]; do
    case "${1}" in
      -y|--yes)      export AI_STACK_ASSUME_YES=1; shift ;;
      --debug)       export AI_STACK_LOG_LEVEL=debug; shift ;;
      --quiet)       export AI_STACK_LOG_LEVEL=warn; shift ;;
      --no-color)    export AI_STACK_NO_COLOR=1; shift ;;
      --root)        export AI_STACK_ROOT="${2}"; shift 2 ;;
      *)             break ;;
    esac
  done

  local command="${1:-help}"
  shift || true

  # Les commandes qui manipulent l'infrastructure exigent .env ; `help`,
  # `version` et `secrets init` doivent fonctionner sans.
  case "${command}" in
    help|--help|-h|version|--version|-v|secrets|test|tests) : ;;
    *)
      [ -f "${AI_STACK_ROOT}/.env" ] || ais_die 78 \
        "Configuration absente : ${AI_STACK_ROOT}/.env
       →  ${AI_STACK_ROOT}/ai-manager.sh secrets init"
      ;;
  esac

  case "${command}" in
    start)              cmd_start "$@" ;;
    stop)               cmd_stop "$@" ;;
    restart)            cmd_restart "$@" ;;
    status|st)          cmd_status ;;
    models|model)       cmd_models "$@" ;;
    update|upgrade)     cmd_update "$@" ;;
    resources|res)      cmd_resources ;;
    vram)               cmd_vram "$@" ;;
    profile)            cmd_profile "$@" ;;
    context|ctx)        cmd_context "$@" ;;
    net|network)        cmd_net "$@" ;;
    logs|log)           cmd_logs "$@" ;;
    prune|clean)        cmd_prune ;;
    keys|key)           cmd_keys "$@" ;;
    budget|cost)        cmd_budget "$@" ;;
    cloud|providers)    cmd_cloud "$@" ;;
    secrets)            cmd_secrets "$@" ;;
    doctor|check)       cmd_doctor "$@" ;;
    install-launchd)    cmd_install_launchd ;;
    install-logrotate)  cmd_install_logrotate ;;
    backup)             cmd_backup "$@" ;;
    compose|dc)         cmd_compose "$@" ;;
    test|tests)         cmd_test "$@" ;;
    help|--help|-h)     cmd_help ;;
    version|--version|-v)
      printf 'ai-manager %s\n' "${AI_MANAGER_VERSION}"
      printf 'racine : %s\n' "${AI_STACK_ROOT}"
      printf 'bash   : %s\n' "${BASH_VERSION}"
      ;;
    *)
      ais_error "Commande inconnue : ${command}"
      cmd_help
      exit 64
      ;;
  esac
}

# `"$@"` transmet les arguments en préservant ceux qui contiennent des espaces.
main "$@"

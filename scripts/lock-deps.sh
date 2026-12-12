#!/usr/bin/env bash
# =============================================================================
#  ai-stack — VERROUILLAGE DES DÉPENDANCES PYTHON (empreintes + délai de carence)
#  Fichier : ~/ai-stack/scripts/lock-deps.sh
#  Appel   : ai-manager.sh update lock      (ou directement ce script)
# =============================================================================
#
#  POURQUOI CE SCRIPT EXISTE — VOIR ADR-007
#  ----------------------------------------
#  Jusqu'en v1.7, les cinq environnements Python étaient installés SANS AUCUNE
#  VERSION : `litellm[proxy]`, `crewai`, `torch`… La première installation
#  prenait ce que PyPI servait ce jour-là, et `update venvs` faisait un
#  `--upgrade` aveugle.
#
#  Or LiteLLM — le composant qui lit .env, donc TOUTES les clés cloud — a été
#  compromis DEUX FOIS en 2026 sur PyPI :
#      · 24 mars    : 1.82.7 et 1.82.8   (≈ 40 min en ligne)
#      · 21 octobre : 1.107.0            (≈ 1 h 43 en ligne)
#  Une installation ou une mise à jour lancée pendant ces fenêtres aurait
#  exécuté un voleur d'identifiants avec accès à .env. Rien dans la stack ne
#  l'aurait empêché, ni même signalé.
#
#  TROIS PROTECTIONS, CUMULÉES
#  ---------------------------
#    1. VERSIONS EXACTES — chaque venv s'installe depuis conf/python/<nom>.lock.txt,
#       jamais depuis une liste ouverte. Deux installations à un mois d'écart
#       produisent le même environnement.
#    2. EMPREINTES SHA-256 — `--require-hashes` refuse tout fichier dont
#       l'empreinte diffère du verrou. Une version republiée, un miroir
#       compromis ou un paquet remplacé sont rejetés à l'installation.
#    3. DÉLAI DE CARENCE — le verrou ne retient que des versions publiées depuis
#       au moins AI_STACK_DEPS_COOLDOWN_DAYS jours (7 par défaut). Les deux
#       compromissions de LiteLLM ont été retirées en moins de deux heures :
#       une semaine de recul les aurait écartées toutes les deux, sans que
#       personne n'ait à surveiller l'actualité de la sécurité.
#
#  CE QUE CE SCRIPT PRODUIT
#  ------------------------
#    conf/python/{litellm,mlx,audio,agents,comfyui}.lock.txt
#        → macOS arm64, Python ${AI_STACK_PYTHON_VERSION} (venvs de l'hôte)
#    services/ai-bus/requirements.lock.txt
#    services/ai-bus-mcp/requirements.lock.txt
#        → toutes plateformes Linux (images construites dans Colima)
#    tests/requirements.lock.txt
#        → toutes plateformes (suite de tests, CI comprise)
#
#  Les fichiers *.in à côté de chaque verrou sont la SEULE chose qu'on édite à
#  la main : ils disent CE QUE l'on veut ; le verrou dit QUELLE VERSION exacte.
#
#  USAGE
#  -----
#      scripts/lock-deps.sh                 # tous les verrous
#      scripts/lock-deps.sh litellm agents  # seulement ceux-là
#      AI_STACK_DEPS_COOLDOWN_DAYS=14 scripts/lock-deps.sh
#
#  Après régénération : relire le diff (git diff conf/python services tests),
#  puis  ai-manager.sh update venvs  et  ai-manager.sh update containers.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
# .env est facultatif ici : le verrouillage peut se faire avant l'installation,
# ou depuis la CI, où .env n'existe pas. Les valeurs par défaut suffisent.
[ -f "${AI_STACK_ROOT}/.env" ] && ais_load_env

PY_VERSION="${AI_STACK_PYTHON_VERSION:-3.12}"
COOLDOWN_DAYS="${AI_STACK_DEPS_COOLDOWN_DAYS:-7}"
# Version minimale de macOS visée par les roues. Le Mac Mini M4 Pro est livré
# sous macOS 15 : en dessous, uv écarterait les roues MLX, publiées pour 14+.
export MACOSX_DEPLOYMENT_TARGET="${AI_STACK_MACOS_TARGET:-15.0}"

ais_require_cmd uv "Installez uv :  brew install uv"

case "${COOLDOWN_DAYS}" in
  ''|*[!0-9]*) ais_die 64 "AI_STACK_DEPS_COOLDOWN_DAYS doit être un entier (jours) : « ${COOLDOWN_DAYS} »" ;;
esac

# -----------------------------------------------------------------------------
#  Date de coupure = maintenant − délai de carence, au format RFC 3339.
#  `date` diffère entre macOS (BSD : -v) et Linux (GNU : -d) : on essaie les
#  deux. Une date ratée ne doit JAMAIS se traduire par « pas de coupure ».
# -----------------------------------------------------------------------------
cutoff="$(date -u -v-"${COOLDOWN_DAYS}"d '+%Y-%m-%dT00:00:00Z' 2>/dev/null \
          || date -u -d "${COOLDOWN_DAYS} days ago" '+%Y-%m-%dT00:00:00Z' 2>/dev/null \
          || true)"
[ -n "${cutoff}" ] || ais_die 70 "Impossible de calculer la date de coupure : ni BSD date ni GNU date."

ais_header "Verrouillage des dépendances Python"
ais_info "Python ${PY_VERSION} · macOS ≥ ${MACOSX_DEPLOYMENT_TARGET} · versions publiées avant ${cutoff} (carence ${COOLDOWN_DAYS} j)"

# --- Une compilation = un verrou ---------------------------------------------
#  $1 nom lisible   $2 fichier .in   $3 fichier .lock.txt   $4.. options uv
compile_lock() {
  local label="${1}" in_file="${2}" out_file="${3}"
  shift 3
  [ -f "${in_file}" ] || ais_die 66 "Introuvable : ${in_file}"
  ais_info "→ ${label}"
  # Le répertoire courant compte : un .in peut inclure `-r fichier` en relatif.
  ( cd "$(dirname "${in_file}")" && \
    uv pip compile "$(basename "${in_file}")" \
      -o "$(basename "${out_file}")" \
      --generate-hashes \
      --python-version "${PY_VERSION}" \
      --exclude-newer "${cutoff}" \
      --quiet "$@" )
  local n
  n="$(grep -cE '^[A-Za-z0-9]' "${out_file}" || true)"
  ais_ok "  ${label} : ${n} paquets épinglés avec empreintes"
}

# --- La suite de tests teste les VERSIONS QUI SERONT INSTALLÉES ----------------
#  tests/requirements.in reprend, version exacte comprise, LiteLLM, FastAPI,
#  httpx, FastMCP et httpx2 tels que les verrous de la stack les figent. Le
#  réécrire ici, juste avant de compiler, rend la dérive impossible : un test
#  vert sur une autre version de LiteLLM que celle du Mac ne prouverait rien.
#  (C'est pourquoi la cible « tests » vient en dernier dans la liste par défaut.)
lock_version() {
  # $1 paquet   $2 verrou  → « paquet==x.y.z » ou rien
  grep -E "^${1}==" "${2}" 2>/dev/null | head -n1 | sed 's/[[:space:]]*\\$//'
}
align_test_requirements() {
  local f="${AI_STACK_ROOT}/tests/requirements.in" litellm_pin
  litellm_pin="$(lock_version litellm "${AI_STACK_ROOT}/conf/python/litellm.lock.txt")"
  [ -n "${litellm_pin}" ] || ais_die 66 "Version de LiteLLM introuvable dans conf/python/litellm.lock.txt"
  {
    printf '%s\n' "# GÉNÉRÉ par scripts/lock-deps.sh — ne pas éditer à la main."
    printf '%s\n' "# Versions alignées sur les verrous de la stack : la suite teste ce qui"
    printf '%s\n' "# sera réellement installé sur le Mac et dans les conteneurs."
    printf '%s\n' "pytest" "respx" "pyyaml"
    printf '%s\n' "${litellm_pin/litellm==/litellm[proxy]==}"
    lock_version fastapi          "${AI_STACK_ROOT}/services/ai-bus/requirements.lock.txt"
    lock_version httpx            "${AI_STACK_ROOT}/services/ai-bus/requirements.lock.txt"
    lock_version python-multipart "${AI_STACK_ROOT}/services/ai-bus/requirements.lock.txt"
    lock_version fastmcp          "${AI_STACK_ROOT}/services/ai-bus-mcp/requirements.lock.txt"
    lock_version httpx2           "${AI_STACK_ROOT}/services/ai-bus-mcp/requirements.lock.txt"
  } > "${f}"
  ais_info "  tests/requirements.in réaligné sur les verrous (${litellm_pin})"
}

targets=("$@")
[ "${#targets[@]}" -gt 0 ] || targets=(litellm mlx audio agents comfyui ai-bus ai-bus-mcp tests)

for t in "${targets[@]}"; do
  case "${t}" in
    litellm|mlx|audio|agents|comfyui)
      compile_lock "venv ${t} (macOS arm64)" \
        "${AI_STACK_ROOT}/conf/python/${t}.in" \
        "${AI_STACK_ROOT}/conf/python/${t}.lock.txt" \
        --python-platform aarch64-apple-darwin ;;
    ai-bus|ai-bus-mcp)
      compile_lock "image ${t} (Linux, toutes architectures)" \
        "${AI_STACK_ROOT}/services/${t}/requirements.in" \
        "${AI_STACK_ROOT}/services/${t}/requirements.lock.txt" \
        --universal ;;
    tests)
      align_test_requirements
      compile_lock "suite de tests (toutes plateformes)" \
        "${AI_STACK_ROOT}/tests/requirements.in" \
        "${AI_STACK_ROOT}/tests/requirements.lock.txt" \
        --universal ;;
    *) ais_die 64 "Cible inconnue : ${t}
       Cibles : litellm mlx audio agents comfyui ai-bus ai-bus-mcp tests" ;;
  esac
done

cat <<AIDE

  VERROUS À JOUR. Avant d'appliquer :
      git diff --stat conf/python services tests
      git diff conf/python/litellm.lock.txt | grep '^[-+][a-z]'   # versions qui bougent

  Puis :
      ai-manager.sh update venvs          # réinstalle depuis les verrous
      ai-manager.sh update containers     # reconstruit ai-bus et ai-bus-mcp
      ai-manager.sh test                  # la suite complète
AIDE

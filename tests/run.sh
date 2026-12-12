#!/usr/bin/env bash
# =============================================================================
#  ai-stack — LANCEUR UNIQUE DE LA SUITE DE TESTS
#  Fichier : tests/run.sh
#  Appel   : ai-manager.sh test [cible]     (ou directement ce script)
# =============================================================================
#
#  SIX FAMILLES, DU PLUS RAPIDE AU PLUS LONG
#  -----------------------------------------
#    statique      bash -n et shellcheck sur tous les scripts, yamllint,
#                  compilation Python                             (~5 s)
#    coherence     les contrôles de `doctor config` + les tests du garde-fou
#                  de contexte                                     (~20 s)
#    unitaires     bus de capacités et façade MCP (pytest)         (~5 s)
#    integration   config.yaml contre la VRAIE bibliothèque LiteLLM du verrou,
#                  repli de panne, coût OpenRouter simulé          (~15 s)
#    installation  00-bootstrap.sh exécuté dans un macOS SIMULÉ, puis keys,
#                  secrets, update, context                        (~60 s)
#    compose       `docker compose config` des deux scénarios (si Docker
#                  est présent ; sinon la famille est SIGNALÉE comme non
#                  exécutée, jamais comptée comme réussie)
#
#      tests/run.sh                 # tout
#      tests/run.sh unitaires integration
#
#  ENVIRONNEMENT DE TEST
#  ---------------------
#  Les familles Python s'exécutent dans venvs/tests, créé à la première
#  utilisation DEPUIS tests/requirements.lock.txt (empreintes exigées) : les
#  tests tournent sur les versions exactes que la stack installera.
#  Hors de l'arborescence : AI_STACK_TESTS_VENV=/chemin.
#
#  Code de sortie : 0 si toutes les familles exécutées réussissent.
# =============================================================================

set -uo pipefail

ICI="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RACINE="$(cd -P "${ICI}/.." && pwd)"
VENV="${AI_STACK_TESTS_VENV:-${RACINE}/venvs/tests}"
#  Aucun test ne doit télécharger de poids ni de tokenizer : la suite tourne
#  hors ligne vis-à-vis de Hugging Face, toutes familles confondues (conftest.py
#  ne couvre que pytest).
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
PY_VERSION="${AI_STACK_PYTHON_VERSION:-3.12}"

declare -a BILAN=()
ECHECS=0
note() {  # note <famille> <OK|ÉCHEC|NON EXÉCUTÉ> [détail]
  BILAN+=("$(printf '%-13s %-14s %s' "$1" "$2" "${3:-}")")
  [ "$2" = "ÉCHEC" ] && ECHECS=$((ECHECS + 1))
  return 0
}
titre() { printf '\n\033[1m━━ %s ━━\033[0m\n' "$1"; }

# --- Environnement Python de test ---------------------------------------------
venv_test() {
  [ -x "${VENV}/bin/python" ] && "${VENV}/bin/python" -c 'import pytest, litellm, fastmcp' 2>/dev/null && return 0
  command -v uv >/dev/null 2>&1 || { echo "uv est requis pour créer ${VENV} (brew install uv)"; return 1; }
  echo "Création de ${VENV} depuis tests/requirements.lock.txt (empreintes exigées)…"
  uv venv -q --python "${PY_VERSION}" "${VENV}" \
    && VIRTUAL_ENV="${VENV}" uv pip install -q --require-hashes -r "${ICI}/requirements.lock.txt"
}

# --- Familles -------------------------------------------------------------------
famille_statique() {
  titre "statique"
  local rc=0 f
  #  Pas de `mapfile` : il n'existe pas dans le Bash 3.2 de macOS, que la
  #  stack s'interdit de dépasser (voir bin/lib/common.sh).
  local scripts=()
  while IFS= read -r f; do scripts+=("${f}"); done < <(
    cd "${RACINE}" && git ls-files -co --exclude-standard -- '*.sh' 2>/dev/null)
  for f in "${scripts[@]}" tests/install/fakebin/_doublure; do
    bash -n "${RACINE}/${f}" || { echo "syntaxe : ${f}"; rc=1; }
  done
  if command -v shellcheck >/dev/null 2>&1; then
    ( cd "${RACINE}" && shellcheck -S warning -x "${scripts[@]}" ) || rc=1
  else
    echo "shellcheck absent : lint non exécuté (brew install shellcheck)"
  fi
  if command -v yamllint >/dev/null 2>&1; then
    ( cd "${RACINE}" && yamllint -d '{extends: relaxed, rules: {line-length: disable}}' \
        compose conf/litellm conf/librechat conf/searxng .github/workflows ) || rc=1
  fi
  ( cd "${RACINE}" && git ls-files -co --exclude-standard -- '*.py' | python3 -I -c '
import sys, py_compile
ko = 0
for f in sys.stdin.read().split():
    try: py_compile.compile(f, doraise=True)
    except py_compile.PyCompileError as e: print(e); ko = 1
sys.exit(ko)' ) || rc=1
  [ "${rc}" -eq 0 ] && note statique OK || note statique ÉCHEC
}

famille_coherence() {
  titre "coherence"
  local rc=0
  #  Le Python du venv de test, pas `python3` : verify-coherence.py lit le
  #  YAML, et sur un Mac python3 n'a pas PyYAML (Ubuntu l'embarque, ce qui
  #  masquait le problème sous Linux).
  #  Repli sur python3 s'il a PyYAML (Ubuntu) : la famille reste exécutable
  #  sans uv, par exemple dans un job d'intégration continue minimal.
  local py=""
  if venv_test; then
    py="${VENV}/bin/python"
  elif python3 -c 'import yaml' >/dev/null 2>&1; then
    py="$(command -v python3)"; echo "→ repli sur ${py} (PyYAML présent)"
  else
    note coherence ÉCHEC "ni environnement de test (uv) ni python3 avec PyYAML"; return
  fi
  ( cd "${RACINE}" && "${py}" scripts/verify-coherence.py ) || rc=1
  ( cd "${RACINE}" && "${py}" scripts/test-context-guard.py ) || rc=1
  [ "${rc}" -eq 0 ] && note coherence OK "doctor config + doctor guard" || note coherence ÉCHEC
}

famille_pytest() {  # $1 = unitaires|integration
  titre "$1"
  local dossier="unit"; [ "$1" = "integration" ] && dossier="integration"
  venv_test || { note "$1" ÉCHEC "environnement de test impossible à créer"; return; }
  ( cd "${RACINE}" && "${VENV}/bin/python" -m pytest -q -p no:cacheprovider -W ignore "tests/${dossier}" ) \
    && note "$1" OK || note "$1" ÉCHEC
}

famille_installation() {
  titre "installation (macOS simulé)"
  #  Les venvs simulés délèguent à un VRAI interpréteur (voir _doublure) : on
  #  leur donne celui de l'environnement de test, qui a — comme le vrai venv
  #  litellm — PyYAML à la version du verrou.
  if venv_test; then export SIM_VENV_PYTHON="${VENV}/bin/python"; fi
  bash "${ICI}/install/simulate-install.sh" && note installation OK "7 scénarios" || note installation ÉCHEC
}

famille_compose() {
  titre "compose"
  if ! docker compose version >/dev/null 2>&1; then
    echo "docker compose absent : configurations NON vérifiées."
    note compose "NON EXÉCUTÉ" "docker compose absent — la CI l'exécute"
    return
  fi
  local rc=0 env_tmp
  env_tmp="$(mktemp)"
  cp "${RACINE}/.env.example" "${env_tmp}"
  for ui in openwebui librechat; do
    local fichiers=(-f "${RACINE}/compose/compose.yml")
    [ "${ui}" = "librechat" ] && fichiers+=(-f "${RACINE}/compose/compose.librechat.yml")
    if AI_STACK_ROOT="${RACINE}" docker compose --project-name aistack --env-file "${env_tmp}" \
         "${fichiers[@]}" --profile core --profile ondemand --profile ui-a --profile ui-b \
         --profile ui-b-search config --quiet; then
      echo "  ✓ scénario ${ui} : configuration valide"
    else
      echo "  ✗ scénario ${ui} : configuration refusée par docker compose"; rc=1
    fi
  done
  rm -f "${env_tmp}"
  [ "${rc}" -eq 0 ] && note compose OK "scénarios A et B" || note compose ÉCHEC
}

# --- Aiguillage -------------------------------------------------------------------
cibles=("$@")
[ "${#cibles[@]}" -gt 0 ] || cibles=(statique coherence unitaires integration installation compose)
for c in "${cibles[@]}"; do
  case "${c}" in
    statique)     famille_statique ;;
    coherence)    famille_coherence ;;
    unitaires)    famille_pytest unitaires ;;
    integration)  famille_pytest integration ;;
    installation) famille_installation ;;
    compose)      famille_compose ;;
    *) echo "Famille inconnue : ${c}"
       echo "Familles : statique coherence unitaires integration installation compose"; exit 64 ;;
  esac
done

titre "Bilan"
printf '%s\n' "${BILAN[@]+"${BILAN[@]}"}"
[ "${ECHECS}" -eq 0 ]

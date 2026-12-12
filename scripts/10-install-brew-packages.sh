#!/usr/bin/env bash
# =============================================================================
#  ai-stack — INSTALLATION DES PAQUETS SYSTÈME (Homebrew)
#  Fichier : ~/ai-stack/scripts/10-install-brew-packages.sh
# =============================================================================
#
#  DOCTRINE : 100 % OPEN SOURCE, ZÉRO LICENCE COMMERCIALE
#  ------------------------------------------------------
#  Docker Desktop est volontairement EXCLU : depuis 2021, son usage en
#  entreprise (au-delà de certains seuils d'effectif ou de chiffre d'affaires)
#  requiert un abonnement payant. Colima (MIT) + le client Docker en ligne
#  de commande (Apache 2.0) couvrent l'intégralité de nos besoins — sans
#  interface graphique superflue ni service de télémétrie résident.
#
#  NOTE SUR LE FORMULE `docker`
#  ----------------------------
#  Le formule Homebrew `docker` installe le CLIENT en ligne de commande. Le
#  DÉMON, lui, tourne dans la VM Colima. C'est exactement la séparation que
#  l'on veut : le client sur macOS, le moteur dans Linux.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
# .env n'existe pas forcément encore à cette étape : on le lit s'il est là
# (pour AI_STACK_PYTHON_VERSION), sans l'exiger.
[ -f "${AI_STACK_ROOT}/.env" ] && ais_load_env

ais_assert_macos_arm
ais_require_cmd brew "Installez Homebrew :  /bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""

# -----------------------------------------------------------------------------
#  INVENTAIRE DES PAQUETS, AVEC JUSTIFICATION
# -----------------------------------------------------------------------------
#  Format : « formule # rôle exact dans la stack »
#  Chaque ligne est justifiée : rien n'est installé « au cas où ».

install_formula() {
  local formula="${1}" reason="${2}"
  if brew list --formula "${formula}" >/dev/null 2>&1; then
    ais_ok "${formula} déjà installé"
  else
    ais_info "Installation de ${formula} — ${reason}"
    brew install "${formula}"
  fi
}

ais_header "Runtime de conteneurs (alternative libre à Docker Desktop)"
install_formula colima          "VM Linux légère : héberge le démon Docker (MIT)"
install_formula docker          "client CLI Docker (le démon vit dans Colima)"
install_formula docker-compose  "orchestration multi-conteneurs (plugin v2)"
install_formula lima            "socle de virtualisation utilisé par Colima"

ais_header "Moteurs d'inférence natifs"
install_formula ollama          "moteur LLM principal, accès Metal direct"
install_formula llama.cpp       "fournit llama-server, utilisé pour le reranking sur Metal"
install_formula ffmpeg          "normalise les formats audio en entrée (m4a, mp3, ogg) pour la transcription"

ais_header "Réseau et sécurité"
install_formula tailscale       "mesh VPN WireGuard : accès distant sans ouvrir de port"
install_formula socat           "relais de secours conteneurs → hôte (voir host-bridge-relay.sh)"

ais_header "Outillage du CLI"
install_formula jq              "analyse des réponses JSON de LiteLLM (budgets, clés)"
install_formula bc              "arithmétique flottante (Bash n'en fait pas)"
install_formula coreutils       "fournit gtimeout : borne la durée d'exécution des agents"
install_formula watch           "supervision en continu (watch ai-manager.sh status)"
#  ⚠ shellcheck n'est pas un confort de développeur : `doctor config` l'EXIGE
#    (contrôle 16, lint de tous les scripts) et échoue volontairement en son
#    absence — un lint qui n'a pas eu lieu ne s'affiche pas en vert. Jusqu'en
#    v1.8, il n'était pas installé ici : `doctor config` ne pouvait donc jamais
#    passer sur un Mac fraîchement installé. Licence GPL-3.0 (ADR-009).
install_formula shellcheck      "lint des scripts, exigé par doctor config (contrôle 16)"

ais_header "Python et compilation"
#  La version vient de .env (AI_STACK_PYTHON_VERSION) quand il existe déjà ;
#  sinon 3.12, celle pour laquelle les verrous de conf/python/ sont calculés.
PY_VERSION="${AI_STACK_PYTHON_VERSION:-3.12}"
install_formula "python@${PY_VERSION}" "interpréteur des venvs (LiteLLM, MLX, ComfyUI, agents)"
install_formula uv              "gestionnaire de paquets Python rapide (installation des venvs)"
install_formula git             "clonage de ComfyUI et de ses nœuds personnalisés"
install_formula cmake           "compilation de certaines extensions natives"

# -----------------------------------------------------------------------------
#  ROSETTA 2 — CONDITIONNEL
# -----------------------------------------------------------------------------
#  Nécessaire uniquement si l'on veut exécuter des images de conteneurs
#  amd64 (certaines images ne sont pas publiées en arm64). Colima s'appuie
#  dessus quand COLIMA_ROSETTA=true.
ais_header "Rosetta 2 (exécution des images amd64)"
if /usr/bin/pgrep -q oahd; then
  ais_ok "Rosetta 2 déjà installé"
else
  ais_info "Installation de Rosetta 2"
  softwareupdate --install-rosetta --agree-to-license
fi

# -----------------------------------------------------------------------------
#  GREFFON « docker compose » — LE RENDRE VISIBLE AU CLIENT DOCKER
# -----------------------------------------------------------------------------
#  ⚠ ÉTAPE ABSENTE JUSQU'EN v1.7, ET ELLE BLOQUAIT TOUTE L'INSTALLATION.
#    Le formule Homebrew `docker-compose` dépose le greffon dans
#    $(brew --prefix)/lib/docker/cli-plugins — un répertoire que le client
#    Docker NE CONSULTE PAS par défaut. Homebrew l'indique dans ses
#    « caveats », que personne ne relit. Résultat : `docker compose` répondait
#    « 'compose' is not a docker command », et chaque commande de la stack
#    (start containers, status, backup…) échouait sur la première installation.
#    On déclare donc le répertoire dans ~/.docker/config.json — en FUSIONNANT
#    avec un fichier existant, jamais en l'écrasant (il peut contenir des
#    identifiants de registre).
ais_header "Greffon docker compose"
plugin_dir="$(brew --prefix)/lib/docker/cli-plugins"
docker_cfg="${HOME}/.docker/config.json"
if docker compose version >/dev/null 2>&1; then
  ais_ok "docker compose déjà reconnu ($(docker compose version --short 2>/dev/null || echo '?'))"
else
  mkdir -p "${HOME}/.docker"
  if [ -s "${docker_cfg}" ]; then
    tmp_cfg="$(mktemp)"
    jq --arg d "${plugin_dir}" \
       '.cliPluginsExtraDirs = (((.cliPluginsExtraDirs // []) + [$d]) | unique)' \
       "${docker_cfg}" > "${tmp_cfg}" \
      || ais_die 65 "${docker_cfg} n'est pas du JSON valide — corrigez-le, puis relancez."
    mv "${tmp_cfg}" "${docker_cfg}"
  else
    printf '{\n  "cliPluginsExtraDirs": ["%s"]\n}\n' "${plugin_dir}" > "${docker_cfg}"
  fi
  docker compose version >/dev/null 2>&1 \
    || ais_die 69 "docker compose reste introuvable malgré ${docker_cfg}.
       Vérifiez :  ls \"${plugin_dir}\"   (docker-compose doit y figurer)"
  ais_ok "docker compose reconnu via ${docker_cfg}"
fi

# -----------------------------------------------------------------------------
#  VÉRIFICATION FINALE
# -----------------------------------------------------------------------------
ais_header "Vérification"
missing=0
for cmd in colima docker ollama llama-server ffmpeg tailscale socat jq bc git uv shellcheck "python${PY_VERSION}"; do
  if ais_has "${cmd}"; then
    ais_row "${cmd}" "OK" "${C_GREEN}" "$(command -v "${cmd}")"
  else
    ais_row "${cmd}" "ABSENT" "${C_RED}"
    missing=$(( missing + 1 ))
  fi
done

if [ "${missing}" -gt 0 ]; then
  ais_die 1 "${missing} commande(s) manquante(s) — corrigez avant de continuer"
fi

cat <<AIDE

  PAQUETS SYSTÈME EN PLACE.

  Étape suivante :
      ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh

  Rappel — ce qui n'est VOLONTAIREMENT pas installé :
    Docker Desktop  → licence commerciale au-delà de certains seuils.
                      Colima le remplace intégralement, sous licence MIT.
    Ollama.app      → lancée par launchd sans notre environnement ; on
                      utilise le binaire en ligne de commande, piloté par
                      scripts/start-ollama.sh.

AIDE

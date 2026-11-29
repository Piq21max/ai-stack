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
#  requiert un abonnement payant. Colima + le client Docker en ligne de
#  commande couvrent l'intégralité de nos besoins sous licence Apache 2.0 et
#  MIT — sans interface graphique superflue ni service de télémétrie résident.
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
install_formula colima          "VM Linux légère : héberge le démon Docker (Apache 2.0)"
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

ais_header "Python et compilation"
install_formula python@3.12     "interpréteur des venvs (LiteLLM, MLX, ComfyUI, agents)"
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
#  VÉRIFICATION FINALE
# -----------------------------------------------------------------------------
ais_header "Vérification"
missing=0
for cmd in colima docker ollama llama-server ffmpeg tailscale socat jq bc git python3; do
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
                      Colima le remplace intégralement, sous Apache 2.0.
    Ollama.app      → lancée par launchd sans notre environnement ; on
                      utilise le binaire en ligne de commande, piloté par
                      scripts/start-ollama.sh.

AIDE

#!/usr/bin/env bash
# =============================================================================
#  ai-stack — INSTALLATION DES SERVICES LAUNCHD
#  Fichier : ~/ai-stack/scripts/30-setup-launchd.sh
#  Appel   : ai-manager.sh install-launchd
# =============================================================================
#
#  CE QUE FAIT CE SCRIPT
#  ---------------------
#   1. Copie chaque modèle de conf/launchd/ vers son emplacement système,
#      en substituant le marqueur __AI_STACK_ROOT__ par le chemin réel
#      (launchd n'interprète NI le tilde NI les variables d'environnement).
#   2. Applique le propriétaire et les permissions attendus.
#   3. Charge les services avec `launchctl bootstrap`.
#
#  DEUX DESTINATIONS, DEUX NIVEAUX DE PRIVILÈGE
#  --------------------------------------------
#    ~/Library/LaunchAgents/     → LaunchAgents (session utilisateur, sans sudo)
#    /Library/LaunchDaemons/     → LaunchDaemons (système, root, avec sudo)
#
#  `launchctl bootstrap` / `bootout` remplacent `load` / `unload`, dépréciés
#  depuis macOS 10.11. La syntaxe moderne exige un « domaine » :
#      gui/<uid>   pour un agent de session
#      system      pour un daemon
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

ais_assert_macos_arm

readonly TEMPLATE_DIR="${AI_STACK_CONF}/launchd"
readonly AGENT_DIR="${HOME}/Library/LaunchAgents"
readonly DAEMON_DIR="/Library/LaunchDaemons"
UID_NUM="$(id -u)"
readonly UID_NUM

mkdir -p "${AGENT_DIR}"
mkdir -p "${AI_STACK_LOGS}/manager" "${AI_STACK_LOGS}/agents"

# -----------------------------------------------------------------------------
#  FONCTION : installation d'un LaunchAgent (domaine utilisateur)
# -----------------------------------------------------------------------------
install_agent() {
  local label="${1}"
  local src="${TEMPLATE_DIR}/${label}.plist"
  local dst="${AGENT_DIR}/${label}.plist"

  [ -f "${src}" ] || { ais_warn "Modèle absent : ${src}"; return 0; }

  # Décharger AVANT de réécrire : launchd garde en mémoire la définition
  # chargée. Écraser le fichier sans bootout laisserait tourner l'ancienne.
  # `2>/dev/null || true` : le service peut ne pas être chargé, ce n'est pas
  # une erreur.
  launchctl bootout "gui/${UID_NUM}/${label}" 2>/dev/null || true

  # Substitution du marqueur. On utilise « | » comme délimiteur sed car le
  # chemin contient des « / ».
  #
  #  ⚠ ON PASSE PAR UN TEMPORAIRE, comme install_daemon plus bas.
  #    Écrire `sed … > "${dst}"` directement dans ~/Library/LaunchAgents/
  #    TRONQUE la destination avant d'écrire. Si sed échoue en route — disque
  #    plein, modèle illisible — il reste un plist mutilé à l'endroit exact où
  #    launchd va le lire au prochain login. Le `plutil -lint` qui suit le
  #    détectait bien, mais après coup : il faisait mourir le script en
  #    LAISSANT le fichier cassé en place.
  local tmp="${AI_STACK_RUNTIME}/${label}.agent.plist"
  sed "s|__AI_STACK_ROOT__|${AI_STACK_ROOT}|g" "${src}" > "${tmp}"

  # Un plist mal formé est refusé SILENCIEUSEMENT par launchd : on le valide
  # explicitement avant de charger, pour obtenir un message utile.
  if ! plutil -lint "${tmp}" >/dev/null; then
    rm -f "${tmp}"
    ais_error "Plist invalide après substitution : ${label}
       Le fichier n'a PAS été installé — l'ancien, s'il existait, est intact."
    launchd_failures=$(( launchd_failures + 1 ))
    return 0
  fi

  mv "${tmp}" "${dst}"
  chmod 644 "${dst}"

  # `bootstrap` charge et démarre (si RunAtLoad).
  if launchctl bootstrap "gui/${UID_NUM}" "${dst}" 2>/dev/null; then
    ais_ok "Agent installé et chargé : ${label}"
  else
    #  ⚠ UN AGENT NON CHARGÉ EST UN AGENT QUI N'EXISTE PAS.
    #    Ce cas n'était qu'un avertissement, et le script se terminait en 0
    #    avec un récapitulatif rassurant. Or chacun de ces agents porte une
    #    fonction dont l'absence est INVISIBLE :
    #      · logrotate  → le disque se remplit, sur un SSD soudé ;
    #      · budget     → la dérive de dépense court trois semaines en silence ;
    #      · agent-watch→ les tâches déposées ne sont jamais exécutées ;
    #      · ollama/litellm → rien ne redémarre après un reboot.
    #    Aucune ne se signale par une erreur : toutes se signalent par une
    #    absence, ce qui ne se remarque pas.
    ais_error "Agent copié mais NON CHARGÉ : ${label}
       Sa fonction ne s'exécutera pas, et rien d'autre ne le signalera.
       Cause fréquente : service déjà chargé depuis un autre chemin.
       Diagnostic :  launchctl print gui/${UID_NUM}/${label}"
    launchd_failures=$(( launchd_failures + 1 ))
  fi
}

# -----------------------------------------------------------------------------
#  FONCTION : installation d'un LaunchDaemon (domaine système, root)
# -----------------------------------------------------------------------------
install_daemon() {
  local label="${1}"
  local src="${TEMPLATE_DIR}/${label}.plist"
  local dst="${DAEMON_DIR}/${label}.plist"
  local tmp="${AI_STACK_RUNTIME}/${label}.plist"

  [ -f "${src}" ] || { ais_warn "Modèle absent : ${src}"; return 0; }

  ais_warn "L'installation d'un LaunchDaemon exige sudo (exécution en root au boot)."

  sudo launchctl bootout "system/${label}" 2>/dev/null || true

  sed "s|__AI_STACK_ROOT__|${AI_STACK_ROOT}|g" "${src}" > "${tmp}"
  plutil -lint "${tmp}" >/dev/null || ais_die 65 "Plist invalide : ${tmp}"

  sudo cp "${tmp}" "${dst}"
  rm -f "${tmp}"


  # ⚠ POINT CRITIQUE : launchd REFUSE, sans aucun message, un daemon qui
  #   n'appartient pas à root:wheel ou dont les permissions sont trop larges.
  #   C'est la cause n°1 des « mon daemon ne démarre pas ».
  sudo chown root:wheel "${dst}"
  sudo chmod 644 "${dst}"

  if sudo launchctl bootstrap system "${dst}" 2>/dev/null; then
    ais_ok "Daemon installé et chargé : ${label}"
  else
    ais_error "Daemon copié mais NON CHARGÉ : ${label}
       Le plafond Metal ne sera donc PAS réappliqué au démarrage. L'oubli se
       manifeste bien plus tard, par un échec de chargement de gros modèle
       qu'aucun message ne relie à cette cause.
       Diagnostic :  sudo launchctl print system/${label}"
    launchd_failures=$(( launchd_failures + 1 ))
  fi
}

# =============================================================================
#  INSTALLATION
# =============================================================================

#  Compteur d'échecs de chargement. Voir la justification dans install_agent :
#  un agent non chargé ne provoque aucune erreur, seulement une absence.
launchd_failures=0

ais_header "Services launchd — agents de session"

# --- Moteurs et passerelle : toujours installés -----------------------------
install_agent com.aistack.ollama
install_agent com.aistack.litellm

# --- Déclencheur d'agents par événement : toujours installé ------------------
# Empreinte nulle au repos : aucune raison de s'en priver.
install_agent com.aistack.agent-watch

# --- Purge des journaux : toujours installée --------------------------------
install_agent com.aistack.logrotate

# --- Surveillance de la dépense : toujours installée -------------------------
# Les cinq niveaux du dispositif financier sont PASSIFS : ils agissent à
# l'appel, sans jamais rien dire. Sans cette tâche, la dépense ne se découvre
# qu'en tapant `ai-manager.sh budget` — et les enveloppes courent sur 30 jours
# glissants, donc une dérive peut s'installer trois semaines en silence.
# La tâche ne parle que si un seuil est franchi ; son coût au repos est nul.
install_agent com.aistack.budget

# --- Colima : choix explicite de l'administrateur ---------------------------
ais_header "Démarrage automatique des conteneurs"
cat <<'EXPLICATION'
  Colima immobilise en permanence la mémoire allouée à sa VM, y compris les
  jours où vous n'utilisez pas les interfaces web.

    OUI  → confort : Open WebUI et AnythingLLM sont disponibles dès le login.
           Recommandé si le Mac Mini est un serveur allumé en continu.

    NON  → économie : vous lancerez `ai-manager.sh start all` à la demande.
           Recommandé si vous alternez travail IA et travail lourd non-IA.

EXPLICATION
if ais_confirm "Installer le démarrage automatique de Colima et des conteneurs ?"; then
  install_agent com.aistack.colima
else
  # Désinstallation explicite : relancer ce script doit pouvoir DÉFAIRE un
  # choix précédent, pas seulement en ajouter.
  launchctl bootout "gui/${UID_NUM}/com.aistack.colima" 2>/dev/null || true
  rm -f "${AGENT_DIR}/com.aistack.colima.plist"
  ais_info "Démarrage automatique de Colima non installé"
fi

# --- Plafond Metal au boot : nécessite root ---------------------------------
ais_header "Plafond mémoire Metal au démarrage du système"
cat <<'EXPLICATION'
  Le plafond `iogpu.wired_limit_mb` retombe à sa valeur par défaut à CHAQUE
  redémarrage. Sans ce daemon, il faut le réappliquer à la main — l'oubli se
  manifeste par un échec de chargement de gros modèle, difficile à diagnostiquer.

EXPLICATION
if ais_confirm "Installer le LaunchDaemon de plafond Metal (nécessite sudo) ?"; then
  install_daemon com.aistack.vram
else
  # NB : pas de guillemets inverses dans une chaîne à guillemets doubles —
  # Bash y verrait une substitution de commande et exécuterait le texte.
  ais_info 'Daemon Metal non installé — pensez à « ai-manager.sh vram set » après chaque reboot'
fi

# =============================================================================
#  RÉCAPITULATIF
# =============================================================================
#  ⚠ ON VÉRIFIE LA LISTE ATTENDUE, PAS « AU MOINS UN ».
#    `launchctl list | grep com.aistack || ais_warn "Aucun service chargé"` ne
#    pouvait échouer qu'en cas de désastre total : un seul agent chargé sur six
#    suffisait à afficher une liste et à passer pour un succès. Or c'est
#    précisément l'agent manquant, pas la liste, qui est l'information utile.
ais_header "Services launchd installés"
charges="$(launchctl list 2>/dev/null | grep 'com\.aistack' || true)"
if [ -n "${charges}" ]; then
  printf '%s\n' "${charges}"
else
  ais_error "AUCUN service com.aistack n'est chargé."
  launchd_failures=$(( launchd_failures + 1 ))
fi

#  Les cinq agents ci-dessous sont installés inconditionnellement : leur
#  absence est donc toujours une anomalie. Colima et vram, eux, dépendent d'un
#  choix explicite de l'administrateur et ne sont pas exigés ici.
for attendu in com.aistack.ollama com.aistack.litellm com.aistack.agent-watch \
               com.aistack.logrotate com.aistack.budget; do
  if ! grep -q "${attendu}" <<< "${charges}"; then  # pas de tuyau sous pipefail (SC2337)
    ais_error "Absent de launchctl : ${attendu}"
    launchd_failures=$(( launchd_failures + 1 ))
  fi
done

if [ "${launchd_failures}" -gt 0 ]; then
  ais_error "${launchd_failures} service(s) ne sont pas opérationnels.
       Chacun porte une fonction dont l'absence ne produit AUCUNE erreur —
       seulement un disque qui se remplit, une dépense qui dérive, ou des
       tâches qui ne s'exécutent jamais. Corrigez avant de compter dessus."
  exit 1
fi
ais_ok "Tous les services attendus sont chargés et opérationnels."

cat <<AIDE

  COMMANDES UTILES

    Lister                 launchctl list | grep com.aistack
    État détaillé          launchctl print gui/${UID_NUM}/com.aistack.ollama
    Recharger un service   launchctl kickstart -k gui/${UID_NUM}/com.aistack.ollama
    Décharger              launchctl bootout gui/${UID_NUM}/com.aistack.ollama
    Journal d'un service   ai-manager.sh logs show ollama

  Les fichiers installés sont des COPIES. Après modification d'un modèle dans
  conf/launchd/, relancez :  ai-manager.sh install-launchd

AIDE

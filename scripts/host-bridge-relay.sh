#!/usr/bin/env bash
# =============================================================================
#  ai-stack — RELAIS DE SECOURS CONTENEURS → HÔTE
#  Fichier : ~/ai-stack/scripts/host-bridge-relay.sh
# =============================================================================
#
#  QUAND UTILISER CE SCRIPT
#  ------------------------
#  UNIQUEMENT si `ai-manager.sh doctor net` signale que les conteneurs ne
#  parviennent pas à joindre les services bare-metal de l'hôte. En
#  fonctionnement nominal, il n'est pas nécessaire.
#
#  LE PROBLÈME QU'IL RÉSOUT
#  ------------------------
#  Ollama et LiteLLM écoutent STRICTEMENT sur 127.0.0.1 (exigence Zero-Trust).
#  Les conteneurs, eux, vivent dans la VM Linux de Colima : « localhost » y
#  désigne la VM, pas le Mac.
#
#  Lima expose normalement le loopback de l'hôte à l'invité sous le nom
#  `host.lima.internal`, et Colima ajoute `host.docker.internal`. Selon le type
#  de VM (vz / qemu) et la version de Lima, ce pont peut toutefois ne pas
#  atteindre un service lié strictement à 127.0.0.1.
#
#  LA SOLUTION APPLIQUÉE ICI
#  -------------------------
#  Un relais socat écoute sur l'ADRESSE DU PONT côté hôte (interface bridge de
#  la VM, non routable depuis le LAN) et retransmet vers 127.0.0.1.
#
#      conteneur ──► bridgeIP:11434 (socat, sur l'hôte) ──► 127.0.0.1:11434
#
#  Le service lui-même reste lié au loopback : la posture Zero-Trust est
#  préservée, seul le relais est exposé, et uniquement sur une interface
#  privée à la machine.
#
#  ALTERNATIVE PLUS SIMPLE MAIS MOINS PROPRE
#  -----------------------------------------
#  Lier directement Ollama à l'adresse du pont (OLLAMA_BIND=<bridgeIP>). Cela
#  fonctionne, mais lie le service à une adresse qui peut changer au
#  redémarrage de Colima, et rend le service injoignable quand Colima est
#  arrêté. Le relais évite ces deux inconvénients.
#
#  USAGE
#  -----
#      scripts/host-bridge-relay.sh start
#      scripts/host-bridge-relay.sh status
#      scripts/host-bridge-relay.sh stop
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

readonly SERVICE_NAME="host-bridge-relay"

# -----------------------------------------------------------------------------
#  DÉTECTION DE L'ADRESSE DU PONT CÔTÉ HÔTE
# -----------------------------------------------------------------------------
#  Colima crée une interface bridge (bridge100, bridge101…) portant l'adresse
#  de l'hôte sur le réseau de la VM. On la repère en cherchant, parmi les
#  interfaces bridge actives, celle qui porte une adresse IPv4 privée.
detect_bridge_ip() {
  local iface ip
  for iface in $(ifconfig -l | tr ' ' '\n' | grep '^bridge'); do
    ip="$(ifconfig "${iface}" 2>/dev/null | awk '/inet /{print $2; exit}')"
    case "${ip}" in
      192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|10.*)
        printf '%s' "${ip}"; return 0 ;;
    esac
  done
  return 1
}

case "${1:-status}" in

  start)
    ais_require_cmd socat "Installez-le :  brew install socat"

    BRIDGE_IP="$(detect_bridge_ip)" || ais_die 1 \
      "Aucune interface bridge active détectée.
       Colima est-il démarré ?  →  ai-manager.sh start colima"

    ais_info "Adresse du pont côté hôte : ${BRIDGE_IP}"
    mkdir -p "${AI_STACK_PID_DIR}" "${AI_STACK_LOGS}/manager"
    relay_failures=0

    # Un relais par service à exposer. On boucle sur des paires « nom:port ».
    for entry in "ollama:${OLLAMA_PORT}" "litellm:${LITELLM_PORT}"; do
      name="${entry%%:*}"
      port="${entry##*:}"
      pidfile="${AI_STACK_PID_DIR}/${SERVICE_NAME}-${name}.pid"

      if [ -f "${pidfile}" ] && kill -0 "$(cat "${pidfile}")" 2>/dev/null; then
        ais_ok "Relais ${name} déjà actif (PID $(cat "${pidfile}"))"
        continue
      fi

      # socat :
      #   TCP-LISTEN  écoute côté pont
      #   fork        un processus par connexion (sinon une seule à la fois)
      #   reuseaddr   réutilise le port sans attendre la fin du TIME_WAIT
      #   bind=       force l'adresse d'écoute : SANS ce paramètre, socat
      #               écouterait sur 0.0.0.0, ce qui exposerait le service au
      #               réseau local et annulerait toute la posture Zero-Trust.
      nohup socat \
        "TCP-LISTEN:${port},bind=${BRIDGE_IP},fork,reuseaddr" \
        "TCP:${LOOPBACK_ADDR}:${port}" \
        >>"${AI_STACK_LOGS}/manager/${SERVICE_NAME}.log" 2>&1 &
      relay_pid=$!
      printf '%s\n' "${relay_pid}" > "${pidfile}"

      #  ⚠ ON VÉRIFIE QUE LE RELAIS ÉCOUTE VRAIMENT.
      #    L'ancien code annonçait « Relais actif (PID $!) » sur la seule foi
      #    du `&`. Or `$!` existe même quand socat meurt aussitôt — adresse de
      #    bind refusée parce que le pont a changé d'IP, port déjà pris,
      #    permission manquante. Il restait alors un fichier PID pointant vers
      #    un processus mort, et un message de succès.
      #
      #    Le coût de cette illusion est élevé et différé : les conteneurs ne
      #    joignent plus Ollama ni LiteLLM. Côté conteneur, cela se présente
      #    comme un délai d'attente réseau ; côté hôte, tout va bien — les
      #    services tournent, `status` affiche ACTIF. Le diagnostic part alors
      #    du mauvais côté du pont.
      #
      #    Deux secondes suffisent : socat écoute immédiatement ou pas du tout.
      relay_rc=0
      ais_wait_for_service "${BRIDGE_IP}" "${port}" 5 "${relay_pid}" || relay_rc=$?
      if [ "${relay_rc}" -ne 0 ]; then
        rm -f "${pidfile}"
        if [ "${relay_rc}" -eq 2 ]; then
          ais_error "Relais ${name} : socat s'est ARRÊTÉ immédiatement.
       Cause la plus fréquente : ${BRIDGE_IP} n'est plus l'adresse du pont —
       Colima la renouvelle à chaque recréation de la VM. Vérifiez avec
       « ifconfig | grep -A3 bridge » puis relancez.
       Journal : ${AI_STACK_LOGS}/manager/${SERVICE_NAME}.log"
        else
          ais_error "Relais ${name} : socat vit mais n'écoute pas sur
       ${BRIDGE_IP}:${port} après 5 s. Le port est-il déjà pris ?
       Journal : ${AI_STACK_LOGS}/manager/${SERVICE_NAME}.log"
        fi
        relay_failures=$(( relay_failures + 1 ))
        continue
      fi
      ais_ok "Relais ${name} : ${BRIDGE_IP}:${port} → ${LOOPBACK_ADDR}:${port} (PID ${relay_pid})"
    done

    if [ "${relay_failures}" -gt 0 ]; then
      ais_die 1 "${relay_failures} relais sur 2 n'ont pas démarré.
       Les conteneurs ne pourront pas joindre les services natifs. Inutile de
       modifier CONTAINER_HOST_GATEWAY tant que ce point n'est pas réglé."
    fi

    cat <<AIDE

  RELAIS ACTIF. Dernière étape : indiquer aux conteneurs d'utiliser cette
  adresse. Dans ~/ai-stack/.env, remplacez :

      CONTAINER_HOST_GATEWAY="host.docker.internal"
  par
      CONTAINER_HOST_GATEWAY="${BRIDGE_IP}"

  puis :

      ai-manager.sh restart containers
      ai-manager.sh doctor net

AIDE
    ;;

  stop)
    for name in ollama litellm; do
      pidfile="${AI_STACK_PID_DIR}/${SERVICE_NAME}-${name}.pid"
      [ -f "${pidfile}" ] || continue
      pid="$(cat "${pidfile}")"
      port_var="$(printf '%s' "${name}" | tr '[:lower:]' '[:upper:]')_PORT"
      eval "relay_port=\"\${${port_var}}\""

      #  socat avec `fork` engendre un processus par connexion. On vise donc le
      #  GROUPE (préfixe « - ») avant le processus seul.
      #
      #  ⚠ LE COMMENTAIRE D'ORIGINE PROMETTAIT PLUS QUE LE CODE NE TENAIT.
      #    Il affirmait « pour n'en laisser aucun ». Or `kill -- -PID` n'atteint
      #    un groupe que si le processus visé en est le LEADER — ce que socat
      #    n'est pas ici : lancé en arrière-plan depuis un script non
      #    interactif, il hérite du groupe du script. Le repli
      #    `|| kill -TERM "${pid}"` s'exécutait donc presque toujours, tuant le
      #    parent et laissant vivre les enfants déjà forkés, qui continuaient
      #    de relayer du trafic sur un port qu'on croyait fermé.
      #
      #    On tue, puis on VÉRIFIE que le port est bien libéré — la seule
      #    affirmation qui vaille pour un relais réseau.
      kill -TERM "-${pid}" 2>/dev/null || kill -TERM "${pid}" 2>/dev/null || true
      rm -f "${pidfile}"

      sleep 1
      if [ -n "${relay_port:-}" ] && ais_port_open "$(detect_bridge_ip || echo 127.0.0.1)" "${relay_port}"; then
        ais_warn "Relais ${name} : le port ${relay_port} ÉCOUTE ENCORE.
       Des processus socat enfants ont survécu au parent et relaient toujours
       du trafic. Terminez-les explicitement :
           pkill -f 'socat.*TCP-LISTEN:${relay_port}'"
      else
        ais_ok "Relais ${name} arrêté (port ${relay_port:-?} libéré)"
      fi
    done
    ;;

  status)
    ais_header "Relais conteneurs → hôte"
    bridge="$(detect_bridge_ip || echo 'non détectée')"
    printf '  Adresse du pont : %s\n\n' "${bridge}"
    for name in ollama litellm; do
      pidfile="${AI_STACK_PID_DIR}/${SERVICE_NAME}-${name}.pid"
      if [ -f "${pidfile}" ] && kill -0 "$(cat "${pidfile}")" 2>/dev/null; then
        ais_row "${name}" "ACTIF" "${C_GREEN}" "PID $(cat "${pidfile}")"
      else
        ais_row "${name}" "INACTIF" "${C_DIM}"
      fi
    done
    printf '\n'
    ;;

  *)
    ais_die 64 "Usage : host-bridge-relay.sh [start|stop|status]"
    ;;
esac

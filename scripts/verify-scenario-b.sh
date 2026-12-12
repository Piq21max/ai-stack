#!/usr/bin/env bash
# =============================================================================
#  ai-stack — VÉRIFICATIONS DU SCÉNARIO B QUI EXIGENT LA MACHINE RÉELLE
#  Fichier : ~/ai-stack/scripts/verify-scenario-b.sh
#  Appel   : ai-manager.sh doctor librechat --deep
# =============================================================================
#
#  POURQUOI CE FICHIER EXISTE SÉPARÉMENT
#  -------------------------------------
#  `doctor config` (35 contrôles) confronte des FICHIERS entre eux, sans réseau
#  ni démon de conteneurs. C'est ce qui le rend utilisable avant de démarrer,
#  et c'est aussi sa limite : il ne peut pas vérifier qu'une version épinglée
#  EXISTE, qu'une image se construit, ni qu'un healthcheck écrit à la main
#  s'exécute réellement.
#
#  Ces vérifications-là exigent PyPI, les registres d'images et un démon
#  Docker. Elles ont donc leur place ici, sur la machine qui les a — et pas
#  dans une suite qu'on lance à l'aveugle.
#
#  ⚠ CE QUE CE SCRIPT COUVRE EST EXACTEMENT CE QUI A ÉTÉ ÉCRIT SANS ÊTRE
#    EXÉCUTÉ. Le scénario B a été conçu dans un environnement sans accès à
#    PyPI ni aux registres. Cinq points en découlent, et chacun est une ligne
#    ci-dessous :
#
#      1. les versions épinglées existent-elles vraiment ?
#      2. l'image de la façade MCP se construit-elle ?
#      3. la façade démarre-t-elle et dérive-t-elle des outils du bus ?
#      4. les healthchecks écrits à la main s'exécutent-ils ?
#      5. mongodump fonctionne-t-il à travers `docker exec` ?
#
#    Un épinglage inventé a d'ailleurs été trouvé à la relecture — `fastmcp`
#    visait la ligne 2.x alors que le paquet est en 4.x. L'erreur venait d'une
#    documentation en ligne décrivant la version où son auteur l'avait écrite.
#    C'est précisément le genre de faute que seule une résolution réelle
#    attrape.
#
#  Code de sortie : 0 si tout passe, 1 sinon.
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

failures=0
note_fail() { ais_error "$1"; failures=$(( failures + 1 )); }

ais_header "Scénario B — vérifications sur machine réelle"

# -----------------------------------------------------------------------------
#  0. PRÉ-REQUIS — on refuse de conclure sans avoir pu regarder
# -----------------------------------------------------------------------------
#  Une section qui s'exécute sans démon et n'affiche rien se lit comme « rien à
#  signaler » alors qu'elle signifie « je n'ai pas regardé » (ADR-005).
if ! ais_docker_up; then
  ais_die 69 "Runtime de conteneurs arrêté — AUCUNE de ces vérifications n'a eu
       lieu. Ce n'est pas un succès : c'est une absence de mesure.
       → ai-manager.sh start colima  puis relancer."
fi

# -----------------------------------------------------------------------------
#  1. LES VERSIONS ÉPINGLÉES EXISTENT-ELLES ?
# -----------------------------------------------------------------------------
#  Un tag d'image inexistant se manifeste par un `manifest unknown` au premier
#  démarrage — soit après l'installation complète, quand on croit avoir fini.
#  `docker manifest inspect` interroge le registre SANS télécharger l'image :
#  quelques kilo-octets pour supprimer cette classe d'échec.
ais_header "1. Existence des images épinglées"
for pair in "LIBRECHAT_IMAGE:${LIBRECHAT_IMAGE:-}" \
            "MONGO_IMAGE:${MONGO_IMAGE:-}" \
            "MEILI_IMAGE:${MEILI_IMAGE:-}"; do
  var="${pair%%:*}"; img="${pair#*:}"
  if [ -z "${img}" ]; then
    note_fail "${var} n'est pas définie dans .env"
    continue
  fi
  if docker manifest inspect "${img}" >/dev/null 2>&1; then
    ais_ok "${var} : ${img}"
  else
    note_fail "${var} : « ${img} » INTROUVABLE dans son registre.
       Le tag a-t-il été retiré, ou mal recopié ? Un tag inexistant ne se
       manifeste qu'au premier démarrage, par un « manifest unknown »."
  fi
done

# -----------------------------------------------------------------------------
#  2. L'IMAGE DE LA FAÇADE MCP SE CONSTRUIT-ELLE ?
# -----------------------------------------------------------------------------
#  C'est ici que se résolvent réellement `fastmcp~=4.0` et `httpx2~=2.12`. Une
#  version inexistante, un conflit de dépendances, une roue indisponible pour
#  l'architecture : tout cela se voit à la construction, et nulle part avant.
ais_header "2. Construction de la façade MCP"
if docker build --quiet \
     --tag "${AI_STACK_PROJECT}/ai-bus-mcp:verify" \
     "${AI_STACK_ROOT}/services/ai-bus-mcp" >/dev/null 2>/tmp/ais-build-mcp.log; then
  ais_ok "L'image se construit — les versions épinglées existent et s'installent"
else
  note_fail "La construction de ai-bus-mcp ÉCHOUE. Causes usuelles : une version
       épinglée qui n'existe pas, ou une roue indisponible pour arm64.
       $(tail -n 5 /tmp/ais-build-mcp.log 2>/dev/null)"
fi

# -----------------------------------------------------------------------------
#  3. LA FAÇADE DÉRIVE-T-ELLE RÉELLEMENT DES OUTILS DU BUS ?
# -----------------------------------------------------------------------------
#  C'est LE contrôle qui compte : une façade qui démarre sans outil est pire
#  qu'une façade absente. LibreChat s'y connecte, n'affiche rien, et
#  l'utilisateur ne sait pas lequel des deux services interroger.
ais_header "3. Outils dérivés du schéma du bus"
if ! grep -qx "${AI_STACK_PROJECT}-ai-bus" < <(docker ps --format '{{.Names}}'); then  # pas de tuyau (SC2337)
  ais_warn "Le bus n'est pas démarré — la façade ne peut pas dériver ses outils.
       → ai-manager.sh start ai-bus   puis relancer ce script."
else
  ais_info "Démarrage éphémère de la façade contre le bus…"
  sortie="$(docker run --rm \
              --network "${COMPOSE_NETWORK_NAME}" \
              --env AIBUS_URL="http://ai-bus:8000" \
              --env AIBUS_API_KEY="${AIBUS_API_KEY}" \
              --env AIBUS_MCP_SCHEMA_TIMEOUT="${AIBUS_MCP_SCHEMA_TIMEOUT:-30}" \
              "${AI_STACK_PROJECT}/ai-bus-mcp:verify" \
              timeout 20 python server.py 2>&1 || true)"
  routes="$(printf '%s' "${sortie}" | grep -o 'Schéma du bus lu : [0-9]* routes' | tail -n1 || true)"
  if [ -n "${routes}" ]; then
    ais_ok "${routes} — la façade voit bien le bus et en dérive ses outils"
  else
    note_fail "La façade n'a PAS pu dériver d'outils.
$(printf '%s' "${sortie}" | tail -n 6)"
  fi
fi

# -----------------------------------------------------------------------------
#  4. LES HEALTHCHECKS ÉCRITS À LA MAIN S'EXÉCUTENT-ILS ?
# -----------------------------------------------------------------------------
#  ⚠ UN HEALTHCHECK QUI ÉCHOUE À S'EXÉCUTER EST INDISCERNABLE D'UN SERVICE
#    MALADE. Compose ne distingue pas « la commande a rendu 1 » de « la
#    commande n'existe pas dans l'image » : les deux donnent `unhealthy`. On
#    vérifie donc que l'interpréteur et l'outil invoqués sont bien présents —
#    `node` pour LibreChat, `mongosh` pour MongoDB — avant de conclure quoi que
#    ce soit d'un état de santé.
ais_header "4. Outils requis par les healthchecks"
verif_outil() {
  local svc="$1" outil="$2"
  local cname="${AI_STACK_PROJECT}-${svc}"
  if ! grep -qx "${cname}" < <(docker ps --format '{{.Names}}'); then
    ais_row "${svc}" "arrêté" "${C_DIM}" "non vérifié"
    return 0
  fi
  if docker exec "${cname}" sh -c "command -v ${outil}" >/dev/null 2>&1; then
    ais_ok "${svc} : « ${outil} » présent — son healthcheck peut s'exécuter"
  else
    note_fail "${svc} : « ${outil} » ABSENT de l'image. Son healthcheck échouera
       toujours, et le conteneur sera marqué unhealthy en permanence — ce qui
       est indiscernable d'un service réellement malade."
  fi
}
verif_outil librechat node
verif_outil mongodb mongosh
#  ⚠ Meilisearch est bâti sur une image minimale ; la présence de `curl` n'est
#    PAS garantie et n'a pas pu être vérifiée à la conception (aucun registre
#    joignable). Si `curl` manque, le healthcheck échoue systématiquement et le
#    conteneur reste marqué unhealthy — indiscernable d'un service malade.
#    Le remède est alors d'une ligne : remplacer la sonde par une vérification
#    de port, comme celle d'ai-bus-mcp.
verif_outil meilisearch curl

# -----------------------------------------------------------------------------
#  5. mongodump FONCTIONNE-T-IL À TRAVERS docker exec ?
# -----------------------------------------------------------------------------
#  backup.sh en dépend. Un dump qui échoue silencieusement produit une archive
#  d'où l'historique des conversations est absent — ce qui ne se découvre qu'à
#  la restauration. Même raisonnement que pour pg_dump (§ backup.sh).
#  ⚠ DEUX PIÈGES DANS LA PREMIÈRE VERSION DE CE CONTRÔLE, EN SENS CONTRAIRES.
#    Elle s'écrivait :
#        if docker exec … mongodump … | head -c 1024 | wc -c | grep -qv '^0$'
#
#    1. FAUX ÉCHEC, dans le cas NORMAL. `head -c 1024` ferme le tuyau dès le
#       kilo-octet lu ; mongodump reçoit alors SIGPIPE et sort en 141. Sous
#       `set -o pipefail` — actif en tête de ce fichier — le pipeline hérite de
#       ce 141, donc le `if` est FAUX. Autrement dit : plus la base contient de
#       conversations, plus sûrement le contrôle annonçait une panne.
#
#    2. FAUX SUCCÈS, dans le cas de PANNE. `grep -qv '^0$'` suppose que `wc -c`
#       écrit « 0 » seul sur sa ligne. C'est vrai sous GNU/Linux ; le `wc` de
#       macOS — la cible de cette stack — aligne à droite et écrit «        0 ».
#       Le motif `^0$` ne correspond alors à rien, `grep -v` réussit, et un
#       dump VIDE était déclaré exploitable.
#
#    Les deux erreurs venaient de la même cause : avoir fait porter le verdict
#    à un enchaînement de tuyaux au lieu de le poser sur une valeur qu'on
#    regarde. On écrit donc le dump dans un fichier et on lit sa taille — la
#    même mécanique que backup.sh, qui est ce que ce contrôle doit éprouver.
ais_header "5. Sauvegarde de MongoDB"
if grep -qx "${AI_STACK_PROJECT}-mongodb" < <(docker ps --format '{{.Names}}'); then
  dump_tmp="$(mktemp -t ais-mongodump.XXXXXX)"
  #  Le fichier temporaire contient une copie de la base : droits restreints,
  #  et suppression garantie même si le script s'interrompt.
  chmod 600 "${dump_tmp}"
  # shellcheck disable=SC2064  # expansion VOULUE à la pose du trap
  trap "rm -f '${dump_tmp}'" EXIT
  if docker exec "${AI_STACK_PROJECT}-mongodb" \
       mongodump --username "${MONGO_USER}" --password "${MONGO_PASSWORD}" \
                 --authenticationDatabase admin --db LibreChat \
                 --archive >"${dump_tmp}" 2>/dev/null; then
    taille_dump="$(ais_file_size "${dump_tmp}")"
    #  Le seuil est le même que celui de backup.sh : en dessous, l'archive
    #  n'est pas un dump mais un en-tête, et la restaurer rendrait une base
    #  LibreChat VIDE sans la moindre erreur.
    if [ "${taille_dump:-0}" -gt 1024 ]; then
      ais_ok "mongodump produit ${taille_dump} octets — flux exploitable"
    else
      note_fail "mongodump ne produit que ${taille_dump:-0} octets. Restaurer une telle
       archive rendrait une base LibreChat VIDE, sans erreur — c'est le mode
       de panne que backup.sh redoute le plus.
       Vérifiez MONGO_USER / MONGO_PASSWORD et le nom de base « LibreChat »."
    fi
  else
    note_fail "mongodump ÉCHOUE. Le script backup.sh fabriquerait une archive
       sans l'historique des conversations LibreChat — absence qui ne se
       découvre qu'au moment de la restauration.
       Vérifiez MONGO_USER / MONGO_PASSWORD."
  fi
  rm -f "${dump_tmp}"
  trap - EXIT
else
  ais_warn "MongoDB arrêté — sauvegarde non vérifiée."
fi

# -----------------------------------------------------------------------------
#  VERDICT
# -----------------------------------------------------------------------------
printf '\n'
if [ "${failures}" -gt 0 ]; then
  ais_die 1 "${failures} vérification(s) en échec.
       Ce sont précisément les points qui n'ont PAS pu être testés au moment de
       la conception, faute d'accès à PyPI et aux registres d'images. Les
       corriger avant de compter sur le scénario B."
fi
ais_ok "Scénario B : toutes les vérifications de machine réelle passent."
ais_info "Ce script complète « ai-manager.sh doctor config » (35 contrôles de
       fichiers) et « doctor librechat » (état d'exécution). Les trois ensemble
       couvrent la configuration, l'exécution et la chaîne de construction."

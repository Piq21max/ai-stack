#!/usr/bin/env bash
# =============================================================================
#  ai-stack — INSTALLATION DE LA ROTATION DES JOURNAUX
#  Fichier : ~/ai-stack/scripts/40-setup-logrotate.sh
#  Appel   : ai-manager.sh install-logrotate
# =============================================================================
#
#  Ce script met en place le NIVEAU 2 de la stratégie anti-explosion des
#  journaux (rotation newsyslog des processus natifs) et vérifie que le
#  NIVEAU 1 (bornes des conteneurs) est bien déclaré.
#
#  Rappel des trois niveaux :
#    1. Conteneurs → log-opts max-size/max-file dans compose.yml   (démon Docker)
#    2. Natifs     → /etc/newsyslog.d/ai-stack.conf                (ce script)
#    3. Filet      → ai-manager.sh logs purge, quotidien           (launchd)
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

ais_assert_macos_arm

readonly SRC="${AI_STACK_CONF}/newsyslog/ai-stack.conf"
readonly DST="/etc/newsyslog.d/ai-stack.conf"
readonly TMP="${AI_STACK_RUNTIME}/ai-stack.newsyslog.conf"

[ -f "${SRC}" ] || ais_die 66 "Modèle introuvable : ${SRC}"

# -----------------------------------------------------------------------------
#  1. CRÉATION PRÉALABLE DE L'ARBORESCENCE DE JOURNAUX
# -----------------------------------------------------------------------------
#  newsyslog ne crée PAS les répertoires manquants : il signale une erreur et
#  ignore la ligne. On s'assure donc que tout existe d'abord.
ais_header "Préparation des répertoires de journaux"
for d in ollama litellm mlx rerank audio comfyui agents manager archive; do
  mkdir -p "${AI_STACK_LOGS}/${d}"
  # Fichier vide si absent : newsyslog n'agit que sur des fichiers existants.
  touch "${AI_STACK_LOGS}/${d}/${d}.log" 2>/dev/null || true
done
ais_ok "Répertoires prêts sous ${AI_STACK_LOGS}"

# -----------------------------------------------------------------------------
#  2. SUBSTITUTION DES MARQUEURS
# -----------------------------------------------------------------------------
#  __AI_STACK_ROOT__ → chemin absolu (newsyslog n'interprète pas le tilde)
#  __USER__          → compte propriétaire des journaux
#
#  ⚠ Le propriétaire doit être celui qui EXÉCUTE les services. Si newsyslog
#    crée le nouveau fichier au nom de root, le service perd le droit d'écrire
#    dans son propre journal — panne silencieuse classique sur macOS.
ais_header "Génération de la configuration newsyslog"
#  ⚠ TOUTES les valeurs de rotation viennent de .env — count et size compris.
#
#    Le commentaire qui occupait cette place affirmait déjà que « le gabarit ne
#    contient AUCUN chiffre en dur ». C'était faux : la correction d'alors
#    n'avait porté que sur OWNER, MODE et FLAGS, et le commentaire décrivait
#    l'intention plutôt que le résultat. Les colonnes count et size gardaient
#    leurs littéraux (5/10240, 3/5120, 3/2048), tandis que NEWSYSLOG_COUNT et
#    NEWSYSLOG_MAX_SIZE_KB restaient déclarées, documentées et lues par
#    personne.
#
#    Un commentaire qui affirme qu'un défaut est corrigé est plus nuisible que
#    pas de commentaire du tout : il DISSUADE de vérifier. Celui-ci a survécu à
#    plusieurs relectures pour cette seule raison.
#
#    Le contrôle n°21 de verify-coherence.py compare désormais les marqueurs du
#    gabarit à ce que ce sed substitue, dans les deux sens.
ais_require_vars NEWSYSLOG_OWNER NEWSYSLOG_MODE NEWSYSLOG_FLAGS \
                 NEWSYSLOG_COUNT NEWSYSLOG_COUNT_SECONDARY \
                 NEWSYSLOG_MAX_SIZE_KB NEWSYSLOG_MAX_SIZE_KB_SECONDARY \
                 NEWSYSLOG_MAX_SIZE_KB_LIGHT

#  ORDRE DE SUBSTITUTION : les marqueurs les plus SPÉCIFIQUES d'abord.
#  Ici sans conséquence — « __NEWSYSLOG_COUNT__ » exige un « __ » juste après
#  COUNT, que « __NEWSYSLOG_COUNT_SECONDARY__ » n'a pas — mais l'habitude
#  compte : le jour où un marqueur devient préfixe d'un autre, l'ordre inverse
#  produit une substitution partielle qui ne ressemble à rien.
sed -e "s|__NEWSYSLOG_COUNT_SECONDARY__|${NEWSYSLOG_COUNT_SECONDARY}|g" \
    -e "s|__NEWSYSLOG_MAX_SIZE_KB_SECONDARY__|${NEWSYSLOG_MAX_SIZE_KB_SECONDARY}|g" \
    -e "s|__NEWSYSLOG_MAX_SIZE_KB_LIGHT__|${NEWSYSLOG_MAX_SIZE_KB_LIGHT}|g" \
    -e "s|__NEWSYSLOG_COUNT__|${NEWSYSLOG_COUNT}|g" \
    -e "s|__NEWSYSLOG_MAX_SIZE_KB__|${NEWSYSLOG_MAX_SIZE_KB}|g" \
    -e "s|__NEWSYSLOG_OWNER__|${NEWSYSLOG_OWNER}|g" \
    -e "s|__NEWSYSLOG_MODE__|${NEWSYSLOG_MODE}|g" \
    -e "s|__NEWSYSLOG_FLAGS__|${NEWSYSLOG_FLAGS}|g" \
    -e "s|__AI_STACK_ROOT__|${AI_STACK_ROOT}|g" \
    "${SRC}" > "${TMP}"

#  Aucun marqueur ne doit survivre. newsyslog n'interprète pas « __X__ » : il
#  le prendrait pour un chemin ou une valeur, ignorerait la ligne, et la
#  rotation de ce service n'aurait jamais lieu — sans que rien ne le dise.
if grep -q '__[A-Z_]*__' "${TMP}"; then
  ais_die 65 "Marqueur(s) non substitué(s) dans le fichier généré :
$(grep -o '__[A-Z_]*__' "${TMP}" | sort -u | sed 's/^/           /')
       Ces lignes seraient ignorées par newsyslog, et les journaux concernés
       ne tourneraient JAMAIS. Fichier conservé : ${TMP}"
fi

ais_info "Aperçu des règles générées :"
grep -v '^\s*#' "${TMP}" | grep -v '^\s*$' | while IFS= read -r line; do
  printf '    %s\n' "${line}"
done

# -----------------------------------------------------------------------------
#  3. SIMULATION AVANT INSTALLATION
# -----------------------------------------------------------------------------
#  `-n` = dry-run : newsyslog indique ce qu'il FERAIT, sans rien modifier.
#  On valide ainsi la syntaxe avant d'écrire dans /etc.
#  ⚠ LA SIMULATION ÉTAIT DÉCORATIVE.
#    `newsyslog -n -v -f … | head -n 40 || ais_warn` ne validait rien :
#      · newsyslog sort en 0 même quand il ignore une ligne mal formée — il
#        se contente de l'écrire sur sa sortie ;
#      · avec `| head`, le code observé est celui de `head`, jamais celui de
#        newsyslog. Et `head` qui ferme le tube provoque un SIGPIPE, donc un
#        141 sur le premier maillon — l'avertissement se déclenchait alors
#        pour une raison sans rapport, ce qui apprenait à l'ignorer.
#    Le commentaire affirmait « On valide ainsi la syntaxe avant d'écrire dans
#    /etc » : c'était faux, on l'affichait sans la lire.
#
#    On capture donc la sortie, on y CHERCHE les erreurs, et on vérifie que
#    nos propres fichiers y apparaissent — preuve que les règles ont bien été
#    analysées, et pas seulement que la commande s'est terminée.
ais_header "Simulation (aucune modification)"
sim_out="$(newsyslog -n -v -f "${TMP}" 2>&1)" || true
printf '%s\n' "${sim_out}" | head -n 40

if grep -qiE 'error|cannot|bad line|malformed|unknown' <<< "${sim_out}"; then  # pas de tuyau (SC2337)
  ais_die 65 "La simulation newsyslog signale une ou plusieurs ERREURS (ci-dessus).
       Installer ce fichier dans /etc/newsyslog.d/ ferait ignorer les règles
       fautives EN SILENCE : les journaux concernés ne tourneraient jamais, et
       rien ne le signalerait avant que le disque soit plein.
       Fichier conservé pour inspection : ${TMP}"
fi

#  newsyslog -v nomme chaque fichier qu'il examine. Si aucun des nôtres n'y
#  figure, c'est que le gabarit n'a produit aucune règle exploitable — une
#  substitution ratée, un chemin faux — et l'installation serait un no-op.
if ! grep -qF "${AI_STACK_LOGS}" <<< "${sim_out}"; then
  ais_die 65 "La simulation ne mentionne AUCUN fichier sous ${AI_STACK_LOGS}.
       Le fichier généré ne contient donc pas de règle applicable : les
       marqueurs __AI_STACK_ROOT__ ou __USER__ n'ont probablement pas été
       substitués. Installer cela ne ferait rien du tout.
       Fichier conservé pour inspection : ${TMP}"
fi
ais_ok "Simulation valide : les règles sont analysées et portent sur nos journaux"

# -----------------------------------------------------------------------------
#  4. INSTALLATION SYSTÈME
# -----------------------------------------------------------------------------
ais_header "Installation dans /etc/newsyslog.d/"
ais_warn "sudo est requis : /etc/newsyslog.d/ appartient au système."

if ais_confirm "Installer ${DST} ?"; then
  sudo cp "${TMP}" "${DST}"
  # Permissions attendues par newsyslog. Un fichier écrivable par le groupe
  # ou par tous serait ignoré (protection contre l'injection de règles).
  sudo chown root:wheel "${DST}"
  sudo chmod 644 "${DST}"
  ais_ok "Installé : ${DST}"

  # Exécution immédiate, pour ne pas attendre le prochain cycle système.
  ais_info "Première exécution…"
  sudo newsyslog -v -f "${DST}" 2>&1 | tail -n 20 || true
  ais_ok "Rotation active"
else
  ais_info "Installation annulée. Le fichier généré reste dans ${TMP}"
  exit 0
fi

rm -f "${TMP}"

# -----------------------------------------------------------------------------
#  5. VÉRIFICATION DU NIVEAU 1 (bornes des conteneurs)
# -----------------------------------------------------------------------------
#  ⚠ UN `grep -q max-size` NE PROUVE RIEN.
#    Les huit services héritent leurs bornes d'une ancre YAML partagée
#    (`x-logging: &default-logging`). Le motif n'apparaît donc qu'UNE fois
#    dans le fichier — et un `grep -q` réussissait même si sept services sur
#    huit avaient cessé de référencer l'ancre. Or il suffit d'UN conteneur non
#    borné pour saturer le disque : le contrôle passait au vert précisément
#    dans le cas qu'il devait attraper.
#
#    On compte donc SERVICE PAR SERVICE, après résolution des ancres — ce que
#    seul un analyseur YAML sait faire, jamais grep.
ais_header "Vérification des bornes de journaux des conteneurs"
#  `ais_python_yaml` et non `python3` : sur un Mac, python3 n'a pas PyYAML
#  (voir bin/lib/common.sh). Le venv litellm, créé à l'étape 3, l'a.
if py_yaml="$(ais_python_yaml)"; then
  if logging_report="$("${py_yaml}" - "${AI_STACK_COMPOSE_DIR}/compose.yml" <<'PYEOF'
import sys, yaml, io
services = yaml.safe_load(io.open(sys.argv[1], encoding="utf-8")).get("services", {})
nus = [n for n, s in services.items()
       if not (s.get("logging") or {}).get("options", {}).get("max-size")]
print("%d/%d" % (len(services) - len(nus), len(services)))
print(" ".join(nus))
PYEOF
  )"; then
    couverts="$(printf '%s' "${logging_report}" | sed -n 1p)"
    nus="$(printf '%s' "${logging_report}" | sed -n 2p)"
    if [ -z "${nus}" ]; then
      ais_ok "Les ${couverts} services de compose.yml bornent tous leurs journaux"
      ais_info "Plafond par conteneur : ${DOCKER_LOG_MAX_SIZE} × ${DOCKER_LOG_MAX_FILE}"
    else
      ais_error "Service(s) SANS borne de journal : ${nus}   (${couverts} couverts)
       Sans max-size/max-file, le pilote json-file écrit sans limite et peut
       saturer le disque virtuel Colima en une nuit. Un seul service suffit.
       → Rattachez-les à l'ancre :  <<: *common   dans compose/compose.yml"
      exit 1
    fi
  else
    ais_error "Analyse de compose.yml impossible (YAML invalide ?) — bornes NON vérifiées."
    exit 1
  fi
else
  #  Aucun Python capable de lire le YAML : on le DIT, plutôt que de laisser
  #  une section vide se lire comme « rien à signaler ». Après l'étape 3, ce
  #  cas signale un venv litellm absent ou incomplet.
  ais_warn "Aucun Python avec PyYAML (ni ${AI_STACK_VENVS}/litellm, ni python3) :
       les bornes de journaux des conteneurs n'ont PAS été vérifiées. Le
       niveau 1 de la stratégie anti-explosion est donc inconnu.
       →  ai-manager.sh update venvs, puis ai-manager.sh doctor config"
fi

# -----------------------------------------------------------------------------
#  6. RAPPEL DU NIVEAU 3
# -----------------------------------------------------------------------------
cat <<AIDE

  ROTATION EN PLACE.

    Niveau 1 (conteneurs)  compose.yml : ${DOCKER_LOG_MAX_SIZE} × ${DOCKER_LOG_MAX_FILE} par conteneur
    Niveau 2 (natifs)      ${DST}
    Niveau 3 (filet)       ai-manager.sh logs purge
                           → rétention ${LOG_RETENTION_DAYS} j, quota ${LOG_TOTAL_QUOTA_MB} Mo

  Le niveau 3 s'exécute chaque nuit à 03h15 SI le service launchd est
  installé :
      ai-manager.sh install-launchd

  Contrôle à tout moment :
      ai-manager.sh logs list

AIDE

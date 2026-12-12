#!/usr/bin/env bash
# =============================================================================
#  ai-stack — BIBLIOTHÈQUE BASH COMMUNE
#  Fichier : ~/ai-stack/bin/lib/common.sh
# =============================================================================
#
#  RÔLE
#  ----
#  Fonctions partagées par ai-manager.sh et par tous les scripts de scripts/.
#  Ce fichier n'est JAMAIS exécuté directement : il est chargé par `source`.
#
#  POURQUOI BASH ET NON ZSH
#  ------------------------
#  macOS utilise zsh comme shell de connexion depuis Catalina, mais :
#    * /bin/bash existe sur TOUTES les installations macOS (version 3.2) ;
#    * launchd, cron et les hooks Docker exécutent /bin/sh ou /bin/bash ;
#    * la syntaxe Bash est portable vers Linux (migration éventuelle du serveur).
#  On cible donc Bash, et on évite les constructions Bash 4+ (tableaux
#  associatifs, `${var,,}`) SAUF si le script vérifie explicitement la version
#  et exige le Bash de Homebrew. Ce point est signalé là où il s'applique.
#
#  CONVENTION
#  ----------
#  Toutes les fonctions publiques sont préfixées `ais_` (ai-stack) afin de ne
#  jamais entrer en collision avec une commande système ou une fonction de
#  l'utilisateur.
# =============================================================================

# -----------------------------------------------------------------------------
#  GARDE-FOU : détecte une exécution directe au lieu d'un `source`
# -----------------------------------------------------------------------------
# ${BASH_SOURCE[0]} = chemin de CE fichier.
# ${0}              = chemin du script réellement lancé.
# S'ils sont égaux, c'est que le fichier a été exécuté → erreur d'usage.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  printf 'ERREUR : %s est une bibliothèque. Utilisez "source %s".\n' \
    "${BASH_SOURCE[0]}" "${BASH_SOURCE[0]}" >&2
  exit 64   # EX_USAGE
fi


# =============================================================================
#  1. COULEURS ET NIVEAUX DE JOURNALISATION
# =============================================================================

# Protection contre un double `source` (le CLI charge la bibliothèque, puis
# appelle un script de scripts/ qui la recharge). Sans ce garde, les
# assignations et les fonctions seraient simplement réévaluées — sans dommage,
# mais on évite le travail inutile et les avertissements sur les `readonly`.
if [ -n "${AIS_COMMON_LOADED:-}" ]; then
  return 0
fi
AIS_COMMON_LOADED=1

# Les couleurs ne sont activées que si la sortie est un terminal interactif.
# Sinon (redirection vers un fichier, appel par launchd), on émet du texte brut :
# des séquences ANSI dans un fichier de log le rendent illisible.
if [ -t 1 ] && [ -z "${AI_STACK_NO_COLOR:-}" ]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_CYAN=$'\033[36m'
else
  C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN=''
fi
readonly C_RESET C_BOLD C_DIM C_RED C_GREEN C_YELLOW C_BLUE C_CYAN

# Correspondance niveau → entier, pour filtrer selon AI_STACK_LOG_LEVEL.
# On utilise une fonction plutôt qu'un tableau associatif : compatible Bash 3.2.
ais_level_value() {
  case "${1}" in
    debug) printf '10' ;;
    info)  printf '20' ;;
    warn)  printf '30' ;;
    error) printf '40' ;;
    *)     printf '20' ;;
  esac
}

# Émet une ligne de log si son niveau est >= au niveau configuré.
# Usage interne : ais_log <niveau> <couleur> <étiquette> <message...>
ais_log() {
  local level="${1}"; shift
  local color="${1}";  shift
  local label="${1}";  shift

  local want cur
  want="$(ais_level_value "${level}")"
  cur="$(ais_level_value "${AI_STACK_LOG_LEVEL:-info}")"
  [ "${want}" -lt "${cur}" ] && return 0

  # Horodatage ISO 8601 local : trié naturellement, non ambigu.
  local ts
  ts="$(date '+%Y-%m-%dT%H:%M:%S%z')"

  # Les niveaux warn/error partent sur stderr : cela permet à un appelant de
  # séparer le résultat utile (stdout) du diagnostic (stderr).
  if [ "${want}" -ge 30 ]; then
    printf '%s%s%s %s%-5s%s %s\n' "${C_DIM}" "${ts}" "${C_RESET}" \
      "${color}" "${label}" "${C_RESET}" "$*" >&2
  else
    printf '%s%s%s %s%-5s%s %s\n' "${C_DIM}" "${ts}" "${C_RESET}" \
      "${color}" "${label}" "${C_RESET}" "$*"
  fi
}

ais_debug() { ais_log debug "${C_DIM}"    "DEBUG" "$@"; }
ais_info()  { ais_log info  "${C_BLUE}"   "INFO"  "$@"; }
ais_ok()    { ais_log info  "${C_GREEN}"  "OK"    "$@"; }
ais_warn()  { ais_log warn  "${C_YELLOW}" "WARN"  "$@"; }
ais_error() { ais_log error "${C_RED}"    "ERROR" "$@"; }

# Erreur fatale : journalise puis interrompt le script avec un code non nul.
# Le code de sortie est passé en 1er argument s'il est numérique, sinon 1.
ais_die() {
  local code=1
  case "${1}" in
    ''|*[!0-9]*) : ;;          # 1er argument non numérique → code 1
    *) code="${1}"; shift ;;
  esac
  ais_error "$@"
  exit "${code}"
}

# Répète un caractère N fois (remplace `printf '%*s' | tr`, absent en Bash 3.2
# pour les caractères multi-octets).
ais_repeat() {
  local char="${1}" count="${2}" out=''
  [ "${count}" -lt 0 ] && count=0
  while [ "${count}" -gt 0 ]; do
    out="${out}${char}"
    count=$(( count - 1 ))
  done
  printf '%s' "${out}"
}

# Titre de section, pour rendre la sortie du CLI lisible.
# La règle de soulignement est calculée sur le titre COMPLET (tous arguments
# concaténés), d'où la variable intermédiaire.
ais_header() {
  local title="$*" pad
  pad=$(( 60 - ${#title} ))
  printf '\n%s%s== %s %s%s\n' "${C_BOLD}" "${C_CYAN}" "${title}" \
    "$(ais_repeat '=' "${pad}")" "${C_RESET}"
}


# =============================================================================
#  2. CHARGEMENT ET VALIDATION DE L'ENVIRONNEMENT
# =============================================================================

# Charge ~/ai-stack/.env dans l'environnement du processus courant.
#
# `set -a` active l'export automatique : toute variable assignée ensuite est
# exportée, donc visible par les processus enfants (docker compose, litellm,
# ollama…). `set +a` le désactive juste après, pour ne pas exporter par
# inadvertance les variables locales du script.
ais_load_env() {
  local env_file="${1:-${AI_STACK_ROOT}/.env}"

  if [ ! -f "${env_file}" ]; then
    ais_die 78 "Fichier d'environnement introuvable : ${env_file}
       → Créez-le :  cp ${AI_STACK_ROOT}/.env.example ${AI_STACK_ROOT}/.env
       → Puis      :  ${AI_STACK_ROOT}/ai-manager.sh secrets init"
  fi

  # Contrôle de permissions : .env contient des clés d'API et des mots de
  # passe. S'il est lisible par le groupe ou par tous, on le corrige.
  #
  # ⚠ PIÈGE `stat` : la syntaxe diffère entre BSD/macOS et GNU/Linux, ET les
  #   deux acceptent les options de l'autre avec une sémantique DIFFÉRENTE.
  #   `stat -f` sous GNU signifie « statistiques du SYSTÈME DE FICHIERS » : il
  #   réussit et renvoie du texte, si bien qu'un simple `||` ne bascule jamais
  #   sur la variante GNU. On teste donc la forme du résultat, pas le code de
  #   retour. (Les scripts ciblent macOS, mais restent testables sous Linux.)
  local perms
  perms="$(stat -f '%Lp' "${env_file}" 2>/dev/null || true)"
  case "${perms}" in
    [0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) : ;;   # BSD/macOS : résultat valide
    *) perms="$(stat -c '%a' "${env_file}" 2>/dev/null || echo '600')" ;;  # GNU
  esac

  case "${perms}" in
    600|400) : ;;
    *) ais_warn "Permissions trop larges sur ${env_file} (${perms}). Correction → 600"
       #  ⚠ `chmod` NU EST UN PIÈGE ICI, et il a déjà été livré tel quel.
       #    Cette fonction est appelée en tête de CHAQUE commande du CLI, sous
       #    `set -e`. Il suffit que .env appartienne à root — ce qui arrive dès
       #    qu'on a lancé une étape d'installation avec sudo — pour que le
       #    chmod échoue et que `status`, `start`, `stop` et `doctor` sortent
       #    en code 1 juste après ce WARN, sans le moindre message de cause.
       #    On échoue donc EXPLICITEMENT, avec la commande de réparation.
       chmod 600 "${env_file}" 2>/dev/null || ais_die 77 \
         "Permissions de ${env_file} non corrigeables (propriétaire différent ?).
       Réparation :
         sudo chown \"\$(id -un)\" ${env_file} && chmod 600 ${env_file}" ;;
  esac

  set -a
  # Le chemin étant dynamique, ShellCheck ne peut pas analyser la cible :
  # la vérification statique de ce `source` est explicitement désactivée.
  # shellcheck disable=SC1090
  . "${env_file}"
  set +a

  ais_debug "Environnement chargé depuis ${env_file}"
}

# Vérifie qu'un ensemble de variables est défini ET non vide.
# Usage : ais_require_vars AI_STACK_ROOT LITELLM_PORT OLLAMA_HOST
ais_require_vars() {
  local missing='' name
  for name in "$@"; do
    # Indirection Bash : ${!name} vaut la valeur de la variable nommée $name.
    if [ -z "${!name:-}" ]; then
      missing="${missing} ${name}"
    fi
  done
  if [ -n "${missing}" ]; then
    ais_die 78 "Variable(s) manquante(s) dans .env :${missing}"
  fi
}

# Refuse de démarrer si un secret est resté à sa valeur d'exemple.
# C'est le garde-fou qui empêche de mettre en production une stack dont les
# mots de passe sont publiquement connus.
ais_assert_no_placeholder() {
  local name value found=0
  for name in "$@"; do
    value="${!name:-}"
    case "${value}" in
      *CHANGEME*|'')
        ais_error "Secret non initialisé : ${name}"
        found=1
        ;;
    esac
  done
  if [ "${found}" -eq 1 ]; then
    ais_die 78 "Exécutez : ${AI_STACK_ROOT}/ai-manager.sh secrets init"
  fi
}

# -----------------------------------------------------------------------------
#  CHOIX DU SCÉNARIO D'INTERFACE  (AI_STACK_UI)
# -----------------------------------------------------------------------------
#  Ces deux fonctions sont le SEUL endroit de la stack qui interprète
#  AI_STACK_UI. C'est délibéré, et c'est la correction d'un défaut réel.
#
#  ⚠ CE QUI SE PASSAIT AVANT.
#    Trois endroits comparaient la variable à la main :
#        ais_compose        (ai-manager.sh)  → ajout de compose.librechat.yml
#        doctor all         (ai-manager.sh)  → exécution des contrôles B
#        backup.sh          (mongodump)      → vidange de MongoDB
#    Chacun écrivait  [ "${AI_STACK_UI:-openwebui}" = "librechat" ]  et traitait
#    donc TOUTE autre valeur comme le scénario A, en silence. Une faute de
#    frappe dans .env — « LibreChat », « librchat » — produisait alors :
#      · des conteneurs du scénario B invisibles pour logs / ps / restart,
#      · un `doctor all` VERT qui n'avait exécuté aucun contrôle de B,
#      · et surtout une SAUVEGARDE ANNONCÉE RÉUSSIE sans le dump MongoDB,
#        c'est-à-dire sans une seule conversation LibreChat.
#    Les trois pannes sont muettes, et la troisième ne se découvre que le jour
#    de la restauration. Le fautif n'était pas la faute de frappe : c'était
#    d'avoir trois interprétations au lieu d'une seule capable de refuser.
#
#  Depuis : une valeur inconnue fait échouer TOUS les appelants avec le même
#  message et le même code 78, immédiatement.

#  Renvoie exactement UN profil Compose : ui-a (Open WebUI) ou ui-b (LibreChat).
#
#  ⚠ POURQUOI LE CLI COMPOSE LES PROFILS AU LIEU DE LES LAISSER AU FICHIER.
#    La façon naturelle d'exclure Open WebUI du scénario B serait de surcharger
#    son profil depuis compose.librechat.yml. Vérification faite avec
#    `docker compose config` : les listes `profiles` de deux fichiers sont
#    FUSIONNÉES, pas remplacées. Le service se retrouverait avec
#    ["ui-a", "jamais"] et `--profile ui-a` le démarrerait quand même.
#    Les DEUX interfaces tourneraient alors en parallèle, chacune consommant sa
#    mémoire et tenant son propre historique de conversations, sans que rien ne
#    le signale. On ne dépend donc d'aucune sémantique de fusion : chaque
#    interface a son profil, et cette fonction en renvoie exactement UN.
#
#  La comparaison est volontairement STRICTE (pas de tolérance de casse) : le
#  message d'erreur affiche les deux valeurs attendues en minuscules, ce qui
#  corrige l'utilisateur en une lecture. Une tolérance ajouterait un chemin de
#  code de plus à tester pour supprimer une erreur qui se signale déjà elle-même.
ais_ui_profile() {
  case "${AI_STACK_UI:-openwebui}" in
    librechat) printf 'ui-b' ;;
    openwebui) printf 'ui-a' ;;
    *) ais_die 78 "AI_STACK_UI vaut « ${AI_STACK_UI} » — valeurs attendues :
       openwebui  (scénario A, défaut)
       librechat  (scénario B, voir ARCHITECTURE.md §8)" ;;
  esac
}

#  Vrai (code 0) si le scénario B est actif, faux (code 1) s'il s'agit du A.
#  Toute autre valeur ne renvoie RIEN : elle interrompt l'appelant via
#  ais_ui_profile. À utiliser partout où l'on écrivait la comparaison à la main.
#
#  ⚠ Appeler cette fonction dans une condition (`if ais_ui_is_b; then`) et NON
#    dans une substitution de commande : `ais_die` fait `exit`, qui ne tuerait
#    qu'un sous-shell. En condition, la fonction s'exécute dans le shell
#    courant et le code 78 remonte réellement à l'appelant.
ais_ui_is_b() {
  #  ⚠ LE `|| exit` N'EST PAS DÉCORATIF — il a été ajouté après avoir vu la
  #    version sans lui échouer. `ais_die` fait `exit 78`, mais il s'exécute
  #    ici DANS une substitution de commande : cet exit ne tue que le
  #    sous-shell. Sans la ligne ci-dessous, `p` valait la chaîne vide, le test
  #    renvoyait « faux », et l'appelant repartait tranquillement en scénario A
  #    — après avoir affiché le message d'erreur, ce qui est le pire des cas :
  #    une alerte visible suivie d'une exécution normale, code de sortie 0.
  #    De plus, un `if` désactive `set -e` dans sa condition : rien d'autre
  #    n'aurait rattrapé l'échec.
  #    `local` sur une ligne séparée : `local p="$(...)"` renverrait le code de
  #    `local` (toujours 0) et masquerait à nouveau l'échec.
  local p
  p="$(ais_ui_profile)" || exit "$?"
  [ "${p}" = "ui-b" ]
}


# =============================================================================
#  3. DÉTECTION DE L'ENVIRONNEMENT ET DES DÉPENDANCES
# =============================================================================

# Vrai si la commande existe dans le PATH.
ais_has() { command -v "${1}" >/dev/null 2>&1; }

# Exige la présence d'une commande, avec un message d'installation utile.
ais_require_cmd() {
  local cmd="${1}" hint="${2:-}"
  ais_has "${cmd}" && return 0
  ais_die 127 "Commande introuvable : ${cmd}${hint:+  → ${hint}}"
}

# Vrai si l'on tourne bien sur macOS Apple Silicon.
# Plusieurs scripts (sysctl Metal, launchd, newsyslog) n'ont aucun sens
# ailleurs : mieux vaut échouer clairement que produire un comportement faux.
ais_assert_macos_arm() {
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  [ "${os}" = "Darwin" ] || ais_die 1 "Cette stack cible macOS. Détecté : ${os}"
  [ "${arch}" = "arm64" ] || ais_warn "Architecture ${arch} : les optimisations Metal/MLX supposent arm64 (Apple Silicon)."
}

# Renvoie la version majeure de macOS (ex : 26).
ais_macos_major() {
  sw_vers -productVersion 2>/dev/null | cut -d. -f1
}


# =============================================================================
#  4. GESTION DES PROCESSUS BARE-METAL (PID FILES)
# =============================================================================
#
#  Les moteurs d'inférence tournent en natif, sans superviseur systemd. On
#  gère donc leur cycle de vie avec des fichiers PID dans runtime/pid/.
#  Chaque fonction est écrite pour être IDEMPOTENTE : la relancer deux fois ne
#  produit pas d'état incohérent.

# Chemin du fichier PID d'un service.
ais_pidfile() { printf '%s/%s.pid' "${AI_STACK_PID_DIR}" "${1}"; }

# Renvoie le PID d'un service s'il tourne réellement, sinon chaîne vide.
# Un fichier PID orphelin (processus mort, fichier resté) est nettoyé au vol :
# c'est la cause n°1 de « le service est marqué démarré mais ne répond pas ».
ais_pid_of() {
  local name="${1}" pidfile pid
  pidfile="$(ais_pidfile "${name}")"
  [ -f "${pidfile}" ] || return 1
  pid="$(cat "${pidfile}" 2>/dev/null)"
  # `kill -0` ne tue rien : il teste seulement l'existence et l'accessibilité.
  if [ -n "${pid}" ] && kill -0 "${pid}" 2>/dev/null; then
    printf '%s' "${pid}"
    return 0
  fi
  #  ⚠ SUR STDERR, IMPÉRATIVEMENT. Cette fonction rend le PID sur stdout ;
  #    or `ais_log` écrit les niveaux < 30 (debug, info) sur STDOUT. Sans cette
  #    redirection, un appelant qui fait `pid="$(ais_pid_of x || true)"` avec
  #    AI_STACK_LOG_LEVEL=debug capture la ligne de journal ENTIÈRE à la place
  #    du PID : `[ -n "${pid}" ]` devient vrai, le service est compté actif, et
  #    `ps -p "<ligne de log>"` disloque le tableau de `resources`.
  ais_debug "Fichier PID obsolète nettoyé : ${pidfile}" >&2
  rm -f "${pidfile}"
  return 1
}

ais_is_running() { ais_pid_of "${1}" >/dev/null 2>&1; }

# Taille d'un fichier en octets, portable BSD/macOS ↔ GNU/Linux.
# Même piège que pour les permissions : `stat -f` a une SÉMANTIQUE DIFFÉRENTE
# sous GNU (statistiques du système de fichiers) et réussit quand même. On
# valide donc la forme du résultat — un nombre — plutôt que le code de retour.
ais_file_size() {
  local path="${1}" size
  size="$(stat -f '%z' "${path}" 2>/dev/null || true)"
  case "${size}" in
    ''|*[!0-9]*) size="$(stat -c '%s' "${path}" 2>/dev/null || echo 0)" ;;
  esac
  printf '%s' "${size:-0}"
}

# Empreinte SHA-256 d'un fichier, sur macOS (shasum) comme sous Linux
# (sha256sum). Sert à savoir quel verrou de dépendances un venv a appliqué
# (fichier .ai-stack-lock, comparé par `doctor`) et à présenter un secret sans
# en révéler le moindre caractère (`secrets show`).
ais_sha256() {
  if ais_has shasum; then
    shasum -a 256 "$@" | awk '{print $1}'
  elif ais_has sha256sum; then
    sha256sum "$@" | awk '{print $1}'
  else
    ais_die 69 "Ni shasum ni sha256sum : impossible de calculer une empreinte."
  fi
}
ais_lock_fingerprint() { ais_sha256 "${1}"; }

# Chemin d'un interpréteur Python CAPABLE DE LIRE DU YAML, ou code 1.
#
#  ⚠ `python3` NE SUFFIT PAS SUR UN MAC. Ni le Python d'Apple ni celui de
#    Homebrew n'embarquent PyYAML ; seul le Python d'Ubuntu le fait. Jusqu'en
#    v1.8, l'installation (étape 8, bornes des journaux) et `doctor config`
#    appelaient `python3` et `import yaml` : tout passait sous Linux — y
#    compris dans la simulation — et l'installation échouait sur un vrai Mac.
#    C'est l'intégration continue macOS qui l'a montré.
#
#    Ordre de préférence :
#      1. le venv `litellm` : créé à l'étape 3 DEPUIS SON VERROU, qui contient
#         PyYAML (dépendance de LiteLLM) — donc toujours présent après
#         l'installation, à une version connue ;
#      2. `python3`, s'il se trouve avoir PyYAML (Linux, ou installation
#         personnelle) — utile avant que les venvs existent.
ais_python_yaml() {
  local cand
  for cand in "${AI_STACK_VENVS:-${AI_STACK_ROOT}/venvs}/litellm/bin/python" \
              "$(command -v python3 2>/dev/null || true)"; do
    if [ -z "${cand}" ] || [ ! -x "${cand}" ]; then continue; fi
    if "${cand}" -c 'import yaml' >/dev/null 2>&1; then
      printf '%s' "${cand}"
      return 0
    fi
  done
  return 1
}

# Arrêt gracieux puis brutal : SIGTERM, attente, puis SIGKILL.
# Un modèle de 40 Go en mémoire met plusieurs secondes à être libéré ; tuer
# trop vite laisse la mémoire unifiée occupée jusqu'au ramasse-miettes du noyau.
ais_stop_pid() {
  local name="${1}" timeout="${2:-20}" pid waited=0
  pid="$(ais_pid_of "${name}")" || { ais_debug "${name} n'est pas démarré"; return 0; }

  ais_info "Arrêt de ${name} (PID ${pid}) — SIGTERM"
  kill -TERM "${pid}" 2>/dev/null || true

  while kill -0 "${pid}" 2>/dev/null; do
    [ "${waited}" -ge "${timeout}" ] && break
    sleep 1
    waited=$(( waited + 1 ))
  done

  if kill -0 "${pid}" 2>/dev/null; then
    ais_warn "${name} ne répond pas après ${timeout}s — SIGKILL"
    kill -KILL "${pid}" 2>/dev/null || true
    sleep 1
  fi

  rm -f "$(ais_pidfile "${name}")"
  ais_ok "${name} arrêté"
}


# =============================================================================
#  5. SONDES RÉSEAU
# =============================================================================

# Vrai si un port TCP accepte les connexions sur l'hôte donné.
# On privilégie le pseudo-périphérique /dev/tcp de Bash : aucune dépendance
# externe (nc n'est pas garanti, et `lsof` est lent).
ais_port_open() {
  local host="${1}" port="${2}" timeout="${3:-2}"
  # `timeout` n'existe pas nativement sur macOS ; on émule avec un sous-shell
  # et SIGALRM via `read -t` n'étant pas applicable ici, on accepte le
  # comportement bloquant court de /dev/tcp (échec quasi immédiat en local).
  ( exec 3<>"/dev/tcp/${host}/${port}" ) >/dev/null 2>&1
}

# Interroge un endpoint HTTP et renvoie 0 si le code est 2xx ou 3xx.
ais_http_ok() {
  local url="${1}" extra_header="${2:-}" code
  if [ -n "${extra_header}" ]; then
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H "${extra_header}" "${url}" 2>/dev/null)"
  else
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${url}" 2>/dev/null)"
  fi
  case "${code}" in
    2??|3??) return 0 ;;
    *) return 1 ;;
  esac
}

# Attend qu'un port devienne joignable, avec délai maximal.
ais_wait_for_port() {
  local host="${1}" port="${2}" timeout="${3:-60}" waited=0
  ais_debug "Attente de ${host}:${port} (max ${timeout}s)"
  while [ "${waited}" -lt "${timeout}" ]; do
    ais_port_open "${host}" "${port}" && return 0
    sleep 1
    waited=$(( waited + 1 ))
  done
  return 1
}

# IP virtuelle Tailscale de cette machine, ou chaîne vide.
ais_tailscale_ip() {
  ais_has tailscale || return 1
  tailscale ip -4 2>/dev/null | head -n1
}


# =============================================================================
#  6. AFFICHAGE TABULAIRE
# =============================================================================

# Ligne de tableau à colonnes fixes, utilisée par `status`.
# Usage : ais_row "<service>" "<état>" "<détail>"
ais_row() {
  printf '  %-22s %b%-12s%b %s\n' "${1}" "${3:-${C_RESET}}" "${2}" "${C_RESET}" "${4:-}"
}

# Formate un nombre d'octets en unité lisible (Ko/Mo/Go).
ais_human_bytes() {
  local bytes="${1}"
  if [ "${bytes}" -ge 1073741824 ]; then
    printf '%s Go' "$(echo "scale=1; ${bytes}/1073741824" | bc)"
  elif [ "${bytes}" -ge 1048576 ]; then
    printf '%s Mo' "$(echo "scale=1; ${bytes}/1048576" | bc)"
  else
    printf '%s Ko' "$(echo "scale=1; ${bytes}/1024" | bc)"
  fi
}

# Demande une confirmation explicite avant une opération destructrice.
#
# Renvoie 0 dans DEUX cas seulement : l'utilisateur répond « o », ou
# AI_STACK_ASSUME_YES=1 (drapeau --yes).
#
# ⚠ EN MODE NON INTERACTIF SANS --yes (launchd, cron, tube), CETTE FONCTION
#   REFUSE — elle ne confirme pas. C'est le choix sûr : une tâche planifiée ne
#   doit pas détruire sans qu'on l'ait explicitement autorisée. Conséquence à
#   connaître : tout script destiné à launchd DOIT poser AI_STACK_ASSUME_YES=1
#   dans son plist, faute de quoi il s'arrêtera poliment sans rien faire — et
#   sortira en code 0, donc sans alerter.
#
#   ⚠ CETTE PHRASE A LONGTEMPS ÉTÉ FAUSSE. Elle affirmait « Les plists livrés
#     le font » alors qu'AUCUN des sept ne le faisait. C'est exactement le
#     type d'affirmation qui devient porteuse : elle dissuade de vérifier au
#     moment précis où quelqu'un ajoute une confirmation à `logs purge` —
#     réflexe naturel sur une commande qui supprime — et où la purge nocturne
#     cesserait alors de fonctionner en silence.
#     Les sept plists le font désormais, et `verify-coherence.py` (contrôle
#     n°19, exposé par `ai-manager.sh doctor config`) le vérifie
#     mécaniquement. La documentation n'est plus la seule garantie.
ais_confirm() {
  local prompt="${1}" answer
  [ "${AI_STACK_ASSUME_YES:-0}" = "1" ] && return 0
  [ -t 0 ] || { ais_warn "Non interactif : confirmation implicite refusée"; return 1; }
  printf '%s%s [o/N] %s' "${C_YELLOW}" "${prompt}" "${C_RESET}"
  read -r answer
  case "${answer}" in
    o|O|oui|OUI|y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

# Notification macOS native (utilisée par les alertes budgétaires).
ais_notify() {
  local title="${1}" message="${2}"
  ais_has osascript || return 0
  osascript -e "display notification \"${message}\" with title \"${title}\"" >/dev/null 2>&1 || true
}

# -----------------------------------------------------------------------------
#  ÉDITION EN PLACE — portable BSD/GNU, ET VÉRIFIÉE
# -----------------------------------------------------------------------------
#
#  POURQUOI CETTE FONCTION EXISTE
#  ------------------------------
#  L'idiome suivant apparaissait huit fois dans la stack, recopié à la main :
#
#      sed -i '' "s|^CLE=.*|CLE=\"valeur\"|" fichier 2>/dev/null \
#        || sed -i "s|^CLE=.*|CLE=\"valeur\"|" fichier
#
#  Il règle un vrai problème — `sed -i` attend un suffixe de sauvegarde sur
#  BSD/macOS (`-i ''`) et n'en attend pas sur GNU — mais il en laisse passer
#  deux autres, et les huit copies les laissaient passer huit fois.
#
#  PROBLÈME 1 : UNE SUBSTITUTION QUI NE TROUVE RIEN RÉUSSIT.
#  `sed` sort en 0 quand son motif ne correspond à AUCUNE ligne. Si la clé
#  visée est absente de .env — commentée, renommée, jamais écrite parce que le
#  fichier vient d'un `.env.example` plus ancien — la commande réussit, ne
#  modifie rien, et l'appelant annonce « appliqué et enregistré ».
#  L'utilisateur relance, constate que rien n'a changé, et n'a aucune piste :
#  aucun message d'erreur n'a jamais été émis. C'est la panne la plus coûteuse
#  à diagnostiquer de toute la famille, parce que l'outil AFFIRME avoir agi.
#
#  PROBLÈME 2 : L'ÉCHEC DES DEUX FORMES EST MUET.
#  Si le fichier n'existe pas ou n'est pas accessible en écriture, la seconde
#  `sed` échoue à son tour. Sous `set -e`, le script s'arrête — sans message,
#  puisque l'erreur a été redirigée vers /dev/null par la PREMIÈRE forme et que
#  la seconde n'en produit qu'une, technique, hors contexte.
#
#  CE QUE CETTE FONCTION GARANTIT
#  ------------------------------
#    · elle fonctionne sur BSD/macOS comme sur GNU ;
#    · elle ÉCHOUE BRUYAMMENT si le fichier est absent ou non modifiable ;
#    · elle ÉCHOUE BRUYAMMENT si la substitution n'a rien changé, ce qui est
#      presque toujours le signe d'une clé absente et jamais d'une opération
#      légitime — on ne réécrit une valeur que parce qu'on veut la changer.
#
#  Usage :  ais_sed_inplace "s|^CLE=.*|CLE=\"valeur\"|" "/chemin/fichier"
#
#  Si une réécriture idempotente est réellement voulue (valeur déjà correcte),
#  utilisez `ais_sed_inplace_opt`, qui tolère l'absence de changement.
# -----------------------------------------------------------------------------
ais_sed_inplace_opt() {
  local expr="${1}" file="${2}"

  [ -f "${file}" ] \
    || ais_die 66 "Fichier introuvable : ${file}
       Impossible d'y appliquer : ${expr}"
  [ -w "${file}" ] \
    || ais_die 77 "Fichier non modifiable : ${file}
       Vérifiez le propriétaire et les droits (ls -l)."

  #  On passe par un temporaire plutôt que par `-i` : c'est la seule forme
  #  identique sur BSD et GNU, et elle laisse le fichier d'origine intact si
  #  `sed` échoue en cours de route (motif invalide, disque plein). `sed -i`
  #  tronque AVANT d'écrire ; une erreur à mi-parcours laisse alors un .env
  #  mutilé, c'est-à-dire une stack qui ne redémarre plus.
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/ais-sed.XXXXXX")" \
    || ais_die 73 "Impossible de créer un fichier temporaire"

  if ! sed "${expr}" "${file}" >"${tmp}" 2>/dev/null; then
    rm -f "${tmp}"
    ais_die 65 "Expression sed refusée : ${expr}"
  fi

  #  Le fichier d'origine peut porter des droits restreints (600 pour .env).
  #  `cat >` préserve l'inode, donc les droits, le propriétaire et les liens —
  #  contrairement à `mv`, qui les remplacerait par ceux du temporaire et
  #  rendrait .env lisible par tous.
  if ! cat "${tmp}" >"${file}"; then
    rm -f "${tmp}"
    ais_die 74 "Écriture impossible dans ${file}"
  fi
  rm -f "${tmp}"
  return 0
}

ais_sed_inplace() {
  local expr="${1}" file="${2}" before after

  before="$(cksum <"${file}" 2>/dev/null || printf 'absent')"
  ais_sed_inplace_opt "${expr}" "${file}"
  after="$(cksum <"${file}" 2>/dev/null || printf 'absent')"

  if [ "${before}" = "${after}" ]; then
    ais_die 65 "Aucune ligne modifiée dans ${file} par :
           ${expr}

       La clé visée est probablement ABSENTE du fichier — commentée,
       renommée, ou héritée d'un .env.example antérieur. La commande sed
       sort en 0 quand son motif ne correspond à rien : sans ce contrôle,
       la commande aurait annoncé « enregistré » sans avoir rien écrit.
       → Comparez votre .env à .env.example :
             diff <(grep -o '^[A-Z_]*=' .env | sort) \\
                  <(grep -o '^[A-Z_]*=' .env.example | sort)"
  fi
  return 0
}

# -----------------------------------------------------------------------------
#  ÉCRITURE D'UNE VARIABLE DANS UN FICHIER .env — vérifiée des deux côtés
# -----------------------------------------------------------------------------
#
#  `ais_sed_inplace` exige que le fichier CHANGE, ce qui est le bon contrat
#  pour un remplacement ponctuel mais le mauvais pour une variable d'environ-
#  nement : réappliquer la valeur déjà en place est parfaitement légitime
#  (`ai-manager.sh context set 32k` quand la fenêtre vaut déjà 32k), et doit
#  réussir sans bruit.
#
#  Le contrôle utile ici n'est donc pas « le fichier a-t-il changé ? » mais :
#
#      1. LA CLÉ EXISTE-T-ELLE ?  Une clé absente — .env hérité d'une version
#         antérieure, ligne commentée à la main — donne une substitution qui
#         ne trouve rien, sort en 0, et laisse l'appelant annoncer « appliqué ».
#         L'utilisateur relance, rien ne change, et aucun message ne l'oriente.
#
#      2. LA VALEUR EST-ELLE CELLE QU'ON VOULAIT, APRÈS COUP ?  C'est le seul
#         contrôle qui résiste à tout : caractère mal échappé, clé présente
#         deux fois (la seconde écrase la première au chargement), fichier
#         remonté par une autre commande entre-temps. On relit ce qu'on vient
#         d'écrire au lieu de faire confiance au code de retour de sed.
#
#  ÉCHAPPEMENT
#  -----------
#  Dans la partie DROITE d'un `s|…|…|`, trois caractères sont spéciaux :
#      \   échappement          &   rappelle la totalité du motif trouvé
#      |   le délimiteur choisi
#  Les secrets de cette stack sont hexadécimaux (`openssl rand -hex`) et n'en
#  contiennent aucun. Mais cette fonction est générique : un mot de passe saisi
#  à la main, lui, peut parfaitement contenir « & ». Sans échappement, il
#  serait remplacé par la ligne entière — un secret corrompu, écrit sans
#  erreur, découvert au prochain démarrage d'un service qui refuse de se
#  connecter. On échappe donc systématiquement, dans cet ordre (`\` d'abord,
#  sans quoi on ré-échapperait les antislashs qu'on vient d'introduire).
# -----------------------------------------------------------------------------
ais_set_env_var() {
  local var="${1}" value="${2}" file="${3}" escaped relu

  grep -q "^${var}=" "${file}" 2>/dev/null || ais_die 65 \
    "Clé « ${var} » absente de ${file} — rien n'a été écrit.
       Votre .env est probablement antérieur au .env.example livré.
       → Comparez les deux jeux de clés :
             diff <(grep -o '^[A-Z_0-9]*=' ${file} | sort) \\
                  <(grep -o '^[A-Z_0-9]*=' ${file%/*}/.env.example | sort)"

  escaped="$(printf '%s' "${value}" | sed -e 's/\\/\\\\/g' -e 's/[&|]/\\&/g')"
  ais_sed_inplace_opt "s|^${var}=.*|${var}=\"${escaped}\"|" "${file}"

  #  Relecture : `head -n1` parce qu'une clé en double n'est pas une erreur de
  #  syntaxe — c'est la PREMIÈRE occurrence que notre sed a réécrite, et la
  #  DERNIÈRE que le shell retiendra au chargement. Si les deux diffèrent, on
  #  le dit, plutôt que de laisser un .env qui se contredit lui-même.
  relu="$(sed -n "s|^${var}=\"\{0,1\}\([^\"]*\)\"\{0,1\}.*|\1|p" "${file}" | head -n1)"
  [ "${relu}" = "${value}" ] || ais_die 65 \
    "Écriture de « ${var} » non confirmée dans ${file}.
       attendu : ${value}
       relu    : ${relu}
       Cause probable : la clé apparaît PLUSIEURS fois dans le fichier. Le
       shell retient la DERNIÈRE au chargement, cette commande a modifié la
       PREMIÈRE — le réglage semblerait alors ignoré sans raison.
       → Vérifiez :  grep -n '^${var}=' ${file}"

  local occurrences
  occurrences="$(grep -c "^${var}=" "${file}" 2>/dev/null || printf '1')"
  [ "${occurrences}" -le 1 ] || ais_warn \
    "« ${var} » est déclarée ${occurrences} fois dans ${file}.
       Le shell ne retiendra que la dernière. Supprimez les doublons."
  return 0
}

# -----------------------------------------------------------------------------
#  ATTENTE D'UN SERVICE — surveille le PORT *ET* le PROCESSUS
# -----------------------------------------------------------------------------
#
#  POURQUOI ais_wait_for_port NE SUFFIT PAS
#  ----------------------------------------
#  Les six scripts de démarrage attendaient l'ouverture d'un port, et rien
#  d'autre. Un processus qui meurt à la deuxième seconde — nom de modèle mal
#  orthographié, poids absents, mémoire insuffisante, dépendance Python
#  cassée — laissait donc le script attendre son délai COMPLET avant de
#  conclure :
#
#      MLX 300 s · audio 300 s · ComfyUI 120 s · LiteLLM 90 s
#      rerank 60 s · Ollama 30 s      =  15 minutes cumulées
#
#  Sur un `ai-manager.sh start all`, une faute de frappe dans .env se paie
#  ainsi d'un quart d'heure de terminal figé, sans le moindre affichage — puis
#  d'un message d'erreur qui arrive quand l'utilisateur a déjà supposé un
#  blocage et interrompu la commande au clavier. L'information existait
#  pourtant dès la deuxième seconde : le processus n'était plus là.
#
#  CE QUE CETTE FONCTION AJOUTE
#  ----------------------------
#  À chaque tour, elle vérifie que le PID est toujours vivant. S'il a disparu,
#  elle rend la main IMMÉDIATEMENT avec un code distinct, ce qui permet à
#  l'appelant de dire « le processus est mort » plutôt que « le port ne
#  s'ouvre pas » — deux pannes différentes, deux diagnostics différents.
#
#  Codes de retour :
#      0  le port écoute — le service est prêt
#      1  délai dépassé, le processus est TOUJOURS VIVANT
#         → il démarre lentement, ou il est bloqué (téléchargement, verrou)
#      2  le processus est MORT avant d'ouvrir son port
#         → la cause est dans son journal, à lire tout de suite
#
#  Usage :  ais_wait_for_service <hôte> <port> <délai> <pid>
# -----------------------------------------------------------------------------
ais_wait_for_service() {
  local host="${1}" port="${2}" timeout="${3:-60}" pid="${4:-}" waited=0

  ais_debug "Attente de ${host}:${port} (max ${timeout}s, PID ${pid:-inconnu})"

  while [ "${waited}" -lt "${timeout}" ]; do
    ais_port_open "${host}" "${port}" && return 0

    #  `kill -0` ne tue rien : il teste l'existence du processus et le droit de
    #  lui envoyer un signal. C'est le test de vivacité le moins cher, et le
    #  seul qui ne dépende pas de `ps`, dont le format varie.
    #
    #  On ne teste QUE si un PID a été fourni : certains appelants (attente
    #  d'un conteneur, d'un service tiers) n'en ont pas, et doivent conserver
    #  l'ancien comportement plutôt que de sortir en erreur.
    if [ -n "${pid}" ] && ! kill -0 "${pid}" 2>/dev/null; then
      ais_debug "Processus ${pid} disparu après ${waited}s"
      return 2
    fi

    sleep 1
    waited=$(( waited + 1 ))
  done
  return 1
}

# -----------------------------------------------------------------------------
#  DIAGNOSTIC D'UN DÉMARRAGE RATÉ — factorisé, pour que tous disent la même chose
# -----------------------------------------------------------------------------
#  Les six scripts affichaient chacun leur variante du même message. Les
#  garder alignés à la main est une dette : à la première divergence, l'un
#  d'eux oublie de dire que le processus est mort, et l'utilisateur cherche un
#  problème de port là où il y a un problème de configuration.
#
#  Usage : ais_report_start_failure <code> <service> <hôte> <port> <délai> <journal>
ais_report_start_failure() {
  local code="${1}" svc="${2}" host="${3}" port="${4}" timeout="${5}" logfile="${6}"

  if [ "${code}" = "2" ]; then
    ais_error "${svc} s'est ARRÊTÉ pendant le démarrage — le port ${host}:${port}
       n'a jamais été ouvert. La cause est dans le journal ci-dessous, pas
       dans la configuration réseau."
  else
    ais_error "${svc} n'écoute toujours pas sur ${host}:${port} après ${timeout} s,
       mais son processus est VIVANT : démarrage lent (téléchargement de poids,
       compilation) ou blocage. Relancer ne servira à rien tant que la cause
       n'est pas levée."
  fi

  if [ -s "${logfile}" ]; then
    printf '\n  ── 30 dernières lignes de %s ──\n' "${logfile}" >&2
    tail -n 30 "${logfile}" >&2 || true
    printf '  ──\n\n' >&2
  else
    #  Un journal vide est une information à part entière : le processus n'a
    #  rien écrit du tout, ce qui oriente vers un binaire introuvable ou un
    #  interpréteur absent plutôt que vers une erreur applicative.
    ais_warn "Le journal ${logfile} est VIDE : le processus n'a rien écrit.
       Cela oriente vers un exécutable introuvable ou un environnement Python
       incomplet, plutôt que vers une erreur de configuration du service."
  fi
}

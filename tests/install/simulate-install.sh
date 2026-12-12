#!/usr/bin/env bash
# =============================================================================
#  ai-stack — SIMULATION DE L'INSTALLATION ET DES COMMANDES D'EXPLOITATION
#  Fichier : tests/install/simulate-install.sh
#  Appel   : ai-manager.sh test installation   (ou tests/run.sh installation)
# =============================================================================
#
#  POURQUOI UNE SIMULATION
#  -----------------------
#  L'installation ne s'éprouve vraiment que sur un Mac neuf — et on n'en a pas
#  un à chaque modification. Jusqu'en v1.7, rien ne l'exécutait donc avant la
#  machine réelle. Deux défauts bloquants l'ont prouvé : le greffon
#  `docker compose` invisible (toute la stack inutilisable au premier
#  démarrage) et `update venvs` qui ne mettait rien à jour.
#
#  Ce banc exécute les VRAIS scripts, dans une copie jetable du dépôt, avec :
#    · un HOME jetable          (~/Library/LaunchAgents, ~/.docker…)
#    · une racine système jetable (/etc/newsyslog.d, /Library/LaunchDaemons)
#    · des doublures pour ce qui n'existe que sur macOS (fakebin/_doublure)
#    · un faux proxy LiteLLM pour l'API des clés (fake_litellm.py)
#  et vérifie les EFFETS : fichiers produits, permissions, secrets, appels
#  passés aux outils, idempotence.
#
#  SCÉNARIOS
#  ---------
#    S1  installation neuve, `00-bootstrap.sh --sans-demarrage`
#    S2  seconde exécution : idempotente, aucun secret régénéré
#    S3  `doctor config` sur l'arborescence installée
#    S4  `secrets show` ne révèle aucun caractère d'aucun secret
#    S5  `keys bootstrap` CONVERGE : un budget baissé dans .env est appliqué
#    S6  `update containers` en scénario B tire ET construit les bons profils
#    S7  `context show` tient compte de l'attention hybride de Qwen3.5/3.6
#
#  Code de sortie : 0 si toutes les assertions passent, 1 sinon.
# =============================================================================

set -uo pipefail

ICI="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPOT="$(cd -P "${ICI}/../.." && pwd)"

# --- Assertions --------------------------------------------------------------
REUSSIS=0; ECHECS=0
ok()  { REUSSIS=$((REUSSIS + 1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
ko()  { ECHECS=$((ECHECS + 1));   printf '  \033[31m✗ %s\033[0m\n' "$1"; [ -n "${2:-}" ] && printf '      %s\n' "$2"; }
verifie() {  # verifie "<description>" <commande…>
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "${d}"; else ko "${d}"; fi
}
titre() { printf '\n\033[1m%s\033[0m\n' "$1"; }
# SHA-256 portable : sha256sum (Linux) ou shasum (macOS, y compris en CI).
empreinte() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | awk '{print $1}'; }

# --- Bac à sable --------------------------------------------------------------
SIM="$(mktemp -d "${TMPDIR:-/tmp}/aistack-sim.XXXXXX")"
nettoie() {
  [ -n "${FAUX_PID:-}" ] && kill "${FAUX_PID}" 2>/dev/null
  # SIM_GARDER=1 conserve le bac à sable pour examiner un échec.
  if [ "${SIM_GARDER:-0}" = 1 ]; then printf "Bac à sable conservé : %s\n" "${SIM}"; else rm -rf "${SIM}"; fi
}
trap nettoie EXIT

export HOME="${SIM}/home"
export SIM_ROOT="${SIM}/racine"
export SIM_LOG="${SIM}/appels.log"
RACINE="${HOME}/ai-stack"
mkdir -p "${HOME}" "${SIM_ROOT}" "${SIM}/bin"
: > "${SIM_LOG}"

# Copie du dépôt TEL QU'IL SERAIT CLONÉ : fichiers suivis + fichiers neufs non
# ignorés. Rien de la machine de test (.env, venvs, data) ne s'y glisse.
#  (`tar --null -T -` et non `xargs tar` : xargs découperait la liste en
#   plusieurs archives concaténées, dont `tar -x` ne lirait que la première.)
#  ⚠ `git ls-files -c` liste l'INDEX : un fichier supprimé mais pas encore
#    committé y figure toujours, et tar échouait sur « Cannot stat » — sans
#    arrêter la simulation, donc sans que rien ne le signale. On ne transmet
#    que les fichiers qui existent (lecture `-d ''` : compatible Bash 3.2).
mkdir -p "${RACINE}"
( cd "${DEPOT}" && git ls-files -co --exclude-standard -z \
    | while IFS= read -r -d '' f; do [ -e "${f}" ] && printf '%s\0' "${f}"; done \
    | tar --null -T - -cf - ) \
  | ( cd "${RACINE}" && tar -xf - )

# Doublures : un lien par commande simulée, devant le PATH réel.
for c in uname sw_vers brew docker sudo sysctl plutil newsyslog pgrep ollama uv git \
         curl colima launchctl softwareupdate tailscale socat llama-server ffmpeg \
         osascript caffeinate "python3.12"; do
  ln -sf "${ICI}/fakebin/_doublure" "${SIM}/bin/${c}"
done
export PATH="${SIM}/bin:${PATH}"
export AI_STACK_ASSUME_YES=1
#  Interpréteur réel derrière les venvs simulés (voir _doublure). Par défaut
#  le venv de test du dépôt s'il existe, sinon python3 — qui, sur un Mac, n'a
#  pas PyYAML : S1 le signalera alors, ce qui est voulu.
if [ -z "${SIM_VENV_PYTHON:-}" ]; then
  SIM_VENV_PYTHON="${AI_STACK_TESTS_VENV:-${DEPOT}/venvs/tests}/bin/python"
  [ -x "${SIM_VENV_PYTHON}" ] || SIM_VENV_PYTHON="$(command -v python3)"
fi
export SIM_VENV_PYTHON
unset AI_STACK_ROOT AI_STACK_UI

printf 'Simulation dans %s\n' "${SIM}"

# =============================================================================
titre "S1 — Installation neuve (00-bootstrap.sh --sans-demarrage)"
# =============================================================================
if bash "${RACINE}/scripts/00-bootstrap.sh" --sans-demarrage >"${SIM}/s1.log" 2>&1; then
  ok "le script d'installation se termine en 0"
else
  ko "le script d'installation échoue (code $?)" "dernières lignes : $(tail -n 5 "${SIM}/s1.log" | tr '\n' '|')"
fi

#  Le contrôle des bornes de journaux (étape 8) doit avoir RÉELLEMENT tourné :
#  un avertissement « non vérifiées » laisse l'installation finir en 0. C'est
#  ainsi que l'absence de PyYAML sur macOS est passée inaperçue jusqu'en v1.8.
grep -q "bornent tous leurs journaux" "${SIM}/s1.log" \
  && ok "bornes de journaux des conteneurs réellement vérifiées (YAML lu)" \
  || ko "bornes de journaux NON vérifiées pendant l'installation" \
        "$(grep -A2 -i "PyYAML\|bornes" "${SIM}/s1.log" | head -n 4 | tr '\n' '|')"

ENV="${RACINE}/.env"
verifie ".env créé" test -f "${ENV}"
perm="$(stat -c '%a' "${ENV}" 2>/dev/null || stat -f '%Lp' "${ENV}" 2>/dev/null)"
[ "${perm}" = "600" ] && ok ".env en 600" || ko ".env en ${perm}, attendu 600"

restants="$(grep -c 'CHANGEME' "${ENV}" 2>/dev/null || true)"
[ "${restants:-1}" = "0" ] && ok "aucun CHANGEME ne survit (23 secrets générés)" \
                         || ko "${restants} CHANGEME restent dans .env" "$(grep CHANGEME "${ENV}" | cut -d= -f1 | tr '\n' ' ')"

val() { sed -n "s/^${1}=\"\{0,1\}\([^\"]*\)\"\{0,1\}.*/\1/p" "${ENV}" | head -n1; }
[ "$(val LIBRECHAT_CREDS_KEY | tr -d '\n' | wc -c | tr -d ' ')" = "64" ] && ok "CREDS_KEY : 64 caractères" || ko "CREDS_KEY : longueur fausse"
[ "$(val LIBRECHAT_CREDS_IV  | tr -d '\n' | wc -c | tr -d ' ')" = "32" ] && ok "CREDS_IV : 32 caractères"  || ko "CREDS_IV : longueur fausse"
case "$(val LITELLM_MASTER_KEY)" in sk-*) ok "clé maîtresse LiteLLM préfixée sk-" ;; *) ko "clé maîtresse sans préfixe sk-" ;; esac
verifie "secret SearXNG injecté (plus de marqueur)" bash -c "! grep -q __SEARXNG_SECRET__ '${RACINE}/conf/searxng/settings.yml'"

# --- Greffon docker compose
grep -q "cliPluginsExtraDirs" "${HOME}/.docker/config.json" 2>/dev/null \
  && grep -q "${SIM_ROOT}/opt/homebrew/lib/docker/cli-plugins" "${HOME}/.docker/config.json" \
  && ok "greffon compose déclaré dans ~/.docker/config.json" \
  || ko "greffon compose NON déclaré : docker compose serait introuvable"

# --- Paquets Homebrew
for f in colima docker docker-compose ollama llama.cpp ffmpeg tailscale jq uv python@3.12; do
  grep -qE "^brew install ${f//./\\.}\$" "${SIM_LOG}" && ok "brew install ${f}" || ko "brew install ${f} jamais appelé"
done

# --- Environnements Python : version imposée, verrous, empreintes
for v in litellm mlx audio agents comfyui; do
  grep -qE "^uv venv --python 3\.12 .*/venvs/${v}\$" "${SIM_LOG}" \
    && ok "venv ${v} créé avec Python 3.12 explicite" || ko "venv ${v} : Python non imposé"
  grep -qE "^uv pip sync .*--require-hashes .*/conf/python/${v}\.lock\.txt\$" "${SIM_LOG}" \
    && ok "venv ${v} installé depuis son verrou, empreintes exigées" || ko "venv ${v} : pas installé depuis son verrou"
  emp_venv="$(cat "${RACINE}/venvs/${v}/.ai-stack-lock" 2>/dev/null)"
  emp_lock="$(empreinte "${RACINE}/conf/python/${v}.lock.txt")"
  [ -n "${emp_venv}" ] && [ "${emp_venv}" = "${emp_lock}" ] \
    && ok "venv ${v} marqué avec l'empreinte de son verrou" || ko "venv ${v} : empreinte de verrou absente ou fausse"
done
ref="$(sed -n 's/^COMFYUI_REF="\(.*\)"/\1/p' "${ENV}")"
grep -qE "^git clone --depth 1 --branch ${ref} https://github.com/Comfy-Org/ComfyUI.git " "${SIM_LOG}" \
  && ok "ComfyUI cloné sur l'étiquette ${ref} (Comfy-Org)" || ko "ComfyUI non cloné sur son étiquette"

# --- launchd
for src in "${RACINE}"/conf/launchd/*.plist; do
  label="$(basename "${src}" .plist)"
  dst=""
  for cand in "${HOME}/Library/LaunchAgents/${label}.plist" "${SIM_ROOT}/Library/LaunchDaemons/${label}.plist"; do
    [ -f "${cand}" ] && dst="${cand}"
  done
  if [ -z "${dst}" ]; then ko "${label} : aucun plist installé"; continue; fi
  #  Quatre conditions, évaluées SÉPARÉMENT : la CI macOS a signalé un échec
  #  sur les sept plists sans qu'on puisse savoir laquelle tombait.
  #  `LC_ALL=C` : hors locale C, la plage [A-Z] de grep peut englober les
  #  minuscules (ordre de collation) et voir des « marqueurs » qui n'en sont pas.
  raisons=""
  python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1],"rb"))' "${dst}" 2>/dev/null \
    || raisons="${raisons} XML-invalide"
  marqueurs="$(LC_ALL=C grep -o '__[A-Z_]*__' "${dst}" | sort -u | tr '\n' ' ')"
  [ -z "${marqueurs}" ] || raisons="${raisons} marqueurs-non-résolus:[ ${marqueurs}]"
  ! grep -q CHANGEME "${dst}" || raisons="${raisons} CHANGEME"
  #  La racine est comparée sous sa forme PHYSIQUE aussi : sur macOS, /var est
  #  un lien vers /private/var, et les scripts résolvent leurs chemins par
  #  `cd -P`.
  racine_p="$(cd -P "${RACINE}" && pwd)"
  grep -q "${RACINE}" "${dst}" || grep -q "${racine_p}" "${dst}" \
    || raisons="${raisons} racine-absente(${racine_p})"
  if [ -z "${raisons}" ]; then
    ok "${label} : plist valide, marqueurs résolus, chemins dans l'arborescence"
  else
    ko "${label} : plist invalide ou marqueurs non résolus" "${raisons# } — ${dst}"
  fi
done

# --- newsyslog
NS="${SIM_ROOT}/etc/newsyslog.d/ai-stack.conf"
if [ -f "${NS}" ] && ! grep -q '__[A-Z_]*__' "${NS}"; then
  ok "rotation newsyslog installée, gabarit entièrement résolu"
else
  ko "rotation newsyslog absente ou marqueurs non résolus" "${NS}"
fi

# --- Plafond Metal
grep -qE "^sysctl -w iogpu\.wired_limit_mb=[0-9]+" "${SIM_LOG}" \
  && ok "plafond Metal appliqué par sysctl (clé moderne)" || ko "plafond Metal jamais appliqué"

# =============================================================================
titre "S2 — Seconde exécution : idempotence"
# =============================================================================
avant="$(empreinte "${ENV}")"
: > "${SIM_LOG}"
if bash "${RACINE}/scripts/00-bootstrap.sh" --sans-demarrage >"${SIM}/s2.log" 2>&1; then
  ok "seconde exécution en 0"
else
  ko "seconde exécution en échec" "$(tail -n 3 "${SIM}/s2.log" | tr '\n' '|')"
fi
[ "$(empreinte "${ENV}")" = "${avant}" ] \
  && ok "aucun secret régénéré : .env strictement identique" || ko ".env modifié par une seconde exécution"

# =============================================================================
titre "S3 — doctor config sur l'arborescence installée"
# =============================================================================
if bash "${RACINE}/ai-manager.sh" doctor config >"${SIM}/s3.log" 2>&1; then
  ok "les contrôles de cohérence passent sur l'installation simulée"
else
  ko "doctor config échoue" "$(grep -E '✗|ÉCHEC|ECHEC' "${SIM}/s3.log" | head -n 3 | tr '\n' '|')"
fi

# =============================================================================
titre "S4 — secrets show ne révèle rien"
# =============================================================================
sortie="$(bash "${RACINE}/ai-manager.sh" secrets show 2>&1)"
fuite=0
while IFS= read -r ligne; do
  nom="${ligne%%=*}"; v="$(val "${nom}")"
  [ "${#v}" -ge 6 ] || continue
  case "${sortie}" in *"${v: -6}"*|*"${v:0:6}"*) fuite=1; ko "fragment de ${nom} visible dans secrets show" ;; esac
done < <(grep -E '^(LITELLM_MASTER_KEY|LITELLM_SALT_KEY|POSTGRES_PASSWORD|VALKEY_PASSWORD|MONGO_PASSWORD|N8N_ENCRYPTION_KEY)=' "${ENV}")
[ "${fuite}" = 0 ] && ok "aucun fragment de secret à l'écran (empreintes SHA-256 seulement)"
n_lignes="$(printf '%s\n' "${sortie}" | grep -c 'DÉFINI' || true)"
[ "${n_lignes}" = "23" ] && ok "les 23 secrets sont contrôlés (scénario B compris)" || ko "${n_lignes} secrets contrôlés, 23 attendus"

# =============================================================================
titre "S5 — keys bootstrap CONVERGE vers .env"
# =============================================================================
PORT_FAUX="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
JOURNAL="${SIM}/litellm.jsonl"; : > "${JOURNAL}"
python3 "${ICI}/fake_litellm.py" "${PORT_FAUX}" "${JOURNAL}" "$(val LITELLM_MASTER_KEY)" &
FAUX_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do (exec 3<>"/dev/tcp/127.0.0.1/${PORT_FAUX}") 2>/dev/null && break; sleep 0.3; done
sed -i.bak "s/^LITELLM_PORT=.*/LITELLM_PORT=\"${PORT_FAUX}\"/" "${ENV}" && rm -f "${ENV}.bak"

export SIM_REAL_CURL=1
bash "${RACINE}/ai-manager.sh" keys bootstrap >"${SIM}/s5a.log" 2>&1 \
  && ok "premier bootstrap : 5 clés créées" || ko "premier bootstrap en échec" "$(tail -n 4 "${SIM}/s5a.log" | tr '\n' '|')"
n_gen="$(grep -c '"/key/generate"' "${JOURNAL}")"
[ "${n_gen}" = "5" ] && ok "5 appels /key/generate" || ko "${n_gen} appels /key/generate, 5 attendus"
python3 - "${JOURNAL}" <<'PY' && ok "chaque clé porte enveloppes, replis budgétaires, rpm et tpm" || ko "une clé est créée sans sa matrice complète"
import json,sys
for l in open(sys.argv[1]):
    r=json.loads(l)
    if r["chemin"]=="/key/generate":
        c=r["corps"]
        assert c["model_max_budget"] and c["budget_fallbacks"] and c["rpm_limit"] and c["tpm_limit"], c["key_alias"]
        # Un repli budgétaire ne descend JAMAIS vers un autre modèle payant.
        for cibles in c["budget_fallbacks"].values():
            assert all(not x.startswith("cloud-") for x in cibles), c["key_alias"]
PY

# L'opérateur baisse l'enveloppe cloud-smart de « chat », puis relance.
sed -i.bak 's/^BUDGET_CHAT_CLOUD_SMART=.*/BUDGET_CHAT_CLOUD_SMART="2"/; s/^LITELLM_BUDGET_CHAT=.*/LITELLM_BUDGET_CHAT="15"/' "${ENV}" && rm -f "${ENV}.bak"
: > "${JOURNAL}"
bash "${RACINE}/ai-manager.sh" keys bootstrap >"${SIM}/s5b.log" 2>&1 \
  && ok "second bootstrap en 0" || ko "second bootstrap en échec" "$(tail -n 4 "${SIM}/s5b.log" | tr '\n' '|')"
python3 - "${JOURNAL}" <<'PY' && ok "la clé existante reçoit /key/update avec le NOUVEAU budget (2 \$)" || ko "le budget baissé n'est PAS appliqué à la clé existante"
import json,sys
maj=[json.loads(l)["corps"] for l in open(sys.argv[1]) if json.loads(l)["chemin"]=="/key/update"]
chat=[c for c in maj if c.get("key_alias")=="chat"]
assert len(maj)==5 and chat
assert chat[0]["model_max_budget"]["cloud-smart"]["budget_limit"]==2
assert chat[0]["max_budget"]==15
PY
grep -q "RÉALIGNÉS sur .env" "${SIM}/s5b.log" && ok "le message annonce le réalignement" || ko "aucun message de réalignement"
unset SIM_REAL_CURL

# =============================================================================
titre "S6 — update containers en scénario B"
# =============================================================================
sed -i.bak 's/^AI_STACK_UI=.*/AI_STACK_UI="librechat"/' "${ENV}" && rm -f "${ENV}.bak"
: > "${SIM_LOG}"
SIM_DOCKER_UP=1 bash "${RACINE}/ai-manager.sh" update containers >"${SIM}/s6.log" 2>&1 \
  && ok "update containers en 0" || ko "update containers en échec" "$(tail -n 4 "${SIM}/s6.log" | tr '\n' '|')"
grep -E '^docker compose .*compose\.librechat\.yml.* --profile ui-b .*pull' "${SIM_LOG}" >/dev/null \
  && ok "l'interface du scénario B est TIRÉE (profil ui-b, superposition chargée)" || ko "l'interface active n'est pas tirée"
grep -E '^docker compose .* build --pull' "${SIM_LOG}" >/dev/null \
  && ok "les images locales (ai-bus, ai-bus-mcp) sont RECONSTRUITES" || ko "aucune reconstruction des images locales"
grep -E '^docker compose .* --profile ui-b .*up -d' "${SIM_LOG}" >/dev/null \
  && ok "les conteneurs sont recréés AVEC l'interface" || ko "l'interface n'est pas recréée"
sed -i.bak 's/^AI_STACK_UI=.*/AI_STACK_UI="openwebui"/' "${ENV}" && rm -f "${ENV}.bak"

# =============================================================================
titre "S7 — context show et attention hybride"
# =============================================================================
sortie="$(bash "${RACINE}/ai-manager.sh" context show 2>&1)"
smart="$(printf '%s\n' "${sortie}" | awk '/local-smart/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9.]+$/) v=$i} END{print v}')"
# Qwen3.6 27B à 32k en q8_0 : ~3,6 Go en attention complète, ~0,9 en hybride.
awk -v v="${smart:-99}" 'BEGIN{exit !(v > 0 && v < 1.5)}' \
  && ok "KV de local-smart (qwen3.6:27b) à 32k : ${smart} Go — facteur hybride appliqué" \
  || ko "KV de local-smart : « ${smart:-?} » Go — facteur hybride absent ?"

# =============================================================================
printf '\n\033[1mSimulation : %d réussies, %d échouées\033[0m\n' "${REUSSIS}" "${ECHECS}"
[ "${ECHECS}" -eq 0 ]

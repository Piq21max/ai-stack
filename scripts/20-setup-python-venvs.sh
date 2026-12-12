#!/usr/bin/env bash
# =============================================================================
#  ai-stack — CRÉATION DES ENVIRONNEMENTS PYTHON ISOLÉS
#  Fichier : ~/ai-stack/scripts/20-setup-python-venvs.sh
# =============================================================================
#
#  POURQUOI CINQ ENVIRONNEMENTS SÉPARÉS ET NON UN SEUL
#  ---------------------------------------------------
#  Les cinq composants Python de la stack ont des dépendances qui entrent en
#  conflit — c'est un fait, pas une précaution théorique :
#
#    litellm  → pydantic, fastapi, uvicorn, prisma…  versions épinglées serrées
#    mlx      → mlx, mlx-lm                          suit de près les releases Apple
#    audio    → mlx, mlx-audio                       suit son propre rythme
#    comfyui  → torch, torchvision, numpy, pillow    très sensible aux versions
#    agents   → crewai, langchain                    tire une longue chaîne de
#                                                    dépendances transitives
#
#  Un environnement unique produirait un enfer de résolution : mettre à jour
#  ComfyUI casserait LiteLLM. Cinq venvs, cinq cycles de vie indépendants.
#
#  ⚠ `mlx` et `audio` partagent la dépendance MLX mais restent séparés : les
#    deux paquets suivent des cadences de publication différentes, et un
#    mlx-audio qui exige une version de mlx plus récente ne doit pas pouvoir
#    casser le serveur de LLM.
#
#  TOUS DANS L'ARBORESCENCE
#  ------------------------
#  ~/ai-stack/venvs/<nom>/  — jamais dans ~/.venvs ni dans un répertoire
#  système. Un seul répertoire à sauvegarder, à déplacer ou à supprimer.
#
#  POURQUOI `uv` PLUTÔT QUE `pip` SEUL
#  -----------------------------------
#  uv résout et installe les dépendances 10 à 100 fois plus vite que pip, ce
#  qui compte réellement pour torch (plusieurs gigaoctets). Il reste
#  compatible avec les venvs standards : le venv produit est un venv Python
#  ordinaire, utilisable avec pip si uv venait à disparaître.
#
#  ⚠ DEPUIS v1.8 : TOUT S'INSTALLE DEPUIS UN VERROU (ADR-007)
#  ---------------------------------------------------------
#  Chaque venv s'installe depuis conf/python/<nom>.lock.txt — versions exactes
#  et empreintes SHA-256 exigées (`--require-hashes`). Jusqu'en v1.7, ce
#  script installait `litellm[proxy]`, `crewai` ou `torch` SANS VERSION, et
#  prenait ce que PyPI servait ce jour-là. LiteLLM — qui lit .env, donc toutes
#  les clés cloud — a été compromis deux fois sur PyPI en 2026 : une
#  installation lancée au mauvais moment aurait exécuté un voleur
#  d'identifiants, sans rien qui le signale. Les verrous se régénèrent par
#  scripts/lock-deps.sh, avec un délai de carence de 7 jours.
#
#  ⚠ ET LA VERSION DE PYTHON EST IMPOSÉE, PAS DEVINÉE
#  --------------------------------------------------
#  10-install-brew-packages.sh installe python@3.12, mais `python3` désigne la
#  version que Homebrew lie PAR DÉFAUT — 3.13 ou 3.14 selon la date. Les venvs
#  héritaient donc d'une version de Python que personne n'avait choisie, et que
#  les verrous (calculés pour ${AI_STACK_PYTHON_VERSION}) ne couvraient pas.
#  On passe désormais la version explicitement à uv, ou on appelle python3.12.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

ais_assert_macos_arm

PY_VERSION="${AI_STACK_PYTHON_VERSION:-3.12}"
LOCK_DIR="${AI_STACK_CONF}/python"

# uv est fortement recommandé mais non obligatoire : repli sur pip.
USE_UV=0
ais_has uv && USE_UV=1
if [ "${USE_UV}" -eq 0 ]; then
  ais_warn "uv absent (brew install uv) — repli sur pip, plus lent"
  ais_require_cmd "python${PY_VERSION}" "brew install python@${PY_VERSION}"
fi

mkdir -p "${AI_STACK_VENVS}"

# -----------------------------------------------------------------------------
#  Version de Python d'un venv, au format « 3.12 ».
# -----------------------------------------------------------------------------
venv_python_version() {
  "${1}/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true
}

# -----------------------------------------------------------------------------
#  FONCTION : création d'un venv et installation DEPUIS SON VERROU
# -----------------------------------------------------------------------------
#  Une empreinte du verrou appliqué est écrite dans le venv (.ai-stack-lock) :
#  `ai-manager.sh doctor` la compare au verrou du dépôt et signale un venv
#  resté sur un ancien verrou — la dérive la plus courante après un `git pull`.
create_venv() {
  local name="${1}"
  local venv="${AI_STACK_VENVS}/${name}"
  local lock="${LOCK_DIR}/${name}.lock.txt"

  ais_header "Environnement Python : ${name}"
  [ -f "${lock}" ] || ais_die 66 "Verrou introuvable : ${lock}
       → scripts/lock-deps.sh ${name}"

  # Un venv créé avec une autre version de Python que celle du verrou ne peut
  # pas être réparé en place : on le dit, et on donne la manœuvre.
  if [ -d "${venv}" ]; then
    local have
    have="$(venv_python_version "${venv}")"
    if [ -n "${have}" ] && [ "${have}" != "${PY_VERSION}" ]; then
      ais_die 78 "${venv} utilise Python ${have}, le verrou vise ${PY_VERSION}.
       Supprimez-le puis relancez ce script :
           rm -rf \"${venv}\" && ${AI_STACK_ROOT}/scripts/20-setup-python-venvs.sh"
    fi
    ais_info "Déjà présent : ${venv} (Python ${have:-?})"
  else
    ais_info "Création de ${venv} (Python ${PY_VERSION})"
    if [ "${USE_UV}" -eq 1 ]; then
      # uv télécharge lui-même l'interpréteur demandé s'il est absent.
      uv venv --python "${PY_VERSION}" "${venv}"
    else
      "python${PY_VERSION}" -m venv "${venv}"
    fi
  fi

  ais_info "Installation depuis le verrou ($(grep -cE '^[A-Za-z0-9]' "${lock}") paquets, empreintes exigées)…"
  if [ "${USE_UV}" -eq 1 ]; then
    #  `sync` et non `install` : le venv devient EXACTEMENT le verrou — un
    #  paquet ajouté à la main entre-temps est retiré, au lieu de survivre
    #  sans que rien ne le dise.
    uv pip sync --python "${venv}/bin/python" --require-hashes "${lock}"
  else
    "${venv}/bin/pip" install --quiet --upgrade pip
    "${venv}/bin/pip" install --require-hashes -r "${lock}"
  fi
  ais_lock_fingerprint "${lock}" > "${venv}/.ai-stack-lock"
  ais_ok "${name} prêt"
}

# =============================================================================
#  1. LITELLM — la passerelle
# =============================================================================
#  `litellm[proxy]` tire fastapi, uvicorn, la gestion des clés virtuelles et
#  le client Prisma. Sans l'extra `[proxy]`, seule la bibliothèque cliente est
#  installée et la commande `litellm` n'existe pas.
#  Contenu voulu : conf/python/litellm.in — versions exactes : litellm.lock.txt
create_venv litellm

# Génération du client Prisma : LiteLLM en a besoin pour parler à PostgreSQL.
# Cette étape télécharge un moteur binaire ; la faire ici évite un premier
# démarrage anormalement long.
if [ -x "${AI_STACK_VENVS}/litellm/bin/prisma" ]; then
  ais_info "Préparation du client Prisma (peut prendre une minute)"
  "${AI_STACK_VENVS}/litellm/bin/prisma" py fetch >/dev/null 2>&1 \
    || ais_warn "Prisma sera initialisé au premier démarrage de LiteLLM"
fi

# =============================================================================
#  2. MLX — le moteur Apple Silicon natif
# =============================================================================
#  mlx-lm fournit à la fois la bibliothèque et l'exécutable `mlx_lm.server`.
#  huggingface_hub sert au téléchargement des poids via `ai-manager.sh models
#  pull --mlx`.
create_venv mlx

# =============================================================================
#  3. AUDIO — mlx-audio (transcription + synthèse, natif Metal)
# =============================================================================
#  Un seul paquet couvre les deux sens et expose l'API OpenAI : l'audio entre
#  donc dans la stack par la même porte que le texte, sans adaptateur.
create_venv audio

# =============================================================================
#  4. AGENTS — CrewAI / LangChain
# =============================================================================
#  Ces paquets ne tournent JAMAIS en permanence : ils sont importés le temps
#  d'une exécution déclenchée par WatchPaths, puis le processus se termine.
#  C'est précisément pourquoi leur poids d'import (plusieurs centaines de Mo)
#  est acceptable ici alors qu'il ne le serait pas dans un démon résident.
create_venv agents

# =============================================================================
#  5. COMFYUI — génération d'images
# =============================================================================
#  ComfyUI se distribue par clonage git, pas par PyPI.
#
#  ⚠ LE CLONE EST ÉPINGLÉ SUR UNE ÉTIQUETTE (COMFYUI_REF), PAS SUR LA BRANCHE.
#    Jusqu'en v1.7 on clonait la branche principale puis on faisait
#    `git pull` à chaque passage : le code exécuté changeait sans que
#    personne ne le décide, et ses dépendances avec. Désormais le code ET les
#    dépendances sont figés ensemble : conf/python/comfyui.lock.txt est calculé
#    à partir du requirements.txt de CETTE étiquette, recopié à côté sous le nom
#    comfyui-upstream-<étiquette>.txt. Changer COMFYUI_REF sans régénérer le
#    verrou est refusé plus bas.
ais_header "ComfyUI ${COMFYUI_REF}"
ais_require_vars COMFYUI_REF COMFYUI_REPO

if [ -d "${COMFYUI_SRC}/.git" ]; then
  current_ref="$(git -C "${COMFYUI_SRC}" describe --tags --exact-match 2>/dev/null || echo '?')"
  if [ "${current_ref}" != "${COMFYUI_REF}" ]; then
    ais_info "Dépôt présent en ${current_ref} — passage à ${COMFYUI_REF}"
    git -C "${COMFYUI_SRC}" fetch --depth 1 origin tag "${COMFYUI_REF}"
    git -C "${COMFYUI_SRC}" checkout --quiet "${COMFYUI_REF}" \
      || ais_die 1 "Bascule vers ${COMFYUI_REF} impossible (modifications locales ?)
       → git -C \"${COMFYUI_SRC}\" status"
  else
    ais_ok "Dépôt déjà en ${COMFYUI_REF}"
  fi
else
  ais_info "Clonage de ComfyUI ${COMFYUI_REF} dans ${COMFYUI_SRC}"
  mkdir -p "$(dirname "${COMFYUI_SRC}")"
  git clone --depth 1 --branch "${COMFYUI_REF}" "${COMFYUI_REPO}" "${COMFYUI_SRC}"
fi

#  Le verrou doit avoir été calculé sur les dépendances de CETTE étiquette.
upstream_copy="${LOCK_DIR}/comfyui-upstream-${COMFYUI_REF}.txt"
[ -f "${upstream_copy}" ] || ais_die 78 "COMFYUI_REF=${COMFYUI_REF} mais aucun verrou n'a été calculé pour cette étiquette
       (attendu : ${upstream_copy}).
       Copiez ${COMFYUI_SRC}/requirements.txt sous ce nom, pointez
       conf/python/comfyui.in dessus, puis :  scripts/lock-deps.sh comfyui"
if ! cmp -s "${upstream_copy}" "${COMFYUI_SRC}/requirements.txt"; then
  ais_die 78 "Le requirements.txt de ComfyUI ${COMFYUI_REF} diffère de la copie verrouillée
       (${upstream_copy}). Le verrou ne décrit plus ce que ComfyUI attend.
       → recopiez-le, puis :  scripts/lock-deps.sh comfyui"
fi

# ⚠ Sur Apple Silicon, la roue PyPI standard de torch inclut déjà le backend
#   MPS : il ne faut SURTOUT PAS ajouter d'index CUDA, qui livrerait une
#   version incompatible. Le verrou ne référence que PyPI.
create_venv comfyui

# Vérification que MPS est bien disponible : c'est LE test qui distingue une
# installation utilisable d'une installation qui tournera sur CPU.
ais_info "Vérification du backend Metal (MPS)…"
#  ⚠ CE CONTRÔLE DOIT ÊTRE BLOQUANT, ET IL NE L'ÉTAIT PAS.
#    `ais_error` journalisait puis le script poursuivait jusqu'à son
#    récapitulatif et sortait en 0. Or c'est LE test qui sépare une
#    installation utilisable d'une installation inutile : sans MPS, ComfyUI
#    tourne sur CPU, soit un à deux ordres de grandeur plus lent.
#
#    Et le symptôme ne ressemble pas à une panne. ComfyUI démarre, accepte les
#    workflows, produit les bonnes images — simplement en quelques minutes au
#    lieu de quelques secondes. L'utilisateur conclut que « la génération
#    d'images, c'est lent sur Mac », ce qui est faux, et n'ouvre jamais le
#    journal d'installation où la ligne d'erreur l'attend.
#
#    Un environnement qui ne remplit pas sa raison d'être ne doit pas être
#    déclaré installé. On sort en erreur, et on donne la manœuvre exacte.
if "${COMFYUI_VENV}/bin/python" -c \
     "import torch; assert torch.backends.mps.is_available(); print(torch.__version__)" 2>/dev/null; then
  ais_ok "PyTorch voit le GPU Metal"
else
  torch_version="$("${COMFYUI_VENV}/bin/python" -c 'import torch; print(torch.__version__)' 2>&1 | tail -n1)"
  ais_error "PyTorch NE VOIT PAS le GPU Metal — ComfyUI tournerait sur CPU.

       Version de torch installée : ${torch_version}

       Ce n'est pas un avertissement cosmétique : la génération d'images serait
       un à deux ORDRES DE GRANDEUR plus lente, sans qu'aucune erreur ne le
       signale à l'usage. ComfyUI démarrerait, accepterait les workflows et
       produirait les bonnes images — en minutes plutôt qu'en secondes.

       Causes usuelles :
         · roue PyTorch x86_64 installée sous Rosetta au lieu d'arm64
             ${COMFYUI_VENV}/bin/python -c 'import platform; print(platform.machine())'
           doit afficher « arm64 » et non « x86_64 » ;
         · version de macOS antérieure à 12.3 (MPS n'existe pas avant) ;
         · torch installé depuis un index qui ne fournit pas les roues Metal.

       Vérification manuelle :
         ${COMFYUI_VENV}/bin/python -c 'import torch; print(torch.backends.mps.is_available())'"
  exit 1
fi

# =============================================================================
#  RÉCAPITULATIF
# =============================================================================
ais_header "Environnements Python installés"
for venv in "${AI_STACK_VENVS}"/*; do
  [ -d "${venv}" ] || continue
  printf '  %-10s %8s  %s\n' \
    "$(basename "${venv}")" \
    "$(du -sh "${venv}" 2>/dev/null | cut -f1)" \
    "$("${venv}/bin/python" --version 2>&1)"
done

cat <<AIDE

  ENVIRONNEMENTS PRÊTS.

  Mise à jour ultérieure de tous les venvs (depuis les verrous) :
      scripts/lock-deps.sh          # recalcule les verrous (carence 7 j)
      ai-manager.sh update venvs    # applique

  Étape suivante :
      ai-manager.sh secrets init
      ai-manager.sh start all

AIDE

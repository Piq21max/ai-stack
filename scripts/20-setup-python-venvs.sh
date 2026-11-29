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
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

ais_assert_macos_arm
ais_require_cmd python3

# uv est fortement recommandé mais non obligatoire : repli sur pip.
USE_UV=0
ais_has uv && USE_UV=1
[ "${USE_UV}" -eq 0 ] && ais_warn "uv absent (brew install uv) — repli sur pip, plus lent"

mkdir -p "${AI_STACK_VENVS}"

# -----------------------------------------------------------------------------
#  FONCTION : création d'un venv et installation de ses dépendances
# -----------------------------------------------------------------------------
#  Le fichier requirements.txt est écrit DANS le venv : `ai-manager.sh update
#  venvs` le relit pour mettre à jour, sans avoir à mémoriser quoi installer.
create_venv() {
  local name="${1}" requirements="${2}"
  local venv="${AI_STACK_VENVS}/${name}"

  ais_header "Environnement Python : ${name}"

  if [ -d "${venv}" ]; then
    ais_info "Déjà présent : ${venv}"
  else
    ais_info "Création de ${venv}"
    if [ "${USE_UV}" -eq 1 ]; then
      uv venv "${venv}"
    else
      python3 -m venv "${venv}"
    fi
  fi

  # Le requirements est conservé pour les mises à jour ultérieures.
  printf '%s\n' "${requirements}" > "${venv}/requirements.txt"

  ais_info "Installation des dépendances…"
  if [ "${USE_UV}" -eq 1 ]; then
    # VIRTUAL_ENV indique à uv quel environnement cibler.
    VIRTUAL_ENV="${venv}" uv pip install --python "${venv}/bin/python" \
      -r "${venv}/requirements.txt"
  else
    "${venv}/bin/pip" install --quiet --upgrade pip setuptools wheel
    "${venv}/bin/pip" install -r "${venv}/requirements.txt"
  fi
  ais_ok "${name} prêt"
}

# =============================================================================
#  1. LITELLM — la passerelle
# =============================================================================
#  `litellm[proxy]` tire fastapi, uvicorn, la gestion des clés virtuelles et
#  le client Prisma. Sans l'extra `[proxy]`, seule la bibliothèque cliente est
#  installée et la commande `litellm` n'existe pas.
create_venv litellm "$(cat <<'REQ'
litellm[proxy]
prisma
psycopg2-binary
redis
gunicorn
REQ
)"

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
create_venv mlx "$(cat <<'REQ'
mlx
mlx-lm
huggingface_hub
REQ
)"

# =============================================================================
#  3. AUDIO — mlx-audio (transcription + synthèse, natif Metal)
# =============================================================================
#  Un seul paquet couvre les deux sens et expose l'API OpenAI : l'audio entre
#  donc dans la stack par la même porte que le texte, sans adaptateur.
create_venv audio "$(cat <<'REQ'
mlx
mlx-audio
huggingface_hub
REQ
)"

# =============================================================================
#  4. AGENTS — CrewAI / LangChain
# =============================================================================
#  Ces paquets ne tournent JAMAIS en permanence : ils sont importés le temps
#  d'une exécution déclenchée par WatchPaths, puis le processus se termine.
#  C'est précisément pourquoi leur poids d'import (plusieurs centaines de Mo)
#  est acceptable ici alors qu'il ne le serait pas dans un démon résident.
create_venv agents "$(cat <<'REQ'
crewai
crewai-tools
langchain
langchain-openai
langchain-community
openai
httpx
python-dotenv
REQ
)"

# =============================================================================
#  5. COMFYUI — génération d'images
# =============================================================================
#  ComfyUI se distribue par clonage git, pas par PyPI : on clone puis on
#  installe ses dépendances dans le venv dédié.
ais_header "ComfyUI"

if [ -d "${COMFYUI_SRC}/.git" ]; then
  ais_info "Dépôt déjà cloné — mise à jour"
  git -C "${COMFYUI_SRC}" pull --ff-only || ais_warn "Mise à jour ignorée (modifications locales ?)"
else
  ais_info "Clonage de ComfyUI dans ${COMFYUI_SRC}"
  mkdir -p "$(dirname "${COMFYUI_SRC}")"
  git clone --depth 1 https://github.com/comfyanonymous/ComfyUI.git "${COMFYUI_SRC}"
fi

# Le venv est créé séparément parce que ComfyUI fournit son propre
# requirements.txt, que l'on ne veut pas réécrire.
if [ ! -d "${COMFYUI_VENV}" ]; then
  ais_info "Création de ${COMFYUI_VENV}"
  if [ "${USE_UV}" -eq 1 ]; then uv venv "${COMFYUI_VENV}"; else python3 -m venv "${COMFYUI_VENV}"; fi
fi

ais_info "Installation de PyTorch avec support Metal (MPS)"
# ⚠ Sur Apple Silicon, la roue PyPI standard de torch inclut déjà le backend
#   MPS : il ne faut SURTOUT PAS ajouter d'index CUDA, qui livrerait une
#   version incompatible.
if [ "${USE_UV}" -eq 1 ]; then
  VIRTUAL_ENV="${COMFYUI_VENV}" uv pip install --python "${COMFYUI_VENV}/bin/python" \
    torch torchvision torchaudio
  VIRTUAL_ENV="${COMFYUI_VENV}" uv pip install --python "${COMFYUI_VENV}/bin/python" \
    -r "${COMFYUI_SRC}/requirements.txt"
else
  "${COMFYUI_VENV}/bin/pip" install --quiet --upgrade pip setuptools wheel
  "${COMFYUI_VENV}/bin/pip" install torch torchvision torchaudio
  "${COMFYUI_VENV}/bin/pip" install -r "${COMFYUI_SRC}/requirements.txt"
fi

# Copie du requirements pour que `ai-manager.sh update venvs` sache quoi faire.
cp "${COMFYUI_SRC}/requirements.txt" "${COMFYUI_VENV}/requirements.txt"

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

  Mise à jour ultérieure de tous les venvs :
      ai-manager.sh update venvs

  Étape suivante :
      ai-manager.sh secrets init
      ai-manager.sh start all

AIDE

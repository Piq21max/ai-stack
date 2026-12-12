#!/usr/bin/env bash
# =============================================================================
#  ai-stack — AMORÇAGE COMPLET (point d'entrée de l'installation)
#  Fichier : ~/ai-stack/scripts/00-bootstrap.sh
# =============================================================================
#
#  Ce script exécute, dans l'ordre, les étapes d'installation. Il est
#  IDEMPOTENT : le relancer sur une installation existante ne casse rien et
#  reprend simplement ce qui manque.
#
#  ORDRE ET RAISON DE CHAQUE ÉTAPE
#  -------------------------------
#    1. Arborescence   les répertoires doivent exister avant tout le reste
#    2. .env           les scripts suivants en dépendent
#    3. Homebrew       fournit colima, ollama, python, jq…
#    4. venvs Python   ont besoin de python3 et uv, installés en 3
#    5. Secrets        générés une fois .env en place
#    6. Metal          plafond mémoire, avant tout chargement de modèle
#    7. launchd        démarrage automatique
#    8. newsyslog      rotation des journaux
#    9. Démarrage      Colima → conteneurs → Ollama → LiteLLM
#   10. Clés virtuelles nécessitent LiteLLM démarré
#   11. Diagnostic     valide l'ensemble de bout en bout
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"

# -----------------------------------------------------------------------------
#  OPTION --sans-demarrage : installer et configurer, SANS rien démarrer
# -----------------------------------------------------------------------------
#  Les étapes 1 à 8 préparent la machine (arborescence, paquets, venvs,
#  secrets, plafond Metal, launchd, rotation). Les étapes 9 à 11 démarrent la
#  stack, téléchargent des modèles et créent les clés virtuelles.
#  Séparer les deux sert à :
#    · préparer une machine aujourd'hui et la démarrer plus tard (téléchargement
#      de plusieurs dizaines de Go à planifier, par exemple) ;
#    · rejouer l'installation dans la SIMULATION de tests/install/, où aucun
#      service ne peut réellement écouter sur un port.
SANS_DEMARRAGE=0
for arg in "$@"; do
  case "${arg}" in
    --sans-demarrage) SANS_DEMARRAGE=1 ;;
    -h|--help)
      printf '%s\n' "Usage : 00-bootstrap.sh [--sans-demarrage]" \
        "  --sans-demarrage   étapes 1 à 8 seulement (rien n'est démarré)"
      exit 0 ;;
    *) ais_die 64 "Option inconnue : ${arg}   (voir --help)" ;;
  esac
done

ais_assert_macos_arm

cat <<'BANNIERE'

  ═══════════════════════════════════════════════════════════════════════
   ai-stack — INSTALLATION D'UNE STACK IA LOCALE SUR APPLE SILICON
  ═══════════════════════════════════════════════════════════════════════

   Cette procédure va :
     · installer les paquets système via Homebrew ;
     · créer cinq environnements Python isolés ;
     · générer tous les secrets ;
     · configurer le plafond mémoire Metal ;
     · installer les services launchd et la rotation des journaux ;
     · démarrer la stack et vérifier son fonctionnement.

   Durée : 20 à 60 minutes selon le débit réseau (PyTorch pèse plusieurs Go).
   Deux mots de passe administrateur vous seront demandés (sudo).

BANNIERE

ais_confirm "Lancer l'installation ?" || { ais_info "Annulé"; exit 0; }

# -----------------------------------------------------------------------------
#  ÉTAPE 1 — ARBORESCENCE
# -----------------------------------------------------------------------------
ais_header "Étape 1/11 — Arborescence"
for d in \
  bin/lib conf/litellm conf/litellm/hooks conf/searxng conf/launchd \
  conf/newsyslog conf/pf compose \
  data/ollama data/mlx data/qdrant data/openwebui data/anythingllm/storage \
  data/anythingllm/hotdir data/n8n data/litellm data/postgres data/valkey \
  data/rerank data/audio/hf data/comfyui/models data/comfyui/input data/comfyui/output \
  data/librechat/images data/librechat/uploads data/librechat/logs \
  data/mongodb data/meilisearch \
  data/comfyui/workflows \
  logs/ollama logs/litellm logs/mlx logs/comfyui logs/rerank logs/audio logs/agents \
  logs/manager \
  runtime/pid runtime/state scripts venvs \
  agents/crewai agents/inbox agents/outbox \
  sandbox/in sandbox/work sandbox/out backups docs
do
  mkdir -p "${AI_STACK_ROOT}/${d}"
done
# Le bac à sable des agents est le seul répertoire qu'ils peuvent écrire :
# on le rend explicite par des permissions restrictives.
chmod 700 "${AI_STACK_ROOT}/sandbox"
ais_ok "Arborescence créée sous ${AI_STACK_ROOT}"

# -----------------------------------------------------------------------------
#  ÉTAPE 2 — FICHIER D'ENVIRONNEMENT
# -----------------------------------------------------------------------------
ais_header "Étape 2/11 — Fichier .env"
if [ -f "${AI_STACK_ROOT}/.env" ]; then
  ais_ok ".env existe déjà — conservé tel quel"
else
  cp "${AI_STACK_ROOT}/.env.example" "${AI_STACK_ROOT}/.env"
  chmod 600 "${AI_STACK_ROOT}/.env"
  ais_ok ".env créé depuis le modèle"
fi
ais_load_env

# -----------------------------------------------------------------------------
#  ÉTAPE 3 — PAQUETS SYSTÈME
# -----------------------------------------------------------------------------
ais_header "Étape 3/11 — Paquets Homebrew"
bash "${AI_STACK_SCRIPTS}/10-install-brew-packages.sh"

# -----------------------------------------------------------------------------
#  ÉTAPE 4 — ENVIRONNEMENTS PYTHON
# -----------------------------------------------------------------------------
ais_header "Étape 4/11 — Environnements Python"
bash "${AI_STACK_SCRIPTS}/20-setup-python-venvs.sh"

# -----------------------------------------------------------------------------
#  ÉTAPE 5 — SECRETS
# -----------------------------------------------------------------------------
ais_header "Étape 5/11 — Secrets"
bash "${AI_STACK_ROOT}/ai-manager.sh" secrets init
# Rechargement : les secrets viennent d'être écrits dans .env.
ais_load_env

# -----------------------------------------------------------------------------
#  ÉTAPE 6 — PLAFOND MÉMOIRE METAL
# -----------------------------------------------------------------------------
ais_header "Étape 6/11 — Plafond mémoire Metal"
bash "${AI_STACK_ROOT}/ai-manager.sh" vram set "${AI_STACK_PROFILE}" \
  || ais_warn "Plafond Metal non appliqué — la stack fonctionnera avec la valeur par défaut"

# -----------------------------------------------------------------------------
#  ÉTAPE 7 — SERVICES LAUNCHD
# -----------------------------------------------------------------------------
ais_header "Étape 7/11 — Services launchd"
bash "${AI_STACK_SCRIPTS}/30-setup-launchd.sh"

# -----------------------------------------------------------------------------
#  ÉTAPE 8 — ROTATION DES JOURNAUX
# -----------------------------------------------------------------------------
ais_header "Étape 8/11 — Rotation des journaux"
bash "${AI_STACK_SCRIPTS}/40-setup-logrotate.sh"

# -----------------------------------------------------------------------------
#  ÉTAPE 9 — DÉMARRAGE
# -----------------------------------------------------------------------------
if [ "${SANS_DEMARRAGE}" -eq 1 ]; then
  cat <<ARRET

  ═══════════════════════════════════════════════════════════════════════
   INSTALLATION TERMINÉE — SANS DÉMARRAGE (étapes 1 à 8)
  ═══════════════════════════════════════════════════════════════════════
   La machine est prête ; rien ne tourne. Pour finir, dans l'ordre :
       ai-manager.sh start all
       ai-manager.sh models pull ${OLLAMA_MODEL_FAST}
       ai-manager.sh models pull ${OLLAMA_MODEL_EMBED}
       ai-manager.sh keys bootstrap
       ai-manager.sh restart containers
       ai-manager.sh doctor
   (ou relancez simplement ce script sans l'option : il est idempotent.)

ARRET
  exit 0
fi

ais_header "Étape 9/11 — Démarrage de la stack"
bash "${AI_STACK_ROOT}/ai-manager.sh" start all

# -----------------------------------------------------------------------------
#  ÉTAPE 10 — MODÈLES ET CLÉS VIRTUELLES
# -----------------------------------------------------------------------------
ais_header "Étape 10/11 — Modèle initial et clés virtuelles"

# Un modèle minimal, pour que le diagnostic de bout en bout puisse aboutir.
ais_info "Téléchargement du modèle « réflexe » : ${OLLAMA_MODEL_FAST}"
bash "${AI_STACK_ROOT}/ai-manager.sh" models pull "${OLLAMA_MODEL_FAST}" \
  || ais_warn "Téléchargement échoué — relancez : ai-manager.sh models pull ${OLLAMA_MODEL_FAST}"

ais_info "Téléchargement du modèle d'embeddings : ${OLLAMA_MODEL_EMBED}"
bash "${AI_STACK_ROOT}/ai-manager.sh" models pull "${OLLAMA_MODEL_EMBED}" \
  || ais_warn "Téléchargement échoué"

bash "${AI_STACK_ROOT}/ai-manager.sh" keys bootstrap

# Les conteneurs ont reçu les clés au démarrage : ils doivent être recréés
# pour prendre en compte les valeurs définitives.
ais_info "Recréation des conteneurs avec les clés définitives"
bash "${AI_STACK_ROOT}/ai-manager.sh" restart containers

# -----------------------------------------------------------------------------
#  ÉTAPE 11 — DIAGNOSTIC
# -----------------------------------------------------------------------------
ais_header "Étape 11/11 — Diagnostic de bout en bout"
bash "${AI_STACK_ROOT}/ai-manager.sh" doctor || \
  ais_warn "Le diagnostic a relevé des points à corriger — voir ci-dessus"

# -----------------------------------------------------------------------------
#  CONCLUSION
# -----------------------------------------------------------------------------
#  L'adresse du chat dépend du scénario : l'afficher en dur annonçait Open WebUI
#  (8080) à qui venait d'installer LibreChat (3080).
if ais_ui_is_b; then
  chat_url="http://${LIBRECHAT_BIND}:${LIBRECHAT_PORT}   (LibreChat — scénario B)"
else
  chat_url="http://${OPENWEBUI_BIND}:${OPENWEBUI_PORT}   (Open WebUI — scénario A)"
fi

cat <<FIN

  ═══════════════════════════════════════════════════════════════════════
   INSTALLATION TERMINÉE
  ═══════════════════════════════════════════════════════════════════════

   ACCÈS LOCAUX
     Chat quotidien       ${chat_url}
     RAG documentaire     http://${ANYTHINGLLM_BIND}:${ANYTHINGLLM_PORT}
     Passerelle LLM       http://${LITELLM_BIND}:${LITELLM_PORT}/v1

   ÉTAPES RESTANTES, À FAIRE À LA MAIN

     0. TOUT DE SUITE — créer les comptes propriétaires, DEPUIS CETTE MACHINE.
        Le premier compte créé sur l'interface de chat, sur AnythingLLM et sur
        n8n (ai-manager.sh start n8n) devient administrateur. Tant qu'il
        n'existe pas, le formulaire est ouvert à quiconque atteint le port
        (ADR-004). En scénario B, refermez ensuite l'inscription :
        LIBRECHAT_ALLOW_REGISTRATION="false" puis restart containers.

     1. ACCÈS DISTANT — connecter la machine au mesh VPN :
            sudo tailscale up
            tailscale ip -4          # relever l'adresse
        puis inscrire cette adresse dans TAILSCALE_IP (.env) et :
            ai-manager.sh restart containers

     2. VOIE CLOUD — facultative, et complémentaire du local : renseigner
        dans .env la ou les clés des fournisseurs que vous utilisez.
        AUCUNE n'est obligatoire — sans elles, la stack fonctionne
        intégralement en 100 % local, ce qui est un mode valide (et gratuit).

            ai-manager.sh cloud list        # les 9 portes et leur état
            ai-manager.sh restart litellm   # après toute modification
            ai-manager.sh cloud test cloud-turbo   # vérifier une voie

        ⚠ Si vous ajoutez un fournisseur qui n'est pas dans le catalogue
          livré, déclarez son PRIX dans conf/litellm/config.yaml : sans
          prix, LiteLLM compte sa dépense à zéro et son enveloppe ne
          s'épuise jamais.  Contrôle :  ai-manager.sh cloud pricing

     3. MODÈLES — télécharger ceux qui correspondent à votre usage :
            ai-manager.sh models pull ${OLLAMA_MODEL_CHAT}
            ai-manager.sh models pull ${OLLAMA_MODEL_CODE}

     4. RACCOURCI — rendre le CLI accessible partout :
            ln -sf ${AI_STACK_ROOT}/ai-manager.sh /usr/local/bin/ai

   COMMANDES DU QUOTIDIEN
     ai-manager.sh status       vue d'ensemble
     ai-manager.sh resources    mémoire, plafond Metal, disque
     ai-manager.sh budget       dépenses cloud
     ai-manager.sh doctor       diagnostic complet
     ai-manager.sh help         aide détaillée

FIN

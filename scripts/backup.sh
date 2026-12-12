#!/usr/bin/env bash
# =============================================================================
#  ai-stack — SAUVEGARDE DE LA CONFIGURATION ET DE L'ÉTAT
#  Fichier : ~/ai-stack/scripts/backup.sh
#  Appel   : ai-manager.sh backup
# =============================================================================
#
#  CE QUI EST SAUVEGARDÉ, ET CE QUI NE L'EST PAS
#  ---------------------------------------------
#  INCLUS (irremplaçable, léger) :
#    conf/, compose/, scripts/, bin/, agents/, services/, les gabarits
#    ComfyUI, ai-manager.sh et .env
#    data/anythingllm  espaces de travail et documents vectorisés
#    data/openwebui    conversations, prompts, réglages          (scénario A)
#    data/librechat    images, fichiers téléversés, journaux     (scénario B)
#    data/mongodb      conversations, comptes, agents LibreChat  (scénario B)
#    data/qdrant       index vectoriel
#    data/n8n          workflows et credentials chiffrés
#    data/postgres     budgets, clés virtuelles, historique de dépense
#
#  EXCLUS (volumineux et retéléchargeable) :
#    data/ollama       les poids : plusieurs centaines de Go, `ollama pull`
#                      les récupère à l'identique
#    data/mlx          cache Hugging Face, idem
#    data/comfyui/src  dépôt git, reclonable
#    venvs/            reconstructibles par 20-setup-python-venvs.sh
#    logs/             par définition jetables
#
#  EXCLUS (dérivé ou transitoire — déclaré dans BACKUP_EXCLUDE_DATA) :
#    data/valkey       cache LiteLLM, se reconstruit au premier appel
#    data/meilisearch  index dérivé de MongoDB, se réindexe
#    sandbox           sas d'échange des agents ; ⚠ un résultat laissé dans
#                      sandbox/out n'est PAS dans l'archive
#
#  ⚠ CES TROIS EXCLUSIONS SONT DÉCLARÉES, PAS SOUS-ENTENDUES. Le contrôle 31
#    de verify-coherence.py exige que tout montage de l'hôte soit soit
#    sauvegardé, soit nommé dans BACKUP_EXCLUDE_DATA : un service ajouté
#    demain avec ses données ne peut plus passer entre les mailles sans
#    qu'une décision soit écrite.
#
#  Ce choix est ce qui fait la différence entre une archive de 200 Mo qu'on
#  peut copier tous les jours, et une archive de 400 Go qu'on ne fera jamais.
#
#  ⚠ COHÉRENCE DES DEUX BASES
#  --------------------------
#  Copier data/postgres — ou data/mongodb — pendant que la base tourne produit
#  une sauvegarde potentiellement incohérente. On effectue donc un `pg_dump`
#  ET un `mongodump` propres en plus de la copie des fichiers : ce sont les
#  dumps qui font foi lors d'une restauration, la copie n'est que le filet.
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AI_STACK_ROOT="${AI_STACK_ROOT:-$(cd -P "${SCRIPT_DIR}/.." && pwd)}"
export AI_STACK_ROOT

# shellcheck source=../bin/lib/common.sh
. "${AI_STACK_ROOT}/bin/lib/common.sh"
ais_load_env

#  ⚠ UMASK AVANT TOUTE CRÉATION DE FICHIER.
#    L'archive finale contient .env, donc tous les secrets en clair. Le
#    `chmod 600` de l'étape 5 arrive APRÈS que tar l'ait écrite : entre les
#    deux, le fichier porte les droits par défaut de l'umask (couramment 644,
#    donc lisible par tout compte de la machine). La fenêtre dure le temps de
#    la compression — plusieurs secondes sur quelques gigaoctets. Elle vaut
#    aussi pour le dump SQL et pour la copie de .env dans ${DEST}.
#    umask 077 ferme la fenêtre à la source ; le chmod final devient une
#    ceinture en plus des bretelles, et non la seule protection.
umask 077

#  Compteur d'anomalies. Une sauvegarde qui a raté la moitié de son travail ne
#  doit pas se conclure par « SAUVEGARDE TERMINÉE » — c'est précisément le
#  genre de succès annoncé qu'on découvre faux le jour de la restauration.
backup_warnings=0

STAMP="$(date +%Y%m%d-%H%M%S)"
readonly STAMP
readonly DEST="${AI_STACK_BACKUPS}/ai-stack-${STAMP}"
readonly ARCHIVE="${DEST}.tar.gz"

mkdir -p "${DEST}"

# -----------------------------------------------------------------------------
#  1. VIDANGE PROPRE DE POSTGRESQL
# -----------------------------------------------------------------------------
ais_header "Sauvegarde de la base LiteLLM"
if ais_docker_up 2>/dev/null && \
   grep -q "^${AI_STACK_PROJECT}-postgres$" < <(docker ps --format '{{.Names}}'); then  # pas de tuyau : SC2337
  # `pg_dump` depuis l'intérieur du conteneur : garantit la cohérence
  # transactionnelle, contrairement à une copie de fichiers à chaud.
  #  ⚠ UN DUMP RATÉ DOIT DISPARAÎTRE, PAS RESTER DANS L'ARCHIVE.
  #    La redirection `>` crée le fichier AVANT que pg_dump ne s'exécute. En
  #    cas d'échec — mot de passe changé, base en cours de migration, disque
  #    plein — il reste donc un `litellm-<date>.sql` vide ou tronqué au milieu
  #    de la sauvegarde. Or les instructions de restauration, en fin de script,
  #    disent explicitement de le passer à psql. Restaurer depuis un dump vide
  #    ne produit AUCUNE erreur : psql applique zéro instruction et rend la
  #    main. On repart alors sur une base LiteLLM vide — clés virtuelles
  #    disparues, historique de dépenses perdu — en croyant avoir restauré.
  #
  #    Le fichier est donc supprimé s'il n'est pas exploitable, pour que son
  #    ABSENCE soit visible au moment de la restauration.
  dump_file="${DEST}/litellm-${STAMP}.sql"
  if docker exec "${AI_STACK_PROJECT}-postgres" \
       pg_dump -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
       > "${dump_file}" 2>"${DEST}/pg_dump.err"; then
    #  Un pg_dump réussi se termine toujours par sa ligne de garde. L'absence
    #  de cette ligne signale une troncature — disque plein, conteneur tué en
    #  cours de route — que le code de retour ne rapporte pas toujours.
    if [ -s "${dump_file}" ] && grep -q 'PostgreSQL database dump complete' < <(tail -n 5 "${dump_file}"); then
      ais_ok "Dump SQL : $(du -h "${dump_file}" | cut -f1) (marqueur de fin présent)"
      rm -f "${DEST}/pg_dump.err"
    else
      ais_error "Le dump SQL est TRONQUÉ (marqueur de fin absent) — il est supprimé.
       Le restaurer aurait produit une base partielle SANS aucune erreur.
       $(head -n 3 "${DEST}/pg_dump.err" 2>/dev/null)"
      rm -f "${dump_file}"
      backup_warnings=$(( backup_warnings + 1 ))
    fi
  else
    ais_error "pg_dump a ÉCHOUÉ — le fichier partiel est supprimé.
       $(head -n 3 "${DEST}/pg_dump.err" 2>/dev/null)
       La sauvegarde continue, mais elle ne contiendra PAS les clés virtuelles
       ni l'historique des dépenses : ils ne vivent qu'en base."
    rm -f "${dump_file}"
    backup_warnings=$(( backup_warnings + 1 ))
  fi
else
  ais_warn "PostgreSQL arrêté — pas de dump SQL.
       ⚠ Les clés virtuelles et l'historique des dépenses ne vivent QU'EN BASE :
         cette sauvegarde ne permettra pas de les restaurer. Pour une
         sauvegarde complète :  ai-manager.sh start core  puis relancer."
  backup_warnings=$(( backup_warnings + 1 ))
fi

# -----------------------------------------------------------------------------
#  1bis. VIDANGE DE MONGODB           (scénario B — LibreChat)
# -----------------------------------------------------------------------------
#  Même raisonnement qu'au 1. pour PostgreSQL : une copie de fichiers d'une
#  base en cours d'écriture n'est pas garantie cohérente. `data/mongodb` figure
#  bien dans BACKUP_STATEFUL, mais c'est le FILET — utile si la base était
#  arrêtée. Le dump est ce qui restaure réellement.
#
#  Ce que MongoDB contient dans cette stack : les conversations, les comptes,
#  les agents et les presets de LibreChat. Le perdre, c'est perdre tout
#  l'historique — la partie que l'utilisateur remarquera immédiatement.
#  ⚠ La condition passe par ais_ui_is_b (bin/lib/common.sh) et non par une
#    comparaison de chaîne : une valeur invalide d'AI_STACK_UI interrompt la
#    sauvegarde au lieu de la faire silencieusement SANS ce dump. Une archive
#    annoncée « terminée » mais dépourvue de toutes les conversations est le
#    défaut le plus coûteux que ce fichier puisse produire.
if ais_ui_is_b; then
  ais_header "Sauvegarde de la base LibreChat (MongoDB)"
  if ais_docker_up 2>/dev/null && \
     grep -q "^${AI_STACK_PROJECT}-mongodb$" < <(docker ps --format '{{.Names}}'); then
    mkdir -p "${DEST}/mongodump"
    if docker exec "${AI_STACK_PROJECT}-mongodb" \
         mongodump --username "${MONGO_USER}" --password "${MONGO_PASSWORD}" \
                   --authenticationDatabase admin --db LibreChat \
                   --archive 2>"${DEST}/mongodump.err" > "${DEST}/mongodump/LibreChat-${STAMP}.archive"; then
      #  Un archive mongodump vide ou minuscule signale un échec que le code de
      #  retour ne rapporte pas toujours — même vigilance que pour pg_dump.
      taille="$(ais_file_size "${DEST}/mongodump/LibreChat-${STAMP}.archive")"
      if [ "${taille:-0}" -gt 1024 ]; then
        ais_ok "Dump MongoDB : $(du -h "${DEST}/mongodump/LibreChat-${STAMP}.archive" | cut -f1)"
        rm -f "${DEST}/mongodump.err"
      else
        ais_error "Le dump MongoDB fait ${taille} octets — il est vide ou tronqué.
       Il est supprimé : le restaurer aurait produit une base LibreChat vide
       SANS aucune erreur, exactement comme un pg_dump tronqué.
       $(head -n 3 "${DEST}/mongodump.err" 2>/dev/null)"
        rm -rf "${DEST}/mongodump"
        backup_warnings=$(( backup_warnings + 1 ))
      fi
    else
      ais_error "mongodump a ÉCHOUÉ — l'historique des conversations LibreChat
       ne sera PAS restaurable depuis cette archive.
       $(head -n 3 "${DEST}/mongodump.err" 2>/dev/null)"
      rm -rf "${DEST}/mongodump"
      backup_warnings=$(( backup_warnings + 1 ))
    fi
  else
    ais_warn "MongoDB arrêté — pas de dump.
       ⚠ Les conversations, comptes et agents de LibreChat ne vivent QU'EN BASE :
         cette sauvegarde ne permettra pas de les restaurer de façon fiable."
    backup_warnings=$(( backup_warnings + 1 ))
  fi
fi

# -----------------------------------------------------------------------------
#  2. CONFIGURATION ET CODE
# -----------------------------------------------------------------------------
ais_header "Copie de la configuration"
# BACKUP_INCLUDE vient de .env : la liste est configurable sans toucher au code.
# `IFS=' '` local : la variable contient des noms séparés par des espaces, or
# l'IFS global du CLI est restreint à \n\t.
IFS=' ' read -r -a includes <<< "${BACKUP_INCLUDE}"
for item in "${includes[@]}"; do
  if [ -e "${AI_STACK_ROOT}/${item}" ]; then
    # `-a` préserve permissions, dates et liens : indispensable pour .env
    # (mode 600) et pour les scripts exécutables.
    if cp -a "${AI_STACK_ROOT}/${item}" "${DEST}/" 2>/dev/null; then
      ais_debug "  ${item}"
    else
      ais_error "Copie ÉCHOUÉE : ${item} — absent de la sauvegarde."
      backup_warnings=$(( backup_warnings + 1 ))
    fi
  else
    #  ⚠ L'ABSENCE ÉTAIT SAUTÉE EN SILENCE, ET C'EST LE PIRE ENDROIT POUR ÇA.
    #    BACKUP_INCLUDE contient « secrets », le répertoire des identifiants de
    #    comptes de service cloud (JSON Vertex, notamment). Tant qu'aucun
    #    fournisseur n'en utilise, il n'existe pas — le sauter est légitime.
    #    Mais le jour où il existe et où une faute de frappe dans .env le fait
    #    manquer, la sauvegarde s'en passe sans un mot, et l'absence ne se
    #    découvre qu'à la restauration.
    ais_warn "  ${item} : absent de ${AI_STACK_ROOT} — non sauvegardé.
       Normal si la fonction correspondante n'est pas utilisée ; sinon,
       vérifiez BACKUP_INCLUDE dans .env."
  fi
done
ais_ok "Configuration copiée"

# -----------------------------------------------------------------------------
#  3. DONNÉES APPLICATIVES
# -----------------------------------------------------------------------------
ais_header "Copie des données applicatives"
mkdir -p "${DEST}/data"
IFS=' ' read -r -a stateful <<< "${BACKUP_STATEFUL}"
for item in "${stateful[@]}"; do
  src="${AI_STACK_ROOT}/${item}"
  [ -d "${src}" ] || continue
  ais_info "  ${item}  ($(du -sh "${src}" 2>/dev/null | cut -f1))"
  mkdir -p "${DEST}/${item}"
  # rsync plutôt que cp : reprend une copie interrompue et affiche moins de
  # bruit sur les fichiers verrouillés.
  rsync -a --quiet "${src}/" "${DEST}/${item}/" 2>/dev/null || \
    cp -a "${src}/." "${DEST}/${item}/" 2>/dev/null || \
    ais_warn "Copie incomplète : ${item}"
done
ais_ok "Données copiées"

# -----------------------------------------------------------------------------
#  4. MANIFESTE
# -----------------------------------------------------------------------------
#  Sans manifeste, une archive retrouvée dans six mois est inexploitable :
#  on ne sait plus quelle version de quoi elle contient.
ais_header "Manifeste"
{
  printf 'Sauvegarde ai-stack\n'
  printf 'Date          : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
  printf 'Machine       : %s\n' "$(hostname -s)"
  printf 'macOS         : %s\n' "$(sw_vers -productVersion)"
  printf 'Racine        : %s\n' "${AI_STACK_ROOT}"
  printf 'Profil actif  : %s\n' "${AI_STACK_PROFILE}"
  printf '\n== Modèles Ollama installés (NON inclus dans l'\''archive) ==\n'
  OLLAMA_HOST="${OLLAMA_HOST}" ollama list 2>/dev/null || printf '(Ollama arrêté)\n'
  printf '\n== Images de conteneurs épinglées ==\n'
  grep -E '^[A-Z_]+_IMAGE=' "${AI_STACK_ROOT}/.env" || true
  #  Une archive doit dire ce qu'elle NE contient PAS : c'est l'information
  #  qui manque le jour de la restauration, quand on cherche un fichier qui
  #  n'y a jamais été.
  printf '\n== Données volontairement HORS archive ==\n'
  printf '%s\n' "${BACKUP_EXCLUDE_DATA:-(non déclaré)}"
  printf '\n== Contenu ==\n'
  du -sh "${DEST}"/* 2>/dev/null || true
} > "${DEST}/MANIFESTE.txt"
ais_ok "Manifeste écrit"

# -----------------------------------------------------------------------------
#  5. ARCHIVAGE
# -----------------------------------------------------------------------------
ais_header "Compression"
tar -czf "${ARCHIVE}" -C "${AI_STACK_BACKUPS}" "$(basename "${DEST}")"

# L'archive contient .env, donc des secrets en clair : permissions
# restrictives obligatoires. (umask 077 en tête les a déjà posées ; ceci est
# la ceinture par-dessus les bretelles.)
chmod 600 "${ARCHIVE}"

#  ⚠ ON RELIT L'ARCHIVE AVANT DE SUPPRIMER LA SOURCE.
#    Une sauvegarde qu'on n'a jamais ouverte n'est pas une sauvegarde : c'est
#    un fichier dont on espère quelque chose. `tar -tzf` la décompresse
#    intégralement en mémoire sans rien écrire — c'est le contrôle le moins
#    cher et le plus utile de tout ce script. Il attrape la troncature par
#    disque plein, la corruption gzip, et le cas où tar a « réussi » sur une
#    arborescence en cours de modification.
#
#    ORDRE VOLONTAIRE : la vérification précède `rm -rf ${DEST}`. Si l'archive
#    est illisible, la copie non compressée est encore là, et on le dit.
#    L'ancien code supprimait la source d'abord, ce qui transformait une
#    archive corrompue en perte sèche.
ais_info "Vérification de l'archive…"
if tar -tzf "${ARCHIVE}" >/dev/null 2>&1; then
  entries="$(tar -tzf "${ARCHIVE}" 2>/dev/null | wc -l | tr -d " ")"
  ais_ok "Archive relue sans erreur : ${entries} entrées"
  rm -rf "${DEST}"
else
  ais_error "L'ARCHIVE EST ILLISIBLE — elle ne serait restaurable en rien.
       La copie non compressée est CONSERVÉE ici :
           ${DEST}
       Causes usuelles : disque plein pendant la compression, fichier modifié
       en cours d\'archivage. Vérifiez l\'espace (df -h) puis relancez."
  exit 1
fi
ais_ok "Archive : ${ARCHIVE}  ($(du -h "${ARCHIVE}" | cut -f1))"

# -----------------------------------------------------------------------------
#  6. RÉTENTION
# -----------------------------------------------------------------------------
ais_header "Rétention"
count="$(find "${AI_STACK_BACKUPS}" -maxdepth 1 -name 'ai-stack-*.tar.gz' | wc -l | tr -d ' ')"
if [ "${count}" -gt "${BACKUP_RETENTION_COUNT}" ]; then
  to_remove=$(( count - BACKUP_RETENTION_COUNT ))
  ais_info "Suppression des ${to_remove} archive(s) la/les plus ancienne(s)"
  find "${AI_STACK_BACKUPS}" -maxdepth 1 -name 'ai-stack-*.tar.gz' \
    -exec ls -t {} + | tail -n "${to_remove}" | while IFS= read -r old; do
      rm -f "${old}"
      ais_debug "  supprimée : $(basename "${old}")"
    done
fi
#  On annonce ce qu'on a COMPTÉ, pas ce qu'on visait : si la rétention a
#  échoué (droits, disque), afficher le nombre voulu ferait croire au ménage.
remaining="$(find "${AI_STACK_BACKUPS}" -maxdepth 1 -name 'ai-stack-*.tar.gz' | wc -l | tr -d ' ')"
ais_ok "${remaining} archive(s) présente(s) (rétention visée : ${BACKUP_RETENTION_COUNT})"

# -----------------------------------------------------------------------------
#  7. VERDICT
# -----------------------------------------------------------------------------
#  ⚠ « SAUVEGARDE TERMINÉE » S'AFFICHAIT DANS TOUS LES CAS.
#    Les échecs partiels — dump SQL raté, copie refusée, données applicatives
#    incomplètes — n'étaient que des `ais_warn` défilant au milieu d'une sortie
#    verbeuse, suivis d'un encadré affirmatif et d'un code de sortie 0. Une
#    sauvegarde planifiée par launchd, dont personne ne lit la sortie, réussit
#    ainsi tous les jours pendant des mois — et le jour de la restauration on
#    découvre qu'il manquait la seule partie qui comptait.
#
#    Le code de sortie compte autant que le message : c'est lui que launchd
#    enregistre, et lui seul qui permet à `ai-manager.sh doctor` ou à une
#    supervision de distinguer les deux situations.
if [ "${backup_warnings}" -gt 0 ]; then
  ais_error "SAUVEGARDE INCOMPLÈTE — ${backup_warnings} anomalie(s) ci-dessus.
       L'archive existe et elle est relisible, mais elle NE CONTIENT PAS tout
       ce qui était demandé. Lisez les lignes ERROR plus haut avant de
       compter dessus pour une restauration.
       Archive : ${ARCHIVE}"
  exit 1
fi

cat <<AIDE

  SAUVEGARDE TERMINÉE : ${ARCHIVE}

  ⚠ CETTE ARCHIVE CONTIENT .env, DONC TOUS VOS SECRETS EN CLAIR.
    Copiez-la hors de la machine et chiffrez-la, par exemple :
        gpg -c "${ARCHIVE}"

  RESTAURATION
      tar -xzf ${ARCHIVE} -C /tmp
      # copier conf/, compose/, .env… vers la nouvelle racine, puis :
      docker exec -i ${AI_STACK_PROJECT}-postgres \\
        psql -U ${POSTGRES_USER} -d ${POSTGRES_DB} < /tmp/.../litellm-*.sql
      ai-manager.sh start all

  Les poids de modèles ne sont pas dans l'archive : après restauration,
      ai-manager.sh models pull <chaque modèle listé dans MANIFESTE.txt>

AIDE

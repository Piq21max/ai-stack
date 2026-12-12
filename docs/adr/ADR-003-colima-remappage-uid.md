# ADR-003 — Colima ne remappe pas les UID : conséquences sur les montages liés

- **Statut** : accepté, avec mitigation détectable
- **Date** : 2026-09-03
- **Portée** : `compose/compose.yml`, `scripts/00-bootstrap.sh`, `ai-manager.sh doctor storage`
- **Dépend de** : ARCHITECTURE.md §2.1–2.2 (choix de Colima contre Docker Desktop)
  *(corrigé : cette ligne renvoyait à l'ADR-001, qui traite du sort d'Open WebUI
  Pipelines et non du choix du moteur de conteneurs. Une référence croisée fausse
  envoie le lecteur vers un document sans rapport et lui fait douter du reste.)*

## Contexte

Le choix de Colima (ADR-001) était dicté par la licence et le coût : Docker
Desktop impose une souscription payante au-delà d'un certain seuil d'entreprise,
Colima est sous Apache 2.0. Ce choix a un prix technique, et ce prix se paie à un
endroit précis qu'il faut nommer.

**Docker Desktop remappe les UID sur les montages liés. Colima ne le fait pas.**

Le partage de fichiers de Docker Desktop (osxfs, puis gRPC-FUSE, puis VirtioFS
avec sa couche de traduction) intercepte les opérations et les réattribue à
l'utilisateur macOS, quel que soit l'UID sous lequel tourne le conteneur. C'est
la raison pour laquelle `docker run -v $PWD:/data postgres` « marche tout seul »
sous Docker Desktop, et c'est aussi la raison pour laquelle presque personne ne
sait que le problème existe.

Colima, via Lima et virtiofs, laisse passer les UID. Or les six services à état
de cette stack écrivent dans des répertoires de l'hôte montés en bind, et
chacun tourne sous un UID différent :

| Service | UID:GID dans l'image | Répertoire hôte |
|---|---|---|
| postgres | `999:999` | `data/postgres` |
| qdrant | `1000:1000` | `data/qdrant` |
| valkey *(redis jusqu'en v1.7)* | `999:1000` | `data/valkey` |
| n8n | `1000:1000` (`node`) | `data/n8n` |
| anythingllm | `1000:1000` | `data/anythingllm/*` |
| open-webui | `0:0` (root) | `data/openwebui` |

Côté macOS, ces répertoires appartiennent au compte de l'utilisateur — UID 501
sur une installation standard. Aucun ne correspond.

## Pourquoi ce n'est pas un simple problème de droits

Le symptôme ne ressemble pas à sa cause, et c'est ce qui rend l'incident coûteux :

- **PostgreSQL** refuse de démarrer et se plaint de son répertoire de données
  (`data directory has wrong ownership`) — message clair, mais qui oriente vers
  une correction locale plutôt que vers la cause systémique ;
- **Qdrant** démarre normalement, passe son healthcheck, et échoue à la
  **première écriture** — c'est-à-dire à la première ingestion de document, bien
  après l'installation, quand plus personne ne fait le lien ;
- **n8n** perd ses workflows à chaque redémarrage, sans erreur : il écrit dans
  une couche éphémère du conteneur ;
- **Open WebUI** tourne en root et ne voit rien du problème — ce qui achève de
  brouiller le diagnostic, puisqu'un des six services fonctionne.

Trois symptômes différents, une seule cause. Et `docker ps` peut afficher
`healthy` entre-temps : le healthcheck de Qdrant interroge son API, pas son
disque.

## Options examinées

| Option | Ce qu'elle coûte | Retenue |
|---|---|---|
| **A. Volumes nommés** au lieu de bind | Les données vivent dans la VM Colima. Plus de sauvegarde par simple copie de `data/`, plus d'inspection au Finder, et `colima delete` détruit tout. Contredit le principe de l'arborescence unique et explicite. | non |
| **B. Directive `user:` forçant l'UID hôte** | Fonctionne pour Qdrant et n8n. PostgreSQL refuse : son point d'entrée exige de pouvoir `chown` son répertoire de données. Redis et AnythingLLM sont inégaux selon les versions. Une solution qui marche pour quatre services sur six est une solution qu'il faudra maintenir service par service à chaque montée de version. | non |
| **C. `chown` des répertoires aux UID attendus** au bootstrap | Exige `sudo`, et fige les UID : une image qui change d'UID à une montée de version casse silencieusement. Rend en outre les données illisibles depuis le Finder sans `sudo`. | non, en première intention |
| **D. Détecter et guider** | Ne corrige rien automatiquement, mais transforme une panne à trois visages en un diagnostic nommé, avec la commande de remède. | **oui** |

## Décision

**On ne corrige pas à l'aveugle : on détecte.**

`ai-manager.sh doctor storage` — inclus dans `doctor all` — fait écrire
réellement chaque conteneur à état dans son montage lié :

```bash
docker exec <conteneur> sh -c "touch <montage>/.probe && rm -f <montage>/.probe"
```

Le contrôle porte sur **ce qui compte** — le conteneur peut-il écrire ? — et non
sur une approximation comme la comparaison des UID, qui donnerait des faux
positifs sur les images tournant en root et des faux négatifs sur les montages
en lecture seule.

En cas d'échec, le message nomme la cause, la distingue explicitement du
comportement de Docker Desktop, et affiche la commande `chown` exacte pour le
service concerné.

### Pourquoi la détection plutôt que la correction

Trois raisons, dans cet ordre :

1. **On ne peut pas tester Colima depuis l'environnement de conception.** Écrire
   un `chown` non testé qui s'exécute avec `sudo` sur les répertoires de données
   de l'utilisateur serait exactement le genre de correctif qui aggrave la
   panne qu'il prétend régler.
2. **Le comportement dépend de la version de Colima, de Lima et du type de
   montage.** `virtiofs`, `sshfs` et `9p` ne se comportent pas identiquement, et
   Lima fait évoluer son mappage. Un correctif figé vieillit mal ; une sonde qui
   teste l'écriture réelle reste juste quelles que soient les versions.
3. **Conformément à ADR-005**, un contrôle doit pouvoir échouer. Celui-ci
   échoue par construction quand le problème est présent, et il refuse de
   prétendre avoir vérifié quand le runtime est éteint — il le dit.

## Conséquences

**Positives** — la panne est nommée avant d'être subie, et le remède est affiché
avec le diagnostic. Le principe de l'arborescence unique et explicite est
préservé : `data/` reste inspectable et sauvegardable par simple copie.

**Négatives** — la première installation peut exiger une intervention manuelle
avec `sudo`. C'est un coût réel, assumé : il est payé une fois, il est guidé, et
il est la contrepartie directe du choix de ne pas dépendre d'un logiciel sous
licence propriétaire.

**Ce qui reste ouvert** — si Colima venait à proposer un remappage d'UID
configurable, l'option A ou B redeviendrait préférable. La sonde resterait utile
en tout état de cause : elle vérifie une propriété, pas une implémentation.

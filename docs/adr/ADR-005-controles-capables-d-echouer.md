# ADR-005 — Tout contrôle doit pouvoir échouer

- **Statut** : accepté
- **Date** : 2026-08-28 · **révisé** : 2026-09-03 (relecture du scénario B)
- **Portée** : `ai-manager.sh doctor`, `verify-coherence.py`, healthchecks Compose, hooks LiteLLM
- **Remplace** : rien — formalise une règle appliquée rétroactivement à toute la stack

## Contexte

La relecture ligne à ligne des 18 000 lignes du scénario A a fait apparaître un
défaut qui n'est pas un bogue isolé mais un **motif**. Sur les quarante défauts
confirmés à l'époque, **vingt et un** appartenaient à la même famille :

> un contrôle, un message ou un indicateur qui affirme une garantie que le code
> ne fournit pas — et qui, structurellement, ne peut pas s'en apercevoir.

La relecture du scénario B, conduite ensuite, a confirmé le motif au lieu de le
démentir : ses deux dernières unités ont produit **dix-sept défauts**, dont
**quinze** de cette même famille. La proportion ne baisse pas d'une relecture à
l'autre — c'est le principal enseignement de cette révision.

Ces défauts ont une signature commune, et c'est elle qui les rend dangereux :

| | Bogue ordinaire | Défaut de cette famille |
|---|---|---|
| Symptôme | erreur, trace, code de retour | **aucun** |
| Voyants | rouges | **verts** |
| Découverte | immédiate | facture, disque plein, qualité qui glisse |
| Imputation | directe | *jamais au bon coupable* |

Le coût réel n'est pas la panne : c'est que le diagnostic **oriente vers une
fausse piste**. On soupçonne le modèle, on change de fournisseur, on élargit la
fenêtre — pendant que la cause dort dans un contrôle qui affiche « OK ».

## Inventaire — scénario A (les vingt et un d'origine)

| # | Contrôle | Pourquoi il ne pouvait pas échouer |
|---|---|---|
| 1 | `doctor` portée inconnue | aucun bloc exécuté, `failures=0`, verdict « aucun problème », sortie 0 |
| 2 | `cloud test` | un repli local renvoie un 200 parfaitement valide |
| 3 | prix manquant (a) | les déploiements sans `model_info` étaient sautés |
| 4 | prix manquant (b) | `0.0` était accepté comme un prix déclaré |
| 5 | `doctor bus` dépendances | bloc placé dans le `else` d'un `if ais_has jq` qui utilisait jq |
| 6 | `secrets show` | affichait la présence de la clé, jamais sa validité |
| 7 | `doctor cloud` | `grep` non gardé : zéro résultat lu comme zéro problème |
| 8 | healthcheck `ai-bus` | n'interrogeait que son propre `localhost` |
| 9 | `context show` garde-fou | conversion ÷4 à l'affichage, ×3,2 à l'écriture : l'alerte exigeait 4×fenêtre quand la commande n'écrivait jamais plus de 3,2×fenêtre |
| 10 | compteur de troncatures | `grep -c context-guard` additionnait les troncatures **et** les erreurs avalées : l'indicateur culminait quand la protection avait disparu |
| 11 | `logs purge` | trois seuils non validés + `2>/dev/null` : purge nulle, « Purge terminée » |
| 12 | `keys bootstrap` | `ais_create_key` n'émettait qu'un `ais_warn` : cinq échecs, sortie 0, « Clés virtuelles en place » |
| 13 | écritures `.env` | `sed` sort en 0 quand son motif ne correspond à rien : « enregistré » sans écriture |
| 14 | `newsyslog -n` (simulation) | sortie affichée mais jamais LUE ; et `\| head` remplaçait le code de retour par celui de `head` |
| 15 | bornes de journaux | `grep -q max-size` réussissait grâce à l'ancre YAML, même avec sept services sur huit débranchés |
| 16 | plists launchd | aucun ne posait `AI_STACK_ASSUME_YES`, alors que `common.sh` affirmait « les plists livrés le font » |
| 17 | récapitulatif launchd | `launchctl list \| grep com.aistack` : un agent chargé sur six suffisait à afficher une liste |
| 18 | agents non chargés | `ais_warn` puis sortie 0 — un agent absent ne produit aucune erreur, seulement une absence |
| 19 | `backup.sh` verdict | « SAUVEGARDE TERMINÉE » quels que soient les échecs partiels ; archive jamais relue |
| 20 | `pg_dump` raté | la redirection créait le fichier avant l'échec : un dump vide restait dans l'archive, et la procédure de restauration disait de le passer à `psql` |
| 21 | relais `socat` | « Relais actif (PID $!) » affiché sur la seule foi du `&`, sans vérifier que le port écoute |

Trois de ces contrôles ne pouvaient pas échouer sur des fonctions que le cahier
des charges exigeait explicitement : la stratégie stricte anti-explosion des
journaux (n°11, 14, 15) et l'accès distant Zero-Trust (n°21). C'est la
signature du motif : il se loge de préférence là où la garantie est écrite
quelque part, parce qu'une garantie écrite dispense de la vérifier.

Le cas n°10 mérite d'être lu deux fois. Le jour où le garde-fou devient inerte
— une faute d'import suffit, son point d'entrée avale toute exception pour ne
jamais casser les cinq clients — il émet **une ligne d'erreur par requête**.
Le compteur explosait, et la commande conseillait d'élargir la fenêtre.
*L'indicateur atteignait son maximum au moment précis où la protection
n'existait plus.*

## Inventaire — scénario B (2026-09-03)

Les mêmes lunettes, appliquées aux ~800 lignes du scénario B et au code partagé
qu'elles touchent. Trois enseignements nouveaux en sont sortis.

### 1. Une comparaison de chaîne ne peut pas refuser

`AI_STACK_UI` était comparée à `"librechat"` en **trois** endroits :
`ais_compose`, `doctor all` et `backup.sh`. Chacun traitait donc toute autre
valeur comme le scénario A, **en silence**. Une faute de casse — `LibreChat`,
le nom que le produit se donne — suffisait à produire :

- des conteneurs de B invisibles pour `logs`, `ps` et `restart` ;
- un `doctor all` **vert** qui n'avait exécuté aucun contrôle de B ;
- et surtout une **sauvegarde annoncée réussie sans `mongodump`**, c'est-à-dire
  sans une seule conversation LibreChat — absence qui ne se découvre qu'à la
  restauration.

Le fautif n'est pas la faute de frappe : c'est d'avoir eu **trois
interprétations au lieu d'une seule capable de refuser**. Correction :
`ais_ui_profile` / `ais_ui_is_b` dans `common.sh`, uniques, qui sortent en 78
sur une valeur inconnue. Contrôle **27**.

### 2. Un contrôle qui lit du texte n'atteste que d'un mot

La première version du contrôle 27 cherchait la chaîne `ais_die 78` dans le
corps de la fonction. Le test négatif l'a prise en défaut : déplacer ce
`ais_die` sur une branche **inatteignable** laissait la chaîne en place et le
contrôle vert, alors que la fonction acceptait désormais n'importe quoi.

> **Règle ajoutée : on éprouve un comportement en l'exécutant.** Les cinq
> contrôles nés de cette relecture (27 à 31) lancent réellement la commande —
> `ais_ui_profile` avec une valeur invalide, `status` sous les deux scénarios,
> `secrets init` sur une racine sans `.env` — au lieu de relire le fichier qui
> est censé la décrire.

Trois défauts ne se voyaient d'aucune autre façon :

| Défaut | Ce qu'il produisait |
|---|---|
| `status` posait son message de repli **avant** le `case` | tout service **arrêté** affichait « type « container » non géré — corrigez le catalogue » : un diagnostic faux, accusant le catalogue, dans l'état le plus courant de la stack |
| `status` avait sa liste de conteneurs figée sur A | en B, LibreChat, MongoDB et la façade MCP n'apparaissaient **nulle part**, et `open-webui ARRÊTÉ` se lisait comme une panne |
| « Chat quotidien » lisait `OPENWEBUI_PORT` | en B, l'URL affichée mène à un port où **rien n'écoute** — et c'est la ligne qu'on copie-colle |

### 3. Le vérificateur n'est pas immunisé contre son propre sujet

Trois défauts de la même famille ont été trouvés **dans `verify-coherence.py`
lui-même** :

- le contrôle 19 nommait `env` sa variable locale de plist et **écrasait** le
  dictionnaire global construit depuis `.env.example`. Tout contrôle ultérieur
  lisant `env` comparait donc aux variables d'un plist. Symptôme observé : un
  **silence** (« aucun montage détecté »), pas une erreur ;
- le contrôle 2 annonçait « 0 alias, tous déclarés » **en vert** quand son
  analyse ne trouvait rien. Une liste vide ne veut pas dire « aucun alias » :
  elle veut dire que l'analyse a cessé de fonctionner ;
- le contrôle 23 portait ses quatre paires d'ancres **en dur** : une cinquième
  politique n'aurait jamais été comparée, et le contrôle serait resté vert en
  couvrant quatre cas sur cinq.

D'où le contrôle **28**, qui compare l'en-tête du script à ce qu'il exécute
vraiment, et les nombres annoncés dans **toute** la documentation aux nombres
réels. Il a immédiatement trouvé sept passages annonçant « vingt-deux
contrôles » pour trente et un exécutés — dont l'aide en ligne du CLI, qui en
annonçait quinze.

### Les autres

| # | Défaut | Contrôle |
|---|---|---|
| B-1 | `secrets init` mourait sur `AI_STACK_CONF: unbound variable` sur une machine **neuve**, après avoir généré les 21 secrets et **avant** de substituer `__SEARXNG_SECRET__` — ce littéral restait le secret réel de SearXNG | **30** |
| B-2 | `restart librechat` répondait « Cible inconnue » alors que `start` et `stop` l'acceptaient : une troisième liste écrite à la main | **8** étendu |
| B-3 | trois montages de données (`data/redis`, `data/meilisearch`, `sandbox`) hors sauvegarde, sans que rien ne distingue « écarté sciemment » d'« oublié » | **31** |
| B-4 | `verify-scenario-b.sh` §5 : `mongodump \| head -c \| wc -c \| grep -qv '^0$'` — SIGPIPE sous `pipefail` faisait échouer le contrôle dans le cas **normal**, et le `wc` de macOS (aligné à droite) le faisait réussir sur un dump **vide** | réécrit |
| B-5 | second argument de `doctor` non validé : `doctor librechat --dep` était accepté sans un mot, les vérifications de machine réelle ne tournaient pas, le verdict restait vert | validation ajoutée |
| B-6 | `<<: *ancre` ne fusionne pas `environment` : les quatre services de B avaient perdu `TZ` | **26** |
| B-7 | trois épinglages **inventés** (`fastmcp~=2.11` pour un paquet en 4.x, `httpx` au lieu de `httpx2`, `version: 1.2.8` de `librechat.yaml`) | **25** + `--deep` |

## Décision

**Aucun contrôle n'entre dans la stack sans qu'on ait démontré qu'il échoue.**

Concrètement, **cinq** règles — la cinquième ajoutée par la relecture de B :

1. **Test négatif obligatoire.** On réintroduit le défaut, on vérifie que le
   contrôle passe au rouge et que le code de retour est non nul. Un contrôle
   qu'on n'a jamais vu échouer n'est pas un contrôle, c'est une décoration.

2. **Le code de retour prime sur le contenu.** On juge sur le code HTTP, le
   code de sortie, la comparaison d'une valeur relue — jamais sur la présence
   d'une sous-chaîne dans une réponse.

3. **L'absence de donnée n'est pas un succès.** « lsof absent », « aucun
   journal », « aucune ligne modifiée » se disent explicitement. Une section
   vide se lit comme « rien à signaler » alors qu'elle signifie « je n'ai pas
   regardé ». *Corollaire ajouté :* zéro élément analysé n'est jamais « tout
   est conforme » — c'est un échec d'analyse, et il se dit.

4. **Le message ne promet que ce que la commande a regardé.** `lsof` sans
   privilèges ne voit que les processus de l'utilisateur courant : le message
   le dit, et indique comment élargir.

5. **On éprouve un comportement en l'exécutant, pas en le relisant.** Chercher
   une chaîne dans un fichier atteste de la présence d'un mot, jamais d'un
   comportement — démontré par un test négatif qui a berné la version textuelle
   du contrôle 27. Quand la commande peut être lancée dans une racine
   temporaire, elle l'est.

## Mise en œuvre

- `scripts/verify-coherence.py` — **33 contrôles**, proxy éteint, confrontant
  les quatre sources de vérité plus la superposition du scénario B. Chacun est
  né d'un défaut réel ; chacun a été vu échouer. Exposé par
  `ai-manager.sh doctor config`.
- `scripts/test-context-guard.py` — **22 tests** de non-régression du seul
  composant qui réécrit les requêtes. Tourne sans proxy, sans clé, sans réseau
  (doublure de `CustomLogger`) : un test qui exige que la stack tourne n'est
  jamais lancé au moment où il servirait. Exposé par `doctor guard`.
- `scripts/verify-scenario-b.sh` — les **cinq** vérifications qui exigent la
  machine réelle (registres, PyPI, démon Docker). Exposé par
  `doctor librechat --deep`. Elles ne peuvent pas être simulées : c'est
  précisément là qu'ont été trouvés les trois épinglages inventés.
- Contrôle n°16 : `bash -n` + `shellcheck -S style` sur les 17 scripts.
  **Le niveau `style` n'est pas un excès de zèle** — des antiquotes dans un
  message français (`SC2006`, classé « style », muet en `warning`) exécutent la
  commande citée ; une apostrophe dans un `${VAR:-défaut}` ouvre une chaîne
  simple jusqu'à la prochaine apostrophe. Ce contrôle a attrapé sa cible
  **cinq fois pendant sa propre rédaction et celle du scénario B**.

  > **Une liste d'exceptions vieillit toute seule.** Repris sur une machine à
  > jour, ce contrôle est passé au ROUGE sur du code **inchangé** : shellcheck
  > 0.11 a introduit `SC2329` (« cette fonction n'est jamais invoquée »), qui
  > frappe `cleanup()` dans `run-agent.sh` — posée par `trap`, donc invisible
  > à l'analyse statique, exactement comme `SC2317`. C'est le comportement
  > voulu : un analyseur qui apprend un motif nouveau doit faire échouer.
  >
  > La correction facile aurait été d'ajouter `SC2329` à la liste `TOLERE`.
  > **Elle aurait rendu le contrôle aveugle à une vraie fonction morte**, qui
  > est précisément ce que ce code sait trouver — on aurait acheté le vert en
  > vendant la couverture, c'est-à-dire fabriqué un défaut de la famille que
  > cet ADR combat. L'exception est donc **conditionnelle** : `SC2329` n'est
  > toléré que si la fonction visée est posée par un `trap` du même fichier.
  >
  > Le test négatif a d'abord échoué, et c'est instructif : ajouter une
  > fonction morte à un autre script ne déclenchait rien — shellcheck
  > n'émet `SC2329` que lorsqu'il est certain, et se tait dès qu'un script
  > invoque quoi que ce soit indirectement. Le sabotage qui éprouve vraiment
  > l'exception est de **retirer le `trap`** de la fonction déjà signalée.
  > Un test négatif qui ne déclenche pas le contrôle ne prouve rien du tout.

- Contrôle n°17 : toute variable lue par un script existe dans `.env.example`.
- Contrôle n°20 : **résolution des noms Python**. Le défaut du `import`
  manquant s'est produit DEUX fois — `json` dans `context_guard.py`, `time`
  dans `run_crew.py` — et `py_compile` passait au vert dans les deux cas.
- Contrôles n°27 à 31 : les cinq contrôles **comportementaux**. Ils lancent la
  commande dans une racine temporaire (lien symbolique vers `bin/`, `.env`
  fabriqué depuis le modèle) plutôt que de relire le code qui la décrit.
  ⚠ `conf/` y est **copié** et non lié : `secrets init` réécrit
  `conf/searxng/settings.yml`, et un lien symbolique aurait fait écrire le
  contrôle dans le dépôt lui-même. Constaté en l'écrivant — le dépôt a dû être
  restauré.
- Contrôle n°33 : **une liste Markdown collée au paragraphe qui la précède**.
  Signalé par l'utilisateur — « j'ai un bug d'affichage » — et invisible à la
  relecture : le `.md` se lit parfaitement dans un éditeur, mais six listes
  d'ADR-001 et ADR-002 s'affichaient en tirets bruts une fois rendues. Le
  défaut n'existe que **chez le lecteur**, jamais chez l'auteur. Le contrôle
  applique la règle n°5 : quand la bibliothèque `markdown` est là, il **rend**
  le fichier et regarde si la puce atterrit dans un `<li>` ou dans un `<p>`.
  Sinon il analyse la source **et le dit** — un repli muet aurait fait de lui
  une décoration.

### Une correction structurelle plutôt que ponctuelle

Quatre fonctions remplacent des idiomes recopiés à la main, chacun porteur du
même angle mort :

- `ais_sed_inplace` / `ais_set_env_var` — huit copies d'un `sed -i` portable
  qui ne vérifiait jamais avoir écrit quoi que ce soit. La nouvelle relit la
  valeur après écriture, échappe `&` et `\`, préserve l'inode (donc le mode
  600 de `.env`) et signale les clés en double.
- `ais_wait_for_service` — les six scripts de démarrage attendaient un port
  sans jamais vérifier que le processus vivait encore. Cumulé : **quinze
  minutes** d'attente possible pour des processus morts à la deuxième seconde.
- `ais_ui_profile` / `ais_ui_is_b` — les trois comparaisons de chaîne décrites
  plus haut, remplacées par un point de décision unique **capable de refuser**.
  ⚠ Sa première version appelait `ais_ui_profile` dans une **substitution de
  commande** : `ais_die` y fait `exit`, qui ne tue que le sous-shell.
  L'appelant repartait donc en scénario A **après** avoir affiché l'erreur,
  code de sortie 0 — pire que le défaut d'origine. Vu en le testant.

## Conséquences

**Positives** — les trente-huit défauts de cette famille sont couverts par un
contrôle qu'on a vu échouer. La régression coûte une commande
(`doctor config`), pas une facture. Le contrôle n°28 a immédiatement trouvé
sept annonces périmées, dont l'aide en ligne du CLI ; le contrôle n°16 a
attrapé sa cible cinq fois pendant sa propre rédaction.

**Négatives** — `doctor config` dure plus longtemps : il lance les 22 tests du
garde-fou et exécute réellement `status` (deux fois) et `secrets init` dans des
racines temporaires. C'est le prix de la règle n°5, et il est assumé : quelques
secondes contre une classe entière de pannes muettes. La liste `TOLERE` de
shellcheck reste une dette : chaque code y est justifié par écrit, faute de quoi
elle redevient une passoire.

**Ce que cela ne couvre pas** — ces contrôles vérifient la **cohérence interne**,
la **logique** et, depuis la révision, le **comportement local**. Ils ne
vérifient pas le contrat avec l'amont : si LiteLLM change la signature attendue
d'un callback, seuls le démarrage réel du proxy et `doctor llm` le verront. Ils
n'atteignent pas non plus ce qui exige un registre ou PyPI —
`doctor librechat --deep` existe pour cela, et **tant qu'il n'a pas été passé
sur le Mac, cinq points du scénario B restent écrits sans avoir été exécutés**.

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# =============================================================================
#  ai-stack — CONTRÔLE DE COHÉRENCE HORS LIGNE
#  Fichier : ~/ai-stack/scripts/verify-coherence.py
#  Appel   : ai-manager.sh doctor config
# =============================================================================
#
#  À QUOI SERT CE FICHIER
#  ----------------------
#  `doctor` interroge des services VIVANTS : il faut que la stack tourne, et il
#  ne voit que ce que les services veulent bien dire. Ce script fait l'inverse :
#  il lit les FICHIERS, proxy éteint, et vérifie que les quatre sources de
#  vérité racontent la même histoire —
#      .env.example   ·   config.yaml   ·   compose.yml   ·   ai-manager.sh
#  auxquelles s'ajoutent, quand le scénario B est livré, la superposition
#  compose.librechat.yml et conf/librechat/librechat.yaml.
#
#  C'est le moment où l'on veut savoir qu'un prix manque : en éditant la
#  configuration, pas après avoir laissé passer les premiers appels facturés.
#
#  POURQUOI CHAQUE CONTRÔLE EXISTE
#  -------------------------------
#  Aucun n'est théorique. Les TRENTE-CINQ (35) sont nés d'un défaut RÉEL trouvé
#  dans ce projet, et chacun aurait empêché sa livraison :
#
#  Le nombre entre parenthèses ci-dessus n'est pas décoratif : le contrôle 28
#  le relit et le compare aux contrôles réellement exécutés.
#
#   1  Cohérence budgétaire       plafond de clé ≠ somme de ses enveloppes
#   2  Alias distribués           une clé recevait un alias inexistant
#   3  Enveloppes ↔ alias         une enveloppe sur un alias non accordé
#   4  Variables référencées      `os.environ/` pointant vers le vide
#   5  Prix déclarés              ⭐ sans prix, LiteLLM compte 0 → budget illimité
#   6  Groupes et poids           `weight` ignoré par la stratégie de routage
#   7  Plafond de sortie          un cloud sans `max_tokens` n'est borné par rien
#   8  Symétrie start/stop        `restart native` éteignait sans rallumer
#   9  Réseaux des conteneurs     ⭐ ai-bus n'était sur AUCUN réseau, tout vert
#  10  Champs réservés            `base_model` détourné → recherche tarifaire KO
#  11  Typage numérique           `max_tokens: os.environ/…` livre une CHAÎNE
#  12  MLX palier gratuit         le seul moteur local survivant n'était jamais tenté
#  13  Replis budgétaires         dégradation vers un alias refusé par la clé
#  14  Callback chargeable        ⭐ préfixe `hooks.` absent → garde-fou inexistant
#  15  Seuil du garde-fou         trois coefficients divergents (3,2 / 4 / 4)
#  16  Syntaxe et lint Bash       antiquotes dans un message = exécution de commande
#  17  Variables ↔ .env.example   réglage documenté que personne ne lit
#  18  Bornes de journaux         `grep -q max-size` réussissait grâce à l'ancre YAML
#  19  Autorisation launchd       aucun plist ne posait AI_STACK_ASSUME_YES
#  20  Noms Python résolus        ⭐ `import` manquant, invisible à py_compile
#  21  Gabarit newsyslog          count et size en dur, variables .env ignorées
#  22  Réglages du bus            lus par app.py, jamais transmis par compose.yml
#  23  Ancres de la superposition  une ancre YAML ne traverse pas les fichiers
#  24  Variables de librechat.yaml substituées à VIDE, sans avertissement
#  25  Imports ↔ requirements     `import httpx` avec `httpx2` épinglé
#  26  Fuseau horaire            `<<:` ne fusionne pas `environment` : TZ perdu
#  27  Scénario interprété 1 fois ⭐ trois comparaisons de chaîne d'AI_STACK_UI :
#                                 une faute de casse retirait MongoDB du backup
#  28  Cet en-tête ↔ le script    l'inventaire ci-dessus avait déjà dérivé
#  29  Tableau de bord exécuté   ⭐ `status` accusait le catalogue, ignorait
#                                 le scénario B et donnait un port mort
#  30  Premier lancement          ⭐ `secrets init` mourait avant de
#                                 substituer le secret de SearXNG
#  31  Décision de sauvegarde     trois montages hors sauvegarde, sans que
#                                 rien ne distingue écarté d'oublié
#  32  Renvois vers les ADR       six ADR cités, zéro livré dans l'archive
#  33  Listes Markdown avalées   six listes d’ADR rendues en tirets bruts
#  34  Dépendances verrouillées  venvs sans version : LiteLLM piégé deux fois
#                                 sur PyPI en 2026, accès à toutes les clés
#  35  Variables retirées amont  ⭐ recherche web et embeddings d'AnythingLLM
#                                 éteints par des noms que plus rien ne lit
#
#  LES HUIT ⭐ SONT LA RAISON D'ÊTRE DU SCRIPT. Ce sont des pannes qui laissent
#  TOUS LES VOYANTS AU VERT : `docker ps` dit `healthy`, `ai-manager.sh status`
#  affiche des lignes vertes, et la stack se contente de ne pas faire son
#  travail — ou de facturer sans compter. Un contrôle qui ne peut pas échouer
#  ne garde rien ; ceux-ci échouent, et ils ont tous échoué au moins une fois.
#
#  CODE DE SORTIE
#  --------------
#      0  toutes les vérifications passent
#      1  au moins un écart — le détail est imprimé, cause par cause
#
#  Utilisable en pré-commit, en intégration continue, ou à la main après toute
#  modification de .env, config.yaml ou compose.yml.
#
#  ⚠ MAINTENIR CETTE LISTE À JOUR EN AJOUTANT UN CONTRÔLE.
#    Elle a elle-même dérivé — elle annonçait treize contrôles alors que le
#    script en exécutait vingt-deux. C'est le défaut que ce script passe son
#    temps à traquer ailleurs, et rien n'immunise un fichier contre son propre
#    sujet. D'où le contrôle 28, qui compare cet en-tête à ce que le script
#    exécute vraiment : la consigne ci-dessus n'était qu'une consigne, et une
#    consigne ne peut pas échouer.
# =============================================================================

#  `os` est importé ICI et non au milieu du fichier : `tous_les_services()`
#  l'utilise et est définie avant le contrôle 14, où l'import se trouvait. Cela
#  fonctionnait — Python résout les noms à l'APPEL, pas à la définition — mais
#  uniquement tant que le premier appel restait après l'import. Une
#  réorganisation des contrôles aurait suffi à produire un NameError. Ce fichier
#  traque exactement ce genre de dépendance implicite ailleurs (contrôle 20).
import io, os, re, subprocess, sys, yaml
ok=True
def bad(m):
    global ok; ok=False; print(u"  ✗ "+m)
def good(m): print(u"  ✓ "+m)

cfg = yaml.safe_load(io.open('conf/litellm/config.yaml',encoding='utf-8'))
aliases = sorted({m['model_name'] for m in cfg['model_list']})
local_aliases = {m['model_name'] for m in cfg['model_list']
                 if m.get('model_info',{}).get('ais_tier')=='local'}

# --- 1. env réel -------------------------------------------------------------
env = {}
out = subprocess.run(['bash','-c','set -a; . ./.env.example; set +a; env'],
                     capture_output=True, text=True).stdout
for l in out.splitlines():
    if '=' in l:
        k,v = l.split('=',1); env[k]=v

print(u"\n[1] Cohérence budgétaire")
profiles = {'CHAT':'chat','RAG':'rag','AGENT':'agent','AUTOMATION':'automation','BUS':'bus'}
total_caps = 0.0
for P,name in profiles.items():
    cap = float(env['LITELLM_BUDGET_'+P])
    envs = {k:float(v) for k,v in env.items() if k.startswith('BUDGET_%s_CLOUD_'%P)}
    ssum = round(sum(envs.values()),4)
    total_caps += cap
    if abs(ssum-cap) > 1e-9:
        bad(u"%-11s plafond %.1f $ ≠ somme des %d enveloppes %.1f $" % (name,cap,len(envs),ssum))
    else:
        good(u"%-11s plafond %.1f $ = somme de %d enveloppes" % (name,cap,len(envs)))
guard = float(env['LITELLM_GLOBAL_MAX_BUDGET'])
if total_caps >= guard:
    bad(u"somme des plafonds %.1f $ ≥ garde-fou %.1f $ (le garde-fou couperait en premier)" % (total_caps,guard))
else:
    good(u"somme des plafonds %.1f $ < garde-fou %.1f $ (marge %.1f $)" % (total_caps,guard,guard-total_caps))

# --- 2. alias distribués aux clés -------------------------------------------
print(u"\n[2] Alias distribués aux clés virtuelles")
sh = io.open('ai-manager.sh',encoding='utf-8').read()
block = sh[sh.index('bootstrap|init)'):sh.index('ais_ok "Clés virtuelles en place')]
declared = set(aliases)
for prof in profiles.values():
    m = re.search(r"ais_create_key %s [^\n]*\n\s+'([^']+)'" % prof, block)
    if not m: bad(u"profil %s introuvable dans keys bootstrap" % prof); continue
    given = re.findall(r'"([a-z0-9-]+)"', m.group(1))
    #  ⚠ ZÉRO ALIAS N'EST PAS « TOUS DÉCLARÉS ».
    #    Sans ce garde, une liste vide passait en VERT : `unknown` était vide,
    #    et le message annonçait « 0 alias, tous déclarés ». Or une liste vide
    #    ne signifie jamais que la clé n'accorde rien — elle signifie que
    #    l'analyse n'a rien trouvé, parce que la mise en forme de l'appel a
    #    changé. Le contrôle se serait donc tu au moment précis où il aurait
    #    cessé de vérifier quoi que ce soit.
    if not given:
        bad(u"%-11s aucun alias extrait de `ais_create_key` — ce n'est pas une "
            u"clé sans alias, c'est l'analyse qui a échoué : la mise en forme "
            u"de l'appel a changé et ce contrôle ne vérifie plus rien" % prof)
    elif [g for g in given if g not in declared]:
        bad(u"%-11s alias inexistants dans config.yaml : %s"
            % (prof, [g for g in given if g not in declared]))
    else:
        good(u"%-11s %d alias, tous déclarés" % (prof, len(given)))

# --- 3. enveloppes ↔ alias ---------------------------------------------------
print(u"\n[3] Chaque enveloppe porte sur un alias que la clé possède")
for prof in profiles.values():
    seg = block[block.index('ais_create_key %s ' % prof):]
    seg = seg[:seg.index('"${RPM_LIMIT_')]
    given = set(re.findall(r'"([a-z0-9-]+)"', seg.split('\n')[1]))
    budg  = set(re.findall(r'ais_model_budget (\S+)', seg))
    fbs   = re.findall(r'"(cloud-[a-z]+)":\s*\[([^\]]+)\]', seg)
    miss = budg - given
    if miss: bad(u"%-11s enveloppe sur un alias non accordé : %s" % (prof,miss))
    fbsrc = {a for a,_ in fbs}
    if fbsrc != budg:
        bad(u"%-11s enveloppes %s ≠ sources de budget_fallbacks %s" % (prof,sorted(budg),sorted(fbsrc)))
    else:
        bad_t=[]
        for a,t in fbs:
            for tgt in re.findall(r'"([a-z0-9-]+)"', t):
                if tgt not in local_aliases: bad_t.append((a,tgt))
        if bad_t: bad(u"%-11s repli budgétaire vers un modèle NON LOCAL : %s" % (prof,bad_t))
        else: good(u"%-11s %d enveloppes, %d replis, tous vers du local" % (prof,len(budg),len(fbs)))

# --- 4. variables ------------------------------------------------------------
print(u"\n[4] Variables référencées par config.yaml")
need = set(re.findall(r'os\.environ/([A-Z][A-Z0-9_]+)', io.open('conf/litellm/config.yaml',encoding='utf-8').read()))
need -= {'NOM','PRIX'}
missing = sorted(n for n in need if n not in env)
if missing: bad(u"absentes de .env.example : %s" % missing)
else: good(u"%d variables, toutes définies dans .env.example" % len(need))

# --- 5. prix -----------------------------------------------------------------
print(u"\n[5] Prix déclarés sur tout déploiement payant non-OpenRouter")
nop=[]
for m in cfg['model_list']:
    mi = m.get('model_info',{}) or {}
    if mi.get('ais_tier')!='cloud': continue
    tgt = str(m['litellm_params']['model']).replace('os.environ/','')
    resolved = env.get(tgt,tgt)
    if resolved.startswith('openrouter/'): continue
    if mi.get('input_cost_per_token') in (None,'') or mi.get('output_cost_per_token') in (None,''):
        nop.append((m['model_name'],resolved))
    elif not isinstance(mi['input_cost_per_token'], float):
        bad(u"%s : prix non numérique (%r)" % (m['model_name'], mi['input_cost_per_token']))
if nop: bad(u"sans prix (dépense comptée à 0) : %s" % nop)
else: good(u"tous les déploiements payants hors OpenRouter portent un prix numérique")

# --- 6. weights --------------------------------------------------------------
print(u"\n[6] Groupes de déploiements et poids")
from collections import defaultdict
grp=defaultdict(list)
for m in cfg['model_list']: grp[m['model_name']].append(m)
for a,ms in sorted(grp.items()):
    if len(ms)<2: continue
    ws=[m['litellm_params'].get('weight') for m in ms]
    if any(w is None for w in ws): bad(u"%-17s poids manquant : %s" % (a,ws))
    else: good(u"%-17s %d déploiements, poids %s" % (a,len(ms),ws))
if cfg['router_settings']['routing_strategy'] != 'simple-shuffle':
    bad(u"routing_strategy=%s : `weight` ne serait pas pris en compte" % cfg['router_settings']['routing_strategy'])
else:
    good(u"routing_strategy=simple-shuffle (seule stratégie qui honore `weight`)")

# --- 7. max_tokens -----------------------------------------------------------
print(u"\n[7] Plafond de sortie sur chaque déploiement payant")
nomax=[m['model_name'] for m in cfg['model_list']
       if (m.get('model_info',{}) or {}).get('ais_tier')=='cloud'
       and 'max_tokens' not in m['litellm_params']]
if nomax: bad(u"sans max_tokens : %s" % nomax)
else: good(u"tous les déploiements cloud portent un plafond de sortie")


# --- 8. symétrie des cibles start / stop / restart ---------------------------
print(u"\n[8] Symétrie des cibles start / stop / restart")
import re as _re
sh = io.open('ai-manager.sh', encoding='utf-8').read()
def targets(fn):
    blk = sh[sh.index("cmd_%s() {" % fn):]
    blk = blk[:blk.index("\n}\n")]
    body = blk[blk.index('case "${target}" in'):]
    out = set()
    for m in _re.finditer(r'^\s{4}([a-z0-9|\-\\\n\s]+?)\)', body, _re.M):
        for t in m.group(1).replace('\\', ' ').split('|'):
            t = t.strip()
            if t and t != '*':
                out.add(t)
    return out
st, sp = targets('start'), targets('stop')
only_stop = sorted(sp - st)
if only_stop:
    bad(u"cibles connues de `stop` mais PAS de `start` : %s "
        u"→ `restart` éteindrait sans rallumer" % only_stop)
else:
    good(u"aucune cible n'est arrêtable sans être démarrable (%d start, %d stop)"
         % (len(st), len(sp)))
#  ⚠ ET LA TROISIÈME LISTE : celle que `cmd_restart` valide à la main.
#    Le contrôle ne comparait que stop \ start. Les quatre services du
#    scénario B étaient donc démarrables ET arrêtables, mais `restart
#    librechat` répondait « Cible inconnue » : une troisième énumération
#    écrite à la main, oubliée à l'ajout du scénario B, et invisible ici.
rs = targets('restart')
_ni_restart = sorted((st & sp) - rs)
if _ni_restart:
    bad(u"cibles démarrables ET arrêtables mais REFUSÉES par `restart` : %s "
        u"→ l'utilisateur peut start et stop, jamais redémarrer" % _ni_restart)
else:
    good(u"`restart` accepte les %d cibles communes à `start` et `stop`" % len(st & sp))
_fantome = sorted(rs - (st | sp))
if _fantome:
    bad(u"cibles acceptées par `restart` mais inconnues de start/stop : %s" % _fantome)

rblk = sh[sh.index("cmd_restart() {"):]
rblk = rblk[:rblk.index("\n}\n")]
#  Retirer les COMMENTAIRES avant d'analyser : sans cela, un commentaire qui
#  cite `cmd_stop` pour expliquer l'ancien bug faisait croire au contrôle que
#  l'appel réel survenait avant la validation. Un vérificateur qui lit les
#  commentaires comme du code produit exactement le genre de faux négatif
#  que cette suite existe pour éviter.
code_only = "\n".join(l for l in rblk.split("\n") if not l.lstrip().startswith("#"))
before_stop = code_only.split("cmd_stop")[0]
if "ais_die" not in before_stop:
    bad(u"`cmd_restart` ne valide pas la cible AVANT d'appeler cmd_stop "
        u"→ un `restart` peut éteindre puis mourir sans rallumer")
else:
    good(u"`cmd_restart` valide la cible avant d'éteindre quoi que ce soit")

# --- 9. tout service compose est sur au moins un réseau ---------------------
#  ⚠ LES DEUX FICHIERS, PAS SEULEMENT LE PRINCIPAL.
#    compose.librechat.yml ajoute quatre services. Ne contrôler que
#    compose.yml laisserait le scénario B hors de portée de TOUS les contrôles
#    structurels — réseaux, bornes de journaux, variables — c'est-à-dire
#    précisément les familles de défauts que ce script existe pour attraper.
def tous_les_services():
    """Services des deux fichiers, avec le nom du fichier d'origine."""
    resultat = {}
    for fichier in ('compose/compose.yml', 'compose/compose.librechat.yml'):
        if not os.path.isfile(fichier):
            continue
        doc = yaml.safe_load(io.open(fichier, encoding='utf-8')) or {}
        for nom, svc in (doc.get('services') or {}).items():
            resultat[nom] = (svc, fichier)
    return resultat

print(u"\n[9] Rattachement réseau des conteneurs")
comp = yaml.safe_load(io.open('compose/compose.yml', encoding='utf-8'))
orphans = [n for n, v in comp['services'].items() if not v.get('networks')]
if orphans:
    bad(u"service(s) sur AUCUN réseau (Compose les isole sur `default`) : %s" % orphans)
else:
    good(u"les %d services déclarent tous leur(s) réseau(x)" % len(comp['services']))

# --- 10. aucun champ RÉSERVÉ de LiteLLM détourné ----------------------------
print(u"\n[10] Champs réservés de LiteLLM")
RESERVES = {'base_model', 'tier'}
det = sorted({k for m in cfg['model_list'] for k in (m.get('model_info') or {}) if k in RESERVES})
if det:
    bad(u"champ(s) réservé(s) détourné(s) dans model_info : %s "
        u"— `base_model` alimente la recherche tarifaire de LiteLLM : "
        u"y mettre « local »/« cloud » fait chercher un modèle de ce nom "
        u"dans la carte des prix, échoue, et fait compter la dépense à 0" % det)
else:
    good(u"aucun champ réservé détourné (classification par `ais_tier`)")

# --- 11. aucun champ NUMÉRIQUE alimenté par os.environ ----------------------
print(u"\n[11] Typage des champs numériques")
NUM = ('max_tokens','timeout','weight','rpm','tpm','stream_timeout',
       'max_input_tokens','max_output_tokens')
leaks = []
for m in cfg['model_list']:
    for k, v in m['litellm_params'].items():
        if k in NUM and isinstance(v, str):
            leaks.append((m['model_name'], k, v))
for k, v in cfg['litellm_settings'].items():
    if k in ('max_budget','num_retries','request_timeout') and isinstance(v, str):
        leaks.append(('litellm_settings', k, v))
if leaks:
    bad(u"champ(s) numérique(s) recevant une CHAÎNE : %s — `get_secret()` ne "
        u"convertit que les booléens ; le fournisseur rejette en 400 et la "
        u"requête repart en repli LOCAL, silencieusement" % leaks)
else:
    good(u"aucun champ numérique alimenté par os.environ/ (littéraux partout)")

# --- 12. MLX est bien un palier gratuit avant le payant ---------------------
print(u"\n[12] MLX comme dernier palier gratuit")
fb = {k: v for d_ in cfg['router_settings']['fallbacks'] for k, v in d_.items()}
local_chat = ['local-fast','local-chat','local-moe','local-smart','local-code']
manque = [a for a in local_chat if 'mlx-fast' not in fb.get(a, [])]
if manque:
    bad(u"alias locaux qui sautent directement au PAYANT sans essayer MLX : %s" % manque)
else:
    good(u"les %d alias locaux de conversation essaient MLX avant le cloud" % len(local_chat))
if 'local' in ' '.join(fb.get('mlx-fast', [])):
    bad(u"`mlx-fast` replie sur un alias local : un secours ne peut pas avoir "
        u"pour secours ce qu'il secourt")
else:
    good(u"`mlx-fast` ne replie pas sur ce qu'il secourt")

# --- 13. le repli budgétaire ne vise que des alias que la clé possède -------
print(u"\n[13] Replis budgétaires vs listes `models`")
probleme = 0
for prof in profiles.values():
    seg = block[block.index('ais_create_key %s ' % prof):]
    seg = seg[:seg.index('"${RPM_LIMIT_')]
    given = set(re.findall(r'"([a-z0-9-]+)"', seg.split('\n')[1]))
    for a, t in re.findall(r'"(cloud-[a-z]+)":\s*\[([^\]]+)\]', seg):
        for tgt in re.findall(r'"([a-z0-9-]+)"', t):
            if tgt not in given:
                bad(u"%-11s repli de %s vers « %s », absent de sa liste models "
                    u"→ refusé par le contrôle d'accès de la clé" % (prof, a, tgt))
                probleme += 1
if not probleme:
    good(u"toutes les cibles de dégradation sont accordées aux clés concernées")

# --- 14. le callback est résolvable par LiteLLM ------------------------------
#  LiteLLM résout un callback personnalisé RELATIVEMENT AU RÉPERTOIRE DU
#  config.yaml, et non via le PYTHONPATH du processus — contrairement à ce que
#  la documentation amont laisse croire. Le hook vivant dans
#  `conf/litellm/hooks/`, la référence DOIT porter le préfixe `hooks.`.
#
#  Ce qui rend l'erreur redoutable, c'est qu'elle est SILENCIEUSE : LiteLLM
#  journalise l'échec d'import puis démarre quand même, sans callback. Le
#  proxy répond, les modèles marchent, `doctor llm` est vert — et le garde-fou
#  n'existe pas. Le seul indicateur est la facture cloud, un mois plus tard.
print(u"\n[14] Le garde-fou de contexte est réellement chargeable")
cb = cfg.get('litellm_settings', {}).get('callbacks')
cbs = cb if isinstance(cb, list) else ([cb] if cb else [])
if not cbs:
    bad(u"aucun `callbacks` déclaré : le garde-fou de contexte n'est pas actif, "
        u"tout dépassement part sur cloud-longctx (payant) sans frein")
for ref in cbs:
    ref = str(ref)
    mod = ref.rsplit('.', 1)[0] if '.' in ref else ref
    path = os.path.join('conf/litellm', mod.replace('.', '/') + '.py')
    if not os.path.isfile(path):
        bad(u"callback « %s » → %s introuvable : LiteLLM démarrera SANS ce "
            u"hook, en ne journalisant qu'une ligne d'import échoué" % (ref, path))
    else:
        good(u"callback « %s » résolu vers %s" % (ref, path))
        attr = ref.rsplit('.', 1)[1] if '.' in ref else None
        src = io.open(path, encoding='utf-8').read()
        if attr and not re.search(r'^%s\s*=' % re.escape(attr), src, re.M):
            bad(u"« %s » n'expose pas l'objet `%s` : LiteLLM attend une "
                u"INSTANCE, pas une classe" % (path, attr))
        else:
            good(u"l'instance `%s` est bien exposée" % attr)
        # Le défaut le plus coûteux de la série : `json.dumps` appelé sans
        # `import json`. Le NameError remontait au `except Exception` du point
        # d'entrée, qui l'avalait → garde-fou totalement inerte, proxy sain,
        # `py_compile` au vert. On vérifie donc que tout module référencé
        # importe ce qu'il utilise, en le CHARGEANT réellement.
        r = subprocess.run([sys.executable, 'scripts/test-context-guard.py'],
                           capture_output=True, text=True)
        if r.returncode != 0:
            bad(u"les tests de non-régression du garde-fou échouent — "
                u"lancez `python3 scripts/test-context-guard.py` pour le détail")
        else:
            good(u"les 22 tests de non-régression du garde-fou passent")

# --- 15. le seuil du garde-fou est aligné sur la fenêtre locale -------------
#  Le seuil vit à TROIS endroits : la valeur livrée (.env.example), la valeur
#  par défaut du hook (context_guard.py) et la formule qui la recalcule
#  (`ai-manager.sh context set`). Une divergence ne casse rien de visible :
#  elle décale simplement le seuil réel de celui qu'on affiche, et
#  l'utilisateur se croit protégé à 32k alors qu'il l'est à 26k.
#
#  Formule unique : fenêtre × 3,2 car./jeton × 0,9 de marge = × 2,88.
print(u"\n[15] Seuil du garde-fou aligné sur la fenêtre (× 2,88)")
window = int(env.get('OLLAMA_CONTEXT_LENGTH', '32768'))
attendu = window * 288 // 100
livre = int(env.get('CONTEXT_GUARD_MAX_CHARS', '0'))
src = io.open('conf/litellm/hooks/context_guard.py', encoding='utf-8').read()
m = re.search(r'CONTEXT_GUARD_MAX_CHARS"\s*,\s*([0-9_]+)\)', src)
defaut = int(m.group(1).replace('_', '')) if m else -1
m = re.search(r'guard_chars=\$\(\(\s*target \* (\d+) / (\d+)\s*\)\)', sh)
formule = (int(m.group(1)), int(m.group(2))) if m else None
if livre != attendu:
    bad(u".env.example : CONTEXT_GUARD_MAX_CHARS = %d, attendu %d "
        u"(%d jetons × 2,88)" % (livre, attendu, window))
else:
    good(u".env.example : %d caractères = %d jetons × 2,88" % (livre, window))
if defaut != attendu:
    bad(u"context_guard.py : défaut %d ≠ %d — un .env sans la variable "
        u"protégerait à un autre seuil que celui documenté" % (defaut, attendu))
else:
    good(u"context_guard.py : même défaut (%d)" % defaut)
if formule != (288, 100):
    bad(u"`ai-manager.sh context set` applique %s au lieu de × 288/100 : "
        u"changer la fenêtre désalignerait le seuil" % (formule,))
else:
    good(u"`ai-manager.sh context set` recalcule avec le même coefficient")
pire = livre * 10 // 32
if pire >= window:
    bad(u"seuil ≤ %d jetons dans le pire cas ≥ fenêtre %d : le garde-fou ne "
        u"freine rien, les dépassements partent sur cloud-longctx" % (pire, window))
else:
    good(u"pire cas %d jetons < fenêtre %d (marge %d %%)"
         % (pire, window, (window - pire) * 100 // window))

# --- 16. syntaxe et lint de TOUS les scripts Bash ---------------------------
#  POURQUOI CE CONTRÔLE EXISTE, ET POURQUOI AU NIVEAU « style »
#  -----------------------------------------------------------
#  Deux fautes ont été introduites pendant la relecture même de ce dépôt, et
#  AUCUNE n'était visible avec le réglage usuel `shellcheck -S warning` :
#
#    a) DES ANTIQUOTES DANS UN MESSAGE.
#       ais_info "Portée : `lsof` sans privilèges ne voit que…"
#       En français, entourer un nom de commande d'antiquotes est un réflexe
#       de rédaction. En Bash, à l'intérieur de guillemets doubles, c'est une
#       SUBSTITUTION DE COMMANDE : le message exécute `lsof` sans argument.
#       shellcheck le signale — mais sous le code SC2006, classé « style ».
#       Au réglage `warning`, il est muet.
#
#    b) UNE APOSTROPHE DANS UNE VALEUR PAR DÉFAUT.
#       ais_ok "Aucun processus de ${USER:-l'utilisateur courant} …"
#       Bash lit cette apostrophe comme l'OUVERTURE d'une chaîne simple, même
#       au sein de guillemets doubles, et avale le reste du fichier jusqu'à
#       l'apostrophe suivante. L'erreur se signale alors des dizaines de
#       lignes plus bas, sur une ligne parfaitement correcte — le message
#       d'erreur désigne un innocent.
#
#  Les deux produisent du code qui S'INSTALLE et se lit bien. La première
#  n'échoue qu'à l'exécution de la branche concernée — c'est-à-dire le jour
#  d'un incident, dans le message censé aider à le résoudre.
#
#  D'où ce contrôle : `bash -n` (syntaxe) + `shellcheck -S style` (le reste)
#  sur CHAQUE fichier, sans exception.
print(u"\n[16] Syntaxe et lint de tous les scripts Bash")
import glob
shells = ['ai-manager.sh'] + sorted(glob.glob('bin/lib/*.sh')) + sorted(glob.glob('scripts/*.sh'))

#  Codes tolérés, chacun justifié — une liste d'exceptions sans motif écrit
#  redevient une passoire au bout de trois mois.
#    SC1091 : shellcheck ne suit pas `. bin/lib/common.sh` sans -x. Le
#             chargement est correct ; c'est l'analyseur qui ne le voit pas.
#    SC2153 : « OLLAMA_PORT n'est peut-être pas assignée ». Ces variables
#             viennent de .env via ais_load_env, hors de portée de l'analyse
#             statique. Leur présence est vérifiée par ailleurs (contrôle 4).
#    SC2317 : « commande apparemment inatteignable » sur les fonctions
#             appelées uniquement par `trap`. Faux positif structurel.
#
#  SC2329 est traité À PART, plus bas : il n'est PAS dans cette liste.
#    « Cette fonction n'est jamais invoquée » a la même cause que SC2317 —
#    shellcheck ne relie pas `trap cleanup EXIT` à `cleanup()` — MAIS le
#    tolérer globalement rendrait le contrôle aveugle à une vraie fonction
#    morte, qui est précisément ce que ce code sait trouver. L'exception est
#    donc CONDITIONNELLE : tolérée si, et seulement si, la fonction visée est
#    posée par un `trap` du même fichier.
#    ⚠ Ce code N'EXISTAIT PAS quand cette liste a été écrite : il est apparu
#    avec shellcheck 0.11 et a fait passer le contrôle 16 au ROUGE sur du code
#    inchangé. C'est le comportement voulu. Conséquence : cette liste est
#    datée — la revoir à chaque montée de version de l'analyseur.
TOLERE = {'SC1091', 'SC2153', 'SC2317'}

manque_shellcheck = subprocess.run(['bash', '-c', 'command -v shellcheck'],
                                   capture_output=True).returncode != 0
syntaxe_ko, lint_ko = [], []
for f in shells:
    if subprocess.run(['bash', '-n', f], capture_output=True).returncode != 0:
        r = subprocess.run(['bash', '-n', f], capture_output=True, text=True)
        syntaxe_ko.append((f, r.stderr.strip().splitlines()[:1]))
if syntaxe_ko:
    for f, msg in syntaxe_ko:
        bad(u"%s : erreur de SYNTAXE — %s" % (f, ' '.join(msg)))
else:
    good(u"les %d scripts Bash passent `bash -n`" % len(shells))

if manque_shellcheck:
    bad(u"shellcheck absent : le lint n'a PAS eu lieu (brew install shellcheck). "
        u"`bash -n` seul ne voit ni les antiquotes dans les messages, ni les "
        u"variables non citées, ni les codes de retour perdus")
else:
    r = subprocess.run(['shellcheck', '-S', 'style', '-f', 'gcc'] + shells,
                       capture_output=True, text=True)
    def _trappee(ligne):
        #  SC2329 n'est toléré QUE sur une fonction posée par un `trap` du
        #  même fichier. On relit la ligne incriminée pour en tirer le nom,
        #  puis on cherche ce nom dans un `trap` — hors commentaire.
        m2 = re.match(r'([^:]+):(\d+):', ligne)
        if not m2:
            return False
        chemin, numero = m2.group(1), int(m2.group(2))
        try:
            lignes = io.open(chemin, encoding='utf-8').read().split('\n')
        except IOError:
            return False
        if numero > len(lignes):
            return False
        mf = re.match(r'\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)',
                      lignes[numero - 1])
        if not mf:
            return False
        nom = mf.group(1)
        return any(re.search(r'^[^#]*\btrap\b[^#]*\b%s\b' % re.escape(nom), l)
                   for l in lignes)

    for line in r.stdout.splitlines():
        m = re.search(r'\[(SC\d+)\]', line)
        if not m:
            continue
        code = m.group(1)
        if code in TOLERE:
            continue
        if code == 'SC2329' and _trappee(line):
            continue
        lint_ko.append(line)
    if lint_ko:
        for line in lint_ko[:12]:
            bad(u"lint : %s" % line)
        if len(lint_ko) > 12:
            bad(u"… et %d autre(s)" % (len(lint_ko) - 12))
    else:
        good(u"`shellcheck -S style` ne signale rien hors %s, "
             u"ni SC2329 sur une fonction posée par `trap`"
             % ', '.join(sorted(TOLERE)))

# --- 17. toute variable lue par un script existe dans .env.example ----------
#  POURQUOI
#  --------
#  Les scripts lisent leur configuration dans .env. Sous `set -u`, une variable
#  absente arrête le script sur « unbound variable » — bruyant, donc
#  acceptable. Mais deux cas fréquents échappent à ce filet :
#
#    · la variable est lue avec un défaut — `"${VAR:-8080}"` — et le script
#      tourne alors sur une valeur que .env ne mentionne nulle part.
#      L'utilisateur qui édite .env pour changer ce réglage ne trouve pas la
#      clé, et conclut que le réglage n'existe pas ;
#    · la variable manque à `ais_require_vars` : au lieu du message qui nomme
#      la clé et renvoie vers .env.example, on obtient « MLX_MAX_TOKENS:
#      unbound variable » à la ligne 94 d'un script — techniquement exact,
#      inexploitable pour qui n'a pas écrit le script.
#
#  Ce contrôle confronte donc les deux inventaires. Il a été ajouté après avoir
#  constaté que `MLX_MAX_TOKENS` était utilisé par start-mlx.sh sans figurer
#  dans sa liste `ais_require_vars`.
print(u"\n[17] Variables lues par les scripts vs .env.example")

#  Variables fournies par le shell ou l'environnement d'exécution : elles
#  n'ont rien à faire dans .env, les exiger produirait du bruit.
SYSTEME = {
    'HOME', 'PATH', 'USER', 'SHELL', 'TMPDIR', 'LANG', 'LC_ALL', 'PWD', 'OLDPWD',
    'IFS', 'PS1', 'PS2', 'RANDOM', 'SECONDS', 'LINENO', 'BASH_SOURCE', 'FUNCNAME',
    'BASH_VERSION', 'HOSTNAME', 'TERM', 'EDITOR', 'PAGER', 'COLUMNS', 'UID',
    'PYTHONPATH', 'VIRTUAL_ENV', 'HF_HOME', 'HF_HUB_CACHE', 'DOCKER_HOST',
    'COMPOSE_PROJECT_NAME', 'no_proxy', 'NO_PROXY',
}

def variables_lues(texte):
    """Noms de variables RÉFÉRENCÉES, hors commentaires."""
    sans_commentaires = re.sub(r'(?m)^\s*#.*$', '', texte)
    noms = set(re.findall(r'\$\{([A-Z][A-Z0-9_]{2,})[:\-\}%#/]', sans_commentaires))
    noms |= set(re.findall(r'\$\{([A-Z][A-Z0-9_]{2,})\}', sans_commentaires))
    return noms

def variables_posees(texte):
    """Noms ASSIGNÉS dans le fichier — donc n'ayant pas à venir de .env."""
    poses = set(re.findall(r'(?m)^\s*(?:local\s+|readonly\s+|export\s+)?([A-Z][A-Z0-9_]{2,})=', texte))
    poses |= set(re.findall(r'(?m)^\s*(?:local|readonly|export)\s+([A-Z][A-Z0-9_]{2,})\b', texte))
    poses |= set(re.findall(r'\bfor\s+([A-Z][A-Z0-9_]{2,})\s+in\b', texte))
    poses |= set(re.findall(r'\bread\s+-r\s+([A-Z][A-Z0-9_]{2,})', texte))
    return poses

#  Interrupteurs internes, posés par les OPTIONS de la ligne de commande et
#  non par .env : les déclarer dans .env.example laisserait croire qu'on les y
#  règle durablement, alors qu'ils ne valent que le temps d'une invocation.
INTERNES = {'AI_STACK_ASSUME_YES', 'AI_STACK_NO_COLOR', 'AI_STACK_LOG_LEVEL',
            'AI_STACK_SANDBOX'}

declarees = set(re.findall(r'(?m)^([A-Z][A-Z0-9_]*)=',
                           io.open('.env.example', encoding='utf-8').read()))

#  bin/lib/common.sh est sourcé par TOUS les scripts : ce qu'il définit (les
#  constantes de couleur, notamment) est disponible partout. Le comptabiliser
#  globalement évite de signaler comme « absente de .env » une variable qui
#  n'a jamais eu vocation à y être.
commun = variables_posees(io.open('bin/lib/common.sh', encoding='utf-8').read())

orphelines = {}
for f in shells:
    txt = io.open(f, encoding='utf-8').read()
    manquantes = (variables_lues(txt) - variables_posees(txt)
                  - SYSTEME - INTERNES - declarees - commun)
    for nom in sorted(manquantes):
        orphelines.setdefault(nom, []).append(f)

if orphelines:
    for nom, fichiers in sorted(orphelines.items()):
        bad(u"« %s » est lue par %s mais absente de .env.example"
            % (nom, ', '.join(fichiers)))
else:
    good(u"les %d variables déclarées couvrent tout ce que les %d scripts lisent"
         % (len(declarees), len(shells)))

# --- 18. tout conteneur borne ses journaux ----------------------------------
#  Niveau 1 de la stratégie anti-explosion des journaux (les niveaux 2 et 3
#  étant newsyslog et `logs purge`). C'est la seule borne DURE : elle est
#  appliquée par le démon Docker lui-même, sans dépendre d'un script ni d'une
#  tâche planifiée.
#
#  Les huit services héritent de l'ancre `x-logging: &default-logging`. Le
#  motif `max-size` n'apparaît donc qu'UNE fois dans le fichier — ce qui
#  rendait inutile le `grep -q max-size` qu'utilisait 40-setup-logrotate.sh :
#  il aurait réussi avec sept services sur huit débranchés de l'ancre. Or un
#  seul conteneur non borné suffit à remplir le disque virtuel Colima en une
#  nuit, et le pilote json-file n'émet aucun avertissement en le faisant.
#
#  On vérifie donc APRÈS résolution des ancres, service par service.
print(u"\n[18] Bornes de journaux des conteneurs")
svcs = {n: v[0] for n, v in tous_les_services().items()}
sans_borne, sans_rotation = [], []
for nom, svc in svcs.items():
    opts = (svc.get('logging') or {}).get('options', {}) or {}
    if not opts.get('max-size'):
        sans_borne.append(nom)
    elif not opts.get('max-file'):
        sans_rotation.append(nom)
if sans_borne:
    bad(u"service(s) sans `max-size` : %s — le pilote json-file écrit alors "
        u"SANS LIMITE, et peut saturer le disque virtuel Colima en une nuit"
        % ', '.join(sorted(sans_borne)))
else:
    good(u"les %d services bornent leur journal (max-size)" % len(svcs))
if sans_rotation:
    bad(u"service(s) avec `max-size` mais sans `max-file` : %s — Docker garde "
        u"alors un nombre non borné de fichiers tournés" % ', '.join(sorted(sans_rotation)))
else:
    good(u"les %d services bornent aussi le NOMBRE de fichiers (max-file)" % len(svcs))

# --- 19. les tâches launchd peuvent réellement s'exécuter -------------------
#  `ais_confirm` REFUSE en environnement non interactif — choix délibéré : une
#  tâche planifiée ne doit pas détruire sans autorisation explicite. launchd
#  n'a par construction aucun terminal. Sans `AI_STACK_ASSUME_YES=1`, toute
#  commande demandant confirmation s'arrête sans rien faire ET SORT EN CODE 0 :
#  launchd enregistre un succès, et rien n'alerte.
#
#  Le commentaire de common.sh affirmait « Les plists livrés le font ».
#  Vérification faite : AUCUN des sept ne le faisait. La documentation
#  décrivait une protection qui n'existait pas — et c'est le type d'affirmation
#  qui devient porteuse : elle dissuade de vérifier au moment où l'on ajoute
#  une confirmation à `logs purge`, c'est-à-dire au moment où le filet cède.
print(u"\n[19] Autorisation non interactive des tâches launchd")
import plistlib, glob as _glob
plists = sorted(_glob.glob('conf/launchd/*.plist'))
manquants = []
for f in plists:
    try:
        d = plistlib.load(open(f, 'rb'))
    except Exception as exc:
        bad(u"%s : plist illisible (%s)" % (f, exc)); continue
    #  ⚠ `env_plist` ET NON `env` : cette variable s'appelait `env`, comme le
    #    dictionnaire GLOBAL construit au contrôle 1 à partir de .env.example.
    #    Elle l'écrasait donc, au niveau module, pour TOUS les contrôles
    #    suivants — qui lisaient ensuite les variables du dernier plist en
    #    croyant lire .env. Aucun contrôle n'en souffrait au moment où c'est
    #    apparu, ce qui est exactement le problème : le piège attendait le
    #    prochain contrôle qui lirait `env`. Il l'a eu (contrôle 31), et s'est
    #    manifesté par « aucun montage détecté », pas par une erreur.
    env_plist = d.get('EnvironmentVariables', {}) or {}
    if str(env_plist.get('AI_STACK_ASSUME_YES', '')) != '1':
        manquants.append(f.split('/')[-1])
    #  Un agent sans PATH explicite ne trouve ni brew, ni docker, ni python3 :
    #  launchd démarre avec un PATH minimal, pas celui du shell de connexion.
    if 'PATH' not in env_plist:
        bad(u"%s ne définit pas PATH : launchd fournit un PATH minimal, où ni "
            u"docker ni python3 ne sont trouvables" % f.split('/')[-1])
if manquants:
    bad(u"plist(s) sans AI_STACK_ASSUME_YES=1 : %s — toute commande demandant "
        u"confirmation s'y arrêtera sans rien faire, en sortant EN CODE 0"
        % ', '.join(manquants))
else:
    good(u"les %d agents launchd portent AI_STACK_ASSUME_YES=1 et un PATH explicite"
         % len(plists))

# --- 20. aucun nom Python non résolu (le défaut du `import` manquant) -------
#  POURQUOI CE CONTRÔLE EXISTE
#  ---------------------------
#  Le défaut s'est produit DEUX FOIS pendant la relecture de ce dépôt :
#
#    · `context_guard.py` appelait `json.dumps` sans `import json` ;
#    · `run_crew.py` appelait `time.time()` sans `import time`.
#
#  Les deux passaient `python3 -m py_compile` au vert : la compilation vérifie
#  la SYNTAXE, jamais la résolution des noms, qui n'a lieu qu'à l'exécution.
#  Les deux vivaient dans une branche rarement empruntée — un chemin de
#  troncature, un cas de repli sur nom de fichier invalide — donc invisibles
#  aux essais rapides.
#
#  Et le premier était le pire de toute la relecture : le `NameError` remontait
#  jusqu'au `except Exception` du hook, qui l'avalait. Garde-fou totalement
#  inerte, proxy en parfait état de marche, une ligne d'erreur par requête dans
#  un journal que personne ne lit, et la facture cloud pour seul indicateur.
#
#  L'analyse d'arbre syntaxique ci-dessous est volontairement SIMPLE et
#  conservatrice : elle ne cherche que les noms qui ne sont ni importés, ni
#  affectés quelque part dans le fichier, ni des primitives. Elle ne remplace
#  pas un vrai analyseur (ruff, pyflakes) — mais elle ne dépend de rien, ce qui
#  est la condition pour qu'elle tourne réellement.
print(u"\n[20] Résolution des noms Python (imports manquants)")
import ast as _ast
import builtins as _builtins

_BUILTIN = set(dir(_builtins)) | {'__file__', '__name__', '__doc__', '__spec__'}

def _noms_non_resolus(source):
    arbre = _ast.parse(source)
    importes, affectes, lus = set(), set(), {}
    for n in _ast.walk(arbre):
        if isinstance(n, _ast.Import):
            for a in n.names:
                importes.add((a.asname or a.name).split('.')[0])
        elif isinstance(n, _ast.ImportFrom):
            for a in n.names:
                importes.add(a.asname or a.name)
        elif isinstance(n, (_ast.FunctionDef, _ast.AsyncFunctionDef, _ast.ClassDef)):
            affectes.add(n.name)
        elif isinstance(n, _ast.arg):
            affectes.add(n.arg)
        elif isinstance(n, _ast.Name):
            if isinstance(n.ctx, (_ast.Store, _ast.Del)):
                affectes.add(n.id)
            else:
                lus.setdefault(n.id, n.lineno)
        elif isinstance(n, _ast.ExceptHandler) and n.name:
            affectes.add(n.name)
        elif isinstance(n, (_ast.Global, _ast.Nonlocal)):
            affectes.update(n.names)
        elif isinstance(n, _ast.alias):
            pass
    return {k: v for k, v in lus.items()
            if k not in importes and k not in affectes and k not in _BUILTIN}

import glob as _g
pyfiles = [f for f in sorted(
    _g.glob('**/*.py', recursive=True)) if '__pycache__' not in f]
souci = 0
for f in pyfiles:
    try:
        manquants = _noms_non_resolus(io.open(f, encoding='utf-8').read())
    except SyntaxError as exc:
        bad(u"%s : erreur de syntaxe ligne %s — %s" % (f, exc.lineno, exc.msg))
        souci += 1
        continue
    for nom, ligne in sorted(manquants.items()):
        bad(u"%s ligne %d : « %s » n'est ni importé ni défini. "
            u"py_compile ne le voit PAS : la faute ne se manifeste qu'à "
            u"l'exécution de cette branche" % (f, ligne, nom))
        souci += 1
if not souci:
    good(u"les %d fichiers Python résolvent tous leurs noms" % len(pyfiles))

# --- 21. gabarit newsyslog : marqueurs ↔ substitutions ↔ .env ---------------
#  POURQUOI
#  --------
#  Le gabarit conf/newsyslog/ai-stack.conf est rempli par substitution de
#  marqueurs « __NOM__ ». Trois inventaires doivent coïncider : ce que le
#  gabarit CONTIENT, ce que le script SUBSTITUE, et ce que .env DÉCLARE.
#  Chaque écart a une conséquence propre, et aucune ne se voit à l'exécution :
#
#    · marqueur dans le gabarit, absent du script → il SURVIT à la
#      substitution. newsyslog lit alors « __NEWSYSLOG_COUNT__ » là où il
#      attend un nombre, ignore la ligne, et le journal concerné ne tourne
#      JAMAIS. Aucun message : newsyslog passe simplement à la suivante ;
#    · substitution dans le script, absente du gabarit → un `sed -e` qui ne
#      fait rien. Inoffensif, mais c'est le symptôme d'un marqueur renommé
#      d'un seul côté ;
#    · variable déclarée dans .env, absente du gabarit → le cas RÉEL trouvé
#      ici : NEWSYSLOG_COUNT et NEWSYSLOG_MAX_SIZE_KB étaient documentées au
#      kilo-octet près pendant que le gabarit portait ses propres littéraux.
#      Les relever ne changeait rien, et rien ne le disait.
#
#  Ce dernier cas avait survécu à plusieurs relectures pour une raison qui
#  mérite d'être notée : le script portait, juste au-dessus du sed, un
#  commentaire affirmant que le défaut était corrigé. Un commentaire qui dit
#  « c'est fait » dissuade de vérifier — il est plus nuisible que pas de
#  commentaire du tout.
print(u"\n[21] Gabarit newsyslog : marqueurs, substitutions, variables")
tpl_path = 'conf/newsyslog/ai-stack.conf'
scr_path = 'scripts/40-setup-logrotate.sh'
tpl = io.open(tpl_path, encoding='utf-8').read()
scr = io.open(scr_path, encoding='utf-8').read()

#  Marqueurs présents dans les LIGNES DE RÈGLE, pas dans les commentaires :
#  ceux-ci en citent à titre d'exemple sans qu'ils aient à être substitués.
regles = [l for l in tpl.splitlines() if l.startswith('__AI_STACK_ROOT__')]
dans_gabarit = set(re.findall(r'__[A-Z_]+__', '\n'.join(regles)))
substitues = set(re.findall(r's\|(__[A-Z_]+__)\|', scr))

survivants = dans_gabarit - substitues
if survivants:
    bad(u"marqueur(s) du gabarit que le script ne substitue PAS : %s — ils "
        u"survivraient à l'installation, newsyslog ignorerait ces lignes en "
        u"silence et les journaux concernés ne tourneraient jamais"
        % ', '.join(sorted(survivants)))
else:
    good(u"les %d marqueurs du gabarit sont tous substitués" % len(dans_gabarit))

inutiles = substitues - dans_gabarit
if inutiles:
    bad(u"substitution(s) du script sans marqueur correspondant : %s — signe "
        u"d'un marqueur renommé d'un seul côté" % ', '.join(sorted(inutiles)))
else:
    good(u"aucune substitution orpheline dans %s" % scr_path)

#  Toute variable NEWSYSLOG_* de .env doit servir : une variable documentée
#  mais ignorée est un réglage qui ment.
declarees_ns = set(re.findall(r'(?m)^(NEWSYSLOG_[A-Z_]*)=',
                              io.open('.env.example', encoding='utf-8').read()))
ignorees = {v for v in declarees_ns if '__%s__' % v not in dans_gabarit}
if ignorees:
    bad(u"variable(s) NEWSYSLOG_* déclarées dans .env mais ABSENTES du "
        u"gabarit : %s — les modifier n'a aucun effet, et rien ne le signale"
        % ', '.join(sorted(ignorees)))
else:
    good(u"les %d variables NEWSYSLOG_* sont toutes utilisées par le gabarit"
         % len(declarees_ns))

#  Les colonnes count et size ne doivent porter aucun littéral : c'est la
#  règle « pas de codage en dur » appliquée là où elle avait cédé.
en_dur = [l.split()[0].replace('__AI_STACK_ROOT__', '…')
          for l in regles
          if len(l.split()) >= 5 and (l.split()[3].isdigit() or l.split()[4].isdigit())]
if en_dur:
    bad(u"ligne(s) du gabarit avec un count ou une size EN DUR : %s"
        % ', '.join(en_dur))
else:
    good(u"aucune valeur de rotation codée en dur dans les %d règles" % len(regles))

# --- 22. réglages du bus réellement transmis au conteneur -------------------
#  POURQUOI
#  --------
#  `services/ai-bus/app.py` lit ses réglages par `os.environ.get("AIBUS_…",
#  défaut)`. Le conteneur ne voit QUE ce que compose.yml lui passe dans son
#  bloc `environment:`. Une variable absente de ce bloc laisse donc le code sur
#  sa valeur par défaut — silencieusement.
#
#  C'est le pendant conteneurisé du contrôle n°17, et il échoue de la même
#  façon : l'utilisateur trouve la clé dans .env, la modifie, redémarre, et
#  rien ne change. Il n'a aucune piste — la variable existe, elle est
#  documentée, le service tourne. Deux réglages de sécurité ajoutés pendant
#  cette relecture (plafond de lecture, débit de recherche web) sont tombés
#  exactement dans ce trou.
print(u"\n[22] Réglages AIBUS_* transmis au conteneur")
app_src = io.open('services/ai-bus/app.py', encoding='utf-8').read()
lues = set(re.findall(r'os\.environ\.get\(\s*"(AIBUS_[A-Z0-9_]+)"', app_src))
#  On passe par l'analyseur YAML plutôt que par des index de chaîne : le
#  découpage textuel dépendait de l'indentation exacte du bloc suivant, ce qui
#  est précisément le genre d'hypothèse qui casse au premier reformatage — et
#  qui a cassé ici, `healthcheck:` étant indenté de quatre espaces et non deux.
bus_env = (yaml.safe_load(io.open('compose/compose.yml', encoding='utf-8'))
           ['services']['ai-bus'].get('environment', {}) or {})
if isinstance(bus_env, list):
    #  Compose accepte les deux formes : dictionnaire ou liste « CLE=valeur ».
    bus_env = dict(e.split('=', 1) for e in bus_env if '=' in e)
transmises = {k for k in bus_env if k.startswith('AIBUS_')}

absentes = lues - transmises
if absentes:
    bad(u"réglage(s) lus par app.py mais NON transmis par compose.yml : %s — "
        u"le code reste sur sa valeur par défaut, et modifier .env n'a aucun "
        u"effet visible" % ', '.join(sorted(absentes)))
else:
    good(u"les %d réglages AIBUS_* lus par le bus lui sont tous transmis" % len(lues))

#  Et chacun doit exister dans .env.example, sans quoi Compose substitue une
#  chaîne VIDE — pire que le défaut : `int("")` lève au démarrage du bus.
sans_declaration = {v for v in transmises if v not in declarees}
if sans_declaration:
    bad(u"réglage(s) transmis par compose.yml mais absents de .env.example : %s "
        u"— Compose y substituerait une chaîne vide, et int('') fait échouer le "
        u"démarrage du bus" % ', '.join(sorted(sans_declaration)))
else:
    good(u"les %d réglages transmis sont tous déclarés dans .env.example"
         % len(transmises))

# --- 23. les ancres dupliquées de la superposition n'ont pas dérivé ---------
#  POURQUOI CETTE DUPLICATION EXISTE — ELLE EST SUBIE, PAS CHOISIE.
#  Une ancre YAML ne traverse PAS les fichiers : Compose analyse chaque fichier
#  comme un document indépendant AVANT de les fusionner. Vérification faite :
#
#      $ docker compose -f base.yml -f overlay.yml config
#      yaml: line 3: unknown anchor 'common' referenced
#
#  compose.librechat.yml doit donc redéfinir les mêmes politiques de
#  journalisation, de redémarrage et de sécurité. L'échec initial est bruyant,
#  mais la DÉRIVE qui suit ne l'est pas : on relève max-size dans compose.yml,
#  on oublie la superposition, et quatre conteneurs du scénario B écrivent
#  sans la borne qu'on croit avoir posée partout.
print(u"\n[23] Ancres dupliquées entre les deux fichiers compose")
if not os.path.isfile('compose/compose.librechat.yml'):
    good(u"pas de superposition livrée — rien à comparer")
else:
    base = yaml.safe_load(io.open('compose/compose.yml', encoding='utf-8'))
    over = yaml.safe_load(io.open('compose/compose.librechat.yml', encoding='utf-8'))
    #  Les ancres sont résolues par l'analyseur : on compare donc les blocs
    #  `x-*` tels qu'ils sont écrits, pas leur nom.
    #
    #  ⚠ LES PAIRES SONT DÉDUITES, PLUS ÉNUMÉRÉES À LA MAIN.
    #    La première version portait la liste des quatre politiques en dur.
    #    Une cinquième politique ajoutée dans les deux fichiers n'aurait donc
    #    jamais été comparée — et le contrôle serait resté VERT en couvrant
    #    quatre cas sur cinq, sans que rien ne le signale. C'est le défaut que
    #    ce contrôle traque, appliqué à lui-même : une liste écrite à la main
    #    est une liste qui vieillit.
    paires = []
    for cle_base in sorted(k for k in base if k.startswith('x-')):
        cle_over = cle_base + '-b'
        if cle_over in over:
            paires.append((cle_base[2:], cle_base, cle_over))
    #  Une ancre « -b » sans jumelle dans le fichier principal est une
    #  politique qui n'existe QUE pour le scénario B : elle échappe alors à
    #  toute comparaison, et c'est exactement ainsi qu'une divergence
    #  s'installe sans être vue.
    orphelines = sorted(k for k in over
                        if k.startswith('x-') and k.endswith('-b')
                        and k[:-2] not in base)
    for k in orphelines:
        bad(u"%s est définie dans la superposition sans jumelle « %s » dans "
            u"compose.yml : cette politique n'est comparée à rien"
            % (k, k[:-2]))
    if not paires:
        bad(u"aucune paire d'ancres à comparer : les conventions de nommage "
            u"(x-NOM / x-NOM-b) ont changé, et ce contrôle ne vérifie plus rien")
    ecarts = []
    for etiquette, cle_base, cle_over in paires:
        a, b = base.get(cle_base), over.get(cle_over)
        if a is None or b is None:
            ecarts.append(u"%s : bloc absent (%s=%s, %s=%s)"
                          % (etiquette, cle_base, a is not None, cle_over, b is not None))
        elif a != b:
            ecarts.append(u"%s : %r ≠ %r" % (etiquette, a, b))
    if ecarts:
        for e in ecarts:
            bad(u"ancre désynchronisée entre compose.yml et la superposition — %s" % e)
        bad(u"la politique commune n'est donc PAS commune : les services du "
            u"scénario B n'héritent pas de ce que le fichier principal impose")
    else:
        good(u"les %d politiques communes sont identiques dans les deux fichiers"
             % len(paires))

# --- 24. variables lues par librechat.yaml et transmises au conteneur -------
#  LibreChat substitue « ${NOM} » depuis l'environnement DU CONTENEUR. Une
#  variable absente est remplacée par une chaîne VIDE, sans avertissement :
#  `baseURL` devient « http://:/v1 », chaque appel échoue, et le message
#  affiché ne mentionne aucune variable. C'est le pendant, côté LibreChat, des
#  contrôles 17 et 22.
print(u"\n[24] Variables de librechat.yaml transmises au conteneur")
lc_conf = 'conf/librechat/librechat.yaml'
if not os.path.isfile(lc_conf):
    good(u"scénario B non livré — rien à vérifier")
else:
    #  On retire les commentaires AVANT l'analyse : ils citent des marqueurs à
    #  titre d'exemple (« ${NOM} ») qui n'ont pas à être transmis. C'est la
    #  même précaution que dans les contrôles 16 et 17 — et elle est née d'un
    #  faux positif réel.
    over_conf = yaml.safe_load(io.open(lc_conf, encoding='utf-8'))
    brut = io.open(lc_conf, encoding='utf-8').read()
    sans_com = re.sub(r'(?m)^\s*#.*$', '', brut)
    lues_lc = set(re.findall(r'\$\{([A-Z_][A-Z0-9_]*)\}', sans_com))

    over = yaml.safe_load(io.open('compose/compose.librechat.yml', encoding='utf-8'))
    env_lc = over['services']['librechat'].get('environment', {}) or {}
    if isinstance(env_lc, list):
        env_lc = dict(e.split('=', 1) for e in env_lc if '=' in e)

    absentes_lc = lues_lc - set(env_lc)
    if absentes_lc:
        bad(u"librechat.yaml lit %s, que compose.librechat.yml ne transmet PAS — "
            u"LibreChat y substituerait une chaîne vide, sans avertissement, et "
            u"chaque appel échouerait avec un message sans rapport"
            % ', '.join(sorted(absentes_lc)))
    else:
        good(u"les %d variables lues par librechat.yaml lui sont transmises"
             % len(lues_lc))

    #  ⚠ LES ALIAS ANNONCÉS PAR LibreChat DOIVENT EXISTER **ET** ÊTRE ACCORDÉS.
    #    `models.default` sert de repli quand /v1/models est injoignable au
    #    démarrage, et `titleModel` est appelé à CHAQUE nouvelle conversation.
    #    Deux façons de se tromper, aux symptômes différents et tous deux
    #    tardifs :
    #      · alias inexistant dans config.yaml → LibreChat le PROPOSE dans son
    #        menu, et l'appel échoue au moment de l'envoi, pas du choix ;
    #      · alias existant mais absent de la liste `models` de la clé `chat`
    #        → 401 du proxy, que LibreChat affiche comme une panne de modèle.
    #    Un `titleModel` fautif est le pire des deux : il casse la génération
    #    de titre de CHAQUE conversation, ce qui passe pour un défaut cosmétique
    #    plutôt que pour une erreur de configuration.
    ep = (over_conf.get('endpoints', {}) or {}).get('custom', [{}])[0]
    annonces = set((ep.get('models', {}) or {}).get('default', []) or [])
    if ep.get('titleModel'):
        annonces.add(ep['titleModel'])

    inexistants = sorted(a for a in annonces if a not in set(aliases))
    if inexistants:
        bad(u"librechat.yaml annonce des alias absents de config.yaml : %s — "
            u"LibreChat les proposera dans son menu et l'appel échouera au "
            u"moment de l'envoi" % ', '.join(inexistants))
    else:
        good(u"les %d alias annoncés par LibreChat existent tous" % len(annonces))

    #  La clé `chat` est celle que LibreChat porte (voir son apiKey).
    seg_chat = sh[sh.index('ais_create_key chat '):]
    seg_chat = seg_chat[:seg_chat.index('"${RPM_LIMIT_')]
    accordes = set(re.findall(r'"([a-z0-9-]+)"', seg_chat.split('\n')[1]))
    refuses = sorted(a for a in annonces if a not in accordes)
    if refuses:
        bad(u"la clé « chat » n'accorde pas %s, que librechat.yaml annonce — "
            u"le proxy répondra 401 et LibreChat l'affichera comme une panne "
            u"de modèle" % ', '.join(refuses))
    else:
        good(u"la clé « chat » accorde tous les alias annoncés")

    #  Le corollaire d'ADR-006 : le pipeline RAG natif reste désactivé.
    if str(env_lc.get('RAG_API_URL', '')).strip():
        bad(u"RAG_API_URL est renseignée : cela activerait le pipeline RAG propre "
            u"à LibreChat et sa base pgvector. La stack aurait deux corpus sans "
            u"recouvrement — voir ADR-006")
    else:
        good(u"RAG_API_URL vide : le corpus documentaire reste unique (ADR-006)")

# --- 25. ce qu'un service importe figure dans SON requirements.txt ----------
#  POURQUOI CE CONTRÔLE EXISTE — IL EST NÉ D'UNE BÉVUE DE CETTE SESSION.
#
#  `services/ai-bus-mcp/server.py` importait `httpx` pendant que son
#  requirements.txt épinglait `httpx2` — deux paquets DIFFÉRENTS, httpx2 étant
#  la continuation maintenue d'httpx. L'image se serait construite sans erreur
#  (httpx2 s'installe), puis le conteneur aurait échoué au démarrage sur un
#  ModuleNotFoundError.
#
#  C'est la même famille que le contrôle 20 (`import` manquant), déplacée d'un
#  cran : le nom EST importé, mais le paquet qui le fournit n'est pas installé.
#  Ni `py_compile` ni l'analyse de noms ne le voient — seule la confrontation
#  des deux fichiers le montre.
#
#  ⚠ CE CONTRÔLE NE REMPLACE PAS UNE CONSTRUCTION D'IMAGE. Il vérifie la
#    cohérence interne, pas que la version épinglée existe ni que son API est
#    celle qu'on appelle. `scripts/verify-scenario-b.sh`, à lancer sur le Mac,
#    couvre ce que celui-ci ne peut pas atteindre.
#
#  ⚠ RÉÉCRIT EN v1.8, ET LA RAISON EST LA DOCTRINE MÊME DE CE SCRIPT.
#    Les services sont passés de requirements.txt à requirements.in (ce que
#    l'on veut) + requirements.lock.txt (versions et empreintes exactes). Le
#    contrôle sautait tout service SANS requirements.txt — il aurait donc sauté
#    TOUS les services, en silence, et conclu « aucun service avec
#    requirements.txt » : un contrôle devenu incapable d'échouer, le jour même
#    où il changeait de sujet. Il exige désormais les DEUX fichiers, et que
#    chaque paquet importé figure dans l'un ET dans l'autre.
print(u"\n[25] Imports Python vs requirements.in et verrou de chaque service")

#  Correspondance nom de module → nom de distribution, quand ils diffèrent.
#  La liste est courte et explicite : la deviner par heuristique produirait des
#  faux positifs qu'on finirait par désactiver.
MODULE_VERS_PAQUET = {
    'yaml': 'pyyaml', 'httpx2': 'httpx2', 'httpx': 'httpx',
    'fastmcp': 'fastmcp', 'fastapi': 'fastapi', 'uvicorn': 'uvicorn',
    'pydantic': 'pydantic', 'multipart': 'python-multipart',
    'dotenv': 'python-dotenv', 'litellm': 'litellm',
}
#  ⚠ `sys.stdlib_module_names` n'existe qu'à partir de Python 3.10. Le repli
#    silencieux `getattr(..., ())` rendait un ensemble VIDE : tous les modules
#    de la bibliothèque standard (os, json, sys…) auraient alors été signalés
#    comme absents de requirements.txt. Le contrôle serait devenu bruyant et
#    faux, ce qu'on finit par contourner en le désactivant — c'est-à-dire la
#    façon la plus efficace de perdre un contrôle. On le dit donc franchement.
STDLIB = set(getattr(sys, 'stdlib_module_names', ()))
if not STDLIB:
    bad(u"python %s ne fournit pas sys.stdlib_module_names (3.10+ requis) : "
        u"ce contrôle ne peut pas distinguer la bibliothèque standard des "
        u"paquets tiers et ne conclut rien" % sys.version.split()[0])

souci25 = 0
services25 = sorted(_g.glob('services/*/'))
if not services25:
    bad(u"aucun répertoire services/*/ : le bus et sa façade ont disparu ?")
for svc_dir in services25:
    req = os.path.join(svc_dir, 'requirements.in')
    verrou = os.path.join(svc_dir, 'requirements.lock.txt')
    pys = _g.glob(os.path.join(svc_dir, '*.py'))
    if not pys:
        continue
    if not os.path.isfile(req) or not os.path.isfile(verrou):
        bad(u"%s : requirements.in ET requirements.lock.txt sont exigés "
            u"(le Dockerfile installe depuis le verrou)" % svc_dir.rstrip('/'))
        souci25 += 1
        continue
    declares = set()
    for ligne in io.open(req, encoding='utf-8'):
        ligne = ligne.split('#')[0].strip()
        if ligne:
            declares.add(re.split(r'[<>=~!\[ ]', ligne)[0].strip().lower())
    verrouilles = set(m.group(1).lower() for m in re.finditer(
        r'^([A-Za-z0-9_.\-]+)==', io.open(verrou, encoding='utf-8').read(), re.M))

    importes = set()
    for f in pys:
        arbre = _ast.parse(io.open(f, encoding='utf-8').read())
        for n in _ast.walk(arbre):
            if isinstance(n, _ast.Import):
                for a in n.names:
                    importes.add(a.name.split('.')[0])
            elif isinstance(n, _ast.ImportFrom) and n.level == 0 and n.module:
                importes.add(n.module.split('.')[0])

    manquants = []
    for mod in sorted(importes):
        if mod in STDLIB or mod.startswith('_'):
            continue
        paquet = MODULE_VERS_PAQUET.get(mod, mod).lower()
        if paquet not in declares or paquet not in verrouilles:
            manquants.append((mod, paquet))
    if manquants:
        for mod, paquet in manquants:
            bad(u"%s importe « %s » (paquet %s) absent de requirements.in ou du "
                u"verrou — l'image se construirait, puis le conteneur échouerait "
                u"au démarrage sur un ModuleNotFoundError"
                % (svc_dir.rstrip('/'), mod, paquet))
            souci25 += 1
    else:
        good(u"%-24s %d import(s) tiers, tous déclarés ET verrouillés"
             % (svc_dir.rstrip('/'), len([m for m in importes if m not in STDLIB])))

# --- 26. chaque service déclare TZ (le piège des clés de fusion YAML) -------
#  POURQUOI — UNE ANCRE NE FUSIONNE PAS `environment`, ELLE EST REMPLACÉE.
#
#  L'ancre `x-common` porte `environment: {TZ: …}`. Un service qui écrit
#  `<<: *common` PUIS son propre bloc `environment:` ne les additionne pas : en
#  YAML, la clé explicite l'emporte sur la clé fusionnée. TZ disparaît.
#
#  Le symptôme est nul jusqu'à l'incident : le conteneur démarre, tout marche,
#  et ses horodatages sont en UTC au lieu du fuseau configuré. On le découvre
#  en corrélant les journaux d'un conteneur avec ceux de l'hôte — c'est-à-dire
#  au moment précis où une heure de décalage coûte le plus cher.
#
#  Et l'ancre AFFIRME le contraire, par son commentaire « horodatages cohérents
#  entre l'hôte et les conteneurs ». compose.yml contourne le piège en répétant
#  TZ dans chaque service ; la superposition du scénario B l'avait oublié pour
#  ses quatre services. Ce contrôle rend l'oubli impossible dans les deux
#  fichiers.
print(u"\n[26] Fuseau horaire déclaré par chaque conteneur")
sans_tz = []
for nom, (svc, fichier) in sorted(tous_les_services().items()):
    env_svc = svc.get('environment', {}) or {}
    if isinstance(env_svc, list):
        env_svc = dict(e.split('=', 1) for e in env_svc if '=' in e)
    #  Un service SANS bloc `environment` hérite bien de l'ancre : c'est le
    #  seul cas où l'absence de TZ explicite est correcte.
    if 'environment' in svc and 'TZ' not in env_svc:
        sans_tz.append((nom, fichier))
if sans_tz:
    for nom, fichier in sans_tz:
        bad(u"%s (%s) déclare `environment` sans TZ : son bloc REMPLACE celui "
            u"de l'ancre, le conteneur tournera en UTC et ses journaux "
            u"cesseront d'être corrélables avec ceux de l'hôte" % (nom, fichier))
else:
    good(u"les %d services déclarant `environment` y répètent tous TZ"
         % len([1 for _, (svc, _) in tous_les_services().items() if 'environment' in svc]))

# --- 27. AI_STACK_UI n'est interprété qu'à UN seul endroit ------------------
#  POURQUOI — TROIS INTERPRÉTATIONS, TROIS PANNES MUETTES.
#
#  Le choix du scénario tient dans une variable de .env. Trois fichiers la
#  comparaient chacun de leur côté à la chaîne "librechat" :
#     ais_compose  → ajoute (ou non) compose.librechat.yml
#     doctor all   → exécute (ou non) les contrôles du scénario B
#     backup.sh    → vidange (ou non) MongoDB
#  Une comparaison de chaîne ne peut pas refuser : toute valeur autre que
#  "librechat" — donc une simple faute de casse, « LibreChat » — était traitée
#  comme le scénario A. Résultat : conteneurs de B invisibles pour logs/ps,
#  `doctor all` VERT sans avoir rien vérifié de B, et une sauvegarde annoncée
#  réussie SANS une seule conversation LibreChat. Aucun des trois ne pouvait
#  s'en apercevoir : c'est le défaut n°1 du registre de l'ADR-005.
#
#  La correction : ais_ui_profile / ais_ui_is_b (bin/lib/common.sh) sont le seul
#  interpréteur, et il REFUSE ce qu'il ne connaît pas (code 78). Ce contrôle
#  interdit à une quatrième comparaison manuelle de réapparaître.
print(u"\n[27] AI_STACK_UI interprété uniquement par bin/lib/common.sh")
import glob as _g27
_re_ui = re.compile(r'AI_STACK_UI[^\n]*?=[^\n]*?"(?:librechat|openwebui)"')
_fichiers27 = ['ai-manager.sh'] + sorted(_g27.glob('bin/lib/*.sh')) + sorted(_g27.glob('scripts/*.sh'))
_coupables = []
for _chemin in _fichiers27:
    if _chemin.endswith('lib/common.sh'):
        continue                      # le point de décision unique, légitime
    for _n, _ligne in enumerate(io.open(_chemin, encoding='utf-8').read().splitlines(), 1):
        _nu = _ligne.strip()
        if _nu.startswith('#'):
            continue                  # les commentaires citent la variable
        if _re_ui.search(_ligne):
            _coupables.append((_chemin, _n, _nu[:70]))
if _coupables:
    for _f, _n, _t in _coupables:
        bad(u"%s:%d compare AI_STACK_UI à la main — utilisez `ais_ui_is_b` : "
            u"une comparaison de chaîne traite toute valeur inconnue comme le "
            u"scénario A, en silence  →  %s" % (_f, _n, _t))
else:
    good(u"aucune comparaison manuelle dans les %d scripts : "
         u"ais_ui_profile/ais_ui_is_b font foi" % (len(_fichiers27) - 1))

#  ⚠ LE POINT DE DÉCISION EST ÉPROUVÉ EN L'EXÉCUTANT, PAS EN LE LISANT.
#    La première version de ce contrôle cherchait la chaîne "ais_die 78" dans
#    le corps d'ais_ui_profile. Le test négatif l'a prise en défaut : déplacer
#    le `ais_die` sur une branche INATTEIGNABLE laissait la chaîne en place et
#    le contrôle vert, alors que la fonction acceptait désormais n'importe
#    quelle valeur. Un contrôle qui lit du texte atteste de la présence d'un
#    mot, pas d'un comportement. On lance donc réellement la fonction.
_bash27 = ['bash', '-c',
           'set -euo pipefail; export AI_STACK_ROOT="%s"; '
           '. "$AI_STACK_ROOT/bin/lib/common.sh"; %s' % (os.getcwd(), '%s')]
def _essai27(corps, env_ui):
    argv = list(_bash27); argv[2] = argv[2] % corps
    e = dict(os.environ); e['AI_STACK_UI'] = env_ui
    r = subprocess.run(argv, capture_output=True, text=True, env=e)
    return r.returncode, r.stdout.strip()

_rc, _ = _essai27('ais_ui_profile', 'valeur-invalide')
if _rc != 78:
    bad(u"ais_ui_profile n'a PAS refusé AI_STACK_UI=valeur-invalide "
        u"(code %d au lieu de 78) : une faute de frappe dans .env "
        u"repasserait en scénario A sans le dire" % _rc)
else:
    good(u"ais_ui_profile exécutée sur une valeur inconnue : refus, code 78")

_rc, _sortie = _essai27('if ais_ui_is_b; then :; fi; echo POURSUITE', 'valeur-invalide')
if _rc != 78 or 'POURSUITE' in _sortie:
    bad(u"ais_ui_is_b a laissé le script POURSUIVRE sur une valeur inconnue "
        u"(code %d, sortie %r) : `ais_die` s'exécute dans une substitution de "
        u"commande et ne tue que le sous-shell — l'appelant repart en "
        u"scénario A APRÈS avoir affiché l'erreur, code de sortie 0" % (_rc, _sortie))
else:
    good(u"ais_ui_is_b interrompt réellement l'appelant (code 78, rien après)")

for _ui, _attendu in (('librechat', 'ui-b'), ('openwebui', 'ui-a'), ('', 'ui-a')):
    _rc, _sortie = _essai27('ais_ui_profile', _ui)
    if _rc != 0 or _sortie != _attendu:
        bad(u"AI_STACK_UI=%r donne %r (code %d) au lieu de %r"
            % (_ui, _sortie, _rc, _attendu))
    else:
        good(u"AI_STACK_UI=%-9r → profil Compose %s" % (_ui or u'(vide)', _attendu))


# --- 28. l'en-tête de CE fichier décrit-il CE fichier ? ---------------------
#  POURQUOI — LA CONSIGNE NE POUVAIT PAS ÉCHOUER.
#
#  L'en-tête énumère les contrôles un par un. Il a annoncé TREIZE contrôles
#  pendant que le script en exécutait VINGT-DEUX : neuf contrôles livrés,
#  documentés nulle part, et un lecteur qui croyait connaître la couverture du
#  script en avait une image fausse — précisément le reproche que ce fichier
#  adresse à tout le reste du dépôt.
#
#  La correction d'alors avait été d'ajouter, en bas de l'en-tête, un « ⚠ tenir
#  cette liste à jour ». C'est-à-dire un vœu. Rien ne l'appliquait, rien ne
#  pouvait signaler qu'il avait été oublié : exactement la forme de garantie
#  que l'ADR-005 recense comme la plus coûteuse — celle qui rassure sans rien
#  garantir.
#
#  Ce contrôle transforme le vœu en contrainte : il compare le nombre annoncé,
#  la liste numérotée de l'en-tête, et les `print(u"\n[N] …")` réellement
#  exécutés. Ajouter un contrôle sans le documenter fait désormais ÉCHOUER
#  le script, à la ligne près.
print(u"\n[28] Cet en-tête décrit-il ce que le script exécute ?")
_src28 = io.open(__file__, encoding='utf-8').read()
_entete28 = _src28.split(u'# ======', 3)[2]          # le grand bloc de commentaire

#  ⚠ On découpe l'INVENTAIRE et non l'en-tête entier. Deux pièges rencontrés en
#    écrivant ce contrôle, tous deux dus à une lecture trop large :
#      · le bloc « CODE DE SORTIE » énumère « 0 » et « 1 » avec la même mise en
#        forme que l'inventaire — ils étaient comptés comme des contrôles ;
#      · la phrase « LES CINQ ⭐ … » contient elle-même un ⭐, faussant le
#        décompte des étoiles d'une unité.
#    Un contrôle qui se trompe de périmètre produit un échec faux, ce qui use
#    la confiance aussi sûrement qu'un contrôle qui ne voit rien.
_inventaire28 = _entete28.split(u"chacun aurait empêché sa livraison", 1)[-1]
#    La coupe se fait AVANT « LES CINQ ⭐ … » et non avant « SONT LA RAISON » :
#    couper plus loin laissait le ⭐ de cette phrase dans l'inventaire et
#    faisait compter six étoiles pour cinq contrôles — le contrôle échouait
#    sur sa propre lecture. Vu en le testant, pas en le relisant.
_inventaire28 = re.split(r'#\s+LES [A-ZÀ-Ü]+ ⭐', _inventaire28, maxsplit=1)[0]

#  a) les contrôles réellement exécutés, dans l'ordre d'apparition
_executes = [int(n) for n in re.findall(r'^print\(u"\\n\[(\d+)\]', _src28, re.M)]
#  b) les contrôles décrits par l'inventaire de l'en-tête
_decrits  = [int(n) for n in re.findall(r'^#\s+(\d+)\s{2,}\S', _inventaire28, re.M)]
#  c) le nombre annoncé en toutes lettres, doublé en chiffres
#  Le nombre en toutes lettres peut compter plusieurs mots — « TRENTE ET UN ».
#  La première version n'acceptait qu'un seul mot et a déclaré l'en-tête
#  invérifiable en passant de trente à trente et un : un contrôle qui échoue
#  sur sa propre grammaire, pas sur le fichier qu'il surveille.
_annonce  = re.search(r'Les [A-ZÀ-Ü][A-ZÀ-Ü \-]* \((\d+)\)', _entete28)

_manque_doc = sorted(set(_executes) - set(_decrits))
_manque_code = sorted(set(_decrits) - set(_executes))
if _manque_doc:
    bad(u"contrôle(s) %s exécuté(s) mais ABSENT(S) de l'inventaire de l'en-tête : "
        u"un lecteur croira la couverture plus étroite qu'elle n'est"
        % u', '.join(str(n) for n in _manque_doc))
if _manque_code:
    bad(u"contrôle(s) %s annoncé(s) par l'en-tête mais JAMAIS exécuté(s) : "
        u"l'en-tête promet une garantie que le script ne rend pas"
        % u', '.join(str(n) for n in _manque_code))
if _executes != sorted(set(_executes)):
    bad(u"la numérotation des contrôles exécutés n'est ni croissante ni unique : %s"
        % _executes)
if _annonce is None:
    bad(u"l'en-tête n'annonce plus le nombre de contrôles en chiffres "
        u"(forme attendue : « Les VINGT-HUIT (28) … ») — il redeviendrait "
        u"invérifiable")
elif int(_annonce.group(1)) != len(_executes):
    bad(u"l'en-tête annonce %s contrôles, le script en exécute %d"
        % (_annonce.group(1), len(_executes)))
if not (_manque_doc or _manque_code or _annonce is None
        or int(_annonce.group(1)) != len(_executes)):
    good(u"les %d contrôles exécutés sont tous décrits, et le nombre annoncé "
         u"correspond" % len(_executes))

#  ⚠ Et le nom des ⭐ : l'en-tête les compte en toutes lettres. S'il en dit
#    QUATRE alors qu'il en marque cinq, c'est la même dérive en plus petit.
_etoiles = len(re.findall(u'⭐', _inventaire28))
_mots = {2: u'DEUX', 3: u'TROIS', 4: u'QUATRE', 5: u'CINQ', 6: u'SIX',
         7: u'SEPT', 8: u'HUIT', 9: u'NEUF', 10: u'DIX'}
if (u'LES %s ⭐' % _mots.get(_etoiles, u'?')) not in _entete28:
    bad(u"l'en-tête marque %d ⭐ mais n'annonce pas « LES %s ⭐ »"
        % (_etoiles, _mots.get(_etoiles, u'?')))
else:
    good(u"les %d contrôles ⭐ (pannes tous voyants au vert) sont annoncés comme tels"
         % _etoiles)

#  ⚠ ET LE MÊME NOMBRE, LÀ OÙ L'UTILISATEUR LE LIT VRAIMENT.
#    Tenir l'en-tête à jour ne sert à rien si le README et l'ARCHITECTURE
#    continuent d'annoncer un autre chiffre : le lecteur ne fait pas la
#    différence entre « 22 contrôles » écrit dans la doc et 28 exécutés — il
#    croit simplement connaître la couverture. C'est le cas qui existait au
#    moment d'écrire ce contrôle : quatre passages de la doc annonçaient 22.
#
#    DEUX PRÉCAUTIONS APPRISES EN L'ÉCRIVANT :
#      · On lit le nombre de tests du garde-fou en EXÉCUTANT
#        test-context-guard.py, parce qu'il le calcule à l'exécution
#        (`self.ok + len(self.ko)`) : aucun littéral à relire dans le fichier.
#        Chercher un nombre écrit en dur aurait donné un contrôle qui ne
#        vérifie rien — la première version le faisait.
#      · On cherche les chiffres dans une FENÊTRE autour de chaque mention de
#        l'outil, et non sur la seule ligne : la phrase fautive
#        « Aucun de ses vingt-deux contrôles n'est théorique » ne nomme pas
#        l'outil, elle se rapporte à la phrase précédente. Une lecture ligne
#        à ligne l'avait laissée passer.
#        ⚠ Les nombres cités dans CE commentaire sont écrits en toutes
#          lettres à dessein : en chiffres, ce contrôle se signalerait
#          lui-même sur ses propres exemples historiques.
#  Troisième sujet : le NOMBRE DE SCRIPTS analysés par le contrôle 16. Il est
#  annoncé dans l'ARCHITECTURE et dans l'ADR-005 (« sur les 17 scripts ») et il
#  a déjà dérivé : la livraison est passée de 16 à 17 scripts avec
#  verify-scenario-b.sh, sans que la phrase bouge. Le lecteur croyait la
#  couverture complète alors qu'elle l'était devenue par accident.
_sujets28 = {
    u'config': (u'%d contrôles' , [u'doctor config', u'verify-coherence'],
                len(_executes)),
    u'guard':  (u'%d tests'     , [u'doctor guard',  u'test-context-guard'],
                None),
    u'scripts': (u'%d scripts'  , [u'shellcheck', u'bash -n'],
                 len(['ai-manager.sh'] + sorted(_g27.glob('bin/lib/*.sh'))
                     + sorted(_g27.glob('scripts/*.sh')))),
}
#  Le nombre RÉEL de tests du garde-fou : on le demande au fichier qui le sait.
try:
    _r28 = subprocess.run([sys.executable, 'scripts/test-context-guard.py'],
                          capture_output=True, text=True, timeout=120)
    _m28 = re.search(r'(\d+)/(\d+) tests? passent', _r28.stdout)
    _sujets28[u'guard'] = (_sujets28[u'guard'][0], _sujets28[u'guard'][1],
                           int(_m28.group(2)) if _m28 else None)
except Exception as _e28:                                    # noqa: BLE001
    _sujets28[u'guard'] = (_sujets28[u'guard'][0], _sujets28[u'guard'][1], None)

#  ⚠ TOUS LES FICHIERS, PAS TROIS FICHIERS CHOISIS.
#    La première version n'inspectait que README.md, ARCHITECTURE.md et
#    ai-manager.sh. Deux annonces périmées — « vingt-cinq » — dormaient dans
#    scripts/verify-scenario-b.sh — un fichier qui parle de `doctor config`
#    dans son en-tête ET dans son verdict final. Un contrôle anti-dérive dont
#    le périmètre est écrit à la main dérive lui aussi : on balaie désormais
#    tous les scripts et toute la documentation.
_LIBELLE28 = {u'config':  u'`doctor config`',
              u'guard':   u'`doctor guard`',
              u'scripts': u'le contrôle 16 (lint de tous les scripts)'}
_docs28 = [u'README.md', u'ai-manager.sh'] \
        + sorted(_g27.glob('docs/*.md')) \
        + sorted(_g27.glob('docs/adr/*.md')) \
        + sorted(_g27.glob('scripts/*.sh')) \
        + sorted(_g27.glob('scripts/*.py')) \
        + sorted(_g27.glob('bin/lib/*.sh'))
for _cle, (_forme, _marqueurs, _reel) in sorted(_sujets28.items()):
    if _reel is None:
        bad(u"nombre réel de tests du garde-fou introuvable : le contrôle ne "
            u"peut pas vérifier ce que la documentation en annonce")
        continue
    _ecarts = []
    for _doc in _docs28:
        try:
            _lignes = io.open(_doc, encoding='utf-8').read().splitlines()
        except IOError:
            bad(u"%s est introuvable : la documentation fait partie de la livraison"
                % _doc)
            continue
        #  Fenêtre de ±6 lignes autour de chaque mention de l'outil.
        _zone = set()
        for _i, _l in enumerate(_lignes):
            if any(_mk in _l for _mk in _marqueurs):
                _zone.update(range(max(0, _i - 6), min(len(_lignes), _i + 7)))
        _mot = {u'config': u'contrôles?', u'guard': u'tests?',
                u'scripts': u'scripts'}[_cle]
        for _i in sorted(_zone):
            for _m in re.finditer(r'(\d+)\s+' + _mot, _lignes[_i]):
                if int(_m.group(1)) != _reel:
                    _ecarts.append((_doc, _i + 1, int(_m.group(1)),
                                    _lignes[_i].strip()[:64]))
    if _ecarts:
        for _doc, _n, _v, _t in _ecarts:
            bad(u"%s:%d annonce %d %s pour %s, il y en a %d  →  %s"
                % (_doc, _n, _v, _mot.replace(u'?', u''),
                   _LIBELLE28[_cle], _reel, _t))
    else:
        #  ⚠ On nomme le SUJET, pas la clé du dictionnaire. La première version
        #    écrivait « `doctor scripts` », une commande qui n'existe pas :
        #    un message d'erreur qui invente une commande envoie l'utilisateur
        #    droit dans le mur, et fait douter du reste du diagnostic.
        good(u"%s : les %d %s sont annoncés au bon nombre dans les %d fichiers "
             u"balayés" % (_LIBELLE28[_cle], _reel, _mot.replace(u'?', u''),
                           len(_docs28)))


# --- 29. le tableau de bord dit-il la vérité, dans LES DEUX scénarios ? ----
#  POURQUOI — TROIS DÉFAUTS DANS LA COMMANDE LA PLUS UTILISÉE, AUCUN VISIBLE.
#
#  `status` est la commande qu'on tape en premier quand quelque chose cloche.
#  Trois défauts y coexistaient, et les 28 contrôles précédents — tous
#  statiques — ne pouvaient en voir aucun :
#
#    a) TOUT service arrêté affichait « type « container » non géré — corrigez
#       le catalogue ». Le message de repli, destiné aux seuls types inconnus,
#       était posé AVANT le `case` et n'était réécrit que dans la branche
#       ACTIF. Il accusait donc le catalogue, qui était juste, dans l'état le
#       plus courant de la stack.
#    b) La liste des conteneurs était figée sur le scénario A : en scénario B,
#       LibreChat, MongoDB et la façade MCP n'apparaissaient NULLE PART, et
#       « open-webui ARRÊTÉ » s'affichait comme si c'était une anomalie.
#    c) « Chat quotidien » et « Accès distant » pointaient toujours vers le
#       port d'Open WebUI — donc, en scénario B, vers un port où rien
#       n'écoute. C'est la ligne que l'utilisateur copie-colle.
#
#  Aucun de ces trois n'est une faute de cohérence entre fichiers : ce sont des
#  fautes de COMPORTEMENT. On exécute donc réellement la commande, dans une
#  racine temporaire (`--root`), sous les deux scénarios.
print(u"\n[29] Le tableau de bord `status`, exécuté sous les deux scénarios")
import shutil as _sh29, tempfile as _tf29
_racine29 = _tf29.mkdtemp(prefix='ais-status-')
try:
    os.symlink(os.path.abspath('bin'), os.path.join(_racine29, 'bin'))
    _env29 = io.open('.env.example', encoding='utf-8').read()
    #  Les valeurs CHANGEME feraient échouer ais_assert_no_placeholder : on les
    #  remplace par une valeur hexadécimale de longueur plausible. Ce .env ne
    #  sert qu'à faire tourner `status`, il n'atteint jamais un service.
    _env29 = re.sub(r'CHANGEME[A-Za-z0-9_-]*',
                    '0123456789abcdef0123456789abcdef', _env29)

    def _status29(ui, recherche='false'):
        _t = re.sub(r'(?m)^AI_STACK_UI=.*$', 'AI_STACK_UI="%s"' % ui, _env29)
        _t = re.sub(r'(?m)^LIBRECHAT_SEARCH=.*$',
                    'LIBRECHAT_SEARCH="%s"' % recherche, _t)
        _f = os.path.join(_racine29, '.env')
        io.open(_f, 'w', encoding='utf-8').write(_t)
        os.chmod(_f, 0o600)
        _r = subprocess.run(['bash', './ai-manager.sh', '--root', _racine29, 'status'],
                            capture_output=True, text=True, timeout=180,
                            env=dict(os.environ, NO_COLOR='1', AI_STACK_LOG_LEVEL='error'))
        return _r.returncode, _r.stdout

    _rc_a, _out_a = _status29('openwebui')
    _rc_b, _out_b = _status29('librechat', 'true')

    if _rc_a != 0 or _rc_b != 0:
        bad(u"`status` sort en erreur (scénario A : %d, scénario B : %d) — "
            u"la commande la plus utilisée de l'outil ne va pas au bout"
            % (_rc_a, _rc_b))
    else:
        good(u"`status` s'exécute jusqu'au bout dans les deux scénarios")

    #  a) le diagnostic de repli ne doit apparaître pour AUCUN service
    _faux = [l.strip() for l in (_out_a + _out_b).splitlines()
             if 'corrigez le catalogue' in l]
    if _faux:
        bad(u"%d ligne(s) de `status` accusent le catalogue alors qu'il est "
            u"correct — le message de repli des types inconnus s'affiche pour "
            u"des services simplement arrêtés  →  %s"
            % (len(_faux), _faux[0][:70]))
    else:
        good(u"aucun service correct n'est accusé d'être « non géré »")

    #  b) chaque scénario montre SES services d'interface, et pas ceux de l'autre
    _attendu = {
        u'A': (_out_a, ['open-webui'], ['librechat', 'mongodb', 'ai-bus-mcp']),
        u'B': (_out_b, ['librechat', 'mongodb', 'ai-bus-mcp', 'meilisearch'],
               ['open-webui']),
    }
    _pb = []
    for _sc, (_out, _doit, _ne_doit_pas) in sorted(_attendu.items()):
        _lignes = [l for l in _out.splitlines() if 'SERVICES APPLICATIFS' in l
                   or re.match(r'^  [a-z0-9-]+ +(ACTIF|ARRÊTÉ|DÉGRADÉ|EXTERNE|INCONNU)', l)]
        _bloc = u"\n".join(_lignes)
        for _svc in _doit:
            if not re.search(r'^  %s ' % re.escape(_svc), _bloc, re.M):
                _pb.append(u"scénario %s : %s absent du tableau" % (_sc, _svc))
        for _svc in _ne_doit_pas:
            if re.search(r'^  %s ' % re.escape(_svc), _bloc, re.M):
                _pb.append(u"scénario %s : %s affiché alors qu'il relève de "
                           u"l'autre scénario (ligne ARRÊTÉ lue comme une panne)"
                           % (_sc, _svc))
    if _pb:
        for _m in _pb:
            bad(_m)
    else:
        good(u"chaque scénario affiche ses services d'interface, et seulement eux")

    #  c) l'adresse du chat suit le scénario
    def _url_chat(_out):
        _m = re.search(r'Chat quotidien\s+http://\S+:(\d+)', _out)
        return _m.group(1) if _m else None
    _p_a, _p_b = _url_chat(_out_a), _url_chat(_out_b)
    _attendus = {}
    for _cle, _var in ((u'A', 'OPENWEBUI_PORT'), (u'B', 'LIBRECHAT_PORT')):
        _m = re.search(r'(?m)^%s="?(\d+)"?' % _var, _env29)
        _attendus[_cle] = _m.group(1) if _m else None
    if _p_a != _attendus[u'A'] or _p_b != _attendus[u'B']:
        bad(u"« Chat quotidien » annonce le port %s en scénario A (attendu %s) "
            u"et %s en scénario B (attendu %s) : l'utilisateur est envoyé vers "
            u"un port où rien n'écoute"
            % (_p_a, _attendus[u'A'], _p_b, _attendus[u'B']))
    else:
        good(u"« Chat quotidien » pointe vers %s en A et %s en B"
             % (_p_a, _p_b))
finally:
    _sh29.rmtree(_racine29, ignore_errors=True)


# --- 30. `secrets init` sur une installation NEUVE -------------------------
#  POURQUOI — LA TOUTE PREMIÈRE COMMANDE D'UNE INSTALLATION S'ARRÊTAIT EN VOL.
#
#  Le CLI ne charge .env que s'il existe : c'est délibéré, `secrets init` doit
#  pouvoir tourner avant. Mais la commande utilisait ensuite AI_STACK_CONF —
#  une variable qui n'est définie QUE dans .env. Sur une machine neuve, sous
#  `set -u`, elle s'interrompait donc sur « AI_STACK_CONF: unbound variable » :
#    · APRÈS avoir généré les 21 secrets (une colonne de lignes vertes),
#    · AVANT de remplacer __SEARXNG_SECRET__ dans conf/searxng/settings.yml.
#  Ce marqueur restait alors le secret réel de SearXNG : un littéral identique
#  sur toutes les installations de cette stack, donc publiquement connu — la
#  faille que le bloc de substitution existe précisément pour empêcher.
#  Les avertissements finaux (« SAUVEGARDEZ .env ») n'étaient pas affichés.
#
#  Aucun contrôle statique ne pouvait le voir : la variable est correctement
#  écrite, correctement orthographiée, et déclarée dans .env.example. Seule son
#  ABSENCE À CET INSTANT pose problème. On exécute donc la commande, dans une
#  racine neuve où .env n'existe pas encore.
print(u"\n[30] `secrets init` sur une installation neuve (.env inexistant)")
_r30 = _tf29.mkdtemp(prefix='ais-secrets-')
try:
    os.symlink(os.path.abspath('bin'), os.path.join(_r30, 'bin'))
    #  ⚠ conf/ est COPIÉ, jamais lié : `secrets init` réécrit
    #    conf/searxng/settings.yml pour y injecter le secret. Un lien
    #    symbolique ferait écrire le contrôle dans le dépôt lui-même — il
    #    remplacerait le marqueur par un vrai secret et le laisserait là.
    #    (Constaté en écrivant ce contrôle : le dépôt a dû être restauré.)
    _sh29.copytree('conf', os.path.join(_r30, 'conf'))
    _sh29.copy('.env.example', os.path.join(_r30, '.env.example'))

    _res30 = subprocess.run(['bash', './ai-manager.sh', '--root', _r30,
                             'secrets', 'init'],
                            capture_output=True, text=True, timeout=180,
                            env=dict(os.environ, NO_COLOR='1'))
    if _res30.returncode != 0:
        _der = [l for l in (_res30.stdout + _res30.stderr).splitlines() if l.strip()]
        bad(u"`secrets init` échoue sur une installation neuve (code %d) — "
            u"c'est la toute première commande que tape un utilisateur  →  %s"
            % (_res30.returncode, (_der[-1] if _der else u'')[:90]))
    else:
        good(u"`secrets init` va au bout sur une racine sans .env")

    _env30 = os.path.join(_r30, '.env')
    if not os.path.isfile(_env30):
        bad(u"`secrets init` n'a pas créé .env")
    else:
        _t30 = io.open(_env30, encoding='utf-8').read()
        _restants = [l.split('=')[0] for l in _t30.splitlines()
                     if not l.lstrip().startswith('#') and 'CHANGEME' in l]
        if _restants:
            bad(u"%d secret(s) restent à CHANGEME après `secrets init` : %s — "
                u"une valeur identique sur toutes les installations"
                % (len(_restants), u', '.join(_restants)))
        else:
            good(u"aucun CHANGEME ne survit à `secrets init`")

        #  Longueurs imposées par LibreChat : fausses, elles ne bloquent pas le
        #  démarrage — elles cassent le déchiffrement bien plus tard.
        _lg = {'LIBRECHAT_CREDS_KEY': 64, 'LIBRECHAT_CREDS_IV': 32}
        _mauvaises = []
        for _v, _n in sorted(_lg.items()):
            _m = re.search(r'(?m)^%s="?([^"\n]*)"?$' % _v, _t30)
            _val = _m.group(1) if _m else u''
            if len(_val) != _n or not re.match(r'^[0-9a-f]+$', _val):
                _mauvaises.append(u"%s : %d caractères (attendu %d hexadécimaux)"
                                  % (_v, len(_val), _n))
        if _mauvaises:
            for _m30 in _mauvaises:
                bad(u"%s — LibreChat démarrera quand même et échouera plus tard "
                    u"au chiffrement des identifiants" % _m30)
        else:
            good(u"CREDS_KEY (64) et CREDS_IV (32) générés aux longueurs exactes")

        _perm = oct(os.stat(_env30).st_mode & 0o777)[-3:]
        if _perm not in ('600', '400'):
            bad(u".env généré en %s : il contient tous les secrets en clair" % _perm)
        else:
            good(u".env généré en %s" % _perm)

    #  Le marqueur de SearXNG ne doit plus exister nulle part.
    _sx = os.path.join(_r30, 'conf', 'searxng', 'settings.yml')
    if os.path.isfile(_sx) and '__SEARXNG_SECRET__' in io.open(_sx, encoding='utf-8').read():
        bad(u"__SEARXNG_SECRET__ subsiste après `secrets init` : ce littéral "
            u"DEVIENT le secret de SearXNG, identique sur toute installation "
            u"de cette stack — rien ne casse, et c'est le problème")
    else:
        good(u"le marqueur __SEARXNG_SECRET__ a bien été remplacé")
finally:
    _sh29.rmtree(_r30, ignore_errors=True)


# --- 31. tout montage de l'hôte est sauvegardé, ou écarté par écrit ---------
#  POURQUOI — L'OUBLI DE SAUVEGARDE NE SE VOIT QU'À LA RESTAURATION.
#
#  Chaque service à état monte un répertoire de l'hôte. Trois d'entre eux ne
#  figuraient dans aucune des deux listes de sauvegarde — data/redis (cache,
#  aujourd'hui data/valkey),
#  data/meilisearch (index dérivé) et sandbox (sas d'échange). Les trois
#  exclusions sont justifiées ; le problème est qu'elles n'étaient écrites
#  NULLE PART. Rien ne distinguait « écarté sciemment » d'« oublié », et le
#  jour où un service est ajouté avec ses données, la sauvegarde s'en serait
#  passée exactement pareil : sans un mot.
#
#  La boucle de backup.sh fait `[ -d "${src}" ] || continue` — un répertoire
#  absent de la liste ne produit donc même pas d'avertissement. La sauvegarde
#  se conclut par « TERMINÉE », et l'absence se découvre le jour où l'on
#  restaure, c'est-à-dire le pire jour possible.
#
#  Ce contrôle exige une DÉCISION ÉCRITE pour chaque montage : sauvegardé
#  (BACKUP_INCLUDE / BACKUP_STATEFUL) ou explicitement écarté
#  (BACKUP_EXCLUDE_DATA). Aucun troisième cas.
print(u"\n[31] Décision de sauvegarde pour chaque montage de l'hôte")
#  ⚠ SENTINELLE — le dictionnaire `env` a DÉJÀ été écrasé une fois.
#    Le contrôle 19 nommait `env` sa variable locale de plist. Au niveau
#    module, Python n'a pas de portée de bloc : le dictionnaire construit au
#    contrôle 1 à partir de .env.example était donc remplacé par les variables
#    du dernier plist, pour tous les contrôles suivants. Le symptôme, ici,
#    n'a PAS été une erreur mais un silence — « aucun montage détecté ».
#    Cette ligne fait de l'écrasement une panne bruyante.
if 'AI_STACK_ROOT' not in env or 'BACKUP_STATEFUL' not in env:
    bad(u"le dictionnaire `env` ne contient plus les variables de "
        u".env.example : un contrôle précédent l'a écrasé, et tous les "
        u"contrôles qui le lisent ensuite comparent au mauvais dictionnaire")
_racine31 = env.get('AI_STACK_ROOT', '')

def _resoudre31(chaine):
    return re.sub(r'\$\{([A-Z0-9_]+)\}', lambda m: env.get(m.group(1), m.group(0)), chaine)

_montages = {}
for _nom, (_svc, _fic) in sorted(tous_les_services().items()):
    for _v in (_svc.get('volumes') or []):
        if not isinstance(_v, str):
            continue                       # volume nommé en forme longue
        _hote = _resoudre31(_v.split(':')[0])
        if _racine31 and _hote.startswith(_racine31 + '/'):
            _montages.setdefault(os.path.relpath(_hote, _racine31), set()).add(_nom)

_sauve = set(env.get('BACKUP_INCLUDE', '').split()) \
       | set(env.get('BACKUP_STATEFUL', '').split())
_ecarte = set(env.get('BACKUP_EXCLUDE_DATA', '').split())

def _couvert31(chemin, ensemble):
    return any(chemin == c or chemin.startswith(c.rstrip('/') + '/') for c in ensemble)

if not _montages:
    bad(u"aucun montage de l'hôte détecté : le contrôle ne vérifie plus rien "
        u"(AI_STACK_ROOT ou la forme des volumes a changé)")
else:
    _sans_decision, _double = [], []
    for _chemin in sorted(_montages):
        _s, _e = _couvert31(_chemin, _sauve), _couvert31(_chemin, _ecarte)
        if not _s and not _e:
            _sans_decision.append((_chemin, sorted(_montages[_chemin])))
        elif _s and _e:
            _double.append(_chemin)
    for _chemin, _svcs in _sans_decision:
        bad(u"%s (monté par %s) n'est ni sauvegardé ni déclaré dans "
            u"BACKUP_EXCLUDE_DATA : la sauvegarde s'en passera sans un mot, "
            u"et l'absence se découvrira à la restauration"
            % (_chemin, u', '.join(_svcs)))
    for _chemin in _double:
        bad(u"%s est à la fois sauvegardé et déclaré exclu — l'une des deux "
            u"listes ment sur ce que contient l'archive" % _chemin)
    if not _sans_decision and not _double:
        good(u"les %d montages de l'hôte ont tous une décision écrite "
             u"(%d sauvegardés, %d écartés explicitement)"
             % (len(_montages),
                len([c for c in _montages if _couvert31(c, _sauve)]),
                len([c for c in _montages if _couvert31(c, _ecarte)])))

#  Et l'inverse : une exclusion déclarée pour un montage qui n'existe plus est
#  une décision périmée, qui donne l'illusion d'un arbitrage encore d'actualité.
_perimees = [c for c in sorted(_ecarte)
             if not any(m == c or m.startswith(c.rstrip('/') + '/') for m in _montages)]
if _perimees:
    bad(u"BACKUP_EXCLUDE_DATA écarte %s, qui n'est monté par aucun service : "
        u"exclusion périmée" % u', '.join(_perimees))
else:
    good(u"aucune exclusion périmée dans BACKUP_EXCLUDE_DATA")


# --- 32. les ADR cités par la documentation existent dans la livraison ------
#  POURQUOI — UNE RÉFÉRENCE CROISÉE FAUSSE COÛTE PLUS QU'UNE ABSENCE.
#
#  ARCHITECTURE.md renvoie six fois à un « ADR-00X » pour le raisonnement
#  complet derrière un arbitrage. Ces six documents n'existaient QUE dans le
#  projet claude.ai : l'archive que l'utilisateur extrait sur son Mac les
#  citait sans les contenir. Le lecteur suivait un renvoi vers rien.
#
#  Et un renvoi peut aussi désigner le mauvais document, ce qui est pire : deux
#  ADR pointaient « ADR-001 » pour, l'un le choix de Colima, l'autre le bus de
#  capacités — alors qu'ADR-001 traite du sort d'Open WebUI Pipelines. Le
#  lecteur arrive sur un texte sans rapport et doute alors de tout le reste.
#
#  Ce contrôle vérifie les deux : que chaque ADR cité existe, et qu'il porte
#  bien le numéro annoncé dans son propre titre.
print(u"\n[32] Les ADR cités existent et portent le bon numéro")
_docs32 = ['README.md', 'docs/ARCHITECTURE.md'] + sorted(_g27.glob('docs/adr/*.md'))
_cites = set()
for _f32 in _docs32:
    try:
        _t32 = io.open(_f32, encoding='utf-8').read()
    except IOError:
        continue
    _cites.update(re.findall(r'ADR[-\u2011 ]?(\d{3})', _t32))

_fichiers32 = {}
for _f32 in sorted(_g27.glob('docs/adr/*.md')):
    _m32 = re.search(r'ADR-(\d{3})', os.path.basename(_f32))
    if _m32:
        _fichiers32[_m32.group(1)] = _f32

_absents = sorted(_cites - set(_fichiers32))
if _absents:
    bad(u"ADR cité(s) par la documentation mais absent(s) de docs/adr/ : %s — "
        u"l'archive renvoie le lecteur vers un document qu'elle ne contient pas"
        % u', '.join(u'ADR-' + n for n in _absents))
elif not _cites:
    bad(u"aucun ADR cité nulle part : soit la documentation a perdu ses renvois, "
        u"soit ce contrôle ne sait plus les reconnaître")
else:
    good(u"les %d ADR cités sont tous livrés dans docs/adr/" % len(_cites))

#  Le titre de chaque fichier doit porter son propre numéro : un fichier
#  ADR-004 dont le titre annonce « ADR-003 » est un renvoi faux de plus.
_mal_titres = []
for _num, _f32 in sorted(_fichiers32.items()):
    _premiere = io.open(_f32, encoding='utf-8').readline()
    if ('ADR-%s' % _num) not in _premiere:
        _mal_titres.append((os.path.basename(_f32), _premiere.strip()[:60]))
if _mal_titres:
    for _b32, _t32 in _mal_titres:
        bad(u"%s : son titre n'annonce pas son propre numéro  →  %s" % (_b32, _t32))
else:
    good(u"les %d fichiers ADR portent le numéro annoncé par leur titre"
         % len(_fichiers32))



# --- 33. aucune liste Markdown avalee par le paragraphe qui la precede ------
#  POURQUOI — UN DÉFAUT QUI NE SE VOIT QUE CHEZ LE LECTEUR.
#
#  Signalé par l'utilisateur : « j'ai un bug d'affichage ». Six listes à puces
#  d'ADR-001 et ADR-002 s'affichaient en tirets bruts, en pavé de texte, au
#  lieu de puces. La cause tient en une ligne manquante :
#
#      **Positives**            ← étiquette en gras
#      - Accès à des capacités…   ← liste COLLÉE à l'étiquette
#
#  Sans ligne vide, python-markdown — comme la plupart des lecteurs Markdown
#  hors CommonMark strict — avale la liste dans le paragraphe. Le fichier .md
#  reste parfaitement lisible dans un éditeur : c'est précisément ce qui rend
#  le défaut invisible à la relecture. Il n'apparaît qu'une fois rendu, dans
#  la page publiée ou sur une forge — c'est-à-dire chez le lecteur, jamais
#  chez l'auteur.
#
#  ⚠ Ce contrôle RÉINSTALLE la règle n°5 : quand la bibliothèque `markdown`
#    est disponible, il REND réellement le fichier et regarde où la puce
#    atterrit — dans un <li> ou dans un <p>. C'est le symptôme lui-même, pas
#    une heuristique sur la source. Si la bibliothèque manque, il retombe sur
#    une analyse de la source et LE DIT : un repli muet transformerait ce
#    contrôle en décoration.
print(u"\n[33] Aucune liste Markdown avalée par le paragraphe précédent")
_docs33 = ['README.md', 'docs/ARCHITECTURE.md'] + sorted(_g27.glob('docs/adr/*.md'))
_avalees = []
try:
    import markdown as _md33
except ImportError:
    _md33 = None

if _md33 is not None:
    _rendu = _md33.Markdown(extensions=['tables', 'fenced_code', 'attr_list', 'sane_lists'])
    _puce33 = re.compile(r'(?:^|<br\s*/?>|\n)\s*(?:[-*+]|\d+[.)])\s+\S')
    for _f33 in _docs33:
        try:
            _rendu.reset()
            _html33 = _rendu.convert(io.open(_f33, encoding='utf-8').read())
        except IOError:
            continue
        for _p33 in re.findall(r'<p>(.*?)</p>', _html33, flags=re.S):
            #  Le contenu d'un <code> peut légitimement commencer par un tiret
            #  (une option de commande) : on le retire avant de chercher.
            if _puce33.search(re.sub(r'<code>.*?</code>', '', _p33, flags=re.S)):
                _avalees.append((_f33, re.sub(r'<[^>]+>', '', _p33).strip()[:70]))
    _methode33 = u'rendu réel'
else:
    #  Repli annoncé : on suit l'état « suis-je dans une liste ? » pour ne pas
    #  confondre une puce collée avec la continuation indentée d'une puce
    #  précédente — confusion qui produisait vingt faux positifs.
    _etiq33 = re.compile(r'^\s{0,3}(?:[-*+]\s+|\d+[.)]\s+)\S')
    for _f33 in _docs33:
        try:
            _lignes33 = io.open(_f33, encoding='utf-8').read().split('\n')
        except IOError:
            continue
        _code33, _liste33 = False, False
        for _i33, _l33 in enumerate(_lignes33):
            if _l33.lstrip().startswith('```'):
                _code33 = not _code33
                continue
            if _code33:
                continue
            if not _l33.strip():
                continue
            _est_puce = bool(_etiq33.match(_l33))
            _indente = bool(re.match(r'^\s{2,}\S', _l33))
            if _est_puce:
                _prec = _lignes33[_i33 - 1] if _i33 else ''
                if _prec.strip() and not _liste33:
                    _avalees.append((_f33, _l33.strip()[:70]))
                _liste33 = True
            elif not _indente:
                _liste33 = False
    _methode33 = u'analyse de la source (bibliothèque `markdown` absente)'

if _avalees:
    for _f33, _extrait33 in _avalees:
        bad(u"%s : liste rendue en texte brut — il manque une ligne vide "
            u"avant  « %s »" % (_f33, _extrait33))
else:
    good(u"les %d documents Markdown rendent leurs listes en listes (%s)"
         % (len(_docs33), _methode33))


# --- 34. Dépendances Python verrouillées, avec empreintes -------------------
#  POURQUOI — LiteLLM A ÉTÉ COMPROMIS DEUX FOIS SUR PyPI EN 2026 (ADR-007).
#
#  Jusqu'en v1.7, les venvs s'installaient SANS VERSION (`litellm[proxy]`,
#  `crewai`, `torch`) et `update venvs` faisait `--upgrade`. Une installation
#  lancée pendant la fenêtre d'une version piégée l'aurait exécutée, avec accès
#  à .env — donc à toutes les clés cloud. Rien ne l'aurait signalé : le venv
#  fonctionne parfaitement, il exfiltre en plus.
#
#  Ce contrôle exige que CHAQUE ensemble de dépendances ait son verrou, que
#  chaque paquet du verrou porte une empreinte SHA-256, et que les deux
#  Dockerfiles installent avec `--require-hashes`. Il refuse aussi toute ligne
#  `pip install` ou `uv pip install` qui, dans un script, ne lirait pas un
#  verrou : c'est la porte par laquelle une version non vérifiée rentrerait.
print(u"\n[34] Dépendances Python verrouillées, avec empreintes")
_verrous34 = [([u'conf/python/%s.in' % n], u'conf/python/%s.lock.txt' % n)
              for n in ('litellm', 'mlx', 'audio', 'agents', 'comfyui')]
_verrous34 += [([u'services/%s/requirements.in' % s], u'services/%s/requirements.lock.txt' % s)
               for s in ('ai-bus', 'ai-bus-mcp')]
_verrous34 += [([u'tests/requirements.in'], u'tests/requirements.lock.txt')]
_souci34 = 0
for _ins34, _lock34 in _verrous34:
    if not all(os.path.isfile(x) for x in _ins34) or not os.path.isfile(_lock34):
        bad(u"%s : verrou ou fichier .in manquant" % _lock34)
        _souci34 += 1
        continue
    _txt34 = io.open(_lock34, encoding='utf-8').read()
    _paquets34 = re.findall(r'^([A-Za-z0-9_.\-]+)==\S+', _txt34, re.M)
    _blocs34 = re.split(r'^(?=[A-Za-z0-9_.\-]+==)', _txt34, flags=re.M)[1:]
    _sans34 = [b.split('==')[0] for b in _blocs34 if '--hash=sha256:' not in b]
    if not _paquets34:
        bad(u"%s ne fige aucune version" % _lock34)
        _souci34 += 1
    elif _sans34:
        bad(u"%s : %d paquet(s) SANS empreinte (%s) — `--require-hashes` "
            u"refuserait l'installation" % (_lock34, len(_sans34), u', '.join(_sans34[:5])))
        _souci34 += 1
    else:
        good(u"%-44s %3d paquets, tous avec empreinte" % (_lock34, len(_paquets34)))
for _df34 in (u'services/ai-bus/Dockerfile', u'services/ai-bus-mcp/Dockerfile'):
    _d34 = io.open(_df34, encoding='utf-8').read()
    if not re.search(r'pip install[^\n]*--require-hashes[^\n]*requirements\.lock\.txt', _d34):
        bad(u"%s n'installe pas depuis requirements.lock.txt avec --require-hashes" % _df34)
        _souci34 += 1
_ouverts34 = []
for _sh34 in sorted(_g.glob('scripts/*.sh')) + ['ai-manager.sh']:
    for _n34, _l34 in enumerate(io.open(_sh34, encoding='utf-8'), 1):
        _c34 = _l34.split('#', 1)[0]
        if re.search(r'\b(pip|uv pip) install\b', _c34) and 'require-hashes' not in _c34 \
           and 'install --quiet --upgrade pip' not in _c34:
            _ouverts34.append(u"%s:%d" % (_sh34, _n34))
if _ouverts34:
    bad(u"installation Python HORS verrou : %s" % u', '.join(_ouverts34))
    _souci34 += 1
if _souci34 == 0:
    good(u"Dockerfiles et scripts n'installent QUE depuis des verrous à empreintes")


# --- 35. Variables d'environnement retirées en amont --------------------------
#  POURQUOI — UNE VARIABLE IGNORÉE NE PRODUIT AUCUNE ERREUR.
#
#  La v1.8 en a trouvé deux, chacune désactivant une fonction entière sans un
#  message :
#    · ENABLE_RAG_WEB_SEARCH / RAG_WEB_SEARCH_ENGINE — renommées par
#      Open WebUI : la recherche web restait éteinte ;
#    · EMBEDDING_API_KEY — qu'AnythingLLM ne lit pas pour le moteur
#      generic-openai : toute l'ingestion documentaire partait sans clé (401).
#  Et deux plus anciennes, déjà corrigées : N8N_BASIC_AUTH_* (retirées de n8n
#  1.0, ADR-004) et N8N_RUNNERS_ENABLED (sans effet depuis n8n 2.0).
#  La liste est EXPLICITE : on n'y met que des noms dont la disparition est
#  vérifiée dans le code amont, pas des soupçons.
print(u"\n[35] Variables d'environnement retirées en amont")
_retirees35 = {
    u'ENABLE_RAG_WEB_SEARCH': u'Open WebUI lit désormais ENABLE_WEB_SEARCH',
    u'RAG_WEB_SEARCH_ENGINE': u'Open WebUI lit désormais WEB_SEARCH_ENGINE',
    u'EMBEDDING_API_KEY': u'AnythingLLM (generic-openai) lit GENERIC_OPEN_AI_EMBEDDING_API_KEY',
    u'N8N_BASIC_AUTH_ACTIVE': u'retirée de n8n 1.0 (ADR-004)',
    u'N8N_BASIC_AUTH_USER': u'retirée de n8n 1.0 (ADR-004)',
    u'N8N_BASIC_AUTH_PASSWORD': u'retirée de n8n 1.0 (ADR-004)',
    u'N8N_RUNNERS_ENABLED': u'sans effet depuis n8n 2.0',
}
_souci35 = 0
for _fc35 in (u'compose/compose.yml', u'compose/compose.librechat.yml'):
    _doc35 = yaml.safe_load(io.open(_fc35, encoding='utf-8'))
    for _svc35, _def35 in (_doc35.get('services') or {}).items():
        _env35 = _def35.get('environment') or {}
        _noms35 = _env35.keys() if isinstance(_env35, dict) else [e.split('=')[0] for e in _env35]
        for _nom35 in _noms35:
            if _nom35 in _retirees35:
                bad(u"%s → %s : %s n'est plus lue (%s)"
                    % (_fc35, _svc35, _nom35, _retirees35[_nom35]))
                _souci35 += 1
if _souci35 == 0:
    good(u"aucun service ne reçoit une variable que son image ne lit plus (%d noms surveillés)"
         % len(_retirees35))

print(u"\n" + (u"══ TOUTES LES VÉRIFICATIONS PASSENT ══" if ok else u"══ ÉCHECS DÉTECTÉS ══"))
sys.exit(0 if ok else 1)

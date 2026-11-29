# -*- coding: utf-8 -*-
"""
Variantes « scénario B » des quatre schémas qui nomment Open WebUI.

⚠ CE N'EST PAS UN REMPLACEMENT DE CHAÎNE. La superposition AJOUTE MongoDB, la
  façade MCP et, en option, Meilisearch — et LibreChat n'atteint pas le bus de
  la même façon (MCP, pas OpenAPI direct). Un schéma qui se contenterait de la
  substitution affirmerait une topologie qui n'existe pas.

Les colonnes des connecteurs sont CALCULÉES depuis la largeur des boîtes :
un schéma ASCII décalé se lit comme une erreur de contenu.
"""
import io

def boite(lignes, w):
    out = ['┌' + '─' * w + '┐']
    for l in lignes:
        assert len(l) <= w, 'ligne trop longue (%d>%d) : %r' % (len(l), w, l)
        out.append('│' + l.ljust(w) + '│')
    return out + ['└' + '─' * w + '┘']

def cote(blocs, ecart, depart=0):
    """Juxtapose des blocs ET renvoie la colonne de départ de chacun."""
    larg = [max(len(l) for l in b) for b in blocs]
    cols, c = [], depart
    for w in larg:
        cols.append(c); c += w + ecart
    h = max(len(b) for b in blocs)
    out = []
    for i in range(h):
        s = ' ' * depart
        for b, w, c0 in zip(blocs, larg, cols):
            s = s.ljust(c0) + ((b[i] if i < len(b) else '').ljust(w))
        out.append(s.rstrip())
    return out, cols, larg

def pose(marques, largeur=0):
    """Construit une ligne en posant des chaînes à des colonnes précises."""
    s = [' '] * max(largeur, max(c + len(t) for c, t in marques) if marques else 0)
    for c, t in marques:
        for i, ch in enumerate(t):
            s[c + i] = ch
    return ''.join(s).rstrip()

def vers(nom, col, fin='┐', indent=3, tiret='─'):
    """« nom ─────┐ » dont le caractère final tombe exactement sur `col »."""
    base = ' ' * indent + nom + ' '
    assert len(base) < col, nom
    return base + tiret * (col - len(base)) + fin

D = []
def P(*l): D.extend(l)
BARRE = '═' * 86

P('SCÉNARIO B — LibreChat : les quatre schémas qui changent', BARRE, '',
  "Les schémas §1.4, §3.2, §4.7 et §5.5 d'ARCHITECTURE.md nomment Open WebUI.",
  'Voici leur forme en scénario B. Tout ce qui ne figure pas ici est IDENTIQUE',
  "dans les deux scénarios, par construction : LiteLLM, les 19 alias, les 5 clés",
  'virtuelles, les enveloppes, le bus et ses 9 capacités, Qdrant, AnythingLLM,',
  'les agents, n8n, les moteurs natifs, le garde-fou de contexte et la posture',
  "réseau. C'est le sens même de la variante : une variable, pas un fork.", '', '')

# ── B-1 ───────────────────────────────────────────────────────────────────
P('B-1 · §1.4 — COUCHE 3, INTERFACES ET ORCHESTRATEURS', '─' * 86, '',
  'Seule la couche 3 diffère. Les couches 4 (clients), 2 (LiteLLM) et 1 (moteurs',
  'et bases) sont inchangées — les reproduire ici créerait deux copies qui',
  'finiraient par diverger.', '')
P('╔' + '═' * 86 + '╗',
  '║' + 'COUCHE 3 · SCÉNARIO B — LibreChat'.center(86) + '║',
  '║' + 'conteneurs · réseau aistack-net'.center(86) + '║',
  '╚' + '═' * 86 + '╝', '')

lc = boite(['  L i b r e C h a t  ', '       :3080         ', '',
            ' chat humain         ', ' comptes · rôles     ',
            ' agents natifs       ', ' ramifications       '], 21)
al = boite([' AnythingLLM    ', '    :3001       ', '',
            ' ┌────────────┐ ', ' │ Collector  │ ', ' │   :8888    │ ',
            ' │  INTERNE   │ ', ' └────────────┘ '], 16)
n8 = boite(['     n8n      ', '    :5678     ', '',
            ' à la demande ', ' workflows    ', ' webhooks     '], 14)
bloc, cols, larg = cote([lc, al, n8], 4, depart=2)
P(*bloc)
c1, c2, c3 = [c + w // 2 for c, w in zip(cols, larg)]   # axes des trois boîtes
JONC = 18                                               # colonne de convergence

P(pose([(c1, '│'), (c2, '│'), (c3, '│')]),
  pose([(c1, '│ MCP'), (c2, '│ OpenAPI'), (c3, '│ OpenAPI')]),
  pose([(c1, '▼'), (c2, '│'), (c3, '│')]), '')
mcp = boite([' a i - b u s - m c p                                    ', '',
             ' ⚠ NON PUBLIÉ sur l\'hôte : LibreChat ne connaît jamais  ',
             '   la clé du bus                                        ',
             ' ZÉRO route métier — les outils sont DÉRIVÉS du schéma  ',
             '   que le bus publie déjà (FastMCP.from_openapi)        ',
             ' ⇒ ajouter une route au bus la rend disponible dans LES ',
             '   DEUX scénarios, sans toucher à la façade             '], 56)
P(*[' ' * (c1 - 1) + l for l in mcp])
P(pose([(c1, '│ OpenAPI'), (c2, '│'), (c3, '│')]),
  pose([(JONC, '└' + '─' * (c3 - JONC - 1) + '┘')]) if False else
  pose([(c1, '└'), (c1 + 1, '─' * (c3 - c1 - 1)), (c3, '┘')]),
  pose([((c1 + c3) // 2, '▼')]), '')
bus = boite([' a i - b u s   : 9 1 0 0                                ',
             ' 9 capacités : RAG, image, audio, fichiers, web         ', '',
             ' ⚠ Les trois clients frappent LA MÊME implémentation.   ',
             '   La façade ne réécrit rien : elle traduit.            '], 56)
P(*[' ' * 8 + l for l in bus], '')
P('        │ /web/search                     │ jetons',
  '        ▼                                 ▼',
  '   SearXNG :8181                    LiteLLM :4000   ← inchangé, ainsi que',
  '   appelé PAR le bus,                                 tout ce qui suit',
  '   ce n\'est pas un client', '')

P('  Et deux services que le scénario A n\'a pas :', '')
mg = boite(['     M o n g o D B      ', ' base de LibreChat      ', '',
            ' réseau DÉDIÉ           ', ' non publié sur l\'hôte  ', '',
            ' ⚠ MONGO_CACHE_GB=0.25  ', '   sans cette borne,    ',
            '   MongoDB prend ~3 Go  ', '   au lieu de 350 Mo    '], 24)
ms = boite(['   M e i l i s e a r c h   ', ' recherche de convers.     ', '',
            ' OPTIONNEL — éteint par    ', ' défaut                    ', '',
            ' +120 Mo s\'il est activé   ', ' index dérivé de MongoDB : ',
            ' hors sauvegarde, il se    ', ' réindexe                  '], 27)
b2, _, _ = cote([mg, ms], 3, depart=2)
P(*b2, '')
P("  ⚠ Ce que LibreChat ne fait PAS : aucun endpoint autre que LiteLLM, et",
  "    RAG_API_URL reste VIDE (ADR-006). Le pipeline RAG natif de LibreChat",
  "    n'est pas déployé — il donnerait à la stack deux corpus documentaires",
  "    sans recouvrement. C'est le pendant exact d'ENABLE_OLLAMA_API=false",
  "    côté A : aucune voie parallèle, ni vers un moteur ni vers un index.", '', '')

# ── B-2 ───────────────────────────────────────────────────────────────────
P('B-2 · §3.2 — LE BUS DE CAPACITÉS', '─' * 86, '',
  'Le raisonnement est identique ; seul le dernier saut change pour LibreChat.', '')
B, G = 28, 38        # colonne du connecteur · largeur FIXE de la colonne gauche
def g(t): return t.ljust(G)     # sans ljust, chaque ligne décalait d'un cran
P((g('   AVANT — N clients × M capacités') + '   APRÈS — N clients → 1 bus').rstrip(), '',
  (g('   LibreChat ───┐  ┌── transcription') + vers('LibreChat ▶ ai-bus-mcp', B)).rstrip(),
  (g('   AnythingLLM ─┼──┼── recherche doc.') + vers('AnythingLLM', B, '┤')).rstrip(),
  (g('   n8n ─────────┼──┼── image') + vers('n8n', B, '┼') + '──▶ ai-bus').rstrip(),
  (g('   CrewAI ──────┘  └── fichiers') + vers('CrewAI', B, '┘') + '    9 capacités').rstrip(), '',
  (g('   chaque lien = une intégration') + '   un seul client passe par la façade ;').rstrip(),
  (g('   à écrire, tester et maintenir') + '   la capacité est écrite UNE fois pour tous').rstrip(), '',
  "  ⚠ La façade n'est PAS une seconde implémentation. Réécrire les neuf",
  '    capacités en MCP produirait deux comportements divergents selon',
  "    l'interface — précisément le cloisonnement que le principe n°6 interdit.", '', '')

# ── B-3 ───────────────────────────────────────────────────────────────────
P('B-3 · §4.7 — LE GARDE-FOU DE CONTEXTE', '─' * 86, '',
  "Ce schéma-là ne se traduit pas : il se RACCOURCIT, et c'est instructif.", '')
P('   SCÉNARIO A                            SCÉNARIO B', '',
  '   AVANT  Open WebUI ─ filtre ─ LiteLLM  AVANT  — sans objet —',
  '          AnythingLLM ──────── LiteLLM          Pipelines était un composant',
  '          n8n ──────────────── LiteLLM          d\'Open WebUI. En scénario B il',
  '          CrewAI ───────────── LiteLLM          n\'a jamais existé : il n\'y avait',
  '          ai-bus ───────────── LiteLLM          AUCUN garde-fou, nulle part.',
  '          1 client protégé sur 5', '',
  '   APRÈS  Open WebUI ──┐                 APRÈS  LibreChat ───┐',
  '          AnythingLLM ─┤                        AnythingLLM ─┤',
  '          n8n ─────────┼ LiteLLM · guard        n8n ─────────┼ LiteLLM · guard',
  '          CrewAI ──────┤                        CrewAI ──────┤',
  '          ai-bus ──────┘                        ai-bus ──────┘',
  '          5 clients sur 5                       5 clients sur 5', '',
  "  ⇒ L'argument qui a fait déplacer le garde-fou dans la passerelle vaut",
  '    DOUBLE ici : posé dans l\'interface, il aurait été à refaire à chaque',
  '    changement d\'interface. Dans LiteLLM, la bascule A↔B ne le touche pas.', '', '')

# ── B-4 ───────────────────────────────────────────────────────────────────
P('B-4 · §5.5 — ISOLATION RÉSEAU DES CONTENEURS', '─' * 86, '',
  'Trois réseaux au lieu de deux. Le point qui compte ne bouge pas : `backend`',
  'garde EXACTEMENT deux ponts.', '')
P('┌──────────────────────── aistack-net · frontend ─────────────────────────┐',
  "│  172.31.240.0/24 · bridge · accès à l'hôte et à Internet                │",
  '│                                                                         │',
  '│   librechat   ai-bus-mcp   anythingllm ‖   ai-bus ‖   n8n   searxng      │',
  '└───────┬──────────────────────────┬──────────────┬───────────────────────┘',
  '        │ réseau dédié             │ ‖            │ ${CONTAINER_HOST_GATEWAY}',
  '        │                          │              ▼',
  '        │                          │        LiteLLM sur l\'hôte (127.0.0.1:4000)',
  '        ▼                          ▼',
  '┌───────────────────────────┐  ┌──────────────────────────────────────────┐',
  '│  réseau DÉDIÉ LibreChat   │  │  aistack-backend · 172.31.241.0/24       │',
  '│                           │  │  ⚠ internal: true                        │',
  '│  mongodb                  │  │                                          │',
  '│  meilisearch (optionnel)  │  │  qdrant      postgres      redis         │',
  '│  non publiés sur l\'hôte   │  │                                          │',
  '│                           │  │  ⛔ AUCUNE ROUTE VERS L\'EXTÉRIEUR —       │',
  '│  ⚠ séparé du frontend À   │  │     garantie du noyau Linux, pas une     │',
  '│    DESSEIN : la base de   │  │     règle de pare-feu qu\'on peut         │',
  '│    l\'interface n\'a aucune │  │     oublier d\'appliquer                  │',
  '│    raison d\'être jointe   │  │                                          │',
  '│    par n8n, SearXNG ni    │  │  ‖ = les DEUX SEULS ponts :              │',
  '│    par un agent.          │  │      anythingllm et ai-bus               │',
  '└───────────────────────────┘  └──────────────────────────────────────────┘', '',
  "  Le compte ne change pas : DEUX ponts sur `backend`. ai-bus-mcp n'en est",
  '  PAS un troisième — il ne parle qu\'au bus, sur le frontend. Toute demande',
  "  d'ajouter un pont doit être refusée par défaut : chaque pont est une",
  "  brèche potentielle dans l'isolation de Qdrant.")

txt = '\n'.join(D) + '\n'
io.open('/home/claude/schema/scenario-b-schemas.txt', 'w', encoding='utf-8').write(txt)
trop = [(i + 1, len(l)) for i, l in enumerate(D) if len(l) > 90]
print(txt)
print('── %d lignes · largeur max %d · > 90 col : %s'
      % (len(D), max(len(l) for l in D), trop or 'aucune'))

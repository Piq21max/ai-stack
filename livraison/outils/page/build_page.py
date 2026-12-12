# -*- coding: utf-8 -*-
"""
Construit la page web publiée à partir des fichiers SOURCES de la livraison.

POURQUOI UN GÉNÉRATEUR PLUTÔT QU'UNE PAGE ÉCRITE À LA MAIN
----------------------------------------------------------
La version précédente de cette page était du HTML rédigé directement. Elle est
restée bloquée en v1.4.0 : elle annonçait treize contrôles quand le script en
exécutait trente-deux, ignorait le scénario B, et ne connaissait ni l'ADR-003 ni
les trois suivants. Personne ne s'en apercevait, parce que rien ne reliait la
page à ce qu'elle prétendait décrire.

Cette page est désormais RENDUE depuis docs/ARCHITECTURE.md et docs/adr/*.md.
Elle ne peut plus dériver : la régénérer suffit, et ce qu'elle affiche est, par
construction, ce que contient l'archive.
"""
import io, os, re, glob, html, datetime
import markdown

#  Chemins DÉDUITS de l'emplacement du script (livraison/outils/page/) : la
#  version précédente portait ceux de l'environnement où elle avait été écrite,
#  et ne tournait nulle part ailleurs.
ICI = os.path.dirname(os.path.abspath(__file__))
RACINE = os.path.abspath(os.path.join(ICI, '..', '..', '..'))
SORTIE = os.path.join(RACINE, 'livraison', 'ai-stack-page-web.html')

#  La version est LUE dans ai-manager.sh, jamais recopiée : c'est une copie à
#  la main de « v1.7.0 » qui aurait survécu à la v1.8.
VERSION = re.search(r'^(?:readonly\s+)?AI_MANAGER_VERSION="([^"]+)"',
                    io.open(os.path.join(RACINE, 'ai-manager.sh'), encoding='utf-8').read(),
                    re.M).group(1)

md = markdown.Markdown(extensions=['tables', 'fenced_code', 'attr_list', 'sane_lists'])

def rendre(chemin):
    md.reset()
    return md.convert(io.open(chemin, encoding='utf-8').read())

# --- 1. Corps : l'architecture, puis les ADR --------------------------------
corps = [rendre(os.path.join(RACINE, 'docs/ARCHITECTURE.md'))]

#  Seuls les ADR-*.md : l'index docs/adr/README.md n'est pas une décision.
adrs = sorted(glob.glob(os.path.join(RACINE, 'docs/adr/ADR-*.md')))
NOMBRES = {6: 'six', 7: 'sept', 8: 'huit', 9: 'neuf', 10: 'dix', 11: 'onze', 12: 'douze'}
N_ADR = NOMBRES.get(len(adrs), str(len(adrs)))
corps.append('<hr class="sep"><h1 id="adr">Les %s décisions d’architecture</h1>' % N_ADR)
corps.append('<p class="lede">Chaque ADR répond à une question qu’on se reposera '
             'dans six mois : <em>pourquoi ce choix, et qu’est-ce qui le remettrait '
             'en cause ?</em> Ils sont livrés dans l’archive, sous <code>docs/adr/</code>.</p>')
for a in adrs:
    corps.append('<section class="adr">%s</section>' % rendre(a))

html_corps = '\n'.join(corps)

# --- 2. Sommaire latéral, déduit des titres rendus --------------------------
#  ⚠ Déduit, jamais recopié : un sommaire écrit à la main est la première chose
#    qui se désynchronise du document qu'il annonce.
slugs = {}
def slug(txt):
    s = re.sub(r'[^a-z0-9]+', '-', html.unescape(re.sub('<[^>]+>', '', txt)).lower()).strip('-')
    s = s or 'section'
    n = slugs.get(s, 0); slugs[s] = n + 1
    return s if n == 0 else '%s-%d' % (s, n + 1)

entrees = []
def ancrer(m):
    niveau, attrs, texte = m.group(1), m.group(2), m.group(3)
    if 'id=' in attrs:
        ident = re.search(r'id="([^"]+)"', attrs).group(1)
    else:
        ident = slug(texte)
        attrs = ' id="%s"%s' % (ident, attrs)
    if niveau in ('1', '2'):
        entrees.append((niveau, ident, re.sub('<[^>]+>', '', texte)))
    return '<h%s%s>%s</h%s>' % (niveau, attrs, texte, niveau)

html_corps = re.sub(r'<h([1-3])([^>]*)>(.*?)</h\1>', ancrer, html_corps, flags=re.S)

sommaire = []
for niveau, ident, texte in entrees:
    if texte.strip() in ('Sommaire',):
        continue
    sommaire.append('<a class="n%s" href="#%s">%s</a>' % (niveau, ident, html.escape(texte)))

# --- 3. Enrobage : conteneurs à défilement pour tableaux et schémas ---------
#  Sur un téléphone, un schéma ASCII de 99 colonnes ou un tableau de sept
#  colonnes doit défiler DANS SON CADRE — jamais faire défiler la page entière.
#  ⚠ Les tableaux « sans en-tête » de la documentation — écrits « | | | » pour
#    poser deux colonnes sans les nommer — produisent un <thead> dont toutes les
#    cellules sont vides. Rendu tel quel, cela dessine un bandeau gris muet en
#    haut du tableau, qu'un lecteur prend pour un en-tête manquant. On le retire.
html_corps = re.sub(
    r'<thead>\s*<tr>(?:\s*<th[^>]*>\s*</th>)+\s*</tr>\s*</thead>', '', html_corps)

html_corps = html_corps.replace('<table>', '<div class="scroll"><table>')
html_corps = html_corps.replace('</table>', '</table></div>')
html_corps = re.sub(r'<pre>', '<div class="scroll pre"><pre>', html_corps)
html_corps = html_corps.replace('</pre>', '</pre></div>')

MAJ = datetime.date.today().strftime('%d/%m/%Y')
STYLE = io.open(os.path.join(ICI, 'style.css'), encoding='utf-8').read()

PAGE = f"""<title>ai-stack M4 Pro</title>
<style>
{STYLE}
</style>

<div class="wrap">
  <input type="checkbox" id="nav-t" hidden>
  <label for="nav-t" class="nav-b" aria-label="Ouvrir le sommaire">☰ Sommaire</label>

  <nav class="rail" aria-label="Sommaire">
    <div class="rail-h">
      <div class="rail-k">Documentation</div>
      <div class="rail-t">ai-stack</div>
      <div class="rail-v">v{VERSION} · {MAJ}</div>
      <!--  Le bouton est dans l'EN-TÊTE du rail, pas à sa fin : le sommaire
            compte plus de cent entrées, et placé après elles le bouton
            n'était atteignable qu'au prix d'un long défilement. -->
      <button class="theme" id="tt" type="button">Basculer le thème</button>
    </div>
    <div class="rail-l">
      {''.join(sommaire)}
    </div>
  </nav>

  <main class="doc">
    <div class="banner">
      <strong>Cette page est générée depuis les fichiers de l’archive.</strong>
      Elle rend <code>docs/ARCHITECTURE.md</code> et les {N_ADR} <code>docs/adr/ADR-*.md</code>
      tels qu’ils sont livrés : elle ne peut pas annoncer autre chose que ce que
      contient le dépôt. La présentation et les schémas sont à côté d’elle,
      dans <code>livraison/</code>.
    </div>
    {html_corps}
    <footer class="pied">
      ai-stack — Mac Mini M4 Pro 64 Go · documentation v{VERSION} · page générée le {MAJ}
    </footer>
  </main>
</div>

<script>
(function () {{
  "use strict";

  /*  Bascule de thème — trois états côté visualiseur : clair explicite,
      sombre explicite, et « système » (aucun attribut sur la racine). Le
      bouton part de ce que le système affiche RÉELLEMENT : sans cela, le
      premier clic ne ferait rien une fois sur deux. */
  var root = document.documentElement, btn = document.getElementById("tt");
  try {{
    var v = localStorage.getItem("aistack-theme");
    if (v === "light" || v === "dark") root.setAttribute("data-theme", v);
  }} catch (e) {{ /* stockage indisponible : on garde le thème du système */ }}

  if (btn) btn.addEventListener("click", function () {{
    var cur = root.getAttribute("data-theme");
    if (!cur) cur = window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
    var suivant = cur === "dark" ? "light" : "dark";
    root.setAttribute("data-theme", suivant);
    try {{ localStorage.setItem("aistack-theme", suivant); }} catch (e) {{}}
  }});

  /*  Section courante dans le sommaire. IntersectionObserver plutôt qu'un
      écouteur de défilement : le navigateur fait le travail hors du fil
      principal, sur un document de plus de trois mille lignes. */
  var liens = [].slice.call(document.querySelectorAll(".rail-l a"));
  var cibles = liens.map(function (a) {{
    return document.getElementById(a.getAttribute("href").slice(1));
  }});
  if ("IntersectionObserver" in window) {{
    var vus = {{}};
    var io = new IntersectionObserver(function (entrees) {{
      entrees.forEach(function (e) {{ vus[e.target.id] = e.isIntersecting; }});
      var actif = null;
      for (var i = 0; i < cibles.length; i++) {{
        if (cibles[i] && vus[cibles[i].id]) {{ actif = i; break; }}
      }}
      liens.forEach(function (a) {{ a.classList.remove("on"); }});
      if (actif !== null) {{
        liens[actif].classList.add("on");
        /*  Le sommaire compte plus de cent entrées : sans ce recentrage,
            l'entrée active sort du cadre visible dès la section 3. */
        var r = liens[actif].getBoundingClientRect();
        if (r.top < 80 || r.bottom > window.innerHeight - 40) {{
          liens[actif].scrollIntoView({{ block: "center" }});
        }}
      }}
    }}, {{ rootMargin: "-8% 0px -75% 0px", threshold: 0 }});
    cibles.forEach(function (c) {{ if (c) io.observe(c); }});
  }}
}})();
</script>
"""

#  Enveloppe du document : la page livrée est un fichier HTML complet, lisible
#  hors-ligne en double-cliquant dessus. Le fragment ci-dessus en est le <body>.
ENTETE = ('<!doctype html>\n<html lang="fr">\n<head>\n<meta charset="utf-8">\n'
          '<meta name="viewport" content="width=device-width,initial-scale=1">\n'
          '<meta name="description" content="Stack IA locale sur Mac Mini M4 Pro 64 Go — '
          'architecture de référence, documentation complète et %s ADR.">\n'
          '<style>:root{color-scheme:light}body{margin:0}img{max-width:100%%}'
          '[hidden]{display:none!important}</style>\n</head>\n<body>\n') % N_ADR
PAGE = ENTETE + PAGE.rstrip('\n') + '\n\n</body>\n</html>\n'
io.open(SORTIE, 'w', encoding='utf-8').write(PAGE)
print('écrit : %s  (%.0f Ko)' % (SORTIE, os.path.getsize(SORTIE) / 1024))
print('sommaire : %d entrées' % len(sommaire))

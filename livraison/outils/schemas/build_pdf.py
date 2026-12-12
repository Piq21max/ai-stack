# -*- coding: utf-8 -*-
"""
Construit le PDF des schémas : une page par schéma, au format qui lui convient.

POURQUOI UN PDF À FORMATS MIXTES
--------------------------------
Parce que l'alternative est pire. Un format unique impose soit de couper les
grands schémas, soit de les réduire jusqu'à l'illisible. Les lecteurs PDF
gèrent les formats mixtes sans difficulté, et l'impression met à l'échelle.
Quinze des dix-neuf pages restent au format A4 paysage : l'exception est rare,
et chaque page annonce son format en pied de page pour que ce soit lisible
comme une intention, pas comme un accident.
"""
import html, io, json, os, re, subprocess, sys
from collections import Counter   # utilisé dès la page de garde : import en tête

#  Chemins déduits de l'emplacement du script (livraison/outils/schemas/) :
#  la version précédente supposait d'être lancée depuis ce dossier et écrivait
#  le PDF dans le répertoire courant.
ICI = os.path.dirname(os.path.abspath(__file__))
RACINE = os.path.abspath(os.path.join(ICI, '..', '..', '..'))
SORTIE = os.path.join(RACINE, 'livraison', 'ai-stack-schemas.pdf')
#  Version LUE dans ai-manager.sh : la page de garde annonçait « v1.7.0 » en dur.
VERSION = re.search(r'^(?:readonly\s+)?AI_MANAGER_VERSION="([^"]+)"',
                    io.open(os.path.join(RACINE, 'ai-manager.sh'), encoding='utf-8').read(),
                    re.M).group(1)
#  Extraction d'abord : diagrams.json est un produit intermédiaire, jamais
#  une source. Le relire tel quel ferait publier les schémas d'une version
#  précédente de la documentation.
subprocess.run([sys.executable, os.path.join(ICI, 'extract.py')], check=True)
sys.path.insert(0, ICI)
from layout import (choose_format, MARGIN_X, MARGIN_T, MARGIN_B,
                    FONT_FLOOR, ADVANCE, LINE_RATIO, MM_PER_PT)
from playwright.sync_api import sync_playwright
from pypdf import PdfWriter, PdfReader

D = json.load(open(os.path.join(ICI, 'diagrams.json'), encoding='utf-8'))

SUBST = {'⭐': '★', '⛔': '✖', '📦': '▣'}   # absents de DejaVu Sans Mono


def render_line(line):
    for a, b in SUBST.items():
        line = line.replace(a, b)
    return html.escape(line)


def classify(s):
    if any(c in s for c in '╔╗╚╝║═') and s.strip():          return 'banner'
    if '⛔' in s or '⚠' in s or 'JAMAIS' in s or 'AUCUN' in s: return 'warn'
    if '★' in s or '⭐' in s:                                  return 'key'
    return ''


CSS_BASE = """
*{margin:0;padding:0;box-sizing:border-box}
html{-webkit-print-color-adjust:exact;print-color-adjust:exact}
body{font-family:"DejaVu Sans",sans-serif;color:#15181d;background:#fff}
.page{position:relative;overflow:hidden;display:flex;flex-direction:column}
header{position:absolute;top:8mm;left:%(mx)smm;right:%(mx)smm;
  border-bottom:.4pt solid #c8cdd4;padding-bottom:2mm;
  display:flex;align-items:baseline;gap:4mm}
header .num{font-family:"DejaVu Sans Mono",monospace;font-size:8pt;color:#B4531F;font-weight:700}
header .title{font-size:11pt;font-weight:700;letter-spacing:-.01em}
header .sub{font-size:8pt;color:#5a6470;margin-left:auto;text-align:right;font-style:italic}
.art{font-family:"DejaVu Sans Mono",monospace;line-height:%(lr)s;white-space:pre;
  display:flex;flex-direction:column;height:100%%;justify-content:center}
.art .l{display:block;white-space:pre}
.art .banner{color:#0A6ECF;font-weight:700}
.art .warn{color:#8A6100}
.art .key{color:#B4531F}
footer{position:absolute;bottom:6mm;left:%(mx)smm;right:%(mx)smm;
  display:flex;justify-content:space-between;font-size:6.8pt;color:#8b94a0;
  border-top:.3pt solid #e2e6eb;padding-top:1.6mm}
.cover{justify-content:center}
.cover .kicker{font-family:"DejaVu Sans Mono",monospace;font-size:8pt;
  letter-spacing:.18em;text-transform:uppercase;color:#B4531F;margin-bottom:5mm}
.cover h1{font-size:30pt;line-height:1.06;letter-spacing:-.02em;margin-bottom:4mm}
.cover .lede{font-size:10.5pt;line-height:1.5;color:#3c454f;max-width:170mm;margin-bottom:6mm}
.cover .note{font-size:8.5pt;line-height:1.5;color:#5a6470;max-width:170mm;
  border-left:2pt solid #B4531F;padding-left:4mm;margin-bottom:8mm}
.cover dl{display:flex;gap:9mm;border-top:.5pt solid #c8cdd4;padding-top:4mm}
.cover dt{font-size:6.8pt;letter-spacing:.1em;text-transform:uppercase;color:#7E8896;margin-bottom:1mm}
.cover dd{font-family:"DejaVu Sans Mono",monospace;font-size:9pt;font-weight:700}
.toc h2{font-size:15pt;margin-bottom:5mm;letter-spacing:-.01em}
.toc ol{list-style:none;column-count:2;column-gap:12mm}
.toc li{display:flex;align-items:baseline;gap:2.5mm;font-size:8.4pt;
  padding:1.5mm 0;border-bottom:.3pt solid #e8ebef;break-inside:avoid}
.toc .n{font-family:"DejaVu Sans Mono",monospace;font-size:7.2pt;color:#B4531F;width:11mm;flex:none}
.toc .t{font-weight:700}
.toc .f{font-family:"DejaVu Sans Mono",monospace;font-size:6.6pt;color:#7E8896;
  margin-left:auto;text-align:right;white-space:nowrap}
.toc .p{font-family:"DejaVu Sans Mono",monospace;font-size:7.2pt;color:#5a6470;
  width:6mm;text-align:right;flex:none}
""" % {'mx': MARGIN_X, 'lr': LINE_RATIO}


def page_doc(w, h, body, extra=''):
    return (f"<!doctype html><html lang='fr'><head><meta charset='utf-8'>"
            f"<style>@page{{size:{w}mm {h}mm;margin:0}}"
            f".page{{width:{w}mm;height:{h}mm;padding:{MARGIN_T}mm {MARGIN_X}mm {MARGIN_B}mm}}"
            f"{CSS_BASE}{extra}</style></head><body>{body}</body></html>")


# --- Pagination : un schéma = une page --------------------------------------
pages = []
for d in D:
    lines = d['text'].split('\n')
    cols = max(len(l) for l in lines)
    fmt, w, h, font = choose_format(cols, len(lines))
    pages.append({**d, 'fmt': fmt, 'w': w, 'h': h, 'font': font,
                  'lines': lines, 'cols': cols})

TOTAL = len(pages) + 2

#  ⚠ LE DÉCOMPTE DES FORMATS EST CALCULÉ, PLUS ÉCRIT À LA MAIN.
#    La page de garde annonçait « quinze pages en A4 paysage, quatre en portrait
#    ou en grand format ». L'ajout des schémas du scénario B a fait passer le
#    document à seize et cinq, sans que la phrase bouge : le document se
#    décrivait faux dès la première page qu'on lit. C'est exactement le défaut
#    que l'ADR-005 recense — une affirmation que rien n'oblige à rester vraie.
_par_format = Counter(p['fmt'] for p in pages)
_paysage = sum(n for f, n in _par_format.items() if 'paysage' in f)
_autres = len(pages) - _paysage
_MOTS = {1: 'une', 2: 'deux', 3: 'trois', 4: 'quatre', 5: 'cinq', 6: 'six',
         7: 'sept', 8: 'huit', 9: 'neuf', 10: 'dix', 11: 'onze', 12: 'douze',
         13: 'treize', 14: 'quatorze', 15: 'quinze', 16: 'seize',
         17: 'dix-sept', 18: 'dix-huit', 19: 'dix-neuf', 20: 'vingt'}
def _mot(n):
    return _MOTS.get(n, str(n))
REPARTITION = ("%s page%s en A4 paysage, %s en portrait ou en grand format"
               % (_mot(_paysage), 's' if _paysage > 1 else '', _mot(_autres)))

toc = ''.join(
    f"<li><span class='n'>§{p['num']}</span><span class='t'>{html.escape(p['title'])}</span>"
    f"<span class='f'>{p['fmt']}</span><span class='p'>{i}</span></li>"
    for i, p in enumerate(pages, start=3))

cover_body = f"""<section class="page cover">
  <div class="kicker">Architecture de référence · v{VERSION}</div>
  <h1>Stack IA locale<br>sur Apple Silicon</h1>
  <p class="lede">Les {len(pages)} schémas d'architecture, extraits de la documentation et mis en page
  pour être lus et partagés seuls. Chaque schéma porte le numéro de la section dont il provient.</p>
  <div class="note"><strong>Formats mixtes, volontairement.</strong> Un schéma ASCII ne peut être
  ni recadré ni reflowé : son rapport largeur/hauteur est imposé par son contenu. Chaque page adopte
  donc le format qui affiche son schéma <strong>en entier</strong> et lisiblement — {REPARTITION}.
  Le format retenu est indiqué en pied de page.</div>
  <dl>
    <div><dt>Machine</dt><dd>Mac Mini M4 Pro · 64 Go</dd></div>
    <div><dt>Modalités</dt><dd>texte · image · audio · fichiers</dd></div>
    <div><dt>Runtime</dt><dd>Colima · sans Docker Desktop</dd></div>
    <div><dt>Accès distant</dt><dd>Mesh VPN · 0 port ouvert</dd></div>
  </dl>
  <footer><span>ai-stack — schémas d'architecture</span><span>1 / {TOTAL}</span></footer>
</section>"""

toc_body = f"""<section class="page toc">
  <h2>Les {len(pages)} schémas</h2>
  <ol>{toc}</ol>
  <footer><span>ai-stack — sommaire</span><span>2 / {TOTAL}</span></footer>
</section>"""

docs = [(297.0, 210.0, page_doc(297.0, 210.0, cover_body)),
        (297.0, 210.0, page_doc(297.0, 210.0, toc_body))]

for i, p in enumerate(pages, start=3):
    art = ''.join(f"<span class='l {classify(l)}'>{render_line(l)}</span>" for l in p['lines'])
    body = f"""<section class="page">
  <header><span class="num">§{p['num']}</span>
    <span class="title">{html.escape(p['title'])}</span>
    <span class="sub">{html.escape(p['subtitle'])}</span></header>
  <div class="art" style="font-size:{p['font']}pt">{art}</div>
  <footer><span>ai-stack — Mac Mini M4 Pro 64 Go — schémas v{VERSION}</span>
    <span>{p['fmt']} · {i} / {TOTAL}</span></footer>
</section>"""
    docs.append((p['w'], p['h'], page_doc(p['w'], p['h'], body)))

# --- Rendu : une page = un PDF, puis fusion ---------------------------------
#  Chromium n'accepte qu'une taille de page par appel : on rend donc page par
#  page. C'est aussi ce qui permet des formats mixtes, impossible autrement.
import pathlib, tempfile
tmp = pathlib.Path(tempfile.mkdtemp())
parts = []
with sync_playwright() as pw:
    #  CHROMIUM_PATH : facultatif, pour un Chromium hors de l'installation
    #  de Playwright (cas de l'environnement où ce script a été écrit).
    b = pw.chromium.launch(executable_path=os.environ.get('CHROMIUM_PATH') or None)
    pg = b.new_page()
    for i, (w, h, doc) in enumerate(docs):
        f = tmp / f"p{i:03d}.html"
        f.write_text(doc, encoding='utf-8')
        pg.goto(f.as_uri()); pg.wait_for_timeout(320)
        out = tmp / f"p{i:03d}.pdf"
        pg.pdf(path=str(out), width=f"{w}mm", height=f"{h}mm",
               print_background=True, prefer_css_page_size=True,
               margin={'top': '0', 'right': '0', 'bottom': '0', 'left': '0'})
        parts.append(out)
    b.close()

writer = PdfWriter()
for part in parts:
    for page in PdfReader(str(part)).pages:
        writer.add_page(page)
with open(SORTIE, 'wb') as fh:
    writer.write(fh)

print(f"{TOTAL} pages — aucun schéma coupé")
# (Counter est importé en tête de fichier)
for k, v in Counter(p['fmt'] for p in pages).most_common():
    print(f"  {v:>2} × {k}")

# -*- coding: utf-8 -*-
"""
Reproduit le rendu PUBLIÉ (squelette exact de l'outil Artifact, page dans une
iframe comme chez le visualiseur) puis MESURE la page au lieu de la regarder.
"""
import asyncio, json, os, sys, tempfile
from playwright.async_api import async_playwright

#  Chemins déduits de l'emplacement du script (livraison/outils/page/).
#  La page livrée est désormais un document HTML complet (build_page.py pose
#  lui-même l'enveloppe doctype/head/body) : on l'ouvre telle quelle.
ICI = os.path.dirname(os.path.abspath(__file__))
PAGE = os.path.abspath(os.path.join(ICI, '..', '..', 'ai-stack-page-web.html'))
CAPTURES = os.environ.get('AUDIT_CAPTURES') or tempfile.mkdtemp(prefix='audit-page-')

AUDIT = r"""() => {
  const de = document.documentElement, b = document.body;
  const vw = de.clientWidth;
  const large = [];
  document.querySelectorAll('body *').forEach(el => {
    const r = el.getBoundingClientRect();
    if (r.width > vw + 1 || r.right > vw + 1) {
      const s = getComputedStyle(el);
      large.push({
        tag: el.tagName.toLowerCase(),
        cls: (el.className && el.className.toString().slice(0, 40)) || '',
        w: Math.round(r.width), right: Math.round(r.right),
        ovx: s.overflowX,
        txt: (el.textContent || '').trim().slice(0, 45)
      });
    }
  });
  return {
    vw: vw,
    scrollW_de: de.scrollWidth, clientW_de: de.clientWidth,
    scrollW_body: b.scrollWidth, clientW_body: b.clientWidth,
    scrollH: de.scrollHeight, clientH: de.clientHeight,
    defileHorizontal: de.scrollWidth > de.clientWidth + 1,
    debordants: large.slice(0, 12),
    nbDebordants: large.length,
    railW: (document.querySelector('.rail') || {}).offsetWidth || null,
    railPos: document.querySelector('.rail') ? getComputedStyle(document.querySelector('.rail')).position : null,
    liens: document.querySelectorAll('.rail-l a').length,
    ancresManquantes: [].slice.call(document.querySelectorAll('.rail-l a'))
        .filter(a => !document.getElementById(a.getAttribute('href').slice(1))).length,
    bodyBg: getComputedStyle(b).backgroundColor,
    docMaxW: document.querySelector('.doc') ? getComputedStyle(document.querySelector('.doc')).maxWidth : null
  };
}"""

async def main():
    async with async_playwright() as pw:
        b = await pw.chromium.launch()
        for nom, w, h, scheme in (('bureau-clair', 1440, 1000, 'light'),
                                  ('bureau-sombre', 1440, 1000, 'dark'),
                                  ('tablette', 820, 1180, 'light'),
                                  ('mobile', 390, 844, 'light')):
            pg = await b.new_page(viewport={'width': w, 'height': h}, color_scheme=scheme)
            await pg.goto('file://' + PAGE)
            #  ⚠ scroll-behavior: smooth fait durer un saut de 5 000 px bien plus
            #    que l'attente : sans cette neutralisation, les deux captures
            #    « haut » et « milieu » sont identiques et on croit à un blocage.
            await pg.add_style_tag(content='html{scroll-behavior:auto!important}')
            await pg.wait_for_timeout(600)
            res = await pg.evaluate(AUDIT)
            ECHECS.extend('%s : %s' % (nom, k) for k in ('defileHorizontal',) if res[k])
            if res['ancresManquantes']:
                ECHECS.append('%s : %d ancre(s) morte(s)' % (nom, res['ancresManquantes']))
            print('══', nom, '(%dx%d, %s)' % (w, h, scheme))
            print(json.dumps(res, ensure_ascii=False, indent=2))
            await pg.screenshot(path=os.path.join(CAPTURES, 'A-%s-haut.png' % nom))
            await pg.evaluate('window.scrollTo(0, 5200)')
            await pg.wait_for_timeout(300)
            await pg.screenshot(path=os.path.join(CAPTURES, 'A-%s-mil.png' % nom))
            await pg.close()
        await b.close()
ECHECS = []
asyncio.run(main())
print('captures :', CAPTURES)
if ECHECS:
    print('✗ ' + '\n✗ '.join(ECHECS)); sys.exit(1)
print('✓ ni défilement horizontal ni ancre morte, aux quatre tailles')

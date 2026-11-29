# -*- coding: utf-8 -*-
"""
Reproduit le rendu PUBLIÉ (squelette exact de l'outil Artifact, page dans une
iframe comme chez le visualiseur) puis MESURE la page au lieu de la regarder.
"""
import asyncio, json
from playwright.async_api import async_playwright

HTML = open('/home/claude/artifact/v17/ai-stack-v17.html', encoding='utf-8').read()

# Squelette réel, relevé sur l'artefact publié (charset, viewport, reset léger).
SQUELETTE = ('<!doctype html><html><head><meta charset=utf8>'
  '<meta name=viewport content="width=device-width,initial-scale=1">'
  '<style>:root{color-scheme:light}body{margin:0;padding:0;'
  'font:14px -apple-system,BlinkMacSystemFont,sans-serif;background:#faf9f5;'
  'color:#141413}img{max-width:100%}[hidden]{display:none!important}</style>'
  '</head><body>' + HTML + '</body></html>')
open('/tmp/publie.html', 'w', encoding='utf-8').write(SQUELETTE)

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
            await pg.goto('file:///tmp/publie.html')
            #  ⚠ scroll-behavior: smooth fait durer un saut de 5 000 px bien plus
            #    que l'attente : sans cette neutralisation, les deux captures
            #    « haut » et « milieu » sont identiques et on croit à un blocage.
            await pg.add_style_tag(content='html{scroll-behavior:auto!important}')
            await pg.wait_for_timeout(600)
            res = await pg.evaluate(AUDIT)
            print('══', nom, '(%dx%d, %s)' % (w, h, scheme))
            print(json.dumps(res, ensure_ascii=False, indent=2))
            await pg.screenshot(path='/home/claude/artifact/v17/A-%s-haut.png' % nom)
            await pg.evaluate('window.scrollTo(0, 5200)')
            await pg.wait_for_timeout(300)
            await pg.screenshot(path='/home/claude/artifact/v17/A-%s-mil.png' % nom)
            await pg.close()
        await b.close()
asyncio.run(main())

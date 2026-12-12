# -*- coding: utf-8 -*-
"""Extrait les schémas ASCII de docs/ARCHITECTURE.md et les prépare pour la mise en page."""
import os, re, json

#  Chemins déduits de l'emplacement du script (livraison/outils/schemas/).
ICI = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.abspath(os.path.join(ICI, '..', '..', '..', 'docs', 'ARCHITECTURE.md'))
ART = re.compile(r'[─│┌┐└┘├┤┬┴┼═║╔╗╚╝╠╣▼▲▶◀]')

lines = open(SRC, encoding='utf-8').read().split('\n')
blocks, cur, sec, sub = [], None, None, None
for ln in lines:
    if ln.startswith('# Section'):
        sec = ln.lstrip('# ').strip()
    if ln.startswith('## '):
        sub = ln.lstrip('# ').strip()
    if ln.startswith('```'):
        if cur is None:
            cur = {'lines': [], 'sec': sec, 'sub': sub}
        else:
            cur['text'] = '\n'.join(cur['lines'])
            blocks.append(cur); cur = None
    elif cur is not None:
        cur['lines'].append(ln)

art = [b for b in blocks if ART.search(b['text'])]

# Titres courts, lisibles, et sous-titres explicatifs — la doc reste la référence,
# ce PDF doit se lire seul.
META = {
 '1.3':  ("L'arborescence unique",            "Tout ce que la stack possède vit sous ~/ai-stack/"),
 '1.4':  ("La topologie complète",            "Quatre couches, et le bus qui les traverse"),
 '2.4':  ("Le franchissement VM → hôte",      "Le point de friction : conteneurs vers moteurs natifs"),
 '2.5':  ("Le « serverless local »",          "Ce qui n'est pas utilisé ne tourne pas"),
 '3.2':  ("Pourquoi un bus de capacités",     "De N × M intégrations à N + M"),
 '3.5':  ("ComfyUI derrière une API stable",  "Le graphe est la configuration ; l'API ne change pas"),
 '3.7':  ("Chaîne A — la réunion enregistrée","Quatre capacités, trois modalités, une seule clé"),
 '3.9':  ("AnythingLLM et le port 8888",      "Deux processus dans un seul conteneur"),
 '3.11': ("Le pipeline RAG à deux étages",    "Ingestion hors ligne, interrogation en ligne"),
 '4.1':  ("Les alias fonctionnels",           "Aucun client ne connaît le nom d'un modèle réel"),
 '4.5':  ("Le dispositif financier",          "Cinq niveaux, du plafond de sortie au disjoncteur"),
 '4.7':  ("L'escalier vers le payant",        "Ce que le garde-fou de contexte empêche de monter"),
 '5.2':  ("L'accès distant Zero-Trust",       "Mesh VPN chiffré, aucun port ouvert"),
 '5.3':  ("Coexistence avec un VPN sortant",  "Split tunneling : les deux tunnels cohabitent"),
 '5.5':  ("L'isolation réseau des conteneurs","Deux réseaux, deux niveaux de confiance"),
 '5.6':  ("Le confinement des agents",        "Quatre couches indépendantes, du noyau au prompt"),
 '5.7':  ("L'anti-explosion des journaux",    "Trois niveaux de rotation, indépendants"),
 '6.7':  ("Le canevas des scripts",           "Le même enchaînement pour tous les démarrages"),
 '7.5':  ("L'architecture interne du CLI",    "Une bibliothèque, un catalogue, des commandes"),
 #  Scénario B — ajoutés en v1.7.0. Sans ces deux entrées, les schémas de la
 #  section 8 étaient silencieusement écartés : META est un filtre, et un filtre
 #  qu'on oublie de compléter retire du PDF ce qu'on vient d'ajouter à la doc.
 '8.1':  ("Scénario A ou scénario B",         "Ce qui change, et surtout ce qui ne change pas"),
 '8.5':  ("La façade MCP du scénario B",      "Elle dérive ses outils du bus, elle n'en réimplémente aucun"),
}

out = []
for b in art:
    num = (b['sub'] or '').split(' ')[0]
    if num not in META:
        continue
    title, subtitle = META[num]
    # Un seul schéma par numéro de section : on garde le plus grand.
    prev = next((o for o in out if o['num'] == num), None)
    body = b['text'].rstrip('\n')
    if prev:
        if len(body.split('\n')) <= len(prev['text'].split('\n')):
            continue
        out.remove(prev)
    out.append({'num': num, 'title': title, 'subtitle': subtitle,
                'sec': b['sec'], 'text': body})

out.sort(key=lambda o: [int(x) for x in o['num'].split('.')])
json.dump(out, open(os.path.join(ICI, 'diagrams.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

print(f"{len(out)} schémas retenus\n")
for o in out:
    ls = o['text'].split('\n')
    print(f"  §{o['num']:<5} {len(ls):>3}L × {max(len(l) for l in ls):>3}C   {o['title']}")

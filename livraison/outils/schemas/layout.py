# -*- coding: utf-8 -*-
"""
Choisit un FORMAT DE PAGE par schéma, pour qu'aucun ne soit coupé.

LE RAISONNEMENT
---------------
Un schéma ASCII a un rapport largeur/hauteur imposé par son contenu : on ne peut
ni le reflower, ni le recadrer. Forcer tous les schémas dans un format unique
oblige donc soit à couper les plus grands, soit à les réduire jusqu'à
l'illisibilité.

L'observation qui débloque : **un schéma haut veut du portrait, un schéma large
veut du paysage.** La topologie complète fait 166 lignes sur 89 colonnes ; en A2
paysage elle tombe à 5,6 pt, en A2 portrait elle tient à 8,1 pt. Même surface de
papier, deux fois la lisibilité — uniquement parce que l'orientation suit la
forme du contenu.

On balaie donc une échelle de formats, du plus petit au plus grand, dans les deux
orientations, et on retient le PREMIER qui permet d'afficher le schéma ENTIER
au-dessus d'un plancher de lisibilité.
"""

ADVANCE    = 0.602    # largeur d'un glyphe DejaVu Sans Mono, en em
LINE_RATIO = 1.18     # interligne
MM_PER_PT  = 25.4 / 72.0
FONT_FLOOR = 7.6      # plancher de confort, en points
FONT_CAP   = 15.0     # au-delà, un petit schéma paraît disproportionné

#  Échelle des formats, triée par SURFACE croissante. À surface égale, le
#  paysage passe en premier : c'est l'orientation par défaut du document, et
#  changer d'orientation a un coût de lecture qu'on ne paie que si ça sert.
FORMATS = [
    ("A4 paysage",  297.0, 210.0),
    ("A4 portrait", 210.0, 297.0),
    ("A3 paysage",  420.0, 297.0),
    ("A3 portrait", 297.0, 420.0),
    ("A2 paysage",  594.0, 420.0),
    ("A2 portrait", 420.0, 594.0),
    #  A1 : ajouté en v1.4. La topologie du §1.4 est passée de 166 à 180
    #  lignes (les neuf fournisseurs cloud, le groupement d'alias). En A2
    #  portrait elle tombait à 7,5 pt — sous le plancher, donc entière mais
    #  pénible. Plutôt que d'abaisser le plancher (ce qui aurait dégradé
    #  silencieusement TOUS les schémas suivants), on allonge l'échelle :
    #  le format s'adapte au contenu, jamais l'inverse. En A1 portrait le
    #  même schéma tient à 10,8 pt.
    ("A1 paysage",  841.0, 594.0),
    ("A1 portrait", 594.0, 841.0),
]

MARGIN_X, MARGIN_T, MARGIN_B = 14.0, 22.0, 13.0


def usable(w, h):
    return w - 2 * MARGIN_X, h - MARGIN_T - MARGIN_B


def max_font(cols, lines, w, h):
    """Plus grande police (pt) affichant cols × lines entièrement dans w × h."""
    uw, uh = usable(w, h)
    by_width  = uw / (cols * ADVANCE * MM_PER_PT)
    by_height = uh / (lines * LINE_RATIO * MM_PER_PT)
    return min(by_width, by_height, FONT_CAP)


def choose_format(cols, lines):
    """
    Rend (nom, largeur_mm, hauteur_mm, police_pt).

    On prend le premier format de l'échelle qui atteint le plancher. Si aucun
    n'y parvient — cas qui ne se présente pas avec les schémas actuels, mais
    qu'il faut traiter plutôt que d'ignorer — on prend le plus grand et on
    accepte de descendre sous le plancher : un schéma entier en petits
    caractères reste préférable à un schéma coupé en deux.
    """
    for name, w, h in FORMATS:
        f = max_font(cols, lines, w, h)
        if f >= FONT_FLOOR:
            return name, w, h, round(f, 2)
    name, w, h = FORMATS[-1]
    return name, w, h, round(max_font(cols, lines, w, h), 2)

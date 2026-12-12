# Livraison — ce qui est GÉNÉRÉ

Rien dans ce répertoire ne s'édite à la main. Tout y est produit depuis
`docs/ARCHITECTURE.md` et les dix ADR, par les outils de `outils/`.

| Fichier | Ce que c'est | Produit par |
|---|---|---|
| `ai-stack-presentation.pptx` | 18 diapositives pour un public **non informaticien**, avec les notes (v1.8.0) | `outils/presentation/gen.js` |
| `ai-stack-presentation.pdf` | la même, lisible sans PowerPoint | export du précédent |
| `ai-stack-schemas.pdf` | les 21 schémas d'architecture, 23 pages, formats mixtes (v1.8.0) | `outils/schemas/build_pdf.py` |
| `ai-stack-page-web.html` | la documentation complète et les dix ADR, autonome, hors-ligne (v1.8.0) | `outils/page/build_page.py` |

## Pourquoi des générateurs plutôt que des fichiers tenus à la main

La première version de la page web était du HTML rédigé directement. Elle est
restée bloquée en v1.4.0 : elle annonçait treize contrôles quand le script en
exécutait trente-deux, ignorait le scénario B, et ne connaissait ni l'ADR-003
ni les trois suivants. **Personne ne s'en apercevait, parce que rien ne reliait
la page à ce qu'elle prétendait décrire.**

Depuis, la page est *rendue* depuis les sources. Elle ne peut plus dériver : la
régénérer suffit, et ce qu'elle affiche est, par construction, ce que contient
le dépôt.

## Après avoir modifié la documentation

```bash
python3 livraison/outils/page/build_page.py     # régénère la page web
python3 livraison/outils/page/audit.py          # la mesure : défilement, ancres (Playwright)
python3 livraison/outils/schemas/build_pdf.py   # ré-extrait les schémas, régénère le PDF
node    livraison/outils/presentation/gen.js    # régénère la présentation (pptxgenjs)
```

Les scripts se lancent depuis n'importe quel répertoire : leurs chemins sont
déduits de leur propre emplacement, et la version affichée est lue dans
`ai-manager.sh` (`AI_MANAGER_VERSION`). Les nombres que la présentation
affiche en grand — contrôles de cohérence, décisions d'architecture — sont
**comptés** dans `scripts/verify-coherence.py` et `docs/adr/` : la v1.7
annonçait encore « 32 contrôles » et « six décisions » après qu'ils eurent
changé. Le PDF s'exporte depuis LibreOffice
(`soffice --headless --convert-to pdf`), polices Carlito et Caladea.

> **⚠ Le PDF des schémas a sa propre carte.** `outils/schemas/extract.py`
> sélectionne les schémas par une table de sections. Ajouter un schéma à
> `ARCHITECTURE.md` sans l'y déclarer le fait **ignorer en silence** — c'est
> ce qui avait fait disparaître les deux schémas du scénario B d'une livraison.

> **`outils/page/audit.py`** mesure la page rendue au lieu de la regarder :
> débordement horizontal, ancres mortes, largeurs, aux quatre tailles d'écran.
> C'est lui qui a cadré un défaut d'affichage signalé par un lecteur.

> **⚠ Le code en ligne dans la prose peut se couper** (`style.css`) : en v1.8,
> un chemin de fichier de 41 caractères faisait défiler toute la page à
> l'horizontale sur un téléphone. `audit.py` échoue désormais dans ce cas.

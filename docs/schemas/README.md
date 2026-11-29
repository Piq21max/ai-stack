# Schémas

Les schémas ASCII vivent **dans `../ARCHITECTURE.md`**, à l'endroit qu'ils
illustrent : un schéma séparé de son texte dérive de son texte.

Ce répertoire ne contient que ce qui n'a pas sa place dans le fil du document :

| Fichier | Contenu |
|---|---|
| `scenario-b-schemas.txt` | les quatre schémas (§1.4, §3.2, §4.7, §5.5) dans leur forme **scénario B** |
| `gen_b.py` | le générateur qui les produit, colonnes calculées et vérifiées par assertion |

> **Pourquoi un générateur.** Un schéma ASCII désaligné d'une seule colonne se
> lit comme une erreur de contenu. Les connecteurs sont donc calculés depuis la
> largeur des boîtes, et trois décalages d'une colonne plus un débordement à
> 93 caractères ont été attrapés ainsi, à la première passe.

> **⚠ Le PDF des schémas a sa propre carte.** `extract.py` sélectionne les
> schémas à mettre en page par une table de sections. Ajouter un schéma à
> `ARCHITECTURE.md` sans l'y déclarer le fait **ignorer en silence** — c'est
> exactement ce qui avait fait disparaître §8.1 et §8.5 d'une livraison.

# Gabarits de workflow ComfyUI

`POST /image/generate` lit `default.json` et n'y remplace que les champs
marqués. Le reste du graphe — modèle, sampler, LoRA, upscaler — reste sous
votre contrôle, sans toucher au code du bus.

## Produire le gabarit

1. Composez votre workflow dans ComfyUI (`http://127.0.0.1:8188`).
2. Activez **Settings → Enable Dev mode Options**.
3. **Save (API Format)** — c'est ce format-là qu'attend `/prompt`, pas
   l'export normal.
4. Enregistrez le fichier ici sous `default.json`.
5. Remplacez les valeurs variables par ces marqueurs, **guillemets compris** :

   | Marqueur       | Remplacé par                    |
   |----------------|---------------------------------|
   | `"__PROMPT__"`   | le prompt positif             |
   | `"__NEGATIVE__"` | le prompt négatif             |
   | `"__WIDTH__"`    | largeur en pixels             |
   | `"__HEIGHT__"`   | hauteur en pixels             |
   | `"__STEPS__"`    | nombre d'étapes               |
   | `"__SEED__"`     | graine (aléatoire si -1)      |

Exemple, dans un nœud `CLIPTextEncode` :

```json
"inputs": { "text": "__PROMPT__", "clip": ["4", 1] }
```

## Pourquoi un gabarit plutôt qu'un graphe codé en dur

ComfyUI n'est pas une API de génération : il exécute un **graphe**. Coder ce
graphe dans le bus reviendrait à figer le modèle et le sampler dans du Python.
Avec un gabarit, changer de modèle de diffusion ne demande aucun redéploiement.

## Aucun gabarit installé ?

`/image/generate` renvoie une erreur 503 explicite plutôt que d'échouer de
façon obscure. Les autres capacités du bus restent disponibles.

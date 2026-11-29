# ADR-002 — Ouverture de la stack à neuf fournisseurs cloud

**Statut :** Accepté — appliqué le 26 août 2026 (v1.4.0)
**Portée :** `conf/litellm/config.yaml`, `.env.example`, `ai-manager.sh`, `docs/ARCHITECTURE.md`
**Remplace :** rien. **Complète :** ADR-001 (sort des Pipelines)

---

## Contexte

Jusqu'en v1.3.1, la voie cloud de la stack reposait sur **un seul** fournisseur (OpenRouter) servant quatre alias fonctionnels : `cloud-smart`, `cloud-cheap`, `cloud-longctx`, `cloud-vision`.

La demande : maximiser l'accès aux modèles en ajoutant huit points d'entrée — AI/ML API, Hugging Face, AWS Bedrock, Google Vertex AI, Together AI, DeepInfra, Groq, Cerebras — avec la consigne explicite que **les recouvrements de catalogue ne sont pas un problème, la gestion des coûts étant dans LiteLLM**.

## Décision

### 1. Les fournisseurs restent invisibles des clients

Le principe n°2 (« une seule porte d'entrée ») est préservé sans exception : aucun client ne nomme jamais un fournisseur. Les neuf fournisseurs sont regroupés derrière **huit alias fonctionnels**, dont quatre nouveaux :

| Alias | Fournisseurs | Capacité apportée |
|---|---|---|
| `cloud-smart` · `cloud-cheap` · `cloud-longctx` · `cloud-vision` | OpenRouter (poids 9) + AI/ML API (poids 1) | l'étendue — socle généraliste, facturation unifiée |
| `cloud-turbo` | Groq (7) + Cerebras (3) | la vitesse — >500 jetons/s, silicium dédié |
| `cloud-open` | Together AI (5) + DeepInfra (5) | la profondeur — dérivés open-source à bas coût |
| `cloud-lab` | Hugging Face | la fraîcheur — le modèle du jour |
| `cloud-enterprise` | AWS Bedrock (6) + Vertex AI (4) | l'exclusivité — Nova/Titan, Gemini pro, et le cadre contractuel |

26 déploiements pour 19 alias au total (11 locaux + 8 cloud).

### 2. Les alias deviennent des groupes de déploiements

Plusieurs entrées `model_list` partagent un `model_name` : LiteLLM les traite comme un groupe, répartit selon `weight`, et **réessaie sur les pairs du groupe avant** de descendre dans `fallbacks`. Le repli vers le local ne survient que si tous les fournisseurs d'une voie sont tombés.

Le poids 1 sur le second fournisseur est délibéré (et non 0) : une voie de secours jamais exercée est une voie dont on découvre la panne le jour où on en a besoin. Un appel sur dix suffit à détecter une clé expirée ou un quota épuisé.

### 3. `routing_strategy` : `latency-based-routing` → `simple-shuffle`

Deux raisons cumulées :

- **Le réglage était inerte.** Une stratégie ne s'applique qu'à un groupe ; avant la v1.4 aucun alias n'avait plus d'un déploiement (`mlx-fast` et `local-chat` sont deux alias distincts, pas deux membres d'un groupe). L'arbitrage MLX/Ollama que le commentaire décrivait ne pouvait pas se produire.
- **`latency-based-routing` ignore `weight`** (vérifié dans `router_strategy/lowest_latency.py`). Seul `simple-shuffle` le lit, et le lit dans `litellm_params`.

Et sur le fond : arbitrer deux fournisseurs **payants** au chronomètre revient à choisir en ignorant le prix. La vitesse n'est pas perdue — elle est devenue un alias explicite (`cloud-turbo`) au lieu d'un effet de bord du routage.

### 4. ⚠ Les prix sont écrits en dur — seule entorse au principe n°5

**Le risque, et il est silencieux.** Quand LiteLLM ne connaît pas le prix d'un modèle, il n'échoue pas : il enregistre la dépense à **zéro**. L'enveloppe du client ne descend jamais → `budget_fallbacks` ne se déclenche jamais → le garde-fou global n'est jamais atteint → `ai-manager.sh budget` affiche 0,00 $ pendant que le fournisseur facture. Tout le dispositif budgétaire reste visiblement en place et aucune pièce ne fonctionne.

**Pourquoi pas dans `.env`.** La substitution `os.environ/` de LiteLLM ne s'applique qu'aux clés de `litellm_params` ; elle ne descend pas dans `model_info`, où vivent les prix. Y écrire `os.environ/PRIX` déposerait la chaîne littérale dans un champ numérique — le calcul de coût échouerait, silencieusement, ramenant au scénario ci-dessus.

**Règle retenue :** prix littéral dans `model_info` sur tout déploiement sauf OpenRouter (dont LiteLLM connaît la grille et calcule la dépense réelle).

**Valeurs majorées volontairement.** Surestimer fait basculer en local trop tôt : visible, gratuit, réversible. Sous-estimer fait dépenser sans le voir : invisible jusqu'à la facture.

**Garde-fous ajoutés :** `ai-manager.sh cloud pricing` (sort en code d'erreur si un prix manque) et le scope `doctor cloud` (compte comme un échec, pas un avertissement).

### 5. Distribution asymétrique aux cinq profils

Ce qui est refusé compte autant que ce qui est accordé :

| Profil | turbo | open | lab | enterprise | Total /30 j |
|---|:-:|:-:|:-:|:-:|---:|
| `chat` (Open WebUI) | ✅ | ✅ | ✅ | ✅ | 19 $ |
| `bus` (ai-bus) | ✅ | — | — | — | 3 $ |
| `rag` (AnythingLLM) | — | ✅ | — | — | 7 $ |
| `agent` (CrewAI) | ✅ | — | — | — | 4 $ |
| `automation` (n8n) | ✅ | — | — | — | 4 $ |

- `chat` seul reçoit tout : c'est le siège de l'exploration, le seul poste où « essayer pour voir » est un usage légitime.
- `rag` n'a pas `cloud-lab` : une chaîne RAG doit être **reproductible** — réindexer le même corpus dans deux mois doit donner le même résultat.
- `agent` n'a ni `lab` ni `enterprise` : personne ne le regarde travailler ; un processus non surveillé ne doit ni explorer des modèles instables, ni consommer les tarifs les plus élevés.
- `bus` n'a que `turbo` : c'est de l'infrastructure, son comportement doit rester interprétable.

Somme des plafonds : **37 $** (contre 27 $). Garde-fou global relevé de 35 $ à **45 $** — contrainte arithmétique, pas arbitrage : il doit rester au-dessus de la somme, faute de quoi il coupe avant les enveloppes et les rend décoratives. La dépense maximale réelle reste 37 $.

## Conséquences

**Positives**

- Accès à des capacités que le local ne peut pas offrir : >500 jetons/s, catalogues exclusifs, dérivés spécialisés, modèles du jour.
- Redondance réelle sur les quatre voies généralistes : un incident OpenRouter ne coupe plus la voie cloud.
- `cloud-enterprise` ouvre un cadre contractuel (résidence des données, non-réutilisation des prompts) qu'aucun courtier ne peut garantir.

**Négatives, assumées**

- La surface de confiance passe de un à neuf tiers. Bornée par : la liste `models` par clé (quatre profils sur cinq en reçoivent une partie seulement), l'existence de `cloud-enterprise` pour les traitements contraints, et le fait qu'un fournisseur sans clé est inatteignable.
- Les prix doivent être maintenus à la main. Procédure : après un mois d'usage, comparer le relevé du fournisseur (`ai-manager.sh cloud pricing`) au compteur (`ai-manager.sh budget`).

**Neutres**

- Aucune de ces clés n'est obligatoire. Un fournisseur non configuré répond 401 ; `AuthenticationErrorRetries: 0` fait basculer immédiatement sur le pair, et `allowed_fails`/`cooldown_time` le mettent en quarantaine 60 s. Coût réel d'une porte non ouverte : un aller-retour HTTP par minute.

## À vérifier sur la machine réelle

1. **Préfixe AI/ML API** — la documentation amont mentionne `aiml/` dans ses exemples et évoque ailleurs un préfixe `openai` ; elle décrit aussi deux versions d'API (`/v2` pour les complétions, `/v1` pour embeddings et images) sans dire laquelle le connecteur LiteLLM utilise. `AIML_API_BASE` est laissé **vide** pour que LiteLLM applique son propre défaut. À tester : `ai-manager.sh cloud test cloud-smart`.
2. **Identifiants de modèles** — chaque fournisseur a sa convention (`llama3.3-70b` chez Cerebras contre `llama-3.3-70b-versatile` chez Groq, pour le même modèle) et le catalogue accessible dépend du compte. Les valeurs livrées sont des points de départ.
3. **Bedrock** — le modèle doit être activé dans la console de la région `AWS_REGION_NAME`. Un modèle non activé répond `AccessDenied`, pas « modèle inconnu ».
4. **Tarifs réels** — à recaler après le premier mois.

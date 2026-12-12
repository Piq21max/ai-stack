# Politique de sécurité

## Versions maintenues

| Version | Correctifs de sécurité |
|---|---|
| 1.8.x | ✅ oui |
| 1.7.x et antérieures | ❌ non — passer en 1.8 (`docs/MIGRATION-v1.8.md`) |

La 1.7 installait ses dépendances Python **sans version** ; elle est exposée
aux compromissions de la chaîne d'approvisionnement décrites dans l'ADR-007.

## Signaler une vulnérabilité

**N'ouvrez pas de ticket public.** Utilisez le signalement privé de GitHub :
onglet **Security** du dépôt → **Report a vulnerability**.

Indiquez si possible : le fichier et la ligne, le scénario (A ou B), la
commande ou la configuration qui déclenche le problème, et son effet
(fuite de secret, contournement d'un plafond budgétaire, exposition réseau…).

Ce dépôt est maintenu par une seule personne, à titre personnel :

- accusé de réception sous **7 jours** ;
- évaluation et réponse sous **30 jours** ;
- correctif publié dans une version 1.8.x, avec mention dans `CHANGELOG.md`
  — sauf si le signalant préfère ne pas être cité.

## Périmètre

**Dans le périmètre** — le code et la configuration de ce dépôt :
`ai-manager.sh`, `scripts/`, `bin/`, `services/`, `conf/`, `compose/`,
`agents/`, `.github/`. Par exemple : un secret écrit en clair dans un journal,
un service publié hors du loopback, un chemin qui sort du bac à sable, un
réglage qui désactive en silence un plafond budgétaire.

**Hors périmètre** — les vulnérabilités des composants tiers (LiteLLM, Ollama,
Open WebUI, n8n…) : signalez-les à leurs projets respectifs. Si un composant
tiers vulnérable est **épinglé** ici, un signalement est en revanche bienvenu
pour que le verrou soit mis à jour.

## Ce que la stack fait déjà pour se protéger

- Rien n'écoute hors de `127.0.0.1` ; l'accès distant passe par un mesh VPN.
- Dépendances Python verrouillées par empreintes, délai de carence de 7 jours
  (ADR-007) ; images Docker épinglées sur des versions exactes.
- Secrets générés localement (`ai-manager.sh secrets init`), `.env` en 600,
  jamais versionné ; `secrets show` n'en affiche qu'une empreinte.
- Agents confinés par Seatbelt (`sandbox-exec`) au niveau du noyau.
- Analyse CodeQL et suite de tests à chaque poussée (`.github/workflows/`).

## Avant de publier une modification

```bash
git ls-files | grep -E '^\.env$|^data/|^venvs/|^logs/|^backups/|^secrets/' \
  && echo "⚠ fichier sensible suivi" || echo "✓ rien de sensible"
ai-manager.sh test statique coherence
```

Un secret parti sur GitHub reste dans l'historique après suppression : il doit
être **révoqué et régénéré**, pas seulement retiré.

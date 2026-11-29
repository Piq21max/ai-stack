# Pousser ce dépôt sur GitHub

Ce dossier est **déjà un dépôt git**, avec un premier commit sur `main`.
Il ne manque que le dépôt distant — que je ne peux pas créer d'ici (voir plus bas).

## 1. Créer le dépôt vide, privé

En ligne de commande, si vous avez `gh` :

```bash
gh repo create ai-stack --private --description "Stack IA locale sur Mac Mini M4 Pro — architecture de référence, Zero-Trust, 100 % open source"
```

Ou sur github.com → **New repository** → nom `ai-stack`, **Private**,
et surtout **sans** README, **sans** .gitignore et **sans** licence :
ils sont déjà ici, et les ajouter créerait un conflit au premier push.

## 2. Pousser

```bash
cd <ce dossier>
git remote add origin git@github.com:<votre-compte>/ai-stack.git
git push -u origin main
```

(En HTTPS : `https://github.com/<votre-compte>/ai-stack.git`.)

## 3. Vérifier que rien de sensible n'est parti

```bash
git ls-files | grep -E '^\.env$|^data/|^venvs/|^logs/|^backups/' && echo "⚠ PROBLÈME" || echo "✓ rien de sensible"
```

Le `.gitignore` écarte `.env`, `data/`, `venvs/`, `logs/`, `runtime/`,
`backups/` et `sandbox/`. **Si vous ajoutez la stack complète dans ce dossier,
refaites ce contrôle avant de pousser** : `.env` porte 21 secrets, vos clés
cloud et vos budgets.

---

## Pourquoi je n'ai pas créé le dépôt moi-même

Le bac à sable où je travaille n'a **aucun accès à votre GitHub** : son jeton
est un espace réservé de 14 caractères, il n'y a pas de clé SSH, et aucun
connecteur Git n'est installé sur le compte. Créer un dépôt à votre nom
supposerait des identifiants que je n'ai pas — et que vous ne devriez pas me
coller ici.

## Ce que contient ce dépôt

La stack **complète** — 104 fichiers suivis : `ai-manager.sh`, `compose/`,
`conf/`, `scripts/`, `services/`, `agents/`, `.env.example`, la documentation
(`docs/ARCHITECTURE.md` et les six ADR) et les livrables générés
(`livraison/`).

Reconstitué depuis `ai-stack-livraison-v1.7.0.zip`, empreintes SHA-256
vérifiées avant extraction. Les deux suites passent depuis le dépôt :
`doctor config` (33 contrôles, 88 assertions vertes) et `doctor guard` (22/22).

Rien de sensible n'est suivi : ni `.env`, ni `secrets/`, ni `data/`, ni
`venvs/`. Repassez quand même le contrôle du point 3 avant le premier push —
un secret parti sur GitHub reste dans l'historique après suppression.

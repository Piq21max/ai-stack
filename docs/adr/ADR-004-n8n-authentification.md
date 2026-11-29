# ADR-004 — n8n 1.x : l'authentification basique n'existe plus

- **Statut** : accepté
- **Date** : 2026-09-03
- **Portée** : `compose/compose.yml`, `.env.example`, `ai-manager.sh secrets init`
- **Nature** : correction d'un défaut de sécurité, pas un arbitrage

## Contexte

La stack déclarait, dans `.env.example` et dans `compose.yml` :

```
N8N_BASIC_AUTH_ACTIVE="true"
N8N_BASIC_AUTH_USER="admin"
N8N_BASIC_AUTH_PASSWORD="CHANGEME-n8n-pass"
```

et `ai-manager.sh secrets init` générait ce mot de passe avec
`openssl rand -hex 24`, au même titre que les clés LiteLLM ou le secret de
SearXNG.

**Ces trois variables ont été retirées par n8n dans sa version 1.0.** L'image
épinglée par cette stack est `n8nio/n8n:1.108.2`. Elles y sont purement et
simplement ignorées.

## Ce que cela produisait

Le conteneur démarrait normalement. Il ne journalisait aucun avertissement — n8n
ne signale pas les variables d'environnement qu'il ne connaît plus. Et il servait
son **assistant de création de compte propriétaire** à quiconque atteignait son
port.

La stack déclarait donc une protection qui n'existait pas, et fabriquait un
secret qui ne protégeait rien. C'est la combinaison la plus défavorable :

- un lecteur du `.env` voit `N8N_BASIC_AUTH_ACTIVE="true"` et conclut, à raison
  au vu de ce qui est écrit, que l'interface est protégée par mot de passe ;
- `ai-manager.sh secrets show` affichait ce secret comme présent et valide,
  puisque le contrôle porte sur la présence d'une valeur non-placeholder ;
- la vérification que quelqu'un aurait pu faire — « ce mot de passe
  fonctionne-t-il ? » — n'a aucune raison d'être tentée quand tout indique que
  oui.

C'est le motif décrit dans ADR-005, dans sa forme la plus pure : **une
affirmation écrite dissuade de vérifier ce qu'elle affirme.**

Le risque réel restait borné — n8n n'écoute que sur la boucle locale, et
l'accès distant passe par le mesh VPN, sans aucun port ouvert. Mais cette
protection-là est *périmétrique* : elle vaut pour toute machine ayant accès au
mesh, et n'oppose rien à quiconque a déjà obtenu un accès local. La défense en
profondeur annoncée n'existait pas.

## Décision

**Supprimer les trois variables plutôt que d'en corriger l'usage.**

Elles sont retirées de `.env.example`, de `compose.yml` et de la liste de
`secrets init`, chaque suppression étant accompagnée d'un commentaire expliquant
pourquoi elles ne doivent pas être remises — c'est précisément le genre de ligne
qu'un lecteur pressé rétablirait en croyant réparer un oubli.

### Ce qui protège n8n dans cette architecture

1. **Liaison sur la boucle locale** (`N8N_BIND`). Rien n'est joignable depuis le
   réseau local, conformément à la posture générale.
2. **Mesh VPN** pour l'accès distant, sans aucun port ouvert sur la box.
3. **Compte propriétaire créé à la première visite.** C'est le mécanisme
   d'authentification réel de n8n 1.x, et il n'a rien de dégradé : mot de passe
   haché, sessions, gestion multi-utilisateurs.

Le point d'attention est le **moment** : entre le premier démarrage du conteneur
et la création du compte, l'assistant est offert au premier venu. Sur une machine
dont rien n'est publié hors de la boucle locale, la fenêtre est étroite. Elle
n'est pas nulle si le mesh VPN est déjà actif et partagé.

> **Conséquence opérationnelle, à écrire dans la procédure d'installation :** la
> première visite de `http://127.0.0.1:5678` doit être faite immédiatement après
> le premier `start n8n`, **depuis la machine elle-même**, pour prendre le compte
> propriétaire. Ce n'est pas une recommandation de confort.

### Un réglage ajouté au passage

`N8N_SECURE_COOKIE="false"`.

n8n marque par défaut son cookie de session comme `secure`, ce qui interdit au
navigateur de le renvoyer sur une connexion non-TLS. Or l'accès par le mesh VPN
se fait en HTTP simple vers une IP Tailscale — le chiffrement est assuré par le
tunnel WireGuard, en dessous, mais le navigateur n'en sait rien.

Le symptôme est un formulaire de connexion **qui se recharge indéfiniment, sans
message d'erreur**. Rien dans les journaux de n8n, rien dans la console du
navigateur qui désigne la cause. C'est le type de panne qui coûte une soirée à
qui ne connaît pas le réglage.

Le mettre à `false` est sûr ici, et seulement ici : le trafic ne quitte jamais la
boucle locale ou le tunnel chiffré de Tailscale. Ce serait un défaut de sécurité
sur une instance réellement exposée.

## Conséquences

**Positives** — la documentation décrit désormais la protection réelle. Un
secret inutile de moins à générer, à sauvegarder et à faire tourner.

**Négatives** — la protection de n8n dépend d'un geste manuel à faire au bon
moment. C'est moins confortable qu'un mot de passe posé dans un fichier, et cela
doit figurer dans la procédure d'installation plutôt que dans une note de bas de
page.

**Leçon transposable** — une variable d'environnement qu'un logiciel ne
reconnaît plus est ignorée **en silence** : aucun avertissement, aucun code de
retour. C'est vrai de n8n, ce l'est aussi de LiteLLM, de Qdrant et d'Open WebUI.
Épingler les versions d'images (ce que fait cette stack) ne suffit pas : il faut
relire les notes de version au moment où l'on relève une épingle, et ne jamais
tenir une protection pour acquise du seul fait qu'elle est déclarée.

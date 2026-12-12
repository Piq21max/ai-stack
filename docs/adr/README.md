# Décisions d'architecture (ADR)

Chaque ADR répond à une question qu'on se reposera dans six mois :
*pourquoi ce choix, et qu'est-ce qui le remettrait en cause ?*

| ADR | Sujet | Pourquoi le lire |
|---|---|---|
| 001 | Sort des pipelines Open WebUI | pourquoi le composant a été retiré plutôt que porté |
| 002 | Ouverture multi-fournisseurs cloud | le raisonnement derrière les huit voies et neuf fournisseurs |
| 003 | Colima ne remappe pas les UID | le prix technique du choix de Colima, et comment il se détecte |
| 004 | n8n 1.x — l'authentification basique n'existe plus | une protection déclarée qui n'existait pas |
| 005 | Tout contrôle doit pouvoir échouer | la règle née des deux relectures |
| 006 | Scénario B — LibreChat consomme le bus | pourquoi son pipeline RAG natif est refusé, et ce que cela coûte |
| 007 | Chaîne d'approvisionnement — verrous, empreintes, délai de carence | LiteLLM compromis deux fois sur PyPI en 2026 ; ce qui l'aurait arrêté |
| 008 | Tests automatiques et installation simulée | prouver l'installation sans Mac neuf, et les limites de cette preuve |
| 009 | Licences — inventaire exact, Redis remplacé par Valkey | la promesse « 100 % permissif » était fausse ; ce qui est corrigé, ce qui est assumé |
| 010 | Montées de version majeures de la v1.8 | n8n 1 → 3, Qwen3 → Qwen3.5/3.6, Meilisearch : pourquoi et comment |

# =============================================================================
#  ai-bus-mcp — façade MCP du bus de capacités        (scénario B — LibreChat)
#  Fichier : ~/ai-stack/services/ai-bus-mcp/Dockerfile
# =============================================================================
#
#  Image jumelle de celle du bus, et pour les mêmes raisons : aucun modèle n'y
#  tourne, tout le calcul se fait dans les moteurs natifs. Elle ne fait que
#  traduire un protocole en un autre.
#
#  `python:3.12-slim` plutôt que `-alpine` : Alpine utilise musl et oblige à
#  recompiler les roues binaires. Image un peu plus grosse, construction bien
#  plus rapide et fiable.
# =============================================================================

FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

# Les dépendances d'abord, le code ensuite : le cache de couches Docker est
# alors réutilisé à chaque modification du code, qui est le cas fréquent.
#
# ⚠ INSTALLATION DEPUIS LE VERROU, EMPREINTES EXIGÉES (ADR-007).
#   requirements.lock.txt fige chaque paquet à sa version exacte et à son
#   empreinte SHA-256 ; `--require-hashes` refuse tout fichier qui diffère.
#   Un paquet republié ou compromis sur PyPI fait ÉCHOUER la construction au
#   lieu d'entrer dans l'image. On édite requirements.in, puis
#   `scripts/lock-deps.sh ai-bus-mcp` régénère le verrou — jamais l'inverse.
COPY requirements.lock.txt .
RUN pip install --no-cache-dir --require-hashes --only-binary=:all: -r requirements.lock.txt

COPY server.py .

# ⚠ UTILISATEUR NON PRIVILÉGIÉ.
#   Ce conteneur n'écrit dans aucun volume : il n'a strictement aucune raison
#   de tourner en root. C'est gratuit ici, contrairement aux services à état
#   où l'UID doit correspondre au propriétaire du montage lié (ADR-003).
RUN useradd --create-home --uid 10001 aistack
USER aistack

EXPOSE 9101

# Pas de HEALTHCHECK ici : il est déclaré dans compose.librechat.yml, où il
# peut utiliser les variables d'environnement de la stack. Le dupliquer dans
# l'image le figerait.
CMD ["python", "server.py"]

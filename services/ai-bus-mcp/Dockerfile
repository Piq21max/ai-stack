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

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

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

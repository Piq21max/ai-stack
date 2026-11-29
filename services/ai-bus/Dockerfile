# =============================================================================
#  ai-bus — image du bus de capacités
#  Fichier : ~/ai-stack/services/ai-bus/Dockerfile
# =============================================================================
#
#  Image délibérément minimale : le bus n'exécute aucun modèle, il orchestre
#  des appels HTTP. Tout le calcul se fait ailleurs — dans les moteurs natifs
#  qui, eux, ont accès à Metal.
#
#  `python:3.12-slim` plutôt que `-alpine` : Alpine utilise musl, ce qui
#  oblige à recompiler les roues binaires de pydantic et httpx. L'image est un
#  peu plus grosse, la construction bien plus rapide et fiable.
# =============================================================================

FROM python:3.12-slim

# Sorties non bufferisées : sans cela, les journaux du conteneur arrivent par
# à-coups et le débogage devient pénible.
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

# Les dépendances d'abord, le code ensuite : le cache de couches Docker est
# alors réutilisé à chaque modification du code, qui est le cas fréquent.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .
# ⚠ Les gabarits ComfyUI NE SONT PAS copiés ici : ils sont montés depuis
#  ${AI_STACK_DATA}/comfyui/workflows (voir compose.yml). Un graphe est de la
#  configuration — le graver dans l'image imposerait un `docker compose build`
#  à chaque ajustement, et ferait diverger deux copies du même fichier.
#  On crée seulement le point de montage, pour que l'absence de gabarit
#  produise une erreur explicite plutôt qu'un chemin inexistant.
RUN mkdir -p ./workflows

# Utilisateur non privilégié : le bus lit le corpus documentaire et écrit dans
# la hot directory. Aucune de ces opérations n'exige root.
RUN useradd --create-home --uid 10001 aibus && chown -R aibus:aibus /app
USER aibus

# Écoute sur toutes les interfaces DU CONTENEUR — l'exposition réelle est
# décidée par compose.yml, qui ne publie que sur le loopback de l'hôte.
EXPOSE 8000
CMD ["uvicorn", "app:app", "--host", "0.0.0.0", "--port", "8000", "--no-server-header"]

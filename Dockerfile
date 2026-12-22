FROM python:3.13-slim

LABEL org.opencontainers.image.source="https://github.com/Paluello/sala-server" \
      org.opencontainers.image.description="Sala-server: requests for the Sala film app" \
      org.opencontainers.image.licenses="AGPL-3.0-only"

ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy
COPY --from=ghcr.io/astral-sh/uv:0.9 /uv /usr/local/bin/uv

WORKDIR /app
COPY pyproject.toml uv.lock README.md LICENSE ./
RUN uv sync --frozen --no-dev --no-install-project
COPY src ./src
COPY web ./web
RUN uv sync --frozen --no-dev

# Runs as the user given by PUID/PGID in docker-compose (the owner of the films folder).
ENV PATH="/app/.venv/bin:$PATH" SALA_DATA_DIR=/data SALA_MOVIES_DIR=/films SALA_DOWNLOADS_DIR=/films/.sala-download SALA_WEB_DIR=/app/web
EXPOSE 8585 8586/udp
HEALTHCHECK --interval=60s --timeout=5s CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8585/api/v1/health')"
CMD ["sala-server"]

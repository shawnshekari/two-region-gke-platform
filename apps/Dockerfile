# Builds both services. Choose one with: --target quotes-api or --target events-api
# The final images contain no build tools and run as an ordinary user, not as root.
FROM ghcr.io/astral-sh/uv:0.9.7-python3.11-bookworm-slim AS build
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never
# Cloud Profiler has a part written in C++ that is compiled here.
RUN apt-get update && apt-get install --yes --no-install-recommends g++ \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY pyproject.toml uv.lock ./
COPY service-common service-common
COPY quotes-api quotes-api
COPY events-api events-api

FROM build AS build-quotes-api
RUN uv sync --frozen --no-dev --no-editable --package quotes-api

FROM build AS build-events-api
RUN uv sync --frozen --no-dev --no-editable --package events-api

FROM docker.io/library/python:3.11-slim-bookworm AS runtime
ENV PATH=/app/.venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
USER 10001:10001
EXPOSE 8080

FROM runtime AS quotes-api
COPY --from=build-quotes-api /app/.venv /app/.venv
CMD ["python", "-m", "quotes_api"]

FROM runtime AS events-api
COPY --from=build-events-api /app/.venv /app/.venv
CMD ["python", "-m", "events_api"]

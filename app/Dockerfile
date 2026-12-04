# syntax=docker/dockerfile:1.7
# Una sola imagen para los dos sitios: página (Vite) + API (FastAPI).

FROM node:24.23.0-bookworm-slim AS web
WORKDIR /web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web/ ./
RUN npm run build

FROM python:3.14.10-slim-bookworm AS deps
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=never
RUN pip install --no-cache-dir uv==0.13.12
WORKDIR /app
COPY backend/pyproject.toml backend/uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY backend/src ./src
RUN uv sync --frozen --no-dev --no-editable

FROM python:3.14.10-slim-bookworm
ENV PATH="/app/.venv/bin:$PATH" PYTHONUNBUFFERED=1 STATIC_DIR=/app/static
WORKDIR /app
COPY --from=deps /app/.venv /app/.venv
COPY --from=web /web/dist /app/static
USER 10001:10001
EXPOSE 8080
CMD ["uvicorn", "eks2600.main:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log", "--proxy-headers", "--forwarded-allow-ips", "*"]

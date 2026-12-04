"""EKS a 2.600 metros: la misma imagen corre en Bogotá (Local Zone) y en N. Virginia."""

import asyncio
import hashlib
import socket
import ssl
import statistics
import time
from contextlib import asynccontextmanager, suppress
from pathlib import Path
from typing import Any

import boto3
import httpx
from fastapi import FastAPI, HTTPException, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from prometheus_client import CONTENT_TYPE_LATEST, Histogram, generate_latest

from . import kube
from .settings import Settings

settings = Settings()

REQUEST_SECONDS = Histogram(
    "http_request_duration_seconds",
    "Duración de las peticiones HTTP por endpoint",
    ["endpoint", "method", "status", "site"],
    buckets=(0.0005, 0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.15, 0.25, 0.5, 1, 2.5),
)
UPSTREAM_SECONDS = Histogram(
    "upstream_duration_seconds",
    "Duración de las llamadas salientes (servicio regional y pod del otro sitio)",
    ["target", "site"],
    buckets=(0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.15, 0.25, 0.5, 1),
)

_ddb = boto3.client("dynamodb", region_name=settings.aws_region)
_ddb_warm = False


def _ms(seconds: float) -> float:
    return round(seconds * 1000, 3)


def _ddb_get() -> None:
    _ddb.get_item(TableName=settings.ddb_table, Key={"pk": {"S": "ping"}})


@asynccontextmanager
async def lifespan(_: FastAPI):
    async def warm() -> None:
        # Primera llamada: credenciales de Pod Identity + TLS. Se hace fuera del
        # camino de las peticiones para que /regional mida la red, no el arranque.
        global _ddb_warm
        await kube.node_info(settings.node_name)
        if settings.ddb_table:
            with suppress(Exception):
                await asyncio.to_thread(_ddb_get)
                _ddb_warm = True

    task = asyncio.create_task(warm())
    yield
    task.cancel()


app = FastAPI(title="EKS a 2.600 metros", lifespan=lifespan, docs_url="/docs", redoc_url=None)

# La página se sirve desde un sitio y mide al otro: CORS abierto y solo lectura
# (más el POST acotado de /data/records).
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["GET", "POST"],
    allow_headers=["Content-Type", "X-Admin-Token"],
    expose_headers=["Server-Timing", "X-Site"],
)


@app.middleware("http")
async def observe(request: Request, call_next):
    t0 = time.perf_counter()
    response: Response = await call_next(request)
    elapsed = time.perf_counter() - t0
    route = request.scope.get("route")
    endpoint = getattr(route, "path", "static")
    REQUEST_SECONDS.labels(endpoint, request.method, response.status_code, settings.site).observe(
        elapsed
    )
    # Permite al navegador leer tiempos de conexión (Resource Timing) entre orígenes.
    response.headers["Timing-Allow-Origin"] = "*"
    response.headers["Server-Timing"] = f"app;dur={_ms(elapsed)}"
    response.headers["X-Site"] = settings.site
    if endpoint != "static":
        response.headers["Cache-Control"] = "no-store"
    return response


@app.get("/healthz", include_in_schema=False)
async def healthz() -> dict[str, bool]:
    return {"ok": True}


@app.get("/config")
async def config() -> dict[str, Any]:
    """Lo que la página necesita para saber a quién medir."""
    return {
        "site": settings.site,
        "sites": settings.sites,
        "data_enabled": settings.data_enabled,
        "region": settings.aws_region,
    }


@app.get("/whoami")
async def whoami() -> dict[str, Any]:
    node = await kube.node_info(settings.node_name)
    return {
        "site": settings.site,
        "zone": node["zone"],
        "node": settings.node_name,
        "pod": settings.pod_name,
        "namespace": settings.pod_namespace,
        "instance_type": node["instance_type"],
        "region": settings.aws_region,
    }


@app.get("/ping")
async def ping() -> dict[str, Any]:
    return {"pong": True, "site": settings.site}


@app.get("/local")
async def local() -> dict[str, Any]:
    """Trabajo solo en memoria: no sale del pod."""
    t0 = time.perf_counter()
    digest = b"eks-a-2600-metros"
    for _ in range(200):
        digest = hashlib.sha256(digest * 64).digest()
    return {
        "site": settings.site,
        "work_ms": _ms(time.perf_counter() - t0),
        "sha": digest.hex()[:16],
    }


def _probe_regional() -> dict[str, float]:
    """Conexión nueva (DNS, TCP, TLS) + una llamada real a DynamoDB en la región."""
    host = f"dynamodb.{settings.aws_region}.amazonaws.com"
    t0 = time.perf_counter()
    addr = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)[0][4]
    t1 = time.perf_counter()
    with socket.create_connection(addr[:2], timeout=5) as raw:
        t2 = time.perf_counter()
        with ssl.create_default_context().wrap_socket(raw, server_hostname=host):
            t3 = time.perf_counter()
    _ddb_get()  # reutiliza la conexión que boto3 mantiene abierta
    t4 = time.perf_counter()
    return {
        "dns_ms": _ms(t1 - t0),
        "tcp_connect_ms": _ms(t2 - t1),
        "tls_handshake_ms": _ms(t3 - t2),
        "dynamodb_getitem_ms": _ms(t4 - t3),
    }


@app.get("/regional")
async def regional() -> dict[str, Any]:
    """Llama a un servicio que solo vive en la región (DynamoDB en us-east-1)."""
    global _ddb_warm
    if not settings.ddb_table:
        raise HTTPException(503, "DDB_TABLE no está configurada")
    t0 = time.perf_counter()
    try:
        breakdown = await asyncio.to_thread(_probe_regional)
    except Exception as exc:
        raise HTTPException(502, f"Fallo llamando a DynamoDB: {exc}") from exc
    total = time.perf_counter() - t0
    UPSTREAM_SECONDS.labels("dynamodb", settings.site).observe(
        breakdown["dynamodb_getitem_ms"] / 1000
    )
    warm, _ddb_warm = _ddb_warm, True
    return {
        "site": settings.site,
        "servicio": f"DynamoDB ({settings.aws_region})",
        "desglose": breakdown,
        "total_ms": _ms(total),
        "conexion_boto3_caliente": warm,
        "nota": "tcp_connect_ms es prácticamente un ida y vuelta de red hasta la región.",
    }


@app.get("/cross")
async def cross(n: int = 5) -> dict[str, Any]:
    """Llama al pod del otro sitio por la red de la VPC (pod a pod, sin ALB)."""
    if not settings.peer_url:
        raise HTTPException(503, "PEER_URL no está configurada")
    n = max(1, min(n, 20))
    samples: list[float] = []
    try:
        async with httpx.AsyncClient(timeout=5) as client:
            t0 = time.perf_counter()
            (await client.get(f"{settings.peer_url}/ping")).raise_for_status()
            cold = time.perf_counter() - t0  # incluye DNS + conexión TCP
            for _ in range(n):
                t = time.perf_counter()
                (await client.get(f"{settings.peer_url}/ping")).raise_for_status()
                samples.append(time.perf_counter() - t)
    except httpx.HTTPError as exc:
        raise HTTPException(502, f"No pude llegar al otro sitio: {exc!r}") from exc
    for s in samples:
        UPSTREAM_SECONDS.labels("peer", settings.site).observe(s)
    return {
        "desde": settings.site,
        "hacia": settings.peer_site,
        "destino": settings.peer_url,
        "primera_ms": _ms(cold),
        "ida_y_vuelta_ms": {
            "min": _ms(min(samples)),
            "mediana": _ms(statistics.median(samples)),
            "max": _ms(max(samples)),
        },
        "muestras": n,
    }


@app.get("/metrics", include_in_schema=False)
async def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


if settings.data_enabled:
    from .data import build_router

    app.include_router(build_router(settings))

# La página web (build de Vite) se sirve al final para no tapar las rutas del API.
if settings.static_dir and Path(settings.static_dir).is_dir():
    app.mount("/", StaticFiles(directory=settings.static_dir, html=True), name="web")

"""Residencia de datos: escribir en el volumen local y mostrar evidencia de dónde quedó."""

import asyncio
import json
import os
import time
import uuid
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import boto3
from fastapi import APIRouter, Header, HTTPException
from pydantic import BaseModel, Field

from . import kube
from .settings import Settings, is_local_zone

MAX_RECORDS = 500
MAX_WRITES_PER_SECOND = 5
MAX_SNAPSHOTS = 5
SNAPSHOT_COOLDOWN_S = 60
EVIDENCE_TTL_S = 5


class RecordIn(BaseModel):
    texto: str = Field(min_length=1, max_length=200)


def build_router(settings: Settings) -> APIRouter:
    router = APIRouter(prefix="/data", tags=["residencia"])
    records_file = Path(settings.data_dir) / "registros.jsonl"
    write_lock = asyncio.Lock()
    state: dict[str, Any] = {"window": 0, "writes": 0, "evidence": None, "evidence_at": 0.0}
    ec2 = boto3.client("ec2", region_name=settings.aws_region)

    def _read_records() -> list[dict[str, Any]]:
        if not records_file.exists():
            return []
        return [json.loads(line) for line in records_file.read_text().splitlines() if line]

    def _append(record: dict[str, Any]) -> int:
        records = _read_records()
        records.append(record)
        records = records[-MAX_RECORDS:]
        tmp = records_file.with_suffix(".tmp")
        with tmp.open("w") as fh:
            fh.writelines(json.dumps(r, ensure_ascii=False) + "\n" for r in records)
            fh.flush()
            os.fsync(fh.fileno())  # el dato está en el bloque EBS antes de responder
        tmp.replace(records_file)
        return len(records)

    def _describe(volume_id: str) -> dict[str, Any]:
        vol = ec2.describe_volumes(VolumeIds=[volume_id])["Volumes"][0]
        snaps = ec2.describe_snapshots(
            OwnerIds=["self"], Filters=[{"Name": "volume-id", "Values": [volume_id]}]
        )["Snapshots"]
        return {"volume": vol, "snapshots": snaps}

    async def _evidence(fresh: bool = False) -> dict[str, Any]:
        now = time.monotonic()
        if not fresh and state["evidence"] and now - state["evidence_at"] < EVIDENCE_TTL_S:
            return state["evidence"]
        node = await kube.node_info(settings.node_name)
        try:
            claim = await kube.pvc_volume(settings.pod_namespace, settings.pvc_name)
            aws = await asyncio.to_thread(_describe, claim["volume_id"])
        except Exception as exc:
            raise HTTPException(503, f"No pude obtener la evidencia: {exc}") from exc
        vol = aws["volume"]
        vol_zone = vol["AvailabilityZone"]
        snapshots = [
            {
                "id": s["SnapshotId"],
                "estado": s["State"],
                "progreso": s.get("Progress", ""),
                "inicio": s["StartTime"].isoformat(),
                # EC2 solo devuelve AvailabilityZone en snapshots locales.
                "zona": s.get("AvailabilityZone"),
                "almacenado_en": (
                    f"Local Zone {s['AvailabilityZone']} (S3 dentro de la zona)"
                    if s.get("AvailabilityZone")
                    else f"S3 regional en {settings.aws_region}"
                ),
            }
            for s in sorted(aws["snapshots"], key=lambda s: s["StartTime"], reverse=True)
        ]
        local = is_local_zone(vol_zone)
        evidence = {
            "sitio": settings.site,
            "pod": {
                "nombre": settings.pod_name,
                "namespace": settings.pod_namespace,
                "nodo": settings.node_name,
                "zona": node["zone"],
            },
            "pvc": {
                "nombre": claim["pvc"],
                "storage_class": claim["storage_class"],
                "pv": claim["pv"],
            },
            "volumen": {
                "id": claim["volume_id"],
                "zona": vol_zone,  # dato de la API de EC2, no de Kubernetes
                "tipo": vol["VolumeType"],
                "tamano_gib": vol["Size"],
                "cifrado": vol["Encrypted"],
                "estado": vol["State"],
                "es_local_zone": local,
            },
            "snapshots": snapshots,
            "registros": len(await asyncio.to_thread(_read_records)),
            "veredicto": (
                f"Pod y volumen están en {vol_zone} (Local Zone)."
                if local and node["zone"] == vol_zone
                else f"El volumen está en {vol_zone}, una AZ de la región {settings.aws_region}."
            ),
            "consultado": datetime.now(UTC).isoformat(),
        }
        state.update(evidence=evidence, evidence_at=now)
        return evidence

    @router.post("/records")
    async def write_record(body: RecordIn) -> dict[str, Any]:
        window = int(time.monotonic())
        if state["window"] != window:
            state.update(window=window, writes=0)
        state["writes"] += 1
        if state["writes"] > MAX_WRITES_PER_SECOND:
            raise HTTPException(429, "Demasiadas escrituras, intenta de nuevo en un segundo.")
        record = {
            "id": uuid.uuid4().hex[:12],
            "texto": body.texto,
            "escrito": datetime.now(UTC).isoformat(),
            "pod": settings.pod_name,
        }
        t0 = time.perf_counter()
        async with write_lock:
            total = await asyncio.to_thread(_append, record)
        return {
            "registro": record,
            "total": total,
            "fsync_ms": round((time.perf_counter() - t0) * 1000, 3),
            "archivo": str(records_file),
        }

    @router.get("/records")
    async def list_records(limit: int = 10) -> dict[str, Any]:
        records = await asyncio.to_thread(_read_records)
        return {"total": len(records), "ultimos": records[-max(1, min(limit, 50)) :][::-1]}

    @router.get("/evidence")
    async def evidence() -> dict[str, Any]:
        return await _evidence()

    @router.post("/snapshot")
    async def snapshot(x_admin_token: str = Header(default="")) -> dict[str, Any]:
        """Solo el presentador (token): crea recursos con costo."""
        if not settings.admin_token or x_admin_token != settings.admin_token:
            raise HTTPException(403, "Falta el token de administración.")
        ev = await _evidence(fresh=True)
        if len(ev["snapshots"]) >= MAX_SNAPSHOTS:
            raise HTTPException(409, f"Ya hay {MAX_SNAPSHOTS} snapshots de este volumen.")
        if ev["snapshots"]:
            age = datetime.now(UTC) - datetime.fromisoformat(ev["snapshots"][0]["inicio"])
            if age.total_seconds() < SNAPSHOT_COOLDOWN_S:
                raise HTTPException(409, "Ya se creó un snapshot hace menos de un minuto.")
        vol = ev["volumen"]
        tags = {
            "Name": f"{settings.project_tag}-{settings.site}",
            "project": settings.project_tag,
            "owner": settings.owner_tag,
            "ttl": settings.ttl_tag,
            "site": settings.site,
        }
        params: dict[str, Any] = {
            "VolumeId": vol["id"],
            "Description": f"{settings.project_tag}: demo de residencia ({settings.site})",
            "TagSpecifications": [
                {
                    "ResourceType": "snapshot",
                    "Tags": [{"Key": k, "Value": v} for k, v in tags.items() if v],
                }
            ],
        }
        if vol["es_local_zone"]:
            # EBS Local Snapshots: el snapshot se guarda en S3 dentro de la Local Zone.
            # `Location` solo es válido para volúmenes en Local Zones.
            params["Location"] = "local"
        try:
            snap = await asyncio.to_thread(lambda: ec2.create_snapshot(**params))
        except Exception as exc:
            raise HTTPException(502, f"EC2 rechazó el snapshot: {exc}") from exc
        state["evidence"] = None
        return {
            "snapshot_id": snap["SnapshotId"],
            "ubicacion_pedida": params.get("Location", "regional (por defecto)"),
            "zona": snap.get("AvailabilityZone"),
            "estado": snap["State"],
        }

    return router

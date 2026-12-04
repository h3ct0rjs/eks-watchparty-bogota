"""Lecturas mínimas al API de Kubernetes con el token del ServiceAccount.

Se usa para saber, sin depender de IMDS (hop limit 1), en qué zona y tipo de
instancia corre el pod, y cuál es el volumen EBS real detrás del PVC.
"""

import asyncio
from pathlib import Path
from typing import Any

import httpx

SA_DIR = Path("/var/run/secrets/kubernetes.io/serviceaccount")
API = "https://kubernetes.default.svc"

ZONE_LABEL = "topology.kubernetes.io/zone"
INSTANCE_LABEL = "node.kubernetes.io/instance-type"


def in_cluster() -> bool:
    return (SA_DIR / "token").exists()


async def _get(path: str) -> dict[str, Any]:
    token = (SA_DIR / "token").read_text().strip()  # se relee: el token rota
    async with httpx.AsyncClient(verify=str(SA_DIR / "ca.crt"), timeout=5) as client:
        r = await client.get(f"{API}{path}", headers={"Authorization": f"Bearer {token}"})
        r.raise_for_status()
        return r.json()


_node_cache: dict[str, str] = {}
_node_lock = asyncio.Lock()


async def node_info(node_name: str) -> dict[str, str]:
    """Zona y tipo de instancia según los labels que AWS pone en el nodo."""
    unknown = {"zone": "desconocida", "instance_type": "desconocido", "site_label": ""}
    if not node_name or not in_cluster():
        return unknown
    async with _node_lock:
        if not _node_cache:
            try:
                labels = (await _get(f"/api/v1/nodes/{node_name}"))["metadata"]["labels"]
            except httpx.HTTPError, KeyError, OSError:
                return unknown
            _node_cache.update(
                zone=labels.get(ZONE_LABEL, "desconocida"),
                instance_type=labels.get(INSTANCE_LABEL, "desconocido"),
                site_label=labels.get("site", ""),
            )
    return dict(_node_cache)


async def pvc_volume(namespace: str, pvc_name: str) -> dict[str, str]:
    """PVC → PV → ID del volumen EBS (spec.csi.volumeHandle)."""
    pvc = await _get(f"/api/v1/namespaces/{namespace}/persistentvolumeclaims/{pvc_name}")
    pv_name = pvc["spec"]["volumeName"]
    pv = await _get(f"/api/v1/persistentvolumes/{pv_name}")
    return {
        "pvc": pvc_name,
        "namespace": namespace,
        "storage_class": pvc["spec"].get("storageClassName", ""),
        "pv": pv_name,
        "volume_id": pv["spec"]["csi"]["volumeHandle"],
    }

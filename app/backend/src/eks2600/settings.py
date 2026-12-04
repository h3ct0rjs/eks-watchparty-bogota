"""Configuración por variables de entorno (las pone el manifiesto de Kubernetes)."""

import json
import os
import re
from dataclasses import dataclass, field


def _env(name: str, default: str = "") -> str:
    return os.environ.get(name, default)


@dataclass(frozen=True)
class Settings:
    site: str = field(default_factory=lambda: _env("SITE", "local"))
    node_name: str = field(default_factory=lambda: _env("NODE_NAME"))
    pod_name: str = field(default_factory=lambda: _env("POD_NAME", "local"))
    pod_namespace: str = field(default_factory=lambda: _env("POD_NAMESPACE", "default"))
    aws_region: str = field(default_factory=lambda: _env("AWS_REGION", "us-east-1"))
    ddb_table: str = field(default_factory=lambda: _env("DDB_TABLE"))
    peer_url: str = field(default_factory=lambda: _env("PEER_URL"))
    peer_site: str = field(default_factory=lambda: _env("PEER_SITE"))
    sites_json: str = field(default_factory=lambda: _env("SITES_JSON", "{}"))
    static_dir: str = field(default_factory=lambda: _env("STATIC_DIR"))
    # Residencia de datos: solo los pods del StatefulSet tienen DATA_DIR.
    data_dir: str = field(default_factory=lambda: _env("DATA_DIR"))
    pvc_name: str = field(default_factory=lambda: _env("PVC_NAME"))
    admin_token: str = field(default_factory=lambda: _env("ADMIN_TOKEN"))
    project_tag: str = field(default_factory=lambda: _env("PROJECT_TAG", "eks-2600m"))
    owner_tag: str = field(default_factory=lambda: _env("OWNER_TAG", "demo"))
    ttl_tag: str = field(default_factory=lambda: _env("TTL_TAG", ""))

    @property
    def sites(self) -> dict[str, str]:
        try:
            return dict(json.loads(self.sites_json))
        except ValueError:
            return {}

    @property
    def data_enabled(self) -> bool:
        return bool(self.data_dir)


_REGIONAL_AZ = re.compile(r"^[a-z]{2}(-[a-z]+)+-\d[a-z]$")


def is_local_zone(zone: str) -> bool:
    """us-east-1a es una AZ regional; us-east-1-bog-1a es una Local Zone."""
    return bool(zone) and not _REGIONAL_AZ.match(zone)

"""El módulo lee su configuración al importarse: el entorno se fija antes."""

import json
import os
import tempfile

os.environ.update(
    SITE="bogota",
    DATA_DIR=tempfile.mkdtemp(prefix="eks2600-"),
    ADMIN_TOKEN="secreto-de-prueba",  # pragma: allowlist secret (valor ficticio)
    SITES_JSON=json.dumps({"bogota": "https://bog.test"}),
    AWS_EC2_METADATA_DISABLED="true",
    AWS_DEFAULT_REGION="us-east-1",
    AWS_ACCESS_KEY_ID="test",
    AWS_SECRET_ACCESS_KEY="test",  # pragma: allowlist secret (valor ficticio)
)

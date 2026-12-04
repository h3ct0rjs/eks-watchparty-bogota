import pytest
from fastapi.testclient import TestClient

from eks2600.settings import is_local_zone


@pytest.fixture
def client():
    from eks2600 import main

    with TestClient(main.app) as c:
        yield c


def test_zone_classification():
    assert is_local_zone("us-east-1-bog-1a")
    assert not is_local_zone("us-east-1a")
    assert not is_local_zone("")


def test_ping_and_headers(client):
    r = client.get("/ping")
    assert r.json() == {"pong": True, "site": "bogota"}
    assert r.headers["timing-allow-origin"] == "*"
    assert r.headers["x-site"] == "bogota"
    assert "app;dur=" in r.headers["server-timing"]


def test_local_and_whoami_outside_cluster(client):
    assert client.get("/local").json()["work_ms"] >= 0
    who = client.get("/whoami").json()
    assert who["site"] == "bogota" and who["zone"] == "desconocida"


def test_metrics_has_per_endpoint_histogram(client):
    client.get("/ping")
    body = client.get("/metrics").text
    assert 'http_request_duration_seconds_bucket{endpoint="/ping"' in body


def test_records_roundtrip_and_limits(client):
    r = client.post("/data/records", json={"texto": "hola desde Bogotá"})
    assert r.status_code == 200 and r.json()["total"] == 1
    assert client.get("/data/records").json()["ultimos"][0]["texto"] == "hola desde Bogotá"
    assert client.post("/data/records", json={"texto": "x" * 201}).status_code == 422


def test_snapshot_requires_token(client):
    assert client.post("/data/snapshot").status_code == 403
    assert client.post("/data/snapshot", headers={"X-Admin-Token": "otro"}).status_code == 403

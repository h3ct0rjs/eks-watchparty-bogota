#!/usr/bin/env python3
"""make demo-latency: «ping» HTTP/TCP contra los dos sitios, en paralelo.

Los ALB no responden ICMP. Aquí se mide, con la librería estándar:
  - conexión TCP (connect) y handshake TLS, sobre conexiones nuevas;
  - ida y vuelta de GET /ping sobre una conexión ya abierta (min/p50/p95/p99/max).
"""

import argparse
import http.client
import json
import math
import socket
import ssl
import statistics
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlparse


def ms(seconds: float) -> float:
    return seconds * 1000


def pct(sorted_values: list[float], p: float) -> float:
    return sorted_values[max(1, math.ceil(p / 100 * len(sorted_values))) - 1]


def connect_times(host: str, attempts: int) -> tuple[float, float]:
    ctx = ssl.create_default_context()
    tcp, tls = [], []
    for _ in range(attempts):
        t0 = time.perf_counter()
        with socket.create_connection((host, 443), timeout=10) as raw:
            t1 = time.perf_counter()
            with ctx.wrap_socket(raw, server_hostname=host):
                t2 = time.perf_counter()
        tcp.append(ms(t1 - t0))
        tls.append(ms(t2 - t1))
    return statistics.median(tcp), statistics.median(tls)


def measure(name: str, url: str, n: int, path: str) -> dict:
    host = urlparse(url).hostname or url
    tcp, tls = connect_times(host, 5)
    conn = http.client.HTTPSConnection(host, timeout=10)
    conn.request("GET", "/whoami")
    who = json.loads(conn.getresponse().read())
    samples = []
    for _ in range(n):
        t0 = time.perf_counter()
        conn.request("GET", path)
        resp = conn.getresponse()
        resp.read()
        if resp.status != 200:
            raise RuntimeError(f"{name}: HTTP {resp.status} en {path}")
        samples.append(ms(time.perf_counter() - t0))
    conn.close()
    s = sorted(samples)
    return {
        "sitio": name, "zona": who.get("zone", "?"), "instancia": who.get("instance_type", "?"),
        "tcp": tcp, "tls": tls, "n": n,
        "min": s[0], "p50": pct(s, 50), "p95": pct(s, 95), "p99": pct(s, 99), "max": s[-1],
    }


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("sites", nargs="+", metavar="nombre=url")
    ap.add_argument("-n", type=int, default=200, help="peticiones por sitio (200)")
    ap.add_argument("--path", default="/ping")
    args = ap.parse_args()
    sites = [s.split("=", 1) for s in args.sites]

    print(f"«Ping» HTTP/TCP (NO es ICMP: los ALB no lo responden) · GET {args.path} · {args.n} peticiones por sitio, en paralelo\n")
    with ThreadPoolExecutor(len(sites)) as pool:
        rows = list(pool.map(lambda s: measure(s[0], s[1], args.n, args.path), sites))

    cols = ["sitio", "zona", "instancia", "tcp", "tls", "min", "p50", "p95", "p99", "max"]
    head = {"tcp": "TCP conn", "tls": "TLS"}
    print("  ".join(f"{head.get(c, c):>{18 if c == 'zona' else 10}}" for c in cols) + "   (ms)")
    for r in rows:
        print("  ".join(
            f"{r[c]:>{18 if c == 'zona' else 10}}" if isinstance(r[c], str) else f"{r[c]:>10.1f}" for c in cols
        ))
    if len(rows) == 2:
        a, b = sorted(rows, key=lambda r: r["p50"])
        print(f"\n{a['sitio']} responde {b['p50'] / a['p50']:.1f}× más rápido que {b['sitio']} en p50 "
              f"({a['p50']:.1f} ms vs {b['p50']:.1f} ms) desde esta red.")


if __name__ == "__main__":
    main()

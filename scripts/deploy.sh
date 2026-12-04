#!/usr/bin/env bash
# make deploy: aplica k8s/ con los valores de Terraform y espera a que los dos sitios respondan.
set -euo pipefail
source "$(dirname "$0")/env.sh"
load_outputs
[ -f "$ROOT/.build/image" ] || die "No hay imagen publicada. Corre: make push"
export IMAGE; IMAGE="$(cat "$ROOT/.build/image")"
cluster_reachable || die "No llego al clúster. Corre: make kubeconfig"

say "Certificado ACM (se emite cuando la delegación NS ya propagó)"
for i in $(seq 1 80); do
  st="$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --query Certificate.Status --output text)"
  [ "$st" = "ISSUED" ] && { ok "ISSUED"; break; }
  [ "$i" = 80 ] && die "El certificado sigue en $st. Revisa: dig +short NS $DOMAIN @1.1.1.1"
  printf '  esperando (%s)…\r' "$st"; sleep 15
done

say "Manifiestos"
VARS='${PROJECT} ${OWNER} ${TTL} ${IMAGE} ${AWS_REGION} ${DDB_TABLE} ${HOST_BOG} ${HOST_IAD} ${CERT_ARN} ${BOG_PUBLIC_SUBNET} ${REGIONAL_PUBLIC_SUBNETS} ${BOG_ZONE} ${IAD_ZONE}'
OUT="$ROOT/.build/k8s"; rm -rf "$OUT"; mkdir -p "$OUT"
for f in "$ROOT"/k8s/[0-9]*.yaml; do envsubst "$VARS" <"$f" >"$OUT/$(basename "$f")"; done
kubectl apply -f "$OUT/00-namespaces.yaml"
# Token del presentador para crear snapshots (se genera una vez; no sale del clúster).
for ns in datos datos-contraste; do
  kubectl -n "$ns" get secret demo-admin >/dev/null 2>&1 ||
    kubectl -n "$ns" create secret generic demo-admin --from-literal=token="$(openssl rand -hex 24)" >/dev/null
done
for f in 10-storage 20-guardrail 30-rbac 40-app 50-datos 60-ingress; do kubectl apply -f "$OUT/$f.yaml"; done

say "Rollout"
kubectl -n demo rollout status deploy/app-bog deploy/app-iad --timeout=5m
kubectl -n datos rollout status sts/datos-bog --timeout=5m
kubectl -n datos-contraste rollout status sts/datos-iad --timeout=5m

say "ALB + DNS"
# Se consulta primero al servidor autoritativo: preguntar por un nombre que aún
# no existe deja un NXDOMAIN en caché hasta 15 minutos en tu resolver.
ns="$(aws route53 list-hosted-zones-by-name --dns-name "$DOMAIN" --max-items 1 --query 'HostedZones[0].Id' --output text |
      xargs -I{} aws route53 get-hosted-zone --id {} --query 'DelegationSet.NameServers[0]' --output text)"
for host in "$HOST_BOG" "$HOST_IAD"; do
  for i in $(seq 1 60); do
    [ -n "$(dig +short "$host" "@$ns")" ] && break
    [ "$i" = 60 ] && die "$host no aparece en Route53. Revisa: kubectl -n external-dns logs deploy/external-dns"
    printf '  esperando registro de %s…\r' "$host"; sleep 10
  done
  for i in $(seq 1 60); do
    curl -fsS --max-time 5 "https://$host/healthz" >/dev/null 2>&1 && { ok "https://$host responde"; break; }
    [ "$i" = 60 ] && die "https://$host no responde. Revisa: kubectl get ingress -A"
    sleep 10
  done
done
date +%s >"$ROOT/.build/started" 2>/dev/null || true
say "Listo: la demo está arriba"
echo "  Visita:"
echo "    Bogotá       https://$HOST_BOG"
echo "    N. Virginia  https://$HOST_IAD"
echo "  Siguiente: make demo-latency · make demo-residency · make status"

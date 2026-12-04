#!/usr/bin/env bash
# make check: herramientas, credenciales y estado de la Local Zone. Solo lectura.
set -euo pipefail
source "$(dirname "$0")/env.sh"
ZONE="${LOCAL_ZONE:-us-east-1-bog-1a}"
fail=0

say "Herramientas"
for t in terraform aws kubectl helm docker jq envsubst k6 python3 openssl dig curl; do
  if command -v "$t" >/dev/null; then ok "$t"; else warn "falta $t"; fail=1; fi
done
docker info >/dev/null 2>&1 && ok "docker está corriendo" || { warn "docker no responde (hace falta para build/push)"; }

say "Credenciales (perfil $AWS_PROFILE, región $AWS_REGION)"
if arn="$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)"; then
  ok "$(sed -E 's/[0-9]{8}([0-9]{4})/********\1/' <<<"$arn")"
else
  die "No hay credenciales válidas para el perfil $AWS_PROFILE"
fi

say "Local Zone $ZONE"
read -r group status parent state < <(aws ec2 describe-availability-zones --all-availability-zones \
  --filters "Name=zone-name,Values=$ZONE" \
  --query 'AvailabilityZones[0].[GroupName,OptInStatus,ParentZoneId,State]' --output text) || true
if [ "${status:-None}" = "opted-in" ]; then
  ok "habilitada (group $group, zona padre $parent, $state)"
elif [ "${status:-None}" = "not-opted-in" ]; then
  warn "existe pero NO está habilitada; 'make apply' hace el opt-in del group $group"
else
  warn "la zona $ZONE no existe en $AWS_REGION"; fail=1
fi
types="$(aws ec2 describe-instance-type-offerings --location-type availability-zone \
  --filters "Name=location,Values=$ZONE" --query 'InstanceTypeOfferings[].InstanceType' --output text | tr '\t' '\n' | grep -c '\.large$' || true)"
ok "$types tipos .large ofrecidos en la zona"

say "Cuotas"
vcpu="$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A --query Quota.Value --output text 2>/dev/null || echo '?')"
ok "vCPU On-Demand Standard: $vcpu (el demo usa 4: 2 nodos c7i.large)"

say "DNS"
if [ -n "${TF_VAR_cloudflare_api_token:-}" ]; then ok "TF_VAR_cloudflare_api_token está definido"
else warn "TF_VAR_cloudflare_api_token no está definido (lo necesitan plan/apply/destroy de infra/dns)"; fi

[ "$fail" = 0 ] && { say "Todo listo"; } || die "Hay requisitos sin cumplir"

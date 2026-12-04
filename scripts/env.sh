# shellcheck shell=bash
# Se carga con `source`: exporta los outputs de infra/cluster para los demás scripts.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Carga .envrc (token de Cloudflare) si existe, para que todos los scripts lo vean
# aunque no uses direnv. Va antes de fijar el perfil: .envrc no puede cambiarlo.
_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -f "$_root/.envrc" ]; then set -a; . "$_root/.envrc"; set +a; fi
# No se hereda AWS_PROFILE del shell: lo fija el Makefile (DEMO_PROFILE).
export AWS_PROFILE="${DEMO_PROFILE:-watchparty-ops}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION" AWS_PAGER=""
export KUBECONFIG="${KUBECONFIG:-$ROOT/.kube/config}"

say()  { printf '\n\033[1m── %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✔\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '  \033[31m✘\033[0m %s\n' "$*" >&2; exit 1; }

_tf_out="$(terraform -chdir="$ROOT/infra/cluster" output -json 2>/dev/null || echo '{}')"
tfo() { jq -er --arg k "$1" '.[$k].value | if type == "array" then join(",") else . end' <<<"$_tf_out" 2>/dev/null; }

load_outputs() {
  tfo cluster_name >/dev/null || die "No hay outputs de Terraform. Corre primero: make apply"
  export CLUSTER_NAME PROJECT OWNER TTL DOMAIN HOST_BOG HOST_IAD CERT_ARN BOG_ZONE IAD_ZONE \
         BOG_PUBLIC_SUBNET REGIONAL_PUBLIC_SUBNETS ECR_REPO DDB_TABLE
  CLUSTER_NAME="$(tfo cluster_name)"; PROJECT="$(tfo project)"; OWNER="$(tfo owner)"; TTL="$(tfo ttl)"
  DOMAIN="$(tfo domain)"; HOST_BOG="$(tfo host_bog)"; HOST_IAD="$(tfo host_iad)"
  CERT_ARN="$(tfo certificate_arn)"; BOG_ZONE="$(tfo local_zone_name)"; IAD_ZONE="$(tfo iad_az)"
  BOG_PUBLIC_SUBNET="$(tfo bog_public_subnet_id)"; REGIONAL_PUBLIC_SUBNETS="$(tfo regional_public_subnet_ids)"
  ECR_REPO="$(tfo ecr_repository_url)"; DDB_TABLE="$(tfo dynamodb_table)"
}

cluster_reachable() { [ -f "$KUBECONFIG" ] && kubectl get --raw /readyz --request-timeout=8s >/dev/null 2>&1; }
admin_token() { kubectl -n "$1" get secret demo-admin -o jsonpath='{.data.token}' | base64 -d; }

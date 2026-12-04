#!/usr/bin/env bash
# make status: qué hay vivo y dónde.
set -uo pipefail
source "$(dirname "$0")/env.sh"
load_outputs
say "Clúster $CLUSTER_NAME ($(date -u +%Y-%m-%dT%H:%MZ))"
cluster_reachable || die "No llego al clúster (¿make kubeconfig?)"
kubectl version -o json 2>/dev/null | jq -r '"  Kubernetes " + .serverVersion.gitVersion'

say "Nodos por sitio"
kubectl get nodes -L site,topology.kubernetes.io/zone,node.kubernetes.io/instance-type

say "CoreDNS: una réplica por zona"
kubectl -n kube-system get pods -l k8s-app=kube-dns -o custom-columns='POD:.metadata.name,NODO:.spec.nodeName,ESTADO:.status.phase'

say "Pods de la demo"
for ns in demo datos datos-contraste; do kubectl -n "$ns" get pods -o wide --no-headers 2>/dev/null | awk -v ns="$ns" '{printf "  %-16s %-28s %-10s %s\n", ns, $1, $3, $7}'; done

say "Ingress / ALB"
kubectl get ingress -A -o custom-columns='NS:.metadata.namespace,NOMBRE:.metadata.name,HOST:.spec.rules[0].host,ALB:.status.loadBalancer.ingress[0].hostname'
aws elbv2 describe-load-balancers --query "LoadBalancers[?starts_with(LoadBalancerName, '$PROJECT')].[LoadBalancerName,Type,State.Code,join(',',AvailabilityZones[].ZoneName)]" --output text | sed 's/^/  /'

say "Volúmenes (según EC2)"
kubectl get pvc -A --no-headers 2>/dev/null | awk '{printf "  %-16s %-22s %-8s %s\n", $1, $2, $3, $7}'
aws ec2 describe-volumes --filters "Name=tag:project,Values=$PROJECT" "Name=tag-key,Values=kubernetes.io/created-for/pvc/name" \
  --query 'Volumes[].[VolumeId,AvailabilityZone,VolumeType,Size,State]' --output text | sed 's/^/  /'

say "Sitios"
for host in "$HOST_BOG" "$HOST_IAD"; do
  printf '  %s → ' "$host"; curl -fsS --max-time 8 "https://$host/whoami" | jq -c '{site,zone,node,instance_type}' || echo "sin respuesta"
done

if [ -f "$ROOT/.build/started" ]; then
  mins=$(( ($(date +%s) - $(cat "$ROOT/.build/started")) / 60 ))
  say "Arriba hace ${mins} min · costo aproximado \$$(awk -v m="$mins" 'BEGIN{printf "%.2f", m/60*0.42}') (≈ \$0.42/h)"
fi

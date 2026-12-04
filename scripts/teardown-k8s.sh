#!/usr/bin/env bash
# Borra lo que Kubernetes creó en AWS (ALB, volúmenes, snapshots) ANTES del terraform destroy.
set -uo pipefail
source "$(dirname "$0")/env.sh"
PROJECT="${PROJECT:-$(tfo project || echo eks-2600m)}"

if cluster_reachable; then
  say "Ingress → el controlador borra los ALB y external-dns los registros"
  for ns in demo datos datos-contraste; do kubectl -n "$ns" delete ingress --all --ignore-not-found --timeout=5m; done
  sleep 45 # external-dns (intervalo 30s) retira bog./iad. de Route53

  say "StatefulSets y PVC → el driver CSI borra los volúmenes EBS"
  for ns in datos datos-contraste; do
    kubectl -n "$ns" delete statefulset --all --ignore-not-found --timeout=3m
    kubectl -n "$ns" delete pvc --all --ignore-not-found --timeout=5m
  done
  kubectl wait --for=delete pv --all --timeout=5m 2>/dev/null || true

  say "Namespaces de la demo"
  kubectl delete namespace demo datos datos-contraste --ignore-not-found --timeout=5m
  for n in residencia-pvc residencia-pods residencia-storageclass; do
    kubectl delete validatingadmissionpolicybinding "$n" --ignore-not-found
    kubectl delete validatingadmissionpolicy "$n" --ignore-not-found
  done
  kubectl delete storageclass ebs-bogota ebs-virginia --ignore-not-found
  kubectl delete clusterrolebinding eks2600-app --ignore-not-found; kubectl delete clusterrole eks2600-app --ignore-not-found
else
  warn "No llego al clúster: se limpia solo por tags en AWS"
fi

say "Snapshots con tag project=$PROJECT"
for s in $(aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:project,Values=$PROJECT" --query 'Snapshots[].SnapshotId' --output text); do
  aws ec2 delete-snapshot --snapshot-id "$s" && ok "borrado $s"
done

say "Volúmenes huérfanos del driver CSI (tag project=$PROJECT, sin adjuntar)"
for v in $(aws ec2 describe-volumes --filters "Name=tag:project,Values=$PROJECT" "Name=tag-key,Values=kubernetes.io/created-for/pvc/name" "Name=status,Values=available" --query 'Volumes[].VolumeId' --output text); do
  aws ec2 delete-volume --volume-id "$v" && ok "borrado $v"
done

say "ALB que sigan vivos"
left="$(aws elbv2 describe-load-balancers --query "LoadBalancers[?starts_with(LoadBalancerName, '$PROJECT')].LoadBalancerArn" --output text)"
for arn in $left; do aws elbv2 delete-load-balancer --load-balancer-arn "$arn" && ok "borrado ${arn##*/loadbalancer/}"; done
[ -n "$left" ] && sleep 30 || ok "ninguno"
exit 0

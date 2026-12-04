#!/usr/bin/env bash
# make demo-residency: escribir → evidencia → snapshot local → contraste → guardarraíl.
set -euo pipefail
source "$(dirname "$0")/env.sh"
load_outputs
cluster_reachable || die "No llego al clúster (¿make kubeconfig?)"
BOG="https://$HOST_BOG"; IAD="https://$HOST_IAD"

evidence() { # url
  curl -fsS "$1/data/evidence" | jq '{pod: .pod.nombre, zona_del_pod: .pod.zona, storage_class: .pvc.storage_class,
    volumen: .volumen.id, zona_del_volumen_segun_EC2: .volumen.zona, tipo: .volumen.tipo, cifrado: .volumen.cifrado,
    registros, snapshots: [.snapshots[] | {id, estado, almacenado_en}], veredicto}'
}
snapshot() { # url namespace
  local token; token="$(admin_token "$2")"
  curl -sS -X POST -H "X-Admin-Token: $token" "$1/data/snapshot" | jq -c .
}

say "1. Escribir un registro en Bogotá"
curl -fsS -X POST -H 'Content-Type: application/json' \
  -d "{\"texto\":\"Watch Party $(date -u +%H:%M:%SZ): este dato se queda en Colombia\"}" "$BOG/data/records" | jq -c .

say "2. Evidencia: ¿dónde quedó? (zona del volumen según la API de EC2)"
evidence "$BOG"

say "3. Snapshot LOCAL del volumen (EBS Local Snapshots, Location=local)"
snapshot "$BOG" datos
vol="$(curl -fsS "$BOG/data/evidence" | jq -r .volumen.id)"
for _ in $(seq 1 30); do
  st="$(aws ec2 describe-snapshots --owner-ids self --filters "Name=volume-id,Values=$vol" \
        --query 'sort_by(Snapshots,&StartTime)[-1].State' --output text)"
  [ "$st" = "completed" ] && break; printf '  snapshot %s…\r' "$st"; sleep 5
done
echo "  Lo que dice EC2 (aws ec2 describe-snapshots), sin pasar por la app:"
aws ec2 describe-snapshots --owner-ids self --filters "Name=volume-id,Values=$vol" \
  --query 'Snapshots[].{Snapshot:SnapshotId,Estado:State,ZonaDondeSeGuarda:AvailabilityZone,Volumen:VolumeId,Tier:StorageTier}' --output table

say "4. Contraste: el mismo flujo contra un volumen en us-east-1"
curl -fsS -X POST -H 'Content-Type: application/json' \
  -d '{"texto":"este dato vive en N. Virginia"}' "$IAD/data/records" | jq -c .
snapshot "$IAD" datos-contraste
sleep 3
evidence "$IAD"

say "5. Guardarraíl: un PVC del namespace 'datos' que pide un volumen en us-east-1"
echo "  \$ kubectl apply -f k8s/violacion/pvc-fuera-de-bogota.yaml"
if out="$(kubectl apply -f "$ROOT/k8s/violacion/pvc-fuera-de-bogota.yaml" 2>&1)"; then
  kubectl delete -f "$ROOT/k8s/violacion/pvc-fuera-de-bogota.yaml" --wait=false >/dev/null 2>&1 || true
  die "El PVC fue ACEPTADO: el guardarraíl no está funcionando. $out"
fi
sed 's/^/  /' <<<"$out"
ok "Rechazado por el API server (ValidatingAdmissionPolicy residencia-pvc)"

say "Lo que NO queda en Colombia"
cat <<TXT
  - Control plane de EKS y etcd (todos los objetos de Kubernetes): $AWS_REGION
  - Imágenes en ECR, certificado en ACM, tabla de DynamoDB, logs en CloudWatch: $AWS_REGION
  - Llaves KMS del cifrado de EBS y las llamadas a la API de EC2/EBS: $AWS_REGION
  - Salida a internet de los nodos de Bogotá: NAT Gateway regional
  Detalle en README.md → «Residencia de datos: lo que NO queda en Colombia».
TXT

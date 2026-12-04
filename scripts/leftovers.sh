#!/usr/bin/env bash
# Lista lo que siga vivo con el tag del proyecto después del destroy.
set -uo pipefail
source "$(dirname "$0")/env.sh"
PROJECT="${PROJECT:-eks-2600m}"
say "Recursos con tag project=$PROJECT que siguen existiendo"
arns="$(aws resourcegroupstaggingapi get-resources --tag-filters "Key=project,Values=$PROJECT" --query 'ResourceTagMappingList[].ResourceARN' --output text | tr '\t' '\n' | sed '/^$/d')"
if [ -z "$arns" ]; then ok "ninguno"; else
  sed -E 's/[0-9]{8}([0-9]{4}):/********\1:/; s/^/  /' <<<"$arns"
  warn "La API de tags puede tardar unos minutos en dejar de mostrar recursos ya borrados."
  warn "Se conservan a propósito: el bucket de estado de Terraform y el opt-in de la Local Zone."
fi

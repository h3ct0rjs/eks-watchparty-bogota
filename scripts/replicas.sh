#!/usr/bin/env bash
# make replicas: estado global de las réplicas del clúster y en qué zona corre cada una.
set -euo pipefail
source "$(dirname "$0")/env.sh"
cluster_reachable || die "No llego al clúster (¿make kubeconfig?)"

say "Réplicas por workload (deseadas / listas)"
kubectl get deployments,statefulsets,daemonsets -A -o json | jq -r '
  ["NAMESPACE","TIPO","NOMBRE","DESEADAS","LISTAS","ESTADO"],
  (.items | sort_by(.metadata.namespace, .kind, .metadata.name)[] |
    (if .kind == "DaemonSet" then .status.desiredNumberScheduled else (.spec.replicas // 0) end) as $want |
    (if .kind == "DaemonSet" then (.status.numberReady // 0) else (.status.readyReplicas // 0) end) as $ready |
    [.metadata.namespace, .kind, .metadata.name, $want, $ready, (if $ready >= $want then "ok" else "INCOMPLETO" end)])
  | @tsv' | column -t -s $'\t' | sed 's/^/  /'

say "Dónde corre cada réplica (pods por zona)"
zones="$(kubectl get nodes -o json | jq -c '[.items[] | {key: .metadata.name, value: (.metadata.labels["topology.kubernetes.io/zone"] // "?")}] | from_entries')"
kubectl get pods -A -o json | jq -r --argjson zones "$zones" '
  [.items[] | select(.status.phase != "Succeeded") |
    { ns: .metadata.namespace,
      app: (.metadata.labels.app // .metadata.labels["k8s-app"] // .metadata.labels["app.kubernetes.io/name"] // .metadata.name),
      zone: ($zones[.spec.nodeName // ""] // "sin-nodo"),
      ready: ([.status.containerStatuses[]?.ready] | length > 0 and all) }]
  | ([.[].zone] | unique) as $z
  | (["NAMESPACE","APP"] + $z),
    (group_by([.ns, .app])[] | . as $g |
      [$g[0].ns, $g[0].app] + [$z[] as $zone |
        ([$g[] | select(.zone == $zone)] | if length == 0 then "-" else "\([.[] | select(.ready)] | length)/\(length)" end)])
  | @tsv' | column -t -s $'\t' | sed 's/^/  /'
echo "  (listas/total por zona)"

say "Pods que no están listos"
bad="$(kubectl get pods -A --no-headers 2>/dev/null | awk '$4 != "Running" && $4 != "Completed" {print "  " $1 "  " $2 "  " $4}')"
[ -n "$bad" ] && echo "$bad" || ok "ninguno"

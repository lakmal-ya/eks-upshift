#!/usr/bin/env bash
# Zero-downtime node group upgrade using AWS's native managed node group
# rolling update. update-nodegroup-version surges in nodes on the target
# version, drains the old ones respecting PodDisruptionBudgets, then
# terminates them - all handled by the EKS service itself, no kubectl or
# cluster network access required from this pipeline.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLUSTER=$1
NG=$2
TARGET=$3

current_version=$(aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name "$NG" --query 'nodegroup.version' --output text)
status=$(aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name "$NG" --query 'nodegroup.status' --output text)

# Resume rather than re-trigger if a prior run already kicked off an update
# for this node group (e.g. this script failed on the wait step, not the
# update itself).
if [[ "$status" == "UPDATING" ]]; then
  log "Nodegroup $NG already has an update in progress, waiting for it instead of starting a new one"
  LATEST_UPDATE_ID=$(aws eks list-updates --name "$CLUSTER" --nodegroup-name "$NG" --query 'updateIds[-1]' --output text)
  wait_for_cluster_update "$CLUSTER" "$LATEST_UPDATE_ID" --nodegroup-name "$NG"
  current_version=$(aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name "$NG" --query 'nodegroup.version' --output text)
fi

if [[ "$current_version" == "$TARGET" ]]; then
  log "Nodegroup $NG already at k8s $TARGET, skipping"
  exit 0
fi

log "Rolling nodegroup $NG from k8s $current_version to $TARGET"
UPDATE_ID=$(aws eks update-nodegroup-version --cluster-name "$CLUSTER" --nodegroup-name "$NG" --kubernetes-version "$TARGET" --query 'update.id' --output text)
require_update_id "$UPDATE_ID" "update-nodegroup-version"
wait_for_cluster_update "$CLUSTER" "$UPDATE_ID" --nodegroup-name "$NG"

log "Nodegroup $NG successfully upgraded to k8s $TARGET"

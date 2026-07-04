#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLUSTER=$1
TARGET=$2

CURRENT=$(aws eks describe-cluster --name "$CLUSTER" --query 'cluster.version' --output text)
if [[ "$CURRENT" == "$TARGET" ]]; then
  log "Control plane already at $TARGET, skipping"
  exit 0
fi

log "Starting control plane upgrade to $TARGET"
UPDATE_ID=$(aws eks update-cluster-version --name "$CLUSTER" --kubernetes-version "$TARGET" --query 'update.id' --output text)
require_update_id "$UPDATE_ID" "update-cluster-version"
log "Update ID: $UPDATE_ID"
wait_for_cluster_update "$CLUSTER" "$UPDATE_ID"
log "Control plane upgraded to $TARGET"

#!/usr/bin/env bash
# Validates that the requested upgrade is legal and the target k8s version
# has compatible core add-on versions before anything is touched.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLUSTER=$1
TARGET=$2

CURRENT=$(aws eks describe-cluster --name "$CLUSTER" --query 'cluster.version' --output text)
log "Current cluster version: $CURRENT, target: $TARGET"

current_minor=$(echo "$CURRENT" | cut -d. -f2)
target_minor=$(echo "$TARGET" | cut -d. -f2)

# target == current is allowed: it means the control plane is already on
# the target version (e.g. a prior run finished the control plane/add-on
# steps but not node groups) and this run just needs to finish the node
# group rollout. Anything else must be exactly one minor version ahead -
# that's EKS's own hard limit on control plane upgrades.
if (( target_minor < current_minor || target_minor > current_minor + 1 )); then
  log "ERROR: EKS only supports upgrading one minor version at a time (or re-running at the current version to finish a partial upgrade). current=$CURRENT target=$TARGET"
  exit 1
fi

status=$(aws eks describe-cluster --name "$CLUSTER" --query 'cluster.status' --output text)
if [[ "$status" != "ACTIVE" ]]; then
  log "ERROR: cluster is not ACTIVE (status=$status)"
  exit 1
fi

for addon in vpc-cni coredns kube-proxy; do
  if ! aws eks describe-addon --cluster-name "$CLUSTER" --addon-name "$addon" >/dev/null 2>&1; then
    log "Addon $addon is not managed via EKS addons on this cluster, skipping compatibility check"
    continue
  fi
  latest=$(aws eks describe-addon-versions --addon-name "$addon" --kubernetes-version "$TARGET" \
    --query 'addons[0].addonVersions[0].addonVersion' --output text)
  if [[ "$latest" == "None" || -z "$latest" ]]; then
    log "ERROR: no compatible $addon version published yet for k8s $TARGET"
    exit 1
  fi
  log "Compatible $addon version for k8s $TARGET: $latest"
done

log "Preflight checks passed."

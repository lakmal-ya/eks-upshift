#!/usr/bin/env bash
# Upgrades the core EKS-managed add-ons to the latest version compatible
# with the (already upgraded) control plane version.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLUSTER=$1
TARGET=$2
ADDONS=(vpc-cni coredns kube-proxy)

for addon in "${ADDONS[@]}"; do
  if ! aws eks describe-addon --cluster-name "$CLUSTER" --addon-name "$addon" >/dev/null 2>&1; then
    log "Addon $addon not managed via EKS addon manager on this cluster, skipping"
    continue
  fi

  read -r current_version addon_status <<< "$(aws eks describe-addon --cluster-name "$CLUSTER" --addon-name "$addon" --query 'addon.[addonVersion,status]' --output text)"

  # Resume rather than re-trigger if a prior run already kicked off an update
  # for this addon (e.g. this script failed on the wait step, not the update itself).
  if [[ "$addon_status" == "UPDATING" || "$addon_status" == "CREATING" ]]; then
    log "Addon $addon already has an update in progress (status=$addon_status), waiting for it instead of starting a new one"
    LATEST_UPDATE_ID=$(aws eks list-updates --name "$CLUSTER" --addon-name "$addon" --query 'updateIds[-1]' --output text)
    wait_for_cluster_update "$CLUSTER" "$LATEST_UPDATE_ID" --addon-name "$addon"
    current_version=$(aws eks describe-addon --cluster-name "$CLUSTER" --addon-name "$addon" --query 'addon.addonVersion' --output text)
  fi

  target_version=$(aws eks describe-addon-versions --addon-name "$addon" --kubernetes-version "$TARGET" \
    --query 'addons[0].addonVersions[0].addonVersion' --output text)

  if [[ "$current_version" == "$target_version" ]]; then
    log "Addon $addon already at $target_version, skipping"
    continue
  fi

  log "Updating addon $addon: $current_version -> $target_version"
  UPDATE_ID=$(aws eks update-addon --cluster-name "$CLUSTER" --addon-name "$addon" --addon-version "$target_version" \
    --resolve-conflicts OVERWRITE --query 'update.id' --output text)
  require_update_id "$UPDATE_ID" "update-addon ($addon)"
  wait_for_cluster_update "$CLUSTER" "$UPDATE_ID" --addon-name "$addon"
done

log "All add-ons upgraded"

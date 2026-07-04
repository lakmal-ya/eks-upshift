#!/usr/bin/env bash
# Shared helpers for the EKS zero-downtime upgrade pipeline.
set -euo pipefail

log() { echo "[$(date -u +'%Y-%m-%dT%H:%M:%SZ')] $*" >&2; }

# EKS update IDs are always UUIDs. If an `aws eks update-*` call's --query
# 'update.id' capture isn't one, the CLI didn't actually return an update
# object - most likely a misplaced/misnamed flag caused the CLI to print
# something else (its own --version banner, a usage message, etc.) to
# stdout while still exiting 0. Fail on that immediately instead of
# retrying against a bogus ID for minutes before giving up.
require_update_id() {
  local id=$1 context=$2
  if [[ ! "$id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
    log "ERROR: $context did not return a valid update ID, got: '$id'"
    return 1
  fi
}

# Polls `aws eks describe-update` until the update finishes. Pass any extra
# describe-update flags describe-update needs to locate the update - e.g.
# --addon-name for addon updates, --nodegroup-name for node group updates.
# Control-plane updates take no extra args.
wait_for_cluster_update() {
  local cluster=$1 update_id=$2 status raw
  shift 2
  local extra_args=("$@")

  # describe-update can 404 for a few seconds right after the triggering
  # call (update-addon / update-cluster-version / update-nodegroup-version)
  # returns an ID, before AWS finishes indexing it. Tolerate that instead of
  # treating it as a fatal error.
  local not_found_retries=0
  while true; do
    if ! raw=$(aws eks describe-update --name "$cluster" --update-id "$update_id" "${extra_args[@]}" --query 'update.status' --output text 2>&1); then
      if [[ "$raw" == *ResourceNotFoundException* ]]; then
        not_found_retries=$((not_found_retries + 1))
        if (( not_found_retries > 12 )); then
          log "Update $update_id still not found after $not_found_retries attempts: $raw"
          return 1
        fi
        log "Update $update_id not yet visible to the API (attempt $not_found_retries/12), retrying..."
        sleep 10
        continue
      fi
      log "describe-update failed: $raw"
      return 1
    fi
    not_found_retries=0
    status="$raw"
    log "Update $update_id status: $status"
    case "$status" in
      Successful) return 0 ;;
      Failed|Cancelled)
        log "Update failed: $(aws eks describe-update --name "$cluster" --update-id "$update_id" "${extra_args[@]}" --query 'update.errors' --output json)"
        return 1 ;;
      *) sleep 30 ;;
    esac
  done
}

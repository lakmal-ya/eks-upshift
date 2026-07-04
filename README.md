# eks-upshift

A gated, self-service GitHub Actions pipeline for rolling EKS control-plane,
add-on, and node-group upgrades - one approval instead of a manual
maintenance-window procedure.

## How it works

The workflow (`.github/workflows/eks-upgrade.yml`) runs four jobs in order:

1. **preflight** - confirms the target version is exactly one minor version
   above the current cluster version (EKS' own hard limit) and that
   compatible `vpc-cni` / `coredns` / `kube-proxy` add-on versions exist.
2. **upgrade-control-plane** - gated behind a manual-approval GitHub
   Environment (`eks-upgrade-approval`), then calls
   `aws eks update-cluster-version` and waits for it to finish.
3. **upgrade-addons** - bumps `vpc-cni`, `coredns`, `kube-proxy` to the
   latest version compatible with the new control plane.
4. **migrate-nodegroups** - for each node group in `node_groups`, runs
   `scripts/migrate-nodegroup.sh`, which calls AWS's native managed node
   group rolling update (`aws eks update-nodegroup-version`). AWS surges in
   nodes on the target version, drains the old ones (respecting
   PodDisruptionBudgets), then terminates them - the EKS service does the
   drain itself, so this is a plain control-plane API call with no
   `kubectl` or cluster network access needed from the pipeline.

   Node groups are migrated sequentially. Every script is idempotent: if a
   run fails while waiting on an update that's already in progress,
   re-running it detects and waits on that update instead of triggering a
   second one, and skips anything already at the target version.

An earlier version of this pipeline did a hand-rolled blue/green swap
(create a temporary node group, drain onto it, replace the original, drain
back) to get the same zero-downtime guarantee without relying on a
provider-native primitive. `update-nodegroup-version` does the same job
with far less to maintain, so that's what this repo uses.

## Prerequisites

### 1. PodDisruptionBudgets and replica counts

This pipeline drains real nodes. If a workload has only 1 replica and no
`PodDisruptionBudget`, it will see a brief interruption while its one pod
is evicted and rescheduled - that's unavoidable regardless of upgrade
strategy. For true zero-downtime, anything user-facing needs:

- 2+ replicas spread across nodes (pod anti-affinity or topology spread
  constraints help), and
- a `PodDisruptionBudget` with `minAvailable`/`maxUnavailable` set, so the
  rolling node group update waits instead of ever evicting all replicas at
  once.

### 2. IAM role for GitHub OIDC

Create an IAM role GitHub Actions can assume via OIDC (no static keys).
Trust policy (replace `ACCOUNT_ID` and `GITHUB_ORG/REPO`):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": "repo:GITHUB_ORG/REPO:*"
        }
      }
    }
  ]
}
```

(If your account doesn't already have the GitHub OIDC provider registered,
create that first - one-time per account.)

Permissions policy attached to that role:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "eks:DescribeCluster",
        "eks:UpdateClusterVersion",
        "eks:DescribeUpdate",
        "eks:ListUpdates",
        "eks:ListAddons",
        "eks:DescribeAddon",
        "eks:DescribeAddonVersions",
        "eks:UpdateAddon",
        "eks:CreateAddon",
        "eks:DescribeNodegroup",
        "eks:UpdateNodegroupVersion",
        "eks:ListNodegroups"
      ],
      "Resource": "*"
    }
  ]
}
```

That's the entire permission set needed. Everything the pipeline does is a
plain EKS control-plane API call, so there's no `iam:PassRole`, no
`eks:AccessKubernetesApi`, and no cluster-side RBAC to configure.

### 3. Repo configuration

- Repo variable `AWS_ROLE_ARN` set to the role ARN from step 2 (Settings
  -> Secrets and variables -> Actions -> Variables).
- Environment `eks-upgrade-approval` (Settings -> Environments) with
  required reviewers set - this is the one manual gate before the upgrade
  starts. Everything after approval runs unattended.

## Running an upgrade

Actions -> **Upshift** -> Run workflow, fill in:

- `cluster_name`
- `aws_region`
- `target_version` - e.g. `1.29`, must be current version + 1 minor
- `node_groups` - comma-separated, defaults to `general,spot`

Approve the `eks-upgrade-approval` gate when prompted, then the pipeline
runs the control plane upgrade, add-on upgrades, and node group migrations
end to end.

## If something fails mid-run

- **Control plane or add-on step fails**: nothing about node groups has
  been touched yet; investigate via `aws eks describe-update` and re-run
  once fixed.
- **A `migrate-nodegroup.sh` run fails partway**: it's safe to re-run with
  the same `target_version` - it detects an update already in progress for
  that node group and waits on it instead of triggering a second one, and
  skips node groups already at the target version.
- Node groups are migrated one at a time, so a failure on one node group
  never touches another beyond what already completed.
- **Always trigger a fresh "Run workflow" dispatch to retry, never
  "Re-run failed jobs"** - a re-run reuses the exact commit SHA the
  original dispatch used, so if you've since pushed a fix to `main` it
  silently keeps running the old, broken code.
- `describe-update`/`describe-addon`/`describe-nodegroup` can lag a few
  seconds behind an update/create call actually landing - the scripts
  already retry through that, but if you're checking status manually and
  see a `ResourceNotFoundException` right after triggering something, just
  retry the describe call before assuming it failed.

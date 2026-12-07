# Fleet Basics (Rancher GitOps)
> Module 18 · Lesson 04 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

> **Optional module: it needs extra hardware. Do not install Rancher on the 4 GB course VM.**
> Upstream sizes the Rancher v2.16 server on K3s at **4 vCPUs and 16 GB RAM per node** as its
> smallest tier, with three nodes for production
> ([Rancher installation requirements](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-requirements)).
> To run the labs you need:
> - a separate **management VM** (Rocky/RHEL 10) with at least 4 vCPUs, 16 GB RAM and an SSD, for Rancher
>   ([Lesson 02](02_install_rancher_on_k3s.md#set-up-the-management-vm)), and
> - for Lessons 03 and 04, a second, small **downstream VM** running its own single-node k3s
>   (k3s server minimum: 2 cores, 2 GB RAM;
>   [Lesson 03](03_import_existing_clusters.md#set-up-the-downstream-vm)). Lessons 03 and 04
>   **cannot** be done with one cluster: Rancher must not import the cluster it runs on.
>
> **If you skip the labs**, you miss hands-on time with the Rancher UI, importing a cluster and
> Fleet multi-cluster GitOps. Lesson 01 and the explanations in Lessons 02-04 still make sense
> without any VM. **Nothing later depends on this module:** Module 19 uses Flux
> ([Module 11](../11_gitops/02_flux_install_and_setup.md)), not Rancher or Fleet.

## Table of Contents
- [What Fleet Is](#what-fleet-is)
- [Fleet vs Flux vs ArgoCD](#fleet-vs-flux-vs-argocd)
  - [Key Takeaway](#key-takeaway)
- [Fleet Architecture](#fleet-architecture)
- [Fleet Reconciliation Loop](#fleet-reconciliation-loop)
  - [Key Reconciliation Behaviours](#key-reconciliation-behaviours)
- [Core CRDs](#core-crds)
  - [GitRepo](#gitrepo)
  - [Bundle](#bundle)
  - [BundleDeployment](#bundledeployment)
  - [ClusterGroup](#clustergroup)
- [Namespaces: fleet-local vs fleet-default](#namespaces-fleet-local-vs-fleet-default)
- [Targeting Clusters](#targeting-clusters)
  - [1. clusterSelector (Label Matching)](#1-clusterselector-label-matching)
  - [2. clusterGroup (Named Group)](#2-clustergroup-named-group)
  - [3. clusterGroupSelector (Dynamic Group Matching)](#3-clustergroupselector-dynamic-group-matching)
  - [4. Default Targets (Empty Selector = All Clusters)](#4-default-targets-empty-selector--all-clusters)
  - [Targets Priority](#targets-priority)
- [Multi-Cluster Targeting Decision Tree](#multi-cluster-targeting-decision-tree)
- [Fleet with Helm Charts](#fleet-with-helm-charts)
  - [Pattern 1: Chart Directory in the Git Repo](#pattern-1-chart-directory-in-the-git-repo)
  - [Pattern 2: External Helm Repo Reference](#pattern-2-external-helm-repo-reference)
  - [Per-Cluster Values Overlays](#per-cluster-values-overlays)
- [Fleet with Kustomize](#fleet-with-kustomize)
  - [Directory Structure](#directory-structure)
  - [GitRepo with Kustomize Overlays](#gitrepo-with-kustomize-overlays)
  - [Combining Helm and Kustomize](#combining-helm-and-kustomize)
- [Observing Fleet Status](#observing-fleet-status)
  - [Level 1: GitRepo Status](#level-1-gitrepo-status)
  - [Level 2: Bundle Status](#level-2-bundle-status)
  - [Level 3: BundleDeployment Status](#level-3-bundledeployment-status)
  - [Level 4: fleet-agent Logs on Downstream Cluster](#level-4-fleet-agent-logs-on-downstream-cluster)
  - [Quick Status Dashboard](#quick-status-dashboard)
- [Fleet Limitations](#fleet-limitations)
- [Common Pitfalls](#common-pitfalls)
- [Lab: Deploy a Fleet GitRepo](#lab-deploy-a-fleet-gitrepo)
  - [Prerequisites](#prerequisites)
  - [Step 1: Verify Cluster Labels](#step-1-verify-cluster-labels)
  - [Step 2: Apply the GitRepo](#step-2-apply-the-gitrepo)
  - [Step 3: Watch Fleet Reconcile](#step-3-watch-fleet-reconcile)
  - [Step 4: Verify Resources on Downstream Cluster](#step-4-verify-resources-on-downstream-cluster)
  - [Step 5: Test Drift Correction](#step-5-test-drift-correction)
  - [Step 6: Check Status Commands](#step-6-check-status-commands)
  - [Step 7: Update Git and Verify Propagation](#step-7-update-git-and-verify-propagation)
- [Further Reading](#further-reading)

---

## What Fleet Is

**Fleet** is Rancher's built-in GitOps continuous delivery engine, embedded in Rancher Manager since version 2.6. Its design goal is to scale GitOps deployments across **large numbers of clusters** — from a single cluster to thousands — from one centrally-managed Git repository.

Fleet introduces a simple declarative model: you create a `GitRepo` custom resource on the management cluster that says "watch this Git repo, at this branch and path, and deploy its contents to clusters matching these labels." Fleet handles the rest: polling the repo for changes, packaging the manifests into Bundles, targeting the right clusters, applying the changes, and reporting drift.

Fleet can deploy:
- **Raw Kubernetes manifests** (plain YAML files in a directory)
- **Helm charts** (either in-repo chart directories or from external Helm repos, with per-cluster values overlays)
- **Kustomize bases and overlays** (with per-cluster or per-environment overlay directories)
- **Combinations** of the above (Helm + Kustomize together via Fleet's built-in support)

Fleet is not a separate install — it is a core component of Rancher and is automatically upgraded when you upgrade Rancher. The Fleet controllers run in `cattle-fleet-system` on the management cluster, and a `fleet-agent` runs in `cattle-fleet-system` on each downstream cluster (in `cattle-fleet-local-system` for the management cluster itself).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet vs Flux vs ArgoCD

If you are already familiar with Flux or Argo CD, here is how Fleet compares:

| Criterion | Fleet | Flux v2 | Argo CD |
|-----------|-------|---------|---------|
| **Native multi-cluster** | Yes — core design | Requires multi-cluster sharding or federation | Hub-spoke with ApplicationSets |
| **Installation** | Embedded in Rancher | Per-cluster install | Per-cluster or hub install |
| **UI** | Rancher UI (built-in) | None (use Weave GitOps or dashboards) | Argo UI (separate) |
| **Helm support** | Yes (built-in) | HelmRelease CRD | Application CRD |
| **Kustomize support** | Yes (built-in) | Kustomization CRD | Native |
| **Multi-cluster targeting** | `clusterSelector` + ClusterGroup | Manual per-cluster Kustomization | ApplicationSet generators |
| **Drift detection** | Yes — detects; reverts only with `correctDrift` enabled | Yes | Yes |
| **Secrets management** | External (SOPS, external-secrets) | SOPS, sealed-secrets | Vault plugin, sealed-secrets |
| **RBAC** | Rancher RBAC layer | Kubernetes RBAC | Argo RBAC |
| **Air-gap support** | Yes | Yes | Yes |
| **Dependency ordering** | Limited (Fleet bundles) | Kustomization `dependsOn` | App of Apps pattern |
| **Best for** | Rancher-managed multi-cluster | Per-cluster GitOps, complex dependencies | Single/hub cluster, rich UI |

### Key Takeaway

Fleet's primary advantage is **multi-cluster native targeting with zero per-cluster GitOps setup**. When you import a cluster into Rancher, Fleet is automatically deployed. You do not need to configure GitOps on each cluster separately. A single `GitRepo` on the management cluster can immediately deploy to 50 clusters labelled `env=production` without touching each cluster.

Flux and Argo CD are better choices when you have complex dependency ordering requirements, need SOPS secrets management, or want rich per-cluster GitOps configuration that Fleet's simpler model does not support.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet Architecture

```mermaid
flowchart LR
  subgraph "Git Repository"
    REPO["Git repo<br/>(manifests / Helm / Kustomize)"]
  end

  subgraph "Management Cluster — cattle-fleet-system"
    GR["GitRepo CRD<br/>(repo + branch + paths + targets)"]
    FC["Fleet Controller<br/>(polls Git, creates Bundles)"]
    BU["Bundle CRD<br/>(packaged manifests + targets)"]
    BD1["BundleDeployment<br/>(for Cluster A)"]
    BD2["BundleDeployment<br/>(for Cluster B)"]
    GR --> FC
    FC -->|"Poll + package"| BU
    BU --> BD1
    BU --> BD2
  end

  subgraph "Downstream Cluster A"
    FA1["fleet-agent<br/>(Deployment)"]
    RES1["Applied Resources<br/>(Deployment, Service, etc.)"]
    FA1 -->|"kubectl apply"| RES1
  end

  subgraph "Downstream Cluster B"
    FA2["fleet-agent<br/>(Deployment)"]
    RES2["Applied Resources<br/>(Deployment, Service, etc.)"]
    FA2 -->|"kubectl apply"| RES2
  end

  REPO -->|"Git poll<br/>(HTTPS or SSH)"| FC
  BD1 -->|"WSS / HTTPS"| FA1
  BD2 -->|"WSS / HTTPS"| FA2
  FA1 -->|"status report"| FC
  FA2 -->|"status report"| FC
```

Walking the architecture left to right:

1. **Git Repository** — any Git host (GitHub, GitLab, Gitea, Bitbucket, self-hosted). Fleet supports HTTPS with optional credentials and SSH with key authentication.

2. **GitRepo CRD** — your declaration of intent: watch this repo, at this branch, at these paths, and deploy to clusters matching these criteria. Lives in the management cluster's `fleet-local` or `fleet-default` namespace.

3. **Fleet Controller** — polls the Git repo on a configurable interval (default: 15 seconds). When it detects a change, it re-packages the content into a new Bundle revision.

4. **Bundle CRD** — an internal Fleet object representing one version of the packaged deployment content. A Bundle contains the rendered manifests and the targeting configuration (which clusters should receive it). Operators rarely interact with Bundles directly.

5. **BundleDeployment CRD** — one BundleDeployment object per target cluster. Each represents the state of that Bundle on a specific cluster. The fleet-agent on the downstream cluster watches its BundleDeployment objects and applies/reconciles the manifests.

6. **fleet-agent** — runs on each downstream cluster. Watches for BundleDeployment objects created for its cluster ID. Applies the packaged manifests using server-side apply, reports readiness status back to the Fleet controller.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet Reconciliation Loop

```mermaid
sequenceDiagram
  participant GIT as "Git Repository"
  participant FC as "Fleet Controller"
  participant BU as "Bundle CRD"
  participant BD as "BundleDeployment CRD"
  participant FA as "fleet-agent (downstream)"
  participant DS as "Downstream Cluster API"

  loop "Every 15s (configurable)"
    FC->>GIT: Poll for commits on branch
    GIT-->>FC: Latest commit SHA
  end

  FC->>FC: Compare SHA with last known commit
  FC->>GIT: Fetch changed paths
  GIT-->>FC: Manifest content
  FC->>BU: Create or update Bundle (new revision)
  FC->>BD: Create or update BundleDeployment per target cluster
  FA->>BD: Watch for BundleDeployment changes
  BD-->>FA: New BundleDeployment spec
  FA->>DS: kubectl apply manifests (server-side apply)
  DS-->>FA: Apply result
  FA->>BD: Update status — Ready / NotReady
  BD-->>FC: Status propagated to Bundle
  FC-->>BU: Bundle status reflects all BundleDeployments
```

### Key Reconciliation Behaviours

**Drift correction** — If someone manually modifies a resource that is managed by Fleet (e.g., manually scales a Deployment), Fleet detects the drift and shows the BundleDeployment as `Modified`. By default it does **not** revert the change. To have Fleet put the Git state back, enable it per GitRepo with `spec.correctDrift.enabled: true`.

**Forced remediation** — Fleet can be configured to force delete and re-create resources that cannot be patched (e.g., immutable fields changed in a Job spec). By default it uses server-side apply and will report a conflict error without force-deleting.

**Poll interval** — The default 15-second poll interval can be increased for repos with high commit frequency or decreased for repos that need faster propagation. Set `spec.pollingInterval` in the GitRepo spec.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Core CRDs

### GitRepo

The `GitRepo` CRD is the primary user-facing resource in Fleet. Full field reference:

```yaml
apiVersion: fleet.cattle.io/v1alpha1
kind: GitRepo
metadata:
  name: my-app
  namespace: fleet-default          # fleet-default (multi-cluster) or fleet-local (local only)
spec:
  repo: https://github.com/myorg/myrepo
  branch: main                      # Git branch to watch
  revision: ""                      # Specific commit SHA (overrides branch if set)
  paths:
    - apps/nginx                    # Paths within the repo to deploy (relative to repo root)
    - apps/redis
  pollingInterval: 15s              # How often to poll for Git changes (default: 15s)

  # Authentication (for private repos)
  clientSecretName: git-credentials # Secret with username/password or SSH key

  # Targets — which clusters to deploy to (selection only)
  targets:
    - name: production
      clusterSelector:
        matchLabels:
          env: production
    - name: staging
      clusterSelector:
        matchLabels:
          env: staging
```

> **Where Helm options live.** The `GitRepo` spec only decides *what to fetch* and *which clusters to target*. It has no `helm:` block and its `targets` entries take no `helm:` overrides. Helm release name, values and per-cluster overrides belong in a `fleet.yaml` file inside the Git repo (`helm:` plus `targetCustomizations:`), shown in [Fleet with Helm Charts](#fleet-with-helm-charts).

### Bundle

Bundles are created and managed by Fleet controllers. You rarely create them directly. However, understanding their structure helps with debugging:

```bash
kubectl get bundle -A
# Shows: NAMESPACE  NAME                       READY  DESIRED  MODIFIED  ...
```

A Bundle's `status.conditions` shows the aggregate readiness across all BundleDeployments. A Bundle is `Ready` when all target BundleDeployments are `Ready`.

### BundleDeployment

One BundleDeployment per (Bundle, cluster) pair. Created by Fleet controllers; reconciled by the fleet-agent on the downstream cluster.

```bash
kubectl get bundledeployment -A
# Shows per-cluster deployment status

kubectl describe bundledeployment -A    # or: -n NAMESPACE NAME, taken from the get output above
# Shows detailed status, applied resources, and error messages
```

### ClusterGroup

A `ClusterGroup` lets you name a set of clusters and use that name as a target in GitRepo `targets`:

```yaml
apiVersion: fleet.cattle.io/v1alpha1
kind: ClusterGroup
metadata:
  name: edge-europe
  namespace: fleet-default
spec:
  selector:
    matchLabels:
      region: europe
      tier: edge
```

Then in a GitRepo:
```yaml
targets:
  - name: europe-edge
    clusterGroup: edge-europe
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Namespaces: fleet-local vs fleet-default

Fleet uses two main namespaces on the management cluster, and the distinction matters:

| Namespace | Purpose | Clusters Targeted |
|-----------|---------|-------------------|
| `fleet-local` | GitRepos for the **local** (management) cluster only | Only the `local` cluster |
| `fleet-default` | GitRepos for all **downstream** clusters | Any imported/downstream cluster |

**The critical rule:** A GitRepo in `fleet-local` deploys **only to the management cluster**. A GitRepo in `fleet-default` deploys to downstream clusters matching the `targets` configuration.

Common mistake: placing a GitRepo intended for downstream clusters in `fleet-local`. It will deploy to the management cluster only and the downstream clusters will not receive it.

```bash
# List all GitRepos and their namespaces
kubectl get gitrepo -A

# GitRepo in fleet-local → management cluster only
kubectl get gitrepo -n fleet-local

# GitRepo in fleet-default → downstream clusters
kubectl get gitrepo -n fleet-default
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Targeting Clusters

Fleet's targeting system is the most powerful aspect of its multi-cluster design. You can target clusters in four ways:

### 1. clusterSelector (Label Matching)

```yaml
targets:
  - name: prod-clusters
    clusterSelector:
      matchLabels:
        env: production
```

This targets all clusters (registered in `fleet-default`'s namespace) that have the label `env=production`. Labels are set on `Cluster` objects in the management cluster — you set them in the Rancher UI or with `kubectl label`.

### 2. clusterGroup (Named Group)

```yaml
targets:
  - name: europe-edge
    clusterGroup: edge-europe        # References a ClusterGroup object
```

ClusterGroups allow you to name a logical set of clusters and reuse that name in many GitRepos. If you add a cluster to the group (by labelling it), all GitRepos targeting that group automatically start deploying to it.

### 3. clusterGroupSelector (Dynamic Group Matching)

```yaml
targets:
  - name: all-edge-groups
    clusterGroupSelector:
      matchLabels:
        type: edge
```

Targets all ClusterGroups that have the label `type=edge`.

### 4. Default Targets (Empty Selector = All Clusters)

```yaml
targets:
  - name: all
    clusterSelector: {}             # Empty selector matches ALL clusters
```

An empty `clusterSelector` matches every cluster registered in the namespace. Use with care — this deploys to the management cluster's `local` too if you use `fleet-local`.

### Targets Priority

Fleet evaluates targets in order. The **first matching target** wins for a given cluster. This allows you to specify cluster-specific overrides first and a catch-all default last:

```yaml
targets:
  - name: prod-us
    clusterSelector:
      matchLabels:
        env: production
        region: us-west
  - name: prod-eu
    clusterSelector:
      matchLabels:
        env: production
        region: eu-central
  - name: staging-default
    clusterSelector:
      matchLabels:
        env: staging
```

Targets in the GitRepo only select clusters. To give each target different Helm values, use `targetCustomizations` in the bundle's `fleet.yaml`, matching the same labels (see below).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Multi-Cluster Targeting Decision Tree

```mermaid
graph TD
  Q1(["Which clusters should receive this GitRepo?"])
  Q1 -->|"All downstream clusters"| ALL["Use empty clusterSelector: {}"]
  Q1 -->|"Specific label match"| LBL["Use clusterSelector with matchLabels"]
  Q1 -->|"Named logical group"| GRP["Use clusterGroup reference"]
  Q1 -->|"Local cluster only"| LOC["Use fleet-local namespace"]
  Q1 -->|"Multiple environments with different values"| MULTI["Use multiple targets entries"]

  MULTI --> MQ{"Need per-target<br/>Helm value overrides?"}
  MQ -->|"Yes"| HV["Add targetCustomizations in fleet.yaml"]
  MQ -->|"No"| NS["Use shared values in fleet.yaml helm.values"]

  LBL --> LC{"Labels already<br/>on clusters?"}
  LC -->|"Yes"| APPLY["Apply GitRepo — targeting is live"]
  LC -->|"No"| ADDLBL["Add labels to clusters first:<br/>kubectl label clusters.fleet.cattle.io<br/>my-cluster env=production"]
  ADDLBL --> APPLY
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet with Helm Charts

Fleet has first-class support for deploying Helm charts via GitRepo. There are two patterns:

### Pattern 1: Chart Directory in the Git Repo

If your repo contains a Helm chart directory (with `Chart.yaml`), Fleet detects it automatically and deploys it as a Helm release:

```
repo/
  apps/
    podinfo-chart/
      Chart.yaml
      values.yaml
      templates/
        deployment.yaml
        service.yaml
```

```yaml
# GitRepo: selection only
spec:
  repo: https://github.com/myorg/myrepo
  paths:
    - apps/podinfo-chart
  targets:
    - name: all
      clusterSelector: {}
```

```yaml
# apps/podinfo-chart/fleet.yaml (lives in the Git repo)
defaultNamespace: podinfo
helm:
  releaseName: podinfo
  values:
    image:
      tag: "6.17.0"
```

### Pattern 2: External Helm Repo Reference

You can point Fleet at an external Helm chart (without storing the chart in your Git repo) using a `fleet.yaml` file alongside your values:

```
repo/
  apps/
    cert-manager/
      fleet.yaml
      values-production.yaml
      values-staging.yaml
```

```yaml
# fleet.yaml
defaultNamespace: cert-manager
helm:
  repo: https://charts.jetstack.io
  chart: cert-manager
  version: v1.21.3
  releaseName: cert-manager
  values:
    crds:
      enabled: true
```

### Per-Cluster Values Overlays

Use `targetCustomizations` in `fleet.yaml` to apply different Helm values per cluster or environment. Each entry has a `name`, a cluster selector and its own `helm:` overrides:

```yaml
# fleet.yaml
helm:
  chart: ./
  values:
    replicaCount: 2
targetCustomizations:
  - name: production
    clusterSelector:
      matchLabels:
        env: production
    helm:
      valuesFiles:
        - values-production.yaml
      values:
        replicaCount: 3
  - name: staging
    clusterSelector:
      matchLabels:
        env: staging
    helm:
      valuesFiles:
        - values-staging.yaml
      values:
        replicaCount: 1
```

Fleet merges the `valuesFiles` (from Git) with inline `values`; inline `values` take precedence. Base `helm.values` apply to every cluster, and the first matching customization overrides them.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet with Kustomize

Fleet automatically detects Kustomize when a directory contains a `kustomization.yaml` file. No special configuration in the GitRepo spec is needed.

### Directory Structure

```
repo/
  apps/
    nginx/
      base/
        kustomization.yaml
        deployment.yaml
        service.yaml
      overlays/
        production/
          kustomization.yaml
          patch-replicas.yaml
        staging/
          kustomization.yaml
          patch-replicas.yaml
```

### GitRepo with Kustomize Overlays

```yaml
apiVersion: fleet.cattle.io/v1alpha1
kind: GitRepo
metadata:
  name: nginx-kustomize
  namespace: fleet-default
spec:
  repo: https://github.com/myorg/myrepo
  targets:
    - name: production
      clusterSelector:
        matchLabels:
          env: production
      paths:
        - apps/nginx/overlays/production
    - name: staging
      clusterSelector:
        matchLabels:
          env: staging
      paths:
        - apps/nginx/overlays/staging
```

By specifying different `paths` per target, each cluster group receives the appropriate Kustomize overlay. This gives you full per-environment customisation while keeping a single GitRepo.

### Combining Helm and Kustomize

Fleet supports Kustomize post-rendering of Helm charts. Add a `kustomization.yaml` file alongside your Helm chart directory or `fleet.yaml` to apply Kustomize patches on top of the rendered Helm templates:

```yaml
# In kustomization.yaml next to fleet.yaml:
resources: []
patches:
  - patch: |-
      - op: replace
        path: /spec/replicas
        value: 5
    target:
      kind: Deployment
      name: nginx
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Observing Fleet Status

Fleet provides a hierarchy of status objects to inspect. Work top-down when diagnosing issues:

### Level 1: GitRepo Status

```bash
# All GitRepos across all namespaces
kubectl get gitrepo -A

# Detailed status for a specific GitRepo
kubectl describe gitrepo -n fleet-default my-app

# Useful fields in describe output:
# Status.Conditions:
#   - Type: Ready, Status: True = all bundles deployed successfully
#   - Type: Ready, Status: False = one or more bundles failing (check message)
# Status.Summary:
#   - Ready: N      = number of clusters with this bundle in Ready state
#   - NotReady: N   = number of clusters with errors or drift
#   - WaitApplied: N = waiting for apply to complete
```

### Level 2: Bundle Status

```bash
# All Bundles (auto-named from GitRepo)
kubectl get bundle -A

# Expected STATUS column: Active
# If Status shows "NotReady", drill into the Bundle:
kubectl describe bundle -n fleet-default my-app-xxxxx
```

### Level 3: BundleDeployment Status

```bash
# All BundleDeployments (one per target cluster per Bundle)
kubectl get bundledeployment -A

# For a specific failing cluster's deployment:
kubectl describe bundledeployment -A    # or: -n NAMESPACE NAME, taken from the get output above
# Check Status.Conditions and Status.Message for specific error
```

Fleet installs every Bundle on the downstream cluster as a Helm release, even for plain YAML. On the downstream cluster, `helm list -A` shows these releases.

### Level 4: fleet-agent Logs on Downstream Cluster

If the BundleDeployment shows errors but logs are unclear, check the fleet-agent on the downstream cluster:

```bash
# Against the downstream cluster (kubeconfig from Lesson 03)
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-fleet-system logs -l app=fleet-agent --tail=50
# Look for: apply errors, CRD not found, RBAC forbidden, resource conflicts
```

### Quick Status Dashboard

```bash
# One-liner to see Fleet health at a glance
kubectl get gitrepo,bundle,bundledeployment -A \
  -o custom-columns='KIND:.kind,NS:.metadata.namespace,NAME:.metadata.name,READY:.status.summary.ready,NOT_READY:.status.summary.notReady'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Fleet Limitations

Fleet is powerful for its intended use case but has real limitations to be aware of:

| Limitation | Details | Workaround |
|------------|---------|------------|
| **No dependency ordering between GitRepos** | GitRepo A cannot declare that it must be applied after GitRepo B | Use a single GitRepo with multiple paths; or use Helm hooks within a chart |
| **Limited secret management** | Fleet has no built-in secret encryption/decryption | Use External Secrets Operator or SOPS (requires extra setup) |
| **No drift reporting per resource** | Status is aggregate (Ready/NotReady); no per-resource diff view | Check individual BundleDeployment or downstream cluster directly |
| **Reconciliation is eventually consistent** | Changes propagate on the next poll cycle, not instantly | Reduce `pollingInterval` for time-sensitive deployments |
| **No multi-cluster rollout strategies** | Fleet deploys to all matching clusters simultaneously (no canary or blue-green across clusters) | Use multiple ClusterGroups and multiple GitRepos with different targets |
| **Limited support for CRD lifecycle** | Fleet does not handle CRD installation ordering well when new CRDs are needed by the same Bundle | Use a separate GitRepo for CRDs with a ClusterGroup or per-cluster targeting |
| **Git auth is per-GitRepo** | Each GitRepo needs its own `clientSecretName`; no shared credential store | Use the same Secret name across GitRepos if they share the same Git host |
| **No preview/dry-run mode** | Cannot preview what will be applied before committing to Git | Use a staging cluster first; or use Helm's `--dry-run` in your CI pipeline |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Root Cause | Fix |
|---------|-----------|-----|
| GitRepo in `fleet-local` not reaching downstream clusters | `fleet-local` namespace targets only the local management cluster | Move GitRepo to `fleet-default` namespace |
| Cluster labels missing — no clusters receive the bundle | clusterSelector has no matching clusters | Add labels to cluster objects: `kubectl label clusters.fleet.cattle.io CLUSTER_NAME env=production -n fleet-default` |
| Bundle stuck in `WaitApplied` | fleet-agent on downstream cluster is not running | Check `cattle-fleet-system` namespace on downstream cluster |
| Helm release name collision | Two GitRepos deploy to same namespace with same release name | Set a unique `helm.releaseName` in each bundle's `fleet.yaml` or use different target namespaces |
| Private Git repo auth fails | `clientSecretName` missing or has wrong key names | Secret must have `username` and `password` keys (HTTPS) or `ssh-privatekey` (SSH) |
| Resources not updated after Git push | Poll interval has not elapsed yet | Wait for next poll cycle or force re-sync via Rancher UI → GitRepo → Force Update |
| `fleet.yaml` ignored | Placed in wrong directory relative to the `path` | `fleet.yaml` must be in the same directory as the content it configures |
| Kustomize patches not applying | `kustomization.yaml` missing or path in GitRepo spec is wrong | Verify `kustomization.yaml` exists in the target path; check Bundle status for parse errors |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab: Deploy a Fleet GitRepo

This lab deploys the Kubernetes guestbook sample to clusters labelled `env=staging` using Fleet.

> **This lab cannot be done with one cluster.** It needs the downstream VM imported in
> [Lesson 03](03_import_existing_clusters.md#lab-step-by-step-import-walkthrough). With only the
> management cluster, the GitRepo below matches no cluster and Steps 4-5 have nothing to check, so
> read the lab without running it. Never label or target the management cluster's `local` cluster.

### Prerequisites

- The management VM from [Lesson 02](02_install_rancher_on_k3s.md#set-up-the-management-vm), with
  Rancher running. Run every step there.
- The downstream VM from [Lesson 03](03_import_existing_clusters.md#set-up-the-downstream-vm),
  imported and `Active`, with its kubeconfig at `$HOME/.kube/downstream.yaml`.
- The downstream cluster has the label `env=staging` (set in Lesson 03 Step 1, or in Step 1 below).
- `kubectl` pointed at the management cluster. If you exported another `KUBECONFIG` in Lesson 03,
  reset it:

```bash
export KUBECONFIG="$HOME/.kube/config"
kubectl -n cattle-system get deploy rancher     # must exist: this is the management cluster
```

### Step 1: Verify Cluster Labels

```bash
# List clusters in fleet-default and their labels
kubectl get clusters.fleet.cattle.io -n fleet-default --show-labels
# Look for: env=staging
```

If labels are missing, add them:
```bash
CLUSTER_NAME="REPLACE_ME"     # a NAME from the list above (not "local")
if [ "$CLUSTER_NAME" = REPLACE_ME ]; then
  echo "set CLUSTER_NAME first"
elif [ "$CLUSTER_NAME" = local ]; then
  echo "STOP: local is the management cluster; pick the downstream cluster"
else
  kubectl label clusters.fleet.cattle.io "$CLUSTER_NAME" env=staging -n fleet-default
fi
```

### Step 2: Apply the GitRepo

Choose ONE. Both deploy the same `simple` guestbook manifests, so applying both makes two GitRepos
own the same objects and they fight. If you switch, delete the other one first
(`kubectl delete gitrepo --all -n fleet-default` removes both).

Option A: the comprehensive example in the labs directory (the block clones the course to
`~/course_k3s` on the management VM if it is missing; it also
creates `production-app` and `edge-app` GitRepos and a ClusterGroup, so Steps 3-7 below use
`staging-app` instead of `guestbook-staging`; its GitRepos do not enable `correctDrift`, so in
Step 5 Fleet only reports the drift and does not undo it):

```bash
command -v git >/dev/null || sudo dnf install -y git   # Ubuntu/Debian: sudo apt-get install -y git
[ -d ~/course_k3s ] || git clone https://github.com/UncleJS/course_k3s.git ~/course_k3s
kubectl apply -f ~/course_k3s/18_rancher/labs/fleet-multi-cluster.yaml
```

Option B: a minimal example applied directly (the steps below use this name):

```bash
kubectl apply -f - <<'EOF'
apiVersion: fleet.cattle.io/v1alpha1
kind: GitRepo
metadata:
  name: guestbook-staging
  namespace: fleet-default
spec:
  repo: https://github.com/rancher/fleet-examples
  branch: master
  paths:
    - simple            # the Kubernetes guestbook sample (frontend + redis)
  correctDrift:
    enabled: true       # off by default; needed for Step 5
  targets:
    - name: staging
      clusterSelector:
        matchLabels:
          env: staging
EOF
```

### Step 3: Watch Fleet Reconcile

```bash
# GitRepo, Bundle and BundleDeployment status (re-run until READY shows 1/1)
kubectl get gitrepo -n fleet-default
kubectl get bundle -n fleet-default
# BundleDeployments live in per-cluster namespaces (cluster-fleet-default-CLUSTER-HASH)
kubectl get bundledeployment -A
```

To follow changes live, run a watch on its own and stop it with Ctrl-C:

```bash
kubectl get gitrepo -n fleet-default -w
```

Expected progression of `kubectl get gitrepo -n fleet-default`:
```
NAME           REPO                                    COMMIT           BUNDLEDEPLOYMENTS READY
guestbook-staging  https://github.com/rancher/fleet-ex... abc123def456789  0/1
guestbook-staging  https://github.com/rancher/fleet-ex... abc123def456789  1/1
```

### Step 4: Verify Resources on Downstream Cluster

```bash
# The downstream kubeconfig from Lesson 03; every command names it explicitly
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ ! -f "$DOWNSTREAM_KUBECONFIG" ]; then
  echo "missing $DOWNSTREAM_KUBECONFIG: see Lesson 03, Set up the downstream VM"
else
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" get pods,svc -n default
  # Should show the guestbook: frontend, redis-master and redis-slave
fi
```

### Step 5: Test Drift Correction

Manually modify the deployed resource to simulate drift:

```bash
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ ! -f "$DOWNSTREAM_KUBECONFIG" ]; then
  echo "missing $DOWNSTREAM_KUBECONFIG: see Lesson 03, Set up the downstream VM"
elif kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get deploy rancher >/dev/null 2>&1; then
  echo "STOP: $DOWNSTREAM_KUBECONFIG is the management cluster"
else
  # Scale down the guestbook frontend manually on the downstream cluster
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" scale deployment frontend --replicas=0 -n default

  # Because the GitRepo sets correctDrift.enabled: true, Fleet restores the replica
  # count from Git. Without it, Fleet only marks the BundleDeployment "Modified" and
  # leaves your change in place. Wait for the frontend to come back (bounded):
  sleep 30
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" get deployment frontend -n default
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" get pods -n default
fi
```

### Step 6: Check Status Commands

```bash
# The management cluster (the management VM's own kubeconfig)
export KUBECONFIG="$HOME/.kube/config"

# Full Fleet status summary
kubectl get gitrepo -A
kubectl get bundle -A
kubectl get bundledeployment -A

# Detailed GitRepo conditions
kubectl describe gitrepo guestbook-staging -n fleet-default | grep -A 20 "Status:"
```

### Step 7: Update Git and Verify Propagation

Make a change to a Git repository you control (for example a fork of `rancher/fleet-examples`, with the GitRepo `repo` pointed at it), such as updating the frontend image tag. Within 15 seconds, Fleet detects the new commit and creates a new Bundle revision. BundleDeployments are updated on all target clusters automatically.

```bash
# Watch commit hash update in GitRepo status
kubectl get gitrepo -n fleet-default guestbook-staging -w
# The COMMIT column should update to the new SHA after the next poll
```

For the full multi-cluster example including production and staging GitRepos and a ClusterGroup, see `18_rancher/labs/fleet-multi-cluster.yaml`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Fleet Documentation](https://fleet.rancher.io/)
- [Fleet — GitRepo Resource](https://fleet.rancher.io/gitrepo-add)
- [Rancher — Continuous Delivery (Fleet)](https://ranchermanager.docs.rancher.com/integrations-in-rancher/fleet-gitops-at-scale)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

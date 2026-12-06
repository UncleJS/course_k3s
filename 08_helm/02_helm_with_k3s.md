# Helm with k3s
> Module 08 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [k3s Built-in Helm Controller](#k3s-built-in-helm-controller)
  - [Viewing Helm Controller Activity](#viewing-helm-controller-activity)
  - [How k3s Bootstraps Its Own Components](#how-k3s-bootstraps-its-own-components)
- [HelmChart CRD — Declarative Chart Installation](#helmchart-crd--declarative-chart-installation)
  - [HelmChart Spec Reference](#helmchart-spec-reference)
  - [Watching the Installation](#watching-the-installation)
  - [Updating a HelmChart](#updating-a-helmchart)
- [HelmChartConfig CRD — Customising Built-in Charts](#helmchartconfig-crd--customising-built-in-charts)
  - [Customising Traefik (Real Example)](#customising-traefik-real-example)
- [Auto-deploy Manifests from server/manifests](#auto-deploy-manifests-from-servermanifests)
  - [Using server/manifests for Bootstrap](#using-servermanifests-for-bootstrap)
  - [Important Behaviour Notes](#important-behaviour-notes)
- [Helm vs HelmChart CRD: When to Use Each](#helm-vs-helmchart-crd-when-to-use-each)
- [Deploying Applications with Helm CLI](#deploying-applications-with-helm-cli)
  - [Complete Example: Prometheus Stack](#complete-example-prometheus-stack)
- [Managing Values and Upgrades](#managing-values-and-upgrades)
  - [Values Hierarchy](#values-hierarchy)
  - [Upgrade Strategies](#upgrade-strategies)
  - [Helm Release Secrets](#helm-release-secrets)
- [Private Chart Repositories](#private-chart-repositories)
  - [Private Repo in HelmChart CRD](#private-repo-in-helmchart-crd)
- [OCI Chart Registries](#oci-chart-registries)
  - [OCI Chart in HelmChart CRD](#oci-chart-in-helmchart-crd)
- [Helm and GitOps](#helm-and-gitops)
- [Troubleshooting Helm Releases in k3s](#troubleshooting-helm-releases-in-k3s)
  - [Common Issues](#common-issues)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

k3s ships with a built-in **Helm Controller** — a Kubernetes operator that watches for `HelmChart` Custom Resources and automatically installs or upgrades the referenced charts using `helm`. This is exactly how k3s itself deploys Traefik (the `traefik` and `traefik-crd` HelmCharts). The other packaged components are different: CoreDNS, local-storage and metrics-server are plain manifests in `/var/lib/rancher/k3s/server/manifests/`, and Flannel and ServiceLB are built into the k3s binary.

Understanding the k3s Helm integration gives you two complementary paths for managing charts:

1. **Helm CLI** — interactive, scriptable, and familiar. Best for development and CI/CD.
2. **HelmChart CRD** — declarative, reconciled by k3s. Best for GitOps and bootstrapping.

This lesson covers both paths deeply, including how they interact, when each is appropriate, and the special considerations that apply to k3s specifically — including the `/server/manifests/` auto-deploy mechanism and `HelmChartConfig` for customising built-in charts.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## k3s Built-in Helm Controller

The Helm Controller is a Kubernetes operator running inside k3s itself. It lives in `kube-system` and watches two CRD types:

- `HelmChart` — declares a chart to install
- `HelmChartConfig` — extends an existing `HelmChart` with extra values

When a `HelmChart` resource is created or updated, the controller:
1. Creates a `Job` in `kube-system` that runs the `rancher/klipper-helm` image
2. That Job runs `helm install` or `helm upgrade` with the specified values
3. Helm stores the release state as Kubernetes Secrets (standard Helm behaviour)
4. The Job completes and is cleaned up

```mermaid
sequenceDiagram
    participant U as "User / GitOps"
    participant API as "K8s API Server"
    participant HC as "Helm Controller"
    participant J as "helm-install Job"
    participant H as "helm CLI (in Job)"
    participant K as "kube-system Secrets"

    U->>API: "Apply HelmChart CRD"
    API->>HC: "Watch event: HelmChart created"
    HC->>API: "Create helm-install-<name> Job"
    API->>J: "Schedule Job pod"
    J->>H: "helm upgrade --install"
    H->>API: "Create app resources"
    H->>K: "Store release secret"
    J-->>HC: "Job completed"
    HC->>API: "Update HelmChart status"
```

### Viewing Helm Controller Activity

```bash
# Find the Helm controller pod
kubectl get pods -n kube-system | grep helm-controller

# Watch for active install jobs
kubectl get jobs -n kube-system -w

# All HelmChart resources (k3s-managed components)
kubectl get helmchart -n kube-system

# Detailed status of a HelmChart
kubectl describe helmchart traefik -n kube-system

# Helm releases visible to the CLI (same state)
helm list -n kube-system
helm list -A   # All namespaces
```

### How k3s Bootstraps Its Own Components

k3s ships with YAML files in `/var/lib/rancher/k3s/server/manifests/` that define `HelmChart` resources for its built-in components. On first boot, the Helm Controller reads these files and installs Traefik, the CNI config, etc.

```mermaid
flowchart TD
    BOOT(["k3s server starts"])
    SM["/var/lib/rancher/k3s/<br/>server/manifests/"]
    HC["Helm Controller<br/>(watches manifests dir)"]
    CRD["HelmChart CRDs<br/>applied to API"]
    J1["Job: helm-install-traefik"]
    J2["Job: helm-install-traefik-crd"]
    T["Traefik running<br/>in kube-system"]

    BOOT --> SM
    SM -->|"YAML files"| HC
    HC -->|"kubectl apply"| CRD
    CRD -->|"triggers"| J1
    CRD -->|"triggers"| J2
    J1 --> T
    J2 --> T
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HelmChart CRD — Declarative Chart Installation

The `HelmChart` CRD is the k3s-native way to install and manage Helm charts declaratively. You define what you want installed, and the controller ensures it's installed (and kept up to date).

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: my-podinfo
  namespace: kube-system    # convention; any namespace works
spec:
  repo: https://stefanprodan.github.io/podinfo
  chart: podinfo
  version: "6.17.0"         # Pin to a specific version; omit for latest
  targetNamespace: web       # Namespace where the release is installed
  createNamespace: true      # Create targetNamespace if it doesn't exist
  valuesContent: |-
    replicaCount: 2
    service:
      type: ClusterIP
    resources:
      requests:
        cpu: 100m
        memory: 128Mi
```

> **Namespace:** The `HelmChart` resource can live in any namespace; `kube-system` is only the usual convention. Secrets it references (`authSecret`, `valuesSecrets`, ...) must be in the same namespace as the `HelmChart`. The `targetNamespace` field controls where the Helm release is installed.

### HelmChart Spec Reference

| Field | Description | Default |
|-------|-------------|---------|
| `repo` | Chart repository URL | — |
| `chart` | Chart name | — |
| `version` | Chart version (semver) | latest |
| `targetNamespace` | Install release into this namespace | `default` |
| `createNamespace` | Create `targetNamespace` if absent | `false` |
| `valuesContent` | Inline YAML values string | — |
| `set` | Additional `--set` overrides (map) | — |
| `jobImage` | Override the klipper-helm image | bundled |
| `timeout` | Helm operation timeout | `5m0s` |
| `helmVersion` | Helm version; only `v3` is supported | `v3` |
| `backOffLimit` | Job retry limit | `1000` |

### Watching the Installation

```bash
# Watch for the Job created by the controller
kubectl get jobs -n kube-system -w

# Follow Job logs in real time
JOB=$(kubectl get jobs -n kube-system -o name | grep helm-install-my-podinfo)
kubectl logs -n kube-system $JOB -f

# Once complete, verify in target namespace
kubectl get all -n web
```

### Updating a HelmChart

Just edit the `HelmChart` resource and apply. The controller detects the diff and runs `helm upgrade`:

```bash
kubectl edit helmchart my-podinfo -n kube-system
# Change version or valuesContent — controller upgrades automatically
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HelmChartConfig CRD — Customising Built-in Charts

`HelmChartConfig` is a companion CRD that adds extra Helm values to an **existing** `HelmChart` without replacing it. This is the canonical way to customise the Traefik chart (and other k3s built-ins) without touching k3s internals.

The controller **merges** the values from `HelmChartConfig.valuesContent` on top of `HelmChart.valuesContent`, then runs `helm upgrade`.

```mermaid
flowchart TD
    HC["HelmChart: traefik<br/>(base values)"]
    HCC["HelmChartConfig: traefik<br/>(override values)"]
    CTRL["Helm Controller<br/>(merges values)"]
    J["helm upgrade Job"]
    T["Traefik Pod<br/>(updated config)"]

    HC --> CTRL
    HCC --> CTRL
    CTRL -->|"merged values"| J
    J --> T
```

### Customising Traefik (Real Example)

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik           # Must match the HelmChart name exactly
  namespace: kube-system
spec:
  valuesContent: |-
    # Enable access logs (without filePath they go to the container's stdout,
    # which needs no extra volume; a filePath needs a writable mounted volume)
    logs:
      access:
        enabled: true
        format: json

    # Redirect HTTP to HTTPS globally
    ports:
      web:
        http:
          redirections:
            entryPoint:
              to: websecure
              scheme: https
              permanent: true

    # Set resource limits
    resources:
      requests:
        cpu: 100m
        memory: 50Mi
      limits:
        cpu: 300m
        memory: 150Mi

    # Enable Prometheus metrics
    metrics:
      prometheus:
        entryPoint: traefik
```

```bash
# Apply the config
kubectl apply -f traefik-config.yaml

# Watch Traefik pod restart with new config
kubectl rollout status deploy/traefik -n kube-system
```

> **One config per chart:** There can only be one `HelmChartConfig` per `HelmChart`. If you need to manage values from multiple sources, use Flux's `HelmRelease` instead (covered in Module 11).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Auto-deploy Manifests from server/manifests

k3s's `/var/lib/rancher/k3s/server/manifests/` directory is a watched drop zone. Any YAML file placed here is automatically applied to the cluster on startup and whenever the file changes.

```mermaid
flowchart TD
    DEV(["DevOps Engineer"])
    FS["/var/lib/rancher/k3s/<br/>server/manifests/my-app.yaml"]
    K3S["k3s manifest watcher<br/>(inotify-based)"]
    API["K8s API Server"]
    HC["Helm Controller"]
    JOB["helm-install Job"]
    APP["Application<br/>running in cluster"]

    DEV -->|"writes file"| FS
    FS -->|"inotify event"| K3S
    K3S -->|"kubectl apply"| API
    API -->|"HelmChart event"| HC
    HC --> JOB --> APP
```

### Using server/manifests for Bootstrap

```bash
# Drop a HelmChart definition at startup time
sudo tee /var/lib/rancher/k3s/server/manifests/prometheus-stack.yaml <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: prometheus
  namespace: kube-system
spec:
  repo: https://prometheus-community.github.io/helm-charts
  chart: kube-prometheus-stack
  version: "94.5.0"
  targetNamespace: monitoring
  createNamespace: true
  valuesContent: |-
    grafana:
      adminPassword: changeme
      persistence:
        enabled: true
        size: 5Gi
    prometheus:
      prometheusSpec:
        retention: 15d
        storageSpec:
          volumeClaimTemplate:
            spec:
              resources:
                requests:
                  storage: 20Gi
EOF
```

k3s detects the file within seconds and begins the installation. No `kubectl` command needed.

### Important Behaviour Notes

| Behaviour | Details |
|-----------|---------|
| **File added** | Resources are created immediately |
| **File modified** | Resources are updated (`kubectl apply` semantics) |
| **File deleted** | Resources are **NOT** deleted: the `HelmChart` stays, so the release stays. Delete the `HelmChart` with `kubectl delete helmchart <name> -n kube-system` and the controller uninstalls the release. Do not use `helm uninstall` while the `HelmChart` exists: the controller reinstalls it |
| **Idempotent** | Re-applying an unchanged file is safe (no-op) |
| **Ordering** | Files are applied alphabetically — prefix with `00_`, `01_` etc. if ordering matters |

> **GitOps with server/manifests:** This directory is a good place for cluster-level bootstrap resources that should be applied before any GitOps tooling is running (e.g., the Flux or ArgoCD installation itself). Once GitOps is running, let it own the rest.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm vs HelmChart CRD: When to Use Each

```mermaid
flowchart TD
    Q1{"Is this a<br/>k3s built-in chart?"}
    Q2{"Do you want<br/>GitOps / declarative?"}
    Q3{"Is this a<br/>complex multi-chart<br/>deployment?"}
    Q4{"Is this<br/>a CI/CD script?"}

    A_HCC["Use HelmChartConfig<br/>(override built-in values)"]
    A_HC["Use HelmChart CRD<br/>(+ server/manifests for bootstrap)"]
    A_FLUX["Use Flux HelmRelease<br/>or ArgoCD Application<br/>(Module 11)"]
    A_CLI["Use helm CLI<br/>(helm upgrade --install)"]
    A_DEV["Use helm CLI<br/>(interactive dev)"]

    Q1 -->|"Yes"| A_HCC
    Q1 -->|"No"| Q2
    Q2 -->|"Yes"| Q3
    Q2 -->|"No"| Q4
    Q3 -->|"Yes"| A_FLUX
    Q3 -->|"No"| A_HC
    Q4 -->|"Yes"| A_CLI
    Q4 -->|"No"| A_DEV
```

| Scenario | Tool |
|----------|------|
| Customise Traefik, Flannel, etc. | `HelmChartConfig` CRD |
| Declarative single-chart install | `HelmChart` CRD |
| Bootstrap charts at k3s startup | `/server/manifests/` + `HelmChart` CRD |
| Interactive dev installs | `helm install` CLI |
| CI/CD pipelines | `helm upgrade --install` CLI |
| Multi-chart GitOps deployments | Flux / ArgoCD (Module 11) |
| Complex dependency ordering | Flux `HelmRelease` with `dependsOn` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Deploying Applications with Helm CLI

The Helm CLI workflow remains fully functional in k3s — Helm talks directly to the Kubernetes API and manages its own release state.

### Complete Example: Prometheus Stack

```bash
# Step 1: Add the chart repository
helm repo add prometheus-community \
  https://prometheus-community.github.io/helm-charts
helm repo update

# Step 2: Inspect available versions
helm search repo prometheus-community/kube-prometheus-stack --versions | head -10

# Step 3: Review the default values
helm show values prometheus-community/kube-prometheus-stack | less

# Step 4: Create a values override file
cat > values-prometheus.yaml <<'EOF'
grafana:
  adminPassword: "admin123"
  persistence:
    enabled: true
    size: 5Gi
prometheus:
  prometheusSpec:
    retention: 15d
alertmanager:
  enabled: true
EOF

# Step 5: Create target namespace
kubectl create namespace monitoring

# Step 6: Install
# --wait blocks until all pods are Ready; --timeout gives k3s on low-power hardware extra time
helm install prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --version 94.5.0 \
  --values values-prometheus.yaml \
  --wait \
  --timeout 10m

# Step 7: Verify
helm status prometheus -n monitoring
kubectl get pods -n monitoring
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Managing Values and Upgrades

### Values Hierarchy

Helm merges values from multiple sources in this order (later overrides earlier):

```mermaid
flowchart LR
    D["Chart defaults<br/>(values.yaml)"]
    F["--values file<br/>(your overrides)"]
    S["--set flags<br/>(inline overrides)"]
    FINAL["Final values<br/>(used for install/upgrade)"]

    D --> F --> S --> FINAL
```

Multiple `--values` files are merged left to right:

```bash
# base-values.yaml is applied first, env-prod-values.yaml overrides it,
# and --set has the highest priority
helm upgrade prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --values base-values.yaml \
  --values env-prod-values.yaml \
  --set grafana.adminPassword=newpass
```

### Upgrade Strategies

```bash
# Upgrade to a new chart version
helm upgrade prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --version 94.5.0 \
  --values values-prometheus.yaml \
  --wait

# Upgrade only if installed, install if not
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  --values values-prometheus.yaml

# Diff before upgrading (requires helm-diff plugin)
helm plugin install https://github.com/databus23/helm-diff
helm diff upgrade prometheus prometheus-community/kube-prometheus-stack \
  --values values-prometheus.yaml -n monitoring

# Rollback to previous revision
helm history prometheus -n monitoring
helm rollback prometheus 2 -n monitoring  # Roll back to revision 2
```

### Helm Release Secrets

Helm stores each release revision as a Kubernetes Secret in the release namespace:

```bash
# View release secrets
kubectl get secrets -n monitoring -l owner=helm

# The most recent release is the current state.
# The release is base64-encoded twice (Secret data + Helm's own encoding), then gzipped.
kubectl get secret sh.helm.release.v1.prometheus.v3 -n monitoring \
  -o jsonpath='{.data.release}' | base64 -d | base64 -d | gzip -d | jq . | less
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Private Chart Repositories

```bash
# HTTP basic auth
helm repo add myrepo https://charts.company.internal \
  --username ci-user \
  --password "$(cat /run/secrets/helm-token)"

# TLS client certificate
helm repo add myrepo https://charts.company.internal \
  --cert-file ./client.crt \
  --key-file  ./client.key \
  --ca-file   ./ca.crt

# Skip TLS verification (dev only)
helm repo add myrepo https://charts.company.internal \
  --insecure-skip-tls-verify

# Update after adding
helm repo update
helm search repo myrepo/
```

### Private Repo in HelmChart CRD

For private repos with basic auth, store credentials in a Secret:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: helm-repo-credentials
  namespace: kube-system
type: Opaque
stringData:
  username: "ci-user"
  password: "my-token"
---
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: my-private-app
  namespace: kube-system
spec:
  repo: https://charts.company.internal
  chart: my-app
  version: "1.2.0"
  targetNamespace: apps
  authSecret:
    name: helm-repo-credentials
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## OCI Chart Registries

Helm 3.8+ supports OCI (Open Container Initiative) registries. Charts are stored as OCI artifacts alongside container images — in GitHub Container Registry (GHCR), Docker Hub, AWS ECR, and others.

```bash
# Log in to the OCI registry
cat ~/.github-token | helm registry login ghcr.io \
  --username your-github-user \
  --password-stdin

# Pull and install in one step (no repo add needed)
helm install my-app oci://ghcr.io/myorg/charts/myapp --version 1.2.3

# Pull chart locally for inspection
helm pull oci://ghcr.io/myorg/charts/myapp --version 1.2.3
ls myapp-1.2.3.tgz

# Push your chart to OCI registry
helm package ./my-chart/            # Creates my-chart-1.0.0.tgz
helm push my-chart-1.0.0.tgz oci://ghcr.io/myorg/charts

# Show available versions (OCI doesn't support helm search — use registry API)
```

### OCI Chart in HelmChart CRD

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: my-oci-app
  namespace: kube-system
spec:
  # Use 'chart' instead of 'repo' + 'chart' for OCI
  chart: oci://ghcr.io/myorg/charts/myapp
  version: "1.2.3"
  targetNamespace: apps
  createNamespace: true
  valuesContent: |-
    replicaCount: 2
    image:
      tag: "1.2.3"
```

```mermaid
sequenceDiagram
    participant HC as "Helm Controller"
    participant J as "helm-install Job"
    participant REG as "OCI Registry<br/>(ghcr.io)"
    participant K8s as "Kubernetes API"

    HC->>J: "Create Job with chart=oci://..."
    J->>REG: "helm pull oci://ghcr.io/myorg/charts/myapp:1.2.3"
    REG-->>J: "Chart tarball"
    J->>J: "helm upgrade --install (from local tgz)"
    J->>K8s: "Apply manifests"
    J-->>HC: "Job complete"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm and GitOps

In a full GitOps setup, you don't run `helm install` manually — a GitOps controller watches your Git repository and reconciles the cluster state. The two main options are:

**Flux HelmRelease** (Module 11):
```yaml
# Flux watches this HelmRelease in Git and reconciles it
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: my-app
  namespace: apps
spec:
  interval: 5m            # Reconcile every 5 minutes
  chart:
    spec:
      chart: my-app
      version: ">=1.0.0 <2.0.0"  # SemVer range
      sourceRef:
        kind: HelmRepository
        name: myrepo
  values:
    replicaCount: 3
  upgrade:
    remediation:
      retries: 3
```

**ArgoCD Application** (Module 11):
```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: my-app
spec:
  source:
    repoURL: https://stefanprodan.github.io/podinfo
    chart: podinfo
    targetRevision: "6.17.0"
    helm:
      values: |
        replicaCount: 3
  destination:
    server: https://kubernetes.default.svc
    namespace: apps
```

```mermaid
flowchart TD
    GIT["Git Repository<br/>(HelmRelease / Application YAML)"]
    FLUX["Flux / ArgoCD<br/>(GitOps Controller)"]
    HREG["Helm Chart Registry"]
    K8S["k3s Cluster"]

    GIT -->|"spec change detected"| FLUX
    FLUX -->|"fetch chart"| HREG
    HREG --> FLUX
    FLUX -->|"helm upgrade --install"| K8S
```

> **HelmChart CRD vs Flux HelmRelease:** The k3s `HelmChart` CRD is simpler and good for bootstrapping, but Flux's `HelmRelease` has more features: drift detection, automated image updates, dependency ordering, notifications, and better observability. Use `HelmChart` CRD for k3s built-ins and initial cluster bootstrap; use Flux for everything else in a production GitOps setup.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Troubleshooting Helm Releases in k3s

```mermaid
flowchart TD
    FAIL(["Helm install failed"])
    Q1{"Is a Job running<br/>or failed?"}
    Q2{"Does HelmChart<br/>have an error status?"}
    Q3{"Do release pods<br/>fail to start?"}
    Q4{"Is this a built-in<br/>chart override?"}

    A1["Check Job logs:<br/>kubectl logs job/helm-install-NAME -n kube-system"]
    A2["Check HelmChart status:<br/>kubectl describe helmchart NAME -n kube-system"]
    A3["Debug pod:<br/>kubectl describe pod / kubectl logs"]
    A4["Check HelmChartConfig merge:<br/>kubectl get helmchart -n kube-system -o yaml"]

    FAIL --> Q1
    Q1 -->|"Yes"| A1
    Q1 -->|"No"| Q2
    Q2 -->|"Yes"| A2
    Q2 -->|"No"| Q3
    Q3 -->|"Yes"| A3
    Q3 -->|"No"| Q4
    Q4 --> A4
```

### Common Issues

**Job stuck in Pending:**
```bash
# Check if klipper-helm image can be pulled
kubectl describe job helm-install-myapp -n kube-system
# Look for image pull errors
```

**Helm release in failed state:**
```bash
helm history myapp -n target-namespace
helm rollback myapp 1 -n target-namespace   # Roll back to last good revision

# Force reinstall (destructive — deletes and reinstalls)
helm uninstall myapp -n target-namespace
helm install myapp repo/chart -n target-namespace
```

**HelmChartConfig values not applying:**
```bash
# Verify the name matches the HelmChart exactly
kubectl get helmchart -n kube-system
kubectl get helmchartconfig -n kube-system

# Check merged values in the running release
helm get values traefik -n kube-system
```

**CRD conflicts after upgrade:**
```bash
# Helm doesn't update CRDs by default
# Apply the chart's CRDs manually before upgrading:
helm show crds repo/chart | kubectl apply -f -
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

> **Bitnami catalog change (2025):** earlier editions of this lesson used `charts.bitnami.com/bitnami`. Bitnami's free versioned images moved to `docker.io/bitnamilegacy` (no updates) and maintained charts and images are now behind Bitnami Secure Images, so the examples use [podinfo](https://github.com/stefanprodan/podinfo) instead.

This lab deploys an application using all three methods (Helm CLI, HelmChart CRD, and `/server/manifests/`), then demonstrates the upgrade and rollback flow.

```bash
# ── Method 1: Helm CLI ──────────────────────────────────────────────
helm repo add podinfo https://stefanprodan.github.io/podinfo
helm repo update

# Install podinfo with custom values
helm install helm-demo podinfo/podinfo \
  --namespace helm-demo \
  --create-namespace \
  --set replicaCount=1 \
  --set service.type=NodePort \
  --wait

kubectl get all -n helm-demo
helm list -n helm-demo

# Upgrade: increase replicas
helm upgrade helm-demo podinfo/podinfo \
  --namespace helm-demo \
  --set replicaCount=3 \
  --set service.type=NodePort \
  --wait

helm history helm-demo -n helm-demo
# Roll back to revision 1
helm rollback helm-demo 1 -n helm-demo

# ── Method 2: HelmChart CRD ─────────────────────────────────────────
kubectl apply -f - <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: crd-demo-podinfo
  namespace: kube-system
spec:
  repo: https://stefanprodan.github.io/podinfo
  chart: podinfo
  version: "6.17.0"
  targetNamespace: crd-demo
  createNamespace: true
  valuesContent: |-
    replicaCount: 1
    service:
      type: NodePort
EOF

# Watch the install Job
kubectl get jobs -n kube-system -w
kubectl get all -n crd-demo

# ── Method 3: server/manifests ──────────────────────────────────────
sudo tee /var/lib/rancher/k3s/server/manifests/manifest-demo.yaml <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: manifest-demo-podinfo
  namespace: kube-system
spec:
  repo: https://stefanprodan.github.io/podinfo
  chart: podinfo
  version: "6.17.0"
  targetNamespace: manifest-demo
  createNamespace: true
  valuesContent: |-
    replicaCount: 1
    service:
      type: NodePort
EOF

# k3s picks this up automatically — no kubectl needed
sleep 10
kubectl get all -n manifest-demo

# ── Modify via server/manifests ─────────────────────────────────────
sudo sed -i 's/replicaCount: 1/replicaCount: 2/' \
  /var/lib/rancher/k3s/server/manifests/manifest-demo.yaml
# Controller detects the file change and runs helm upgrade

# ── Cleanup ─────────────────────────────────────────────────────────
helm uninstall helm-demo -n helm-demo
kubectl delete helmchart crd-demo-podinfo -n kube-system
# Deleting the file does not remove anything, so also delete the HelmChart.
# The controller then uninstalls the release (helm uninstall would be undone).
sudo rm /var/lib/rancher/k3s/server/manifests/manifest-demo.yaml
kubectl delete helmchart manifest-demo-podinfo -n kube-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — Helm (HelmChart / HelmChartConfig)](https://docs.k3s.io/helm)
- [k3s — Auto-Deploying Manifests](https://docs.k3s.io/installation/packaged-components)
- [Helm Documentation](https://helm.sh/docs/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

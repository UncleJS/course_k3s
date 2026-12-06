# Helm Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Install Helm](#install-helm)
- [Repo Operations](#repo-operations)
- [Search](#search)
- [Install](#install)
- [Upgrade](#upgrade)
- [Rollback](#rollback)
- [Uninstall](#uninstall)
- [Inspect Release](#inspect-release)
- [Template / Lint / Package](#template--lint--package)
- [OCI Registries](#oci-registries)
- [--set Syntax Examples](#--set-syntax-examples)
- [Useful Flags Reference](#useful-flags-reference)
- [HelmChart CRD (k3s Built-in)](#helmchart-crd-k3s-built-in)

---

## Install Helm

```bash
# Script install (Linux/macOS)
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash

# Specific version (newer releases: https://github.com/helm/helm/releases)
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | DESIRED_VERSION=v4.3.2 bash

# Binary download
wget https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz
tar xzf helm-v4.3.2-linux-amd64.tar.gz
sudo mv linux-amd64/helm /usr/local/bin/helm

# Package managers
brew install helm           # macOS Homebrew
scoop install helm          # Windows Scoop
apt install helm            # Debian (after adding repo)

# Verify
helm version
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Repo Operations

| Command | Description |
|---------|-------------|
| `helm repo add <name> <url>` | Add a chart repository |
| `helm repo update` | Fetch latest chart info |
| `helm repo list` | List configured repos |
| `helm repo remove <name>` | Remove a repo |
| `helm repo index ./charts/` | Generate repo index |

```bash
# Common repos (the old `stable` repo is archived/deprecated — omitted)
helm repo add podinfo https://stefanprodan.github.io/podinfo
helm repo add cert-manager https://charts.jetstack.io
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo add longhorn https://charts.longhorn.io
helm repo add argo https://argoproj.github.io/argo-helm
helm repo add flux2 https://fluxcd-community.github.io/helm-charts
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Search

| Command | Description |
|---------|-------------|
| `helm search repo <keyword>` | Search configured repos |
| `helm search hub <keyword>` | Search Artifact Hub |
| `helm search repo podinfo --versions` | List all available versions |
| `helm show chart <repo>/<chart>` | Show chart metadata |
| `helm show values <repo>/<chart>` | Show default values |
| `helm show readme <repo>/<chart>` | Show README |
| `helm show all <repo>/<chart>` | Show everything |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Install

```bash
# Basic install
helm install <release> <chart>
helm install my-podinfo podinfo/podinfo

# Install in namespace (creates ns if it doesn't exist)
helm install my-podinfo podinfo/podinfo -n demo --create-namespace

# Install specific version
helm install my-podinfo podinfo/podinfo --version 6.17.0

# Install with values file
helm install my-podinfo podinfo/podinfo -f values.yaml

# Install with --set overrides
helm install my-podinfo podinfo/podinfo \
  --set replicaCount=2 \
  --set service.type=ClusterIP

# Install from local directory
helm install my-app ./my-chart/

# Dry run (server-side validation)
helm install my-podinfo podinfo/podinfo --dry-run --debug

# Wait until all pods are ready
helm install my-podinfo podinfo/podinfo --wait --timeout=5m

# Atomic (rollback on failure)
helm install my-podinfo podinfo/podinfo --rollback-on-failure --timeout=5m
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Upgrade

```bash
# Basic upgrade
helm upgrade <release> <chart>
helm upgrade my-podinfo podinfo/podinfo

# Upgrade or install (upsert)
helm upgrade --install my-podinfo podinfo/podinfo

# Upgrade with values file
helm upgrade my-podinfo podinfo/podinfo -f values.yaml

# Upgrade with specific version
helm upgrade my-podinfo podinfo/podinfo --version 6.17.0

# Reuse existing values + override
helm upgrade my-podinfo podinfo/podinfo --reuse-values --set replicaCount=3

# Force resource replacement
helm upgrade my-podinfo podinfo/podinfo --force-replace   # named --force in Helm 3

# Cleanup failed upgrade resources
helm upgrade my-podinfo podinfo/podinfo --cleanup-on-fail
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Rollback

```bash
# Rollback to previous revision
helm rollback <release>
helm rollback my-podinfo

# Rollback to specific revision
helm rollback my-podinfo 3

# Rollback with wait
helm rollback my-podinfo --wait

# View history before rollback
helm history my-podinfo
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Uninstall

```bash
# Uninstall release (removes all resources)
helm uninstall <release>
helm uninstall my-podinfo

# Keep history for rollback
helm uninstall my-podinfo --keep-history

# Uninstall from specific namespace
helm uninstall my-podinfo -n ingress
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Inspect Release

| Command | Description |
|---------|-------------|
| `helm list` | List releases in current namespace |
| `helm list -A` | List all releases across namespaces |
| `helm list --failed` | List failed releases |
| `helm status <release>` | Release status and info |
| `helm get values <release>` | Values used in release |
| `helm get values <release> --all` | All values (including defaults) |
| `helm get manifest <release>` | Rendered Kubernetes manifests |
| `helm get hooks <release>` | Release hooks |
| `helm get notes <release>` | Post-install notes |
| `helm history <release>` | Revision history |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Template / Lint / Package

```bash
# Render templates locally (no cluster needed)
helm template my-release ./my-chart/
helm template my-release ./my-chart/ -f values.yaml
helm template my-release ./my-chart/ --set key=val

# Render specific template file
helm template my-release ./my-chart/ -s templates/deployment.yaml

# Lint chart for issues
helm lint ./my-chart/
helm lint ./my-chart/ -f values.yaml --strict

# Package chart into .tgz
helm package ./my-chart/
helm package ./my-chart/ --version 1.2.3 --app-version 2.0.0

# Create new chart scaffold
helm create my-chart
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## OCI Registries

```bash
# Login to OCI registry
helm registry login registry.example.com -u user --password-stdin   # read the password from stdin

# Pull chart from OCI
helm pull oci://registry.example.com/charts/my-chart --version 1.0.0

# Push chart to OCI
helm push my-chart-1.0.0.tgz oci://registry.example.com/charts

# Install from OCI directly
helm install my-release oci://registry.example.com/charts/my-chart --version 1.0.0

# Show chart info from OCI
helm show chart oci://registry.example.com/charts/my-chart --version 1.0.0

# Logout
helm registry logout registry.example.com
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## --set Syntax Examples

| Syntax | YAML Equivalent |
|--------|----------------|
| `--set key=val` | `key: val` |
| `--set a.b=val` | `a: {b: val}` |
| `--set arr[0]=a` | `arr: [a]` |
| `--set arr[0]=a,arr[1]=b` | `arr: [a, b]` |
| `--set "key=v1\,v2"` | `key: "v1,v2"` |
| `--set key={a,b,c}` | `key: [a, b, c]` |
| `--set-string num=42` | Force string type |
| `--set-file key=./file.txt` | Read value from file |
| `--set-json key='{"a":1}'` | Parse as JSON |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Useful Flags Reference

| Flag | Description |
|------|-------------|
| `--dry-run` | Simulate install/upgrade (client-side by default; `--dry-run=server` checks against the cluster) |
| `--debug` | Verbose output |
| `--wait` | Wait for pods to be ready |
| `--timeout <dur>` | Timeout for --wait (default 5m0s) |
| `--rollback-on-failure` | Rollback on failure + implies --wait (Helm 3 called it `--atomic`) |
| `--cleanup-on-fail` | Delete new resources on upgrade failure |
| `--force-replace` | Replace resources instead of patching (may cause downtime); named `--force` in Helm 3 |
| `--reset-values` | Use only new chart defaults on upgrade |
| `--reuse-values` | Reuse last release values on upgrade |
| `--render-subchart-notes` | Show subchart notes |
| `--no-hooks` | Skip chart hooks |
| `--generate-name` | Auto-generate release name |
| `-n, --namespace` | Target namespace |
| `--create-namespace` | Create namespace if not present |
| `--kube-context` | Use specific kubeconfig context |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## HelmChart CRD (k3s Built-in)

k3s includes a `HelmChart` CRD that auto-deploys Helm charts via manifests in `/var/lib/rancher/k3s/server/manifests/`.

```yaml
# /var/lib/rancher/k3s/server/manifests/cert-manager.yaml
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: cert-manager
  namespace: kube-system
spec:
  repo: https://charts.jetstack.io
  chart: cert-manager
  version: v1.21.3
  targetNamespace: cert-manager
  createNamespace: true
  valuesContent: |-
    crds:
      enabled: true
    replicaCount: 1
```

```yaml
# HelmChartConfig — override values separately
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: cert-manager
  namespace: kube-system
spec:
  valuesContent: |-
    replicaCount: 2
    resources:
      limits:
        memory: 256Mi
```

| Field | Description |
|-------|-------------|
| `spec.repo` | Helm repo URL |
| `spec.chart` | Chart name |
| `spec.version` | Chart version |
| `spec.targetNamespace` | Deployment namespace |
| `spec.createNamespace` | Create namespace if missing |
| `spec.valuesContent` | Inline YAML values |
| `spec.set` | Key/value overrides map |
| `spec.jobImage` | Image for helm job pod |
| `spec.helmVersion` | `v3` (default) |
| `spec.authSecret` | Secret for private repos |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

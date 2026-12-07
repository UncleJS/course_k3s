# Helm Basics
> Module 08 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What is Helm?](#what-is-helm)
- [Core Concepts](#core-concepts)
- [Helm Chart Structure](#helm-chart-structure)
- [Installing Helm](#installing-helm)
- [Helm Repositories](#helm-repositories)
- [Finding Charts](#finding-charts)
- [Installing a Chart](#installing-a-chart)
- [Inspecting Releases](#inspecting-releases)
- [Upgrading and Rolling Back](#upgrading-and-rolling-back)
- [Helm Install Sequence](#helm-install-sequence)
- [Uninstalling Releases](#uninstalling-releases)
- [Helm Values](#helm-values)
  - [Inspecting Default Values](#inspecting-default-values)
  - [Creating a Values Override File](#creating-a-values-override-file)
  - [`--set` Syntax Quick Reference](#--set-syntax-quick-reference)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Helm is the package manager for Kubernetes. Instead of managing dozens of individual YAML files, you install, upgrade, and roll back entire applications with single commands. This lesson covers the fundamentals of Helm — repositories, charts, releases, and values.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What is Helm?

```mermaid
graph LR
    CR["Chart Repository artifacthub.io"] -->|helm pull| LC[Local Chart]
    LC -->|helm install| R[Release in Kubernetes]
    R -->|helm upgrade| R
    R -->|helm rollback| R
    R -->|helm uninstall| D[Deleted]
```

Helm is:
- A **CLI tool** (`helm`) that talks to the Kubernetes API
- A **chart format** — a package of Kubernetes manifests + templates
- A **release manager** — tracks what version of a chart is installed where

Since Helm 3 (and in Helm 4, the current version), Helm runs entirely client-side — no Tiller server needed.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Core Concepts

| Concept | Description |
|---------|-------------|
| **Chart** | A package containing templates + default values |
| **Repository** | A collection of charts (like a package registry) |
| **Release** | A specific installation of a chart in a cluster |
| **Values** | Configuration that customises a chart installation |
| **Revision** | A numbered snapshot of a release (for rollback) |
| **Template** | A Go-template YAML file that renders to Kubernetes manifests |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm Chart Structure

A Helm chart is a directory tree with a specific layout. Every file has a defined role, and Helm processes them in a specific order during rendering:

```mermaid
flowchart TD
    ROOT["mychart/"]

    ROOT --> CY["Chart.yaml<br/>(name, version, appVersion,<br/>description, dependencies)"]
    ROOT --> VY["values.yaml<br/>(default configuration<br/>for all templates)"]
    ROOT --> CHARTS["charts/<br/>(downloaded sub-chart .tgz files<br/>from helm dependency update)"]
    ROOT --> TMPL["templates/"]
    ROOT --> IGNORE[".helmignore<br/>(exclude files from package)"]

    TMPL --> DEP["deployment.yaml"]
    TMPL --> SVC["service.yaml"]
    TMPL --> ING["ingress.yaml"]
    TMPL --> CM["configmap.yaml"]
    TMPL --> HPA["hpa.yaml"]
    TMPL --> SA["serviceaccount.yaml"]
    TMPL --> HLP["_helpers.tpl<br/>(named template definitions<br/>— not rendered directly)"]
    TMPL --> NOTES["NOTES.txt<br/>(post-install message<br/>— printed to stdout)"]

    style ROOT fill:#6366f1,color:#fff
    style CY fill:#f59e0b,color:#fff
    style VY fill:#f59e0b,color:#fff
    style HLP fill:#22c55e,color:#fff
    style NOTES fill:#22c55e,color:#fff
```

Files whose names begin with `_` (like `_helpers.tpl`) are never rendered directly as Kubernetes manifests. They serve as a library of named templates that other templates can call via `{{ include "chart.name" . }}`. The `NOTES.txt` file is special — it is rendered and printed to the terminal after a successful `helm install` or `helm upgrade`, giving users connection instructions and next steps.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Helm

```bash
# Both methods are skipped if helm is already installed, so only the first one
# that runs installs it. Pinned; newer releases: https://github.com/helm/helm/releases

# Method 1: Official install script, pinned (the script checks the checksum)
command -v helm >/dev/null ||
  curl -fsSL https://raw.githubusercontent.com/helm/helm/v4.3.2/scripts/get-helm-4 | DESIRED_VERSION=v4.3.2 bash

# Method 2: Manual binary install from the release tarball, checked against
# its published checksum, in a temporary folder
command -v helm >/dev/null || ( cd "$(mktemp -d)" &&
  curl -fsSLO https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz &&
  curl -fsSLO https://get.helm.sh/helm-v4.3.2-linux-amd64.tar.gz.sha256sum &&
  sha256sum -c helm-v4.3.2-linux-amd64.tar.gz.sha256sum &&
  tar xzf helm-v4.3.2-linux-amd64.tar.gz linux-amd64/helm &&
  sudo install -m 755 linux-amd64/helm /usr/local/bin/helm )

# Verify
helm version
# version.BuildInfo{Version:"v4.3.2", ...}
```

> **Helm 3 vs Helm 4:** Helm 4 is the current major version. Charts with `apiVersion: v2` (everything in this course) keep working, and day-to-day commands such as `install`, `upgrade` and `rollback` look the same. The main differences are under the hood: Helm 4 applies manifests with Kubernetes server-side apply by default for new releases, and its plugin system was reworked, so check that any third-party plugins you rely on support Helm 4. Helm 3 (v3.22.x) is still patched if you need it; use the `get-helm-3` script for that. See the [Helm 4 overview](https://helm.sh/docs/overview/) for the full list of changes.

Helm uses your current kubeconfig context:
```bash
# Helm uses the same cluster as kubectl
kubectl config current-context
helm list --all-namespaces
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm Repositories

```bash
# Add popular repositories
# (the old `stable` repo at charts.helm.sh/stable is archived/deprecated — don't use it)
helm repo add podinfo      https://stefanprodan.github.io/podinfo
helm repo add jetstack     https://charts.jetstack.io
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts   # the name later lessons use

# Update all repositories (like apt update)
helm repo update

# List configured repositories
helm repo list

# Remove a repository (shown commented out: the rest of this module uses podinfo)
# helm repo remove podinfo
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

> **Bitnami catalog change (2025):** Bitnami used to be the go-to source for example charts (`charts.bitnami.com/bitnami`). Since 2025 the free versioned images moved to `docker.io/bitnamilegacy` and no longer receive updates, and maintained charts and images sit behind Bitnami Secure Images. This course therefore uses [podinfo](https://github.com/stefanprodan/podinfo), a small web app with a well-maintained chart, for all examples.

---

## Finding Charts

```bash
# Search Artifact Hub (the central chart registry)
helm search hub nginx
helm search hub wordpress --max-col-width=50

# Search a specific repo you've added
helm search repo podinfo/podinfo
helm search repo podinfo --versions   # show all versions

# Get chart information before installing
helm show chart podinfo/podinfo
helm show values podinfo/podinfo        # show all configurable values
helm show readme podinfo/podinfo
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing a Chart

The blocks below are **alternative forms of the same install: choose ONE** to run. They all use the release name `my-podinfo`, so a second `helm install my-podinfo` in the same namespace fails with `cannot re-use a name that is still in use`. To try another form, first run `helm uninstall my-podinfo` (add `-n web` for the namespaced one). The basic install runs as pasted; the other forms are commented out, so remove the `#` from the one you want to try.

Basic install (choose ONE). Release name `my-podinfo`; use `--generate-name` for a random name:

```bash
helm install my-podinfo podinfo/podinfo
```

In a specific namespace, created if needed (choose ONE):

```bash
# helm install my-podinfo podinfo/podinfo \
#   --namespace web \
#   --create-namespace
```

A specific chart version (choose ONE):

```bash
# helm install my-podinfo podinfo/podinfo \
#   --version 6.17.0
```

Custom values via `--set` (choose ONE):

```bash
# helm install my-podinfo podinfo/podinfo \
#   --set service.type=NodePort \
#   --set replicaCount=3
```

Custom values from a file (choose ONE). The block writes a small values file first; [Helm Values](#helm-values) explains the format:

```bash
cat > my-values.yaml <<'EOF'
replicaCount: 2
EOF
# helm install my-podinfo podinfo/podinfo \
#   --values my-values.yaml
```

A dry-run is safe to run at any time, because it only previews the manifests and installs nothing:

```bash
helm install my-podinfo podinfo/podinfo \
  --dry-run --debug | head -100
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Inspecting Releases

```bash
# List all releases
helm list
helm list --all-namespaces

# Show release details
helm status my-podinfo

# Show computed values for a release
helm get values my-podinfo
helm get values my-podinfo --all     # includes defaults

# Show rendered manifests for a release
helm get manifest my-podinfo

# Show all info (values + manifest + hooks)
helm get all my-podinfo

# Show release history
helm history my-podinfo
# REVISION   STATUS     CHART           APP VERSION
# 1          superseded podinfo-6.17.0    6.17.0
# 2          deployed   podinfo-6.17.0    6.17.0
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrading and Rolling Back

```bash
# The values-file examples below need my-values.yaml; create it if you skipped that install form
[ -f my-values.yaml ] || echo "replicaCount: 2" > my-values.yaml

# Upgrade with new values
helm upgrade my-podinfo podinfo/podinfo \
  --set replicaCount=5

# Upgrade to a new chart version
helm upgrade my-podinfo podinfo/podinfo \
  --version 6.17.0

# Upgrade with a values file
helm upgrade my-podinfo podinfo/podinfo \
  --values my-values.yaml

# Upgrade, install if not present (upsert)
helm upgrade --install my-podinfo podinfo/podinfo \
  --namespace web --create-namespace \
  --values my-values.yaml

# Roll back to previous revision
helm rollback my-podinfo

# Roll back to a specific revision
helm rollback my-podinfo 1
```

```mermaid
stateDiagram-v2
    [*] --> Revision1 : helm install
    Revision1 --> Revision2 : helm upgrade
    Revision2 --> Revision3 : helm upgrade
    Revision3 --> Revision2 : helm rollback
    Revision2 --> [*] : helm uninstall
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm Install Sequence

When you run `helm install`, Helm executes several steps before any Kubernetes resources are created. Understanding the sequence helps you debug failed installs and understand what the `--dry-run` flag skips:

```mermaid
sequenceDiagram
    participant U as "User"
    participant H as "Helm CLI"
    participant CR as "Chart + values.yaml"
    participant OV as "User --values / --set"
    participant TE as "Go Template Engine"
    participant KA as "Kubernetes API"
    participant SEC as "Secret (release store)"

    U->>H: helm install my-release podinfo/podinfo --values my-values.yaml
    H->>CR: Load chart (download from repo if needed)
    H->>OV: Merge user values over chart defaults
    Note over H,OV: Merge order: chart defaults<br/>→ values file → --set flags
    H->>TE: Render all templates with merged values
    TE-->>H: Rendered YAML manifests
    H->>H: Validate rendered YAML (schema check)
    H->>KA: POST/PUT rendered manifests via kubectl apply logic
    KA-->>H: Resources created OK
    H->>SEC: Store release metadata as Secret<br/>(sh.helm.release.v1.my-release.v1)
    SEC-->>H: Release recorded (revision 1)
    H-->>U: STATUS: deployed<br/>NOTES printed to terminal
```

Helm stores each release as a Kubernetes `Secret` in the same namespace as the release. This is how `helm rollback` works — it reads the previous revision's Secret and re-applies the manifest stored in it (no re-rendering). The Secret is also why `helm list` works from any machine with cluster access, without needing local state.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstalling Releases

```bash
# Uninstall (removes all Kubernetes resources)
helm uninstall my-podinfo

# Alternative: keep history for potential rollback tracking
# helm uninstall my-podinfo --keep-history

# Uninstall from a specific namespace
helm uninstall my-podinfo --namespace web
```

> `helm uninstall` removes all Kubernetes objects the chart's templates created, including PersistentVolumeClaims that a template renders directly. Two kinds of resources survive: anything annotated `helm.sh/resource-policy: keep`, and the PVCs that a StatefulSet creates from its `volumeClaimTemplates` (Helm never owned those). Check `helm show values <chart>` for options such as `persistence.keep` before you uninstall a chart that holds data.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Helm Values

Values are the configuration layer on top of a chart. They flow:

```mermaid
flowchart TD
    D["Chart's values.yaml<br/>(defaults)"] -->|"overridden by"| F["User's --values file"]
    F -->|"overridden by"| S["--set flags"]
```

### Inspecting Default Values
```bash
helm show values podinfo/podinfo > podinfo-defaults.yaml
```

### Creating a Values Override File
```yaml
# my-values.yaml
replicaCount: 3

service:
  type: NodePort
  nodePort: 30898

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 256Mi

ingress:
  enabled: true
  className: traefik
  hosts:
    - host: myapp.example.com
      paths:
        - path: /
          pathType: ImplementationSpecific
```

### `--set` Syntax Quick Reference

**Explanation only:** `chart/name` is a placeholder for a real chart.

```text
# --set key=value                  simple value
# --set 'a.b.c=value'              nested: a.b.c
# --set 'list[0]=a'                list index (quoted so the shell does not glob it)
# --set 'list={a,b,c}'             whole list
# --set "key=value with spaces"    quoted values
helm install app chart/name \
  --set key=value \
  --set 'a.b.c=value' \
  --set 'list[0]=a' \
  --set 'list={a,b,c}' \
  --set "key=value with spaces"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
# Add the podinfo repo
helm repo add podinfo https://stefanprodan.github.io/podinfo
helm repo update

# A small values file (see "Helm Values" above for what each key does)
cat > my-values.yaml <<'EOF'
replicaCount: 2
EOF

# Inspect the podinfo chart
helm show values podinfo/podinfo | head -50

# Install with override values (upgrade --install: safe to run again)
helm upgrade --install podinfo-demo podinfo/podinfo \
  --namespace helm-demo \
  --create-namespace \
  --values my-values.yaml

# Check the release
helm status podinfo-demo -n helm-demo
kubectl get all -n helm-demo

# Upgrade with changed replicas
helm upgrade podinfo-demo podinfo/podinfo \
  --namespace helm-demo \
  --values my-values.yaml \
  --set replicaCount=3

# View history and rollback
helm history podinfo-demo -n helm-demo
helm rollback podinfo-demo 1 -n helm-demo

# Clean up, including the files and the web namespace from the lesson
helm uninstall podinfo-demo -n helm-demo
kubectl delete namespace helm-demo web --ignore-not-found
rm -f my-values.yaml podinfo-defaults.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Helm Documentation](https://helm.sh/docs/)
- [Helm — Using Helm (quickstart)](https://helm.sh/docs/intro/using_helm/)
- [Artifact Hub (chart registry)](https://artifacthub.io/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

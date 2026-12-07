# Flux Install and Setup
> Module 11 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Flux v2 Architecture](#flux-v2-architecture)
  - [Controllers explained](#controllers-explained)
- [Flux Component CRD Map](#flux-component-crd-map)
- [Bootstrap Sequence](#bootstrap-sequence)
- [GitRepository to Kustomization Chain](#gitrepository-to-kustomization-chain)
- [Installing the Flux CLI](#installing-the-flux-cli)
  - [Linux / macOS](#linux--macos)
  - [Using Homebrew (macOS)](#using-homebrew-macos)
  - [Using asdf](#using-asdf)
  - [Pre-flight check](#pre-flight-check)
- [Bootstrapping with GitHub](#bootstrapping-with-github)
  - [Prerequisites](#prerequisites)
  - [Create the PAT](#create-the-pat)
  - [Bootstrap](#bootstrap)
  - [What bootstrap does](#what-bootstrap-does)
  - [Verify bootstrap](#verify-bootstrap)
- [Bootstrapping with GitLab](#bootstrapping-with-gitlab)
- [GitRepository and Kustomization Sources](#gitrepository-and-kustomization-sources)
  - [GitRepository](#gitrepository)
  - [Kustomization](#kustomization)
  - [HelmRepository + HelmRelease](#helmrepository--helmrelease)
- [Watching for Changes](#watching-for-changes)
  - [Polling (default)](#polling-default)
  - [Webhook-triggered reconciliation (needs a public endpoint)](#webhook-triggered-reconciliation-needs-a-public-endpoint)
- [Useful Flux CLI Commands](#useful-flux-cli-commands)
  - [Viewing status](#viewing-status)
  - [Triggering reconciliation](#triggering-reconciliation)
  - [Viewing logs](#viewing-logs)
  - [Suspending and resuming](#suspending-and-resuming)
  - [Debugging](#debugging)
  - [Uninstalling Flux](#uninstalling-flux)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Flux v2 is a set of CNCF-graduated GitOps controllers for Kubernetes. Unlike Flux v1 (a monolithic daemon), Flux v2 is composed of independent, composable controllers — each managing a specific aspect of the GitOps pipeline.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Flux v2 Architecture

```mermaid
graph TD
    subgraph "Source Layer"
        GR["GitRepository<br/>git clone + watch"]
        HR_SRC["HelmRepository<br/>fetch index.yaml"]
        OCIRepo["OCIRepository<br/>fetch OCI artifact"]
        Bucket["Bucket<br/>S3 / GCS source"]
    end

    subgraph "Flux Controllers"
        SC["source-controller<br/>fetches + archives sources"]
        KC["kustomize-controller<br/>applies Kustomizations"]
        HC["helm-controller<br/>manages HelmReleases"]
        NC["notification-controller<br/>sends alerts + receives webhooks"]
        IC["image-reflector-controller<br/>scans container registries"]
        IAC["image-automation-controller<br/>commits image tag updates"]
    end

    subgraph "Applied to Cluster"
        K8S["Kubernetes Resources"]
        HR_REL["Helm Releases"]
    end

    GR --> SC
    HR_SRC --> SC
    OCIRepo --> SC
    Bucket --> SC

    SC -->|artifact| KC
    SC -->|artifact| HC

    KC -->|"kubectl apply"| K8S
    HC -->|"helm upgrade --install"| HR_REL

    NC -->|"webhook trigger"| SC
    IC -->|"image tags"| IAC
    IAC -->|"git commit"| GR

    style SC fill:#6366f1,color:#fff
    style KC fill:#6366f1,color:#fff
    style HC fill:#6366f1,color:#fff
    style NC fill:#6366f1,color:#fff
```

### Controllers explained

| Controller | API Group | Purpose |
|---|---|---|
| **source-controller** | `source.toolkit.fluxcd.io` | Fetches sources (Git repos, Helm repos, OCI) and makes them available as artifacts |
| **kustomize-controller** | `kustomize.toolkit.fluxcd.io` | Applies `Kustomization` objects — runs `kustomize build` then `kubectl apply` |
| **helm-controller** | `helm.toolkit.fluxcd.io` | Manages `HelmRelease` objects — runs `helm upgrade --install` |
| **notification-controller** | `notification.toolkit.fluxcd.io` | Sends alerts (Slack, GitHub status) and receives webhooks for immediate reconciliation |
| **image-reflector-controller** | `image.toolkit.fluxcd.io` | Scans container registries and reflects tag lists into `ImageRepository` objects |
| **image-automation-controller** | `image.toolkit.fluxcd.io` | Updates image tags in Git based on `ImagePolicy` rules |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Flux Component CRD Map

Each Flux controller owns a set of CRDs. Understanding which controller is responsible for which custom resource helps you know where to look when something goes wrong.

```mermaid
flowchart TD
    subgraph "source-controller"
        SC_CRDS["GitRepository<br/>HelmRepository<br/>OCIRepository<br/>Bucket<br/>HelmChart"]
    end

    subgraph "kustomize-controller"
        KC_CRDS["Kustomization"]
    end

    subgraph "helm-controller"
        HC_CRDS["HelmRelease"]
    end

    subgraph "notification-controller"
        NC_CRDS["Alert<br/>Provider<br/>Receiver"]
    end

    subgraph "image-reflector-controller"
        IC_CRDS["ImageRepository<br/>ImagePolicy"]
    end

    subgraph "image-automation-controller"
        IAC_CRDS["ImageUpdateAutomation"]
    end

    SC_CRDS -->|"produces artifacts consumed by"| KC_CRDS
    SC_CRDS -->|"produces artifacts consumed by"| HC_CRDS
    IC_CRDS -->|"feeds policies into"| IAC_CRDS
    IAC_CRDS -->|"commits tag updates,<br/>triggers"| SC_CRDS
    NC_CRDS -->|"webhook triggers"| SC_CRDS

    style SC_CRDS fill:#6366f1,color:#fff
    style KC_CRDS fill:#0f766e,color:#fff
    style HC_CRDS fill:#0f766e,color:#fff
    style NC_CRDS fill:#7c3aed,color:#fff
    style IC_CRDS fill:#b45309,color:#fff
    style IAC_CRDS fill:#b45309,color:#fff
```

When debugging Flux issues, match the failing resource type to its controller using this map, then check the logs for that resource kind with `flux logs --kind=<Kind>` (for example `flux logs --kind=Kustomization --name=my-app`).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bootstrap Sequence

The `flux bootstrap` command does considerably more than a simple `kubectl apply`. Understanding the full sequence makes it much easier to diagnose failures and reason about what is in your cluster after bootstrap completes.

```mermaid
sequenceDiagram
    participant CLI as "flux CLI<br/>(local machine)"
    participant GH as "GitHub API"
    participant REPO as "Git Repository"
    participant K8S as "k3s API Server"
    participant FC as "Flux Controllers<br/>(flux-system ns)"

    CLI->>GH: Create repo if not exists (PAT auth)
    GH-->>CLI: Repo URL confirmed

    CLI->>K8S: Install Flux CRDs
    K8S-->>CLI: CRDs ready

    CLI->>K8S: Deploy Flux controllers<br/>(source, kustomize, helm, notification)
    K8S-->>CLI: Controllers Running

    CLI->>CLI: Generate deploy key (SSH keypair)
    CLI->>GH: Register SSH deploy key on repository
    GH-->>CLI: Deploy key accepted

    CLI->>REPO: Commit Flux manifests to<br/>clusters/my-cluster/flux-system/
    REPO-->>CLI: Push confirmed

    Note over FC,REPO: Flux controllers now self-manage
    FC->>REPO: GitRepository polls every interval
    REPO-->>FC: Returns latest commit SHA

    FC->>FC: source-controller archives repo
    FC->>FC: kustomize-controller applies<br/>clusters/my-cluster/ path

    FC->>K8S: kubectl apply (idempotent)
    K8S-->>FC: Resources reconciled
```

This is why `flux bootstrap` is idempotent — if you run it twice, it simply re-applies the same manifests. If the deploy key already exists and the controllers are running, bootstrap becomes a no-op.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## GitRepository to Kustomization Chain

Once bootstrapped, every application you add to the cluster follows the same reconciliation chain. The diagram below traces a single manifest change from Git commit to running Pod.

```mermaid
graph LR
    GIT[("Git Repo<br/>(GitHub)")]
    GR["GitRepository CR<br/>polls every interval"]
    ART[("Artifact archive<br/>(tar.gz in source-controller)")]
    KZ["Kustomization CR<br/>path: ./deploy/production"]
    KB["kustomize build<br/>(runs in memory)"]
    KA["kubectl apply<br/>(server-side apply)"]
    DEP["Deployment / Service /<br/>ConfigMap in cluster"]
    HC_CHECK["Health check<br/>deployment.status.availableReplicas"]
    READY{{"All healthy?"}}
    SYNC_OK["Kustomization<br/>status: Ready=True"]
    SYNC_FAIL["Kustomization<br/>status: Ready=False"]

    GIT -->|"new commit detected"| GR
    GR -->|"clone + archive"| ART
    ART -->|"sourceRef"| KZ
    KZ -->|"extract + build"| KB
    KB -->|"apply manifests"| KA
    KA -->|"creates/updates"| DEP
    DEP -->|"checked by"| HC_CHECK
    HC_CHECK --> READY
    READY -->|"yes"| SYNC_OK
    READY -->|"no (timeout)"| SYNC_FAIL

    style GIT fill:#24292e,color:#fff
    style SYNC_OK fill:#16a34a,color:#fff
    style SYNC_FAIL fill:#dc2626,color:#fff
```

The key insight: `source-controller` and `kustomize-controller` are decoupled. A `Kustomization` references a `GitRepository` by name — you can have many `Kustomization` objects all pointing at the same `GitRepository` source, applying different paths with different intervals and target namespaces.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing the Flux CLI

The Flux CLI (`flux`) is used to bootstrap Flux into your cluster and interact with it.

### Linux / macOS

```bash
# Release tarball, pinned to a version and checked against the release
# checksums (find newer ones at https://github.com/fluxcd/flux2/releases)
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_linux_amd64.tar.gz &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_checksums.txt &&
  grep ' flux_2.10.1_linux_amd64.tar.gz$' flux_2.10.1_checksums.txt | sha256sum -c - &&
  tar xzf flux_2.10.1_linux_amd64.tar.gz flux &&
  sudo install -m 755 flux /usr/local/bin/flux )

# Verify
flux --version
# flux version 2.10.1
```

### Using Homebrew (macOS)

```bash
brew install fluxcd/tap/flux
```

### Using asdf

```bash
asdf plugin add flux2 https://github.com/tableflip/asdf-flux2
asdf install flux2 2.10.1
asdf set -u flux2 2.10.1
```

### Pre-flight check

Before bootstrapping, verify your cluster meets requirements:

```bash
flux check --pre
# ► checking prerequisites
# ✔ Kubernetes 1.37.3+k3s1 >=1.35.0-0
# ✔ prerequisites checks passed
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bootstrapping with GitHub

**Bootstrap** installs the Flux controllers into your cluster AND commits the Flux manifests to your Git repository. The cluster then manages itself from Git.

### Prerequisites

> **4 GB node:** Flux needs about 0.3-0.4 GB. If kube-prometheus-stack from Module 10 is still installed, uninstall it first, and don't install Argo CD (Lesson 03) while Flux is running: uninstall Flux at the end of this lesson (the teardown at the end of the [Lab](#lab)). See the sizing table in [Module 10, Fitting Modules 10-13 on one 4 GB node](../10_monitoring/01_prometheus_stack.md#fitting-modules-10-13-on-one-4-gb-node), and check `free -m` first (at least 1.5 GB available).

1. A GitHub repository (can be empty or existing).
2. A GitHub Personal Access Token (PAT) with `repo` scope.

### Create the PAT

```bash
# GitHub → Settings → Developer settings → Personal access tokens → Tokens (classic)
# Scopes required: repo (full control of private repositories)
export GITHUB_TOKEN="REPLACE_ME"     # your token, ghp_...
export GITHUB_USER="REPLACE_ME"      # your GitHub username
```

### Bootstrap

This needs the `flux` CLI from above. The block skips the bootstrap until both values above are set.

```bash
# --repository : repo name (created if it doesn't exist)
# --path       : where Flux commits its manifests
# --personal   : use a personal token (vs an org token)
# --token-auth : use HTTPS with the token (vs an SSH deploy key)
# --components-extra : also install the image automation controllers,
#                      needed for image updates in Lesson 04
if [ "${GITHUB_TOKEN:-REPLACE_ME}" = REPLACE_ME ] || [ "${GITHUB_USER:-REPLACE_ME}" = REPLACE_ME ]; then
  echo "Skipped: set GITHUB_TOKEN and GITHUB_USER first"
else
  flux bootstrap github \
    --owner="${GITHUB_USER}" \
    --repository=fleet-infra \
    --branch=main \
    --path=clusters/my-cluster \
    --personal \
    --token-auth \
    --components-extra=image-reflector-controller,image-automation-controller
fi
```

> **SSH alternative:** Omit `--token-auth` and Flux will generate an SSH deploy key and print the public key. Add it to the repository's deploy keys in GitHub settings.

### What bootstrap does

1. Creates the GitHub repository if it does not exist.
2. Installs Flux CRDs and controllers in the `flux-system` namespace.
3. Generates a `GitRepository` pointing at your repo.
4. Generates a `Kustomization` applying the `clusters/my-cluster/` path.
5. Commits all generated manifests to `clusters/my-cluster/flux-system/`.
6. Pushes to GitHub.
7. The cluster immediately reconciles — Flux is now self-managing.

### Verify bootstrap

```bash
# All Flux pods should be Running
kubectl get pods -n flux-system

# Check the GitRepository source
flux get sources git

# Check the Kustomization
flux get kustomizations
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bootstrapping with GitLab

> **Explanation only: don't run the blocks in this section.** The course uses GitHub; these show the GitLab equivalent with placeholder group, host and token.

```text
export GITLAB_TOKEN=glpat-xxxxxxxxxxxxxxxxxxxx

flux bootstrap gitlab \
  --owner=my-gitlab-group \
  --repository=fleet-infra \
  --branch=main \
  --path=clusters/my-cluster \
  --token-auth \
  --components-extra=image-reflector-controller,image-automation-controller
```

For self-hosted GitLab:

```text
# --hostname : self-hosted GitLab URL
# --ca-file  : path to a custom TLS CA (omit if GitLab uses a public CA)
flux bootstrap gitlab \
  --hostname=gitlab.example.com \
  --owner=my-group \
  --repository=fleet-infra \
  --branch=main \
  --path=clusters/my-cluster \
  --token-auth \
  --components-extra=image-reflector-controller,image-automation-controller \
  --ca-file=/path/to/ca.crt
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## GitRepository and Kustomization Sources

Once bootstrapped, you add your own application sources by creating Flux objects in the `clusters/my-cluster/` directory.

### GitRepository

Tells source-controller where to fetch code from:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: my-app
  namespace: flux-system
spec:
  interval: 1m          # poll Git every 1 minute
  url: https://github.com/my-org/my-app
  ref:
    branch: main
  # For private repos, reference a Secret:
  secretRef:
    name: my-app-git-credentials
```

The referenced Secret:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: my-app-git-credentials
  namespace: flux-system
type: Opaque
stringData:
  username: git
  password: ghp_xxxxxxxxxxxxxxxxxxxx   # GitHub PAT
```

### Kustomization

Tells kustomize-controller which path to apply from a source:

```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: my-app
  namespace: flux-system
spec:
  interval: 5m
  path: "./deploy/production"          # path within the GitRepository
  prune: true                          # delete resources removed from Git
  sourceRef:
    kind: GitRepository
    name: my-app
  targetNamespace: production          # deploy into this namespace
  healthChecks:
    - apiVersion: apps/v1
      kind: Deployment
      name: my-app
      namespace: production
  timeout: 2m
```

### HelmRepository + HelmRelease

For deploying Helm charts from a chart repository:

```yaml
---
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: podinfo
  namespace: flux-system
spec:
  interval: 1h
  url: https://stefanprodan.github.io/podinfo

---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: podinfo
  namespace: default
spec:
  interval: 5m
  chart:
    spec:
      chart: podinfo
      version: ">=6.17.0 <7.0.0"
      sourceRef:
        kind: HelmRepository
        name: podinfo
        namespace: flux-system
  values:
    replicaCount: 2
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Watching for Changes

### Polling (default)

By default Flux polls the Git repository every `interval` (e.g., `1m`). This works everywhere, including a lab VM on a private LAN, because the cluster makes outbound connections only. **Polling is the setting to use on the course VM.** To pick up a push at once without a webhook, run `flux reconcile source git flux-system`.

### Webhook-triggered reconciliation (needs a public endpoint)

> **Optional, not for the course VM.** A Receiver needs an endpoint that GitHub can reach from the internet. Skip this section on a LAN-only VM.

For instant reconciliation on push in production. This only works when GitHub can reach the cluster over the internet (public IP or tunnel, with a real DNS name). A lab VM on a private `192.168.x.x` network can't receive GitHub webhooks: keep the default polling there. The Ingress below is HTTP-only; for an `https://` payload URL, add TLS to it as in [Module 07](../07_ingress_and_tls/03_cert_manager_lets_encrypt.md).

1. Create a Receiver in the cluster:

```yaml
apiVersion: notification.toolkit.fluxcd.io/v1
kind: Receiver
metadata:
  name: github-receiver
  namespace: flux-system
spec:
  type: github
  events:
    - "ping"
    - "push"
  secretRef:
    name: webhook-token
  resources:
    - apiVersion: source.toolkit.fluxcd.io/v1
      kind: GitRepository
      name: flux-system   # bootstrap names its GitRepository flux-system, not after the GitHub repo
---
apiVersion: v1
kind: Secret
metadata:
  name: webhook-token
  namespace: flux-system
type: Opaque
stringData:
  token: "a-random-secret-token"
```

2. Get the webhook URL:

```bash
kubectl get receiver -n flux-system github-receiver \
  -o jsonpath='{.status.webhookPath}'
# /hook/sha256:<hash>
```

3. Expose the notification controller's `webhook-receiver` Service so GitHub can reach it. Without
   this, the Receiver exists but nothing can call it. A Traefik Ingress works on k3s:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: flux-webhook
  namespace: flux-system
spec:
  ingressClassName: traefik
  rules:
    - host: flux.example.com
      http:
        paths:
          - path: /hook/
            pathType: Prefix
            backend:
              service:
                name: webhook-receiver
                port:
                  number: 80
```

4. Add the webhook in GitHub:
   - Repository → Settings → Webhooks → Add webhook
   - Payload URL: `https://flux.example.com` followed by the path from step 2 (`/hook/sha256...`). The `https://` form needs TLS on the Ingress (Module 07); with plain `http://` the hook path and payloads cross the internet unencrypted
   - Content type: `application/json`
   - Secret: your token value
   - Events: Just the push event

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Useful Flux CLI Commands

### Viewing status

```bash
# List all GitRepository sources and their status
flux get sources git

# List all HelmRepository sources
flux get sources helm

# List all Kustomizations
flux get kustomizations

# List all HelmReleases
flux get helmreleases --all-namespaces

# Overall status (all Flux objects)
flux get all --all-namespaces
```

### Triggering reconciliation

```bash
# Reconcile a specific GitRepository (pull latest from Git now).
# Bootstrap's GitRepository is called flux-system, whatever the GitHub repo is named.
flux reconcile source git flux-system

# Reconcile a Kustomization
flux reconcile kustomization my-app

# Reconcile a HelmRelease
flux reconcile helmrelease podinfo -n default
```

### Viewing logs

```bash
# Logs from all Flux controllers
flux logs --all-namespaces

# Logs from a specific controller
flux logs --kind=Kustomization --name=my-app

# Follow logs
flux logs -f --level=error
```

### Suspending and resuming

```bash
# Suspend reconciliation (useful during maintenance)
flux suspend kustomization my-app

# Resume
flux resume kustomization my-app

# Suspend all
flux suspend kustomization --all
```

### Debugging

```bash
# Show detailed status and events for a Kustomization
kubectl describe kustomization my-app -n flux-system

# Check conditions
flux get kustomization my-app

# Show the inventory (what Flux has deployed from a Kustomization)
flux tree kustomization flux-system

# Export the Flux objects as YAML (`flux get` has no -o yaml)
flux export kustomization --all
```

### Uninstalling Flux

Running this here is safe: the [Lab](#lab) below bootstraps Flux again and ends with its own teardown.

```bash
# Preview without deleting anything
flux uninstall --namespace=flux-system --dry-run

# Remove the Flux controllers, the Flux CRDs and the Flux custom resources.
# Workloads Flux deployed stay in the cluster (finalizers are removed first).
# --silent skips the confirmation prompt.
flux uninstall --namespace=flux-system --silent

# Variant that keeps the flux-system namespace:
#   flux uninstall --namespace=flux-system --keep-namespace --silent
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
cd ~/course_k3s/11_gitops   # the lab files are in labs/

# 1. Install the Flux CLI from the release tarball, checked against its checksum
command -v flux >/dev/null || (
  cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_linux_amd64.tar.gz &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_checksums.txt &&
  grep ' flux_2.10.1_linux_amd64.tar.gz$' flux_2.10.1_checksums.txt | sha256sum -c - &&
  tar xzf flux_2.10.1_linux_amd64.tar.gz flux &&
  sudo install -m 755 flux /usr/local/bin/flux )
flux --version

# 2. Pre-flight check
flux check --pre

# 3. Set your GitHub credentials
# (keeps values you already exported in the Bootstrap section)
export GITHUB_TOKEN="${GITHUB_TOKEN:-REPLACE_ME}"
export GITHUB_USER="${GITHUB_USER:-REPLACE_ME}"

# 4. Bootstrap Flux into your k3s cluster. Same repo and path as the lesson
#    above, so if you already bootstrapped, this is a safe no-op.
#    (--components-extra adds the image automation controllers used in Lesson 04)
#    Steps 5-7 only run if the bootstrap ran and succeeded.
if [ "$GITHUB_TOKEN" = REPLACE_ME ] || [ "$GITHUB_USER" = REPLACE_ME ]; then
  echo "set GITHUB_TOKEN and GITHUB_USER first, then paste this block again"
elif flux bootstrap github \
    --owner="${GITHUB_USER}" \
    --repository=fleet-infra \
    --branch=main \
    --path=clusters/my-cluster \
    --personal \
    --token-auth \
    --components-extra=image-reflector-controller,image-automation-controller; then

  # 5. Verify Flux is running
  kubectl get pods -n flux-system
  flux get all

  # 6. Apply the lab resources from labs/flux-kustomization.yaml
  #    (public podinfo repo, so no edits are needed)
  kubectl apply -f labs/flux-kustomization.yaml

  # 7. Wait for reconciliation
  kubectl wait --for=condition=Ready kustomization/podinfo-kustomize -n flux-system --timeout=300s
  kubectl wait --for=condition=Ready helmrelease/podinfo -n default --timeout=300s
  flux get kustomizations
  kubectl get pods -n podinfo-kustomize
else
  echo "flux bootstrap failed: fix the error above, then paste this block again"
fi
```

**Tear down when you finish the lab.** Run Flux or Argo CD, not both: remove Flux before you start [Lesson 03](03_argocd_install_and_setup.md). Delete the lab objects first, while the controllers still run, so Flux prunes the podinfo Deployment and the helm-controller uninstalls the Helm release; then uninstall Flux. The files bootstrap committed to your `fleet-infra` repo stay there, and bootstrapping again later reuses them.

```bash
cd ~/course_k3s/11_gitops
kubectl delete -f labs/flux-kustomization.yaml --ignore-not-found
kubectl wait --for=delete helmrelease/podinfo -n default --timeout=180s || true
kubectl wait --for=delete ns/podinfo-kustomize --timeout=180s || true

if command -v flux >/dev/null && kubectl get ns flux-system >/dev/null 2>&1; then
  flux uninstall --silent
else
  echo "Flux not installed"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Flux — Get Started](https://fluxcd.io/flux/get-started/)
- [Flux — Bootstrap](https://fluxcd.io/flux/installation/bootstrap/)
- [Flux — Core Concepts](https://fluxcd.io/flux/concepts/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Managing Apps with GitOps
> Module 11 · Lesson 04 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Structuring Your Git Repository](#structuring-your-git-repository)
  - [Monorepo (one repo for all clusters and apps)](#monorepo-one-repo-for-all-clusters-and-apps)
  - [Poly-repo (separate repos)](#poly-repo-separate-repos)
  - [Which to choose?](#which-to-choose)
- [App-of-Apps Pattern](#app-of-apps-pattern)
  - [In ArgoCD](#in-argocd)
  - [In Flux](#in-flux)
- [Multi-Cluster Patterns](#multi-cluster-patterns)
  - [Flux — per-cluster paths in one repo](#flux--per-cluster-paths-in-one-repo)
  - [ArgoCD — ApplicationSets for multi-cluster](#argocd--applicationsets-for-multi-cluster)
- [Managing Helm Releases with Flux HelmRelease](#managing-helm-releases-with-flux-helmrelease)
  - [Full HelmRelease example](#full-helmrelease-example)
  - [HelmRepository source](#helmrepository-source)
  - [Checking HelmRelease status](#checking-helmrelease-status)
- [Promoting Across Environments](#promoting-across-environments)
  - [Image tag promotion workflow](#image-tag-promotion-workflow)
  - [Kustomize overlays for environment promotion](#kustomize-overlays-for-environment-promotion)
- [Multi-Environment Promotion Branch Pattern](#multi-environment-promotion-branch-pattern)
- [Image Update Automation with Flux](#image-update-automation-with-flux)
  - [Flux Image Automation CRDs](#flux-image-automation-crds)
- [Secrets in GitOps with Sealed Secrets](#secrets-in-gitops-with-sealed-secrets)
  - [How Sealed Secrets works](#how-sealed-secrets-works)
  - [Install Sealed Secrets controller](#install-sealed-secrets-controller)
  - [Install kubeseal CLI](#install-kubeseal-cli)
  - [Create a Sealed Secret](#create-a-sealed-secret)
  - [Using Sealed Secrets in a HelmRelease](#using-sealed-secrets-in-a-helmrelease)
- [Secrets Management Decision Tree](#secrets-management-decision-tree)
- [Drift Detection and Remediation](#drift-detection-and-remediation)
  - [What is drift?](#what-is-drift)
  - [Flux drift detection](#flux-drift-detection)
  - [ArgoCD drift detection](#argocd-drift-detection)
  - [Ignoring expected drift](#ignoring-expected-drift)
- [When GitOps Might Not Be the Right Fit](#when-gitops-might-not-be-the-right-fit)
  - [Scenarios where GitOps adds friction](#scenarios-where-gitops-adds-friction)
  - [Signs GitOps is working well](#signs-gitops-is-working-well)
- [Further Reading](#further-reading)

---

## Overview

With the fundamentals covered in Lessons 02 and 03, this lesson focuses on the operational patterns that make GitOps work at scale: repository structure, environment promotion, secret management, and knowing when GitOps adds friction rather than value.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Structuring Your Git Repository

A well-structured repository is the foundation of maintainable GitOps. Two common approaches:

### Monorepo (one repo for all clusters and apps)

```
infra/
├── clusters/
│   ├── production/
│   │   ├── flux-system/         ← Flux bootstrap manifests (auto-generated)
│   │   ├── infrastructure/      ← cert-manager, monitoring, ingress
│   │   └── apps/                ← application Kustomizations
│   ├── staging/
│   │   ├── flux-system/
│   │   ├── infrastructure/
│   │   └── apps/
│   └── dev/
│       ├── flux-system/
│       └── apps/
├── infrastructure/
│   ├── base/                    ← common base configs
│   └── overlays/
│       ├── production/
│       └── staging/
└── apps/
    ├── nginx/
    │   ├── base/
    │   └── overlays/
    │       ├── production/
    │       └── staging/
    └── my-app/
        ├── base/
        └── overlays/
```

### Poly-repo (separate repos)

```
fleet-infra/          ← platform team manages: Flux bootstrap, infrastructure
app-manifests/        ← app team manages: application Kustomizations/HelmReleases
my-app/               ← dev team manages: app source code + Containerfile
```

### Which to choose?

| Aspect | Monorepo | Poly-repo |
|---|---|---|
| **Visibility** | Full cluster state in one place | Must search across repos |
| **Access control** | Harder — one repo, many teams | Natural boundaries per repo |
| **Blast radius** | Single PR can affect all envs | Isolated per repo |
| **Cross-app coordination** | Easy | Requires coordination |
| **Recommended for** | Small teams, ≤3 clusters | Large teams, many clusters |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## App-of-Apps Pattern

### In ArgoCD

The **App-of-Apps** pattern uses one root Application to deploy many child Applications. This enables you to bootstrap an entire cluster with a single `kubectl apply`.

```yaml
# Root application — applies everything in clusters/production/apps/
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/my-org/infra
    targetRevision: main
    path: clusters/production/apps     # this directory contains more Application YAMLs
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

```
clusters/production/apps/
├── nginx.yaml           ← Application for nginx
├── monitoring.yaml      ← Application for kube-prometheus-stack
├── cert-manager.yaml    ← Application for cert-manager
└── my-app.yaml          ← Application for your microservice
```

### In Flux

In Flux, the equivalent pattern uses nested Kustomizations:

```yaml
# clusters/production/flux-system/kustomization.yaml points to:
# clusters/production/infrastructure.yaml + clusters/production/apps.yaml

---
# infrastructure.yaml — deploys cert-manager, monitoring, etc.
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: infrastructure
  namespace: flux-system
spec:
  interval: 10m
  path: ./infrastructure/overlays/production
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system   # the GitRepository bootstrap created (not the GitHub repo name)
  healthChecks:
    - apiVersion: apps/v1
      kind: Deployment
      name: cert-manager
      namespace: cert-manager
  timeout: 5m

---
# apps.yaml — deploys application workloads
# Depends on infrastructure being healthy first
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: apps
  namespace: flux-system
spec:
  interval: 5m
  path: ./apps/overlays/production
  prune: true
  sourceRef:
    kind: GitRepository
    name: flux-system   # the GitRepository bootstrap created (not the GitHub repo name)
  dependsOn:
    - name: infrastructure   # wait for infrastructure to be healthy
  timeout: 5m
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Multi-Cluster Patterns

### Flux — per-cluster paths in one repo

```
clusters/
├── production/     ← Flux bootstrapped against this path
│   └── flux-system/
├── staging/        ← separate bootstrap
│   └── flux-system/
└── dev/
    └── flux-system/
```

Each cluster's Flux instance only watches its own `clusters/<cluster-name>/` path.

### ArgoCD — ApplicationSets for multi-cluster

`ApplicationSet` is an ArgoCD controller that generates multiple Applications from a template + generator:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: nginx-all-clusters
  namespace: argocd
spec:
  generators:
    - list:
        elements:
          - cluster: production
            url: https://production-k3s.example.com:6443
            env: prod
          - cluster: staging
            url: https://staging-k3s.example.com:6443
            env: staging
          - cluster: dev
            url: https://kubernetes.default.svc
            env: dev
  template:
    metadata:
      name: nginx-{{ cluster }}
    spec:
      project: default
      source:
        repoURL: https://github.com/my-org/infra
        targetRevision: main
        path: apps/nginx/overlays/{{ env }}
      destination:
        server: "{{ url }}"
        namespace: nginx
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Managing Helm Releases with Flux HelmRelease

Flux's `HelmRelease` CRD provides full lifecycle management for Helm charts with GitOps semantics.

### Full HelmRelease example

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: kube-prometheus-stack
  namespace: monitoring
spec:
  interval: 30m

  chart:
    spec:
      chart: kube-prometheus-stack
      version: ">=94.0.0 <95.0.0"   # semantic version constraint (chart 94.5.0 at time of writing)
      sourceRef:
        kind: HelmRepository
        name: prometheus-community
        namespace: flux-system
      interval: 12h                  # check for new chart versions every 12h

  # Values can come from:
  # 1. Inline values (highest precedence)
  values:
    grafana:
      admin:
        existingSecret: grafana-admin-credentials   # Secret created by Sealed Secrets (see below)

  # 2. ValuesFrom — reference a Secret or ConfigMap
  valuesFrom:
    - kind: Secret
      name: prometheus-helm-values-secret
      valuesKey: values.yaml
      optional: false
    - kind: ConfigMap
      name: prometheus-helm-values-config
      valuesKey: values.yaml
      optional: true

  # ---- Install behaviour ----
  install:
    remediation:
      retries: 3                # retry failed installs 3 times
  upgrade:
    cleanupOnFail: true
    remediation:
      retries: 3
      remediateLastFailure: true
  rollback:
    timeout: 10m
    cleanupOnFail: true

  # ---- Dependency: wait for cert-manager before installing ----
  dependsOn:
    - name: cert-manager
      namespace: cert-manager
```

### HelmRepository source

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: prometheus-community
  namespace: flux-system
spec:
  interval: 1h
  url: https://prometheus-community.github.io/helm-charts
```

### Checking HelmRelease status

> **Explanation only: don't run this block.** It checks the example HelmRelease above, which this lesson doesn't apply (Module 10 installed kube-prometheus-stack with plain Helm).

```text
flux get helmreleases --all-namespaces
kubectl describe helmrelease kube-prometheus-stack -n monitoring   # `flux describe` does not exist
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Promoting Across Environments

Promotion means taking a change from dev → staging → production.

### Image tag promotion workflow

```mermaid
sequenceDiagram
    participant Dev as Developer
    participant CI as CI Pipeline
    participant Reg as Container Registry
    participant Git as Git Repo
    participant FluxDev as "Flux (dev)"
    participant FluxStage as "Flux (staging)"
    participant FluxProd as "Flux (production)"

    Dev->>CI: Push code to feature branch
    CI->>Reg: Build & push image:sha-abc123
    CI->>Git: Update apps/my-app/overlays/dev/kustomization.yaml (newTag)
    FluxDev->>Git: Detect change
    FluxDev->>FluxDev: Deploy to dev cluster

    Dev->>Git: PR: promote image:sha-abc123 to staging
    Git-->>Dev: Code review approval
    Dev->>Git: Merge PR → update overlays/staging/kustomization.yaml
    FluxStage->>Git: Detect change
    FluxStage->>FluxStage: Deploy to staging cluster

    Dev->>Git: PR: promote to production
    Git-->>Dev: Second approval required
    Dev->>Git: Merge PR → update overlays/production/kustomization.yaml
    FluxProd->>Git: Detect change
    FluxProd->>FluxProd: Deploy to production cluster
```

### Kustomize overlays for environment promotion

```
apps/my-app/
├── base/
│   ├── deployment.yaml       ← image: my-app:0.0.0 (placeholder, overridden per overlay)
│   ├── service.yaml
│   └── kustomization.yaml
└── overlays/
    ├── dev/
    │   ├── kustomization.yaml   ← images: newTag: sha-abc123
    │   └── replica-patch.yaml
    ├── staging/
    │   └── kustomization.yaml   ← images: newTag: sha-abc123 (promoted from dev)
    └── production/
        └── kustomization.yaml   ← images: newTag: sha-abc123 (promoted from staging)
```

```yaml
# overlays/dev/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../base
images:
  - name: my-app
    newTag: sha-abc123       # CI updates this field
patches:
  - path: replica-patch.yaml # dev uses 1 replica
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Multi-Environment Promotion Branch Pattern

An alternative to overlay-based promotion is **branch-based promotion**, where each environment tracks a dedicated Git branch. Promotion is a Pull Request merge, giving you a clear audit trail and enforcing review gates.

```mermaid
graph LR
    DEV_BR["dev branch<br/>(auto-deploy on push)"]
    STAGING_BR["staging branch<br/>(deploy on PR merge)"]
    PROD_BR["main / prod branch<br/>(deploy with approval gate)"]

    DEV_CLU[("Dev Cluster<br/>Flux watches: dev branch")]
    STG_CLU[("Staging Cluster<br/>Flux watches: staging branch")]
    PRD_CLU[("Production Cluster<br/>Flux watches: main branch")]

    PR1["PR: dev → staging<br/>(1 reviewer required)"]
    PR2["PR: staging → main<br/>(2 reviewers + CODEOWNERS)"]

    DEV_BR -->|"feature merged"| DEV_CLU
    DEV_BR -->|"open PR"| PR1
    PR1 -->|"merge"| STAGING_BR
    STAGING_BR --> STG_CLU
    STAGING_BR -->|"open PR"| PR2
    PR2 -->|"merge"| PROD_BR
    PROD_BR --> PRD_CLU

    style DEV_BR fill:#1d4ed8,color:#fff
    style STAGING_BR fill:#b45309,color:#fff
    style PROD_BR fill:#16a34a,color:#fff
```

**Branch promotion trade-offs vs overlay promotion:**

| Aspect | Branch promotion | Overlay promotion |
|---|---|---|
| **Audit trail** | Full Git log per branch | Single branch, diff per overlay file |
| **Review gates** | PR branch protection rules | Requires CI checks on overlay paths |
| **Merge conflicts** | Can accumulate if branches diverge | No divergence — single source |
| **Complexity** | Simple to understand | Requires Kustomize knowledge |
| **Recommended for** | Teams already using branch-per-env | Teams with Kustomize experience |

For either approach, the principle is the same: **the Git repository is the only way to change what runs in production**. No direct cluster access, no ad-hoc `helm upgrade`, no SSH into nodes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Image Update Automation with Flux

Manual image tag promotion works well for release cadences measured in days. For teams that ship many times per day, Flux's **Image Reflector** and **Image Automation** controllers automate the commit step — closing the GitOps loop without human intervention for routine deploys.

```mermaid
flowchart TD
    CI["CI Pipeline<br/>builds + pushes image"]
    REG[("Container Registry<br/>ghcr.io / Docker Hub")]
    IR["image-reflector-controller<br/>polls registry every interval"]
    IP["ImagePolicy CR<br/>semver / alphabetical filter"]
    IAC["image-automation-controller<br/>writes new tag to Git file"]
    GIT[("Git Repository<br/>overlays/dev/kustomization.yaml updated")]
    SC["source-controller<br/>detects new commit"]
    KC["kustomize-controller<br/>applies updated manifest"]
    CLU["Dev / Staging Cluster<br/>new Pod rolled out"]

    CI -->|"push image tag"| REG
    REG -->|"tag list reflected into<br/>ImageRepository CR"| IR
    IR -->|"latest tag matching policy"| IP
    IP -->|"new tag available"| IAC
    IAC -->|"git commit + push<br/>updates image tag"| GIT
    GIT -->|"poll or webhook"| SC
    SC -->|"new artifact"| KC
    KC -->|"kubectl apply"| CLU

    style CI fill:#1d4ed8,color:#fff
    style IAC fill:#b45309,color:#fff
    style CLU fill:#16a34a,color:#fff
```

### Flux Image Automation CRDs

```yaml
# 1. ImageRepository — tells the reflector what registry to scan
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImageRepository
metadata:
  name: my-app
  namespace: flux-system
spec:
  image: ghcr.io/my-org/my-app
  interval: 1m    # scan for new tags every minute

---
# 2. ImagePolicy — which tag should be used
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImagePolicy
metadata:
  name: my-app
  namespace: flux-system
spec:
  imageRepositoryRef:
    name: my-app
  policy:
    semver:
      range: ">=1.0.0 <2.0.0"   # only 1.x releases

---
# 3. ImageUpdateAutomation — commits the tag to Git
apiVersion: image.toolkit.fluxcd.io/v1
kind: ImageUpdateAutomation
metadata:
  name: my-app
  namespace: flux-system
spec:
  interval: 1m
  sourceRef:
    kind: GitRepository
    name: flux-system   # the GitRepository bootstrap created (not the GitHub repo name)
  git:
    checkout:
      ref:
        branch: main
    commit:
      author:
        email: fluxbot@example.com
        name: Flux Bot
      # .Updated was removed in the v1 API; use .Changed
      messageTemplate: "chore: update my-app{{range .Changed.Changes}} {{.OldValue}} -> {{.NewValue}}{{end}}"
    push:
      branch: main
  update:
    path: ./apps/my-app/overlays/dev
    strategy: Setters     # uses # {"$imagepolicy": "flux-system:my-app:tag"} markers
```

In your overlay's `kustomization.yaml`, mark the field for automation:

```yaml
# apps/my-app/overlays/dev/kustomization.yaml
images:
  - name: my-app
    newTag: 1.2.3 # {"$imagepolicy": "flux-system:my-app:tag"}
```

The `# {"$imagepolicy": "..."}` comment is a machine-readable marker. The image-automation-controller finds it and updates the value in place on each commit.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Secrets in GitOps with Sealed Secrets

Storing plaintext secrets in Git is a critical security risk. **Sealed Secrets** (from the bitnami-labs project, VMware/Broadcom) encrypts secrets with a cluster-bound key so they are safe to commit.

### How Sealed Secrets works

```mermaid
flowchart LR
    DEV["Developer"] -->|"kubeseal --cert"| PLAIN["Plaintext Secret"]
    PLAIN -->|"encrypted"| SEALED["SealedSecret YAML<br/>safe to commit to Git"]
    SEALED -->|"git push"| REPO[("Git Repo")]
    REPO -->|"GitOps agent"| CLUSTER["k3s Cluster"]
    CLUSTER --> CTRL["sealed-secrets-controller"]
    CTRL -->|"decrypt with private key"| SECRET["Kubernetes Secret<br/>stored in the datastore (encrypted at rest only if secrets-encryption is on, Module 09)"]
```

### Install Sealed Secrets controller

If you installed it in [Module 09](../09_security/04_secrets_management.md), it is already there and the install below is skipped. The old Helm repo (`bitnami-labs.github.io/sealed-secrets`) is gone, so the chart comes straight from its GitHub release; the URL pins chart 2.22.0 (controller v0.41.2, matching the kubeseal CLI below).

```bash
helm status sealed-secrets -n kube-system >/dev/null 2>&1 || \
  helm install sealed-secrets \
    https://github.com/bitnami-labs/sealed-secrets/releases/download/helm-v2.22.0/sealed-secrets-2.22.0.tgz \
    --namespace kube-system \
    --set fullnameOverride=sealed-secrets-controller
```

### Install kubeseal CLI

```bash
# Linux (pinned; newer releases: https://github.com/bitnami-labs/sealed-secrets/releases)
curl -sSL https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.41.2/kubeseal-0.41.2-linux-amd64.tar.gz \
  | tar xz kubeseal
sudo install -m 755 kubeseal /usr/local/bin/kubeseal
```

### Create a Sealed Secret

The block writes the sealed file to `~/sealed-demo`, outside the course checkout:

```bash
mkdir -p ~/sealed-demo

# Step 1: Create a regular Kubernetes secret (don't apply it — pipe it to kubeseal)
kubectl create secret generic my-db-credentials \
  --from-literal=username=dbuser \
  --from-literal=password=supersecret \
  --dry-run=client \
  -o yaml \
  | kubeseal \
    --controller-name=sealed-secrets-controller \
    --controller-namespace=kube-system \
    --format=yaml \
  > ~/sealed-demo/my-db-credentials-sealed.yaml

# Step 2 (no Git repo needed): apply it directly; the controller decrypts it
kubectl apply -f ~/sealed-demo/my-db-credentials-sealed.yaml
sleep 5
kubectl get secret my-db-credentials
```

Optional, the GitOps way: commit the sealed file to your GitOps repo instead of applying it by hand. Run this from inside a clone of that repo (for example the `fleet-infra` repo Flux bootstrap created in [Lesson 02](02_flux_install_and_setup.md)); copy the file in first (`cp ~/sealed-demo/my-db-credentials-sealed.yaml .`). The guard stops if the current folder is not a git checkout, or if the sealed file isn't there.

```bash
sudo dnf install -y git
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "not inside a git clone: cd into your GitOps repo clone first"
elif [ ! -f my-db-credentials-sealed.yaml ]; then
  echo "my-db-credentials-sealed.yaml not found here: cp ~/sealed-demo/my-db-credentials-sealed.yaml . first"
else
  git add my-db-credentials-sealed.yaml
  git commit -m "Add sealed DB credentials"
  git push
fi
```

Clean up when you are done. Deleting the SealedSecret also deletes the Secret the controller made from it. If you committed the file to a repo Flux syncs, remove it there too (`git rm`, commit, push), or Flux creates it again.

```bash
kubectl delete sealedsecret my-db-credentials --ignore-not-found
kubectl delete secret my-db-credentials --ignore-not-found
rm -rf ~/sealed-demo
```

### Using Sealed Secrets in a HelmRelease

```yaml
# sealed-grafana-password.yaml (committed to Git)
apiVersion: bitnami.com/v1alpha1
kind: SealedSecret
metadata:
  name: grafana-admin-credentials
  namespace: monitoring
spec:
  encryptedData:
    admin-user: AgBx2kLQ... (encrypted blob)
    admin-password: AgBy8hCE... (encrypted blob)
  template:
    metadata:
      name: grafana-admin-credentials
      namespace: monitoring
    type: Opaque
```

```yaml
# HelmRelease references the decrypted Secret. The kube-prometheus-stack chart can read
# the admin credentials from it directly (the Secret needs admin-user and admin-password keys):
spec:
  values:
    grafana:
      admin:
        existingSecret: grafana-admin-credentials
# Alternative for charts without an existingSecret option: valuesFrom with targetPath
#   valuesFrom:
#     - kind: Secret
#       name: grafana-admin-credentials
#       valuesKey: admin-password
#       targetPath: grafana.adminPassword
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Secrets Management Decision Tree

No single secrets solution is right for every situation. Use this decision tree to pick the appropriate tool.

```mermaid
flowchart TD
    START(["Which secrets approach<br/>for GitOps?"])

    Q1{"Do secrets change<br/>frequently (rotation,<br/>dynamic credentials)?"}
    Q2{"Do you already run<br/>HashiCorp Vault or<br/>AWS / GCP / Azure SSM?"}
    Q3{"Is a single cluster<br/>with a simple setup<br/>sufficient?"}
    Q4{"Do you need<br/>namespace-scoped<br/>encryption?"}

    SOPS["SOPS + Age / PGP<br/><br/>Encrypt whole files in Git.<br/>Simple, no controller needed.<br/>Best for small teams."]
    ESO["External Secrets Operator<br/><br/>Pulls live secrets from Vault,<br/>AWS SSM, GCP Secret Manager.<br/>Best for dynamic/rotated secrets."]
    SEALED["Sealed Secrets<br/><br/>Cluster-bound encryption.<br/>Controller decrypts on apply.<br/>Best for k8s-only teams."]
    VAULT_AGENT["Vault Agent Injector<br/><br/>Sidecar injects secrets<br/>into pod filesystem at runtime.<br/>Best for apps that can't use k8s secrets."]

    START --> Q1
    Q1 -->|"yes"| Q2
    Q1 -->|"no"| Q3
    Q2 -->|"yes"| ESO
    Q2 -->|"no"| VAULT_AGENT
    Q3 -->|"yes"| Q4
    Q3 -->|"no — multi-cluster"| ESO
    Q4 -->|"yes"| SEALED
    Q4 -->|"no"| SOPS

    style SOPS fill:#1d4ed8,color:#fff
    style ESO fill:#7c3aed,color:#fff
    style SEALED fill:#0f766e,color:#fff
    style VAULT_AGENT fill:#b45309,color:#fff
```

**Quick summary:**

| Tool | Secret stored in Git? | Rotation support | Complexity |
|---|---|---|---|
| **SOPS** | Encrypted yes | Manual re-encrypt | Low |
| **Sealed Secrets** | Encrypted yes | Manual re-seal | Low-Medium |
| **External Secrets Operator** | No (reference only) | Automatic | Medium |
| **Vault Agent Injector** | No | Automatic | High |

For k3s clusters with small teams just starting GitOps, **Sealed Secrets** is the pragmatic choice: zero external dependencies, works offline, and secrets are safe to commit. Migrate to External Secrets Operator when secret rotation becomes a requirement.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Drift Detection and Remediation

### What is drift?

**Drift** occurs when the actual cluster state differs from the desired state in Git. Common causes:
- Manual `kubectl edit` or `kubectl delete` by an operator.
- A controller modifying a resource (e.g., HPA changing `spec.replicas`).
- A failed partial deployment leaving resources in an inconsistent state.

### Flux drift detection

Flux detects drift automatically on every reconciliation (every `interval` seconds). Drift correction (recreating deleted resources and reverting modified ones to match Git) is part of every reconciliation. `prune: true` adds one thing: it also deletes objects that were removed from Git.

> **Explanation only: don't run this block.** `apps` is the Kustomization from the monorepo layout above, which the course doesn't create.

```text
# Check if any Kustomization is drifted
flux get kustomizations --all-namespaces

# Force a reconciliation to detect and fix drift now
flux reconcile kustomization apps --with-source
```

### ArgoCD drift detection

ArgoCD shows `OutOfSync` status when drift is detected. With `selfHeal: true` it automatically re-syncs.

> **Explanation only: don't run this block.** `my-app` is a placeholder, and Argo CD was removed at the end of Lesson 03.

```text
# Check for OutOfSync apps
argocd app list | grep OutOfSync

# Manually sync (apply Git state to cluster)
argocd app sync my-app

# Show the diff
argocd app diff my-app
```

### Ignoring expected drift

Some resources legitimately change outside of Git (e.g., HPA scaling replicas). Tell ArgoCD to ignore specific fields:

```yaml
# In ArgoCD Application spec
ignoreDifferences:
  - group: apps
    kind: Deployment
    jsonPointers:
      - /spec/replicas        # HPA manages this
  - group: ""
    kind: ConfigMap
    name: coredns             # managed by k3s internally
    jsonPointers:
      - /data
```

In Flux, use `kustomize`'s `strategic merge patch` to exclude specific fields, or adjust the reconciler configuration.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## When GitOps Might Not Be the Right Fit

GitOps is powerful, but it is not the right tool for every situation. Apply critical judgement.

### Scenarios where GitOps adds friction

| Scenario | Why GitOps is awkward | Better approach |
|---|---|---|
| **Rapid iteration in dev** | Every change needs a commit + push + reconcile cycle | Use `kubectl apply` locally with Skaffold or Tilt |
| **Database schema migrations** | Migration order and idempotency can't be expressed in YAML alone | Use dedicated tools: Flyway, Liquibase, a Job with init ordering |
| **One-off operational tasks** | `kubectl exec`, `kubectl debug`, port-forward — these are imperative | Run directly; GitOps manages the *desired state*, not operational tasks |
| **Secrets with frequent rotation** | Rotating secrets means many commits, or the commits don't capture the real value | Use an external secrets operator (ESO) pulling from Vault/AWS SSM |
| **Tiny team (1–2 people)** | Full GitOps pipeline overhead may exceed the benefit | Simple `helm upgrade` in a CI pipeline may be sufficient |
| **Stateful data** | Git stores config, not data. PV contents are not in Git | Backup solutions (Velero) handle data; GitOps handles deployment config |

### Signs GitOps is working well

- Rebuilding a cluster from scratch takes minutes, not days.
- Every cluster change has a Git commit, author, and PR review link.
- Rollbacks are a `git revert` away.
- Developers can request production changes via pull request without direct cluster access.
- A new engineer can understand the entire cluster state by reading the repository.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Flux — Manage Helm Releases](https://fluxcd.io/flux/guides/helmreleases/)
- [Argo CD — App of Apps Pattern](https://argo-cd.readthedocs.io/en/stable/operator-manual/cluster-bootstrapping/)
- [Argo CD — Sync Options](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

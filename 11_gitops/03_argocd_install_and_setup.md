# ArgoCD Install and Setup
> Module 11 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [ArgoCD Architecture](#argocd-architecture)
  - [Components](#components)
- [ArgoCD Component Connections](#argocd-component-connections)
- [Sync Flow Sequence](#sync-flow-sequence)
- [Application CR Fields Overview](#application-cr-fields-overview)
- [Installing ArgoCD via Helm](#installing-argocd-via-helm)
  - [Add the Helm repo](#add-the-helm-repo)
  - [Create the namespace](#create-the-namespace)
  - [Install](#install)
  - [Verify](#verify)
- [Accessing the UI](#accessing-the-ui)
  - [Port-forward (quick access)](#port-forward-quick-access)
  - [NodePort access](#nodeport-access)
  - [Expose via Traefik IngressRoute](#expose-via-traefik-ingressroute)
  - [Standard Kubernetes Ingress](#standard-kubernetes-ingress)
- [Initial Admin Password](#initial-admin-password)
  - [Change the password](#change-the-password)
- [Creating an Application via the UI](#creating-an-application-via-the-ui)
- [Creating an Application via YAML](#creating-an-application-via-yaml)
- [Sync Policies](#sync-policies)
  - [Manual sync](#manual-sync)
  - [Automated sync](#automated-sync)
  - [`prune: true` — important consideration](#prune-true--important-consideration)
  - [`selfHeal: true` — important consideration](#selfheal-true--important-consideration)
- [App Health and Sync Status](#app-health-and-sync-status)
  - [Sync status](#sync-status)
  - [Health status](#health-status)
  - [Resource-level health](#resource-level-health)
- [Useful argocd CLI Commands](#useful-argocd-cli-commands)
  - [Install the CLI](#install-the-cli)
  - [Authentication](#authentication)
  - [Managing applications](#managing-applications)
  - [Managing repositories](#managing-repositories)
  - [Managing clusters](#managing-clusters)
  - [Viewing logs and events](#viewing-logs-and-events)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

ArgoCD is a declarative, GitOps continuous delivery tool for Kubernetes. It is part of the CNCF ecosystem and distinguishes itself from Flux with a feature-rich Web UI, powerful multi-cluster management, and role-based access control for application delivery teams.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ArgoCD Architecture

```mermaid
graph TD
    subgraph External
        GIT[("Git Repository")]
        HELM_REPO[("Helm Repository")]
        OCI[("OCI Registry")]
        USER["Developer / Ops"]
        CI["CI Pipeline"]
    end

    subgraph "ArgoCD (namespace: argocd)"
        API["argocd-server<br/>API + Web UI"]
        REPO_SRV["argocd-repo-server<br/>clones + renders manifests"]
        APP_CTRL["argocd-application-controller<br/>reconciles + syncs"]
        REDIS[("Redis cache")]
        DEXSERVER["dex-server<br/>OIDC / OAuth2 auth"]
        NOTIF["notifications-controller<br/>alerts"]
    end

    subgraph "Target Cluster(s)"
        K8S1["Production"]
        K8S2["Staging"]
        K8S3["Dev"]
    end

    USER -->|"HTTPS UI / CLI"| API
    CI -->|"argocd app sync"| API
    API --> REPO_SRV
    REPO_SRV -->|"git clone / helm fetch"| GIT
    REPO_SRV -->|"fetch charts"| HELM_REPO
    REPO_SRV -->|"pull artifact"| OCI
    REPO_SRV --> REDIS
    API -->|"read Application CRs"| K8S1
    APP_CTRL -->|watch| K8S1
    APP_CTRL -->|watch| K8S2
    APP_CTRL -->|watch| K8S3
    APP_CTRL --> REPO_SRV
    API --> DEXSERVER
    NOTIF -->|"Slack / email"| USER

    style API fill:#6366f1,color:#fff
    style APP_CTRL fill:#6366f1,color:#fff
```

### Components

| Component | Purpose |
|---|---|
| **argocd-server** | Serves the Web UI and API. Used by the `argocd` CLI and CI integrations. |
| **argocd-repo-server** | Clones Git repositories, renders Helm/Kustomize manifests, and caches results in Redis. |
| **argocd-application-controller** | Watches Application resources, compares desired (Git) vs live (cluster) state, and syncs on demand or automatically. |
| **dex-server** | OpenID Connect (OIDC) provider for SSO integration (GitHub, GitLab, LDAP). |
| **notifications-controller** | Sends notifications (Slack, email, GitHub commit status) on sync events. |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ArgoCD Component Connections

The architecture diagram above shows all components but may not make the data-flow obvious. This flowchart focuses on the request path — from a developer triggering a sync to manifests landing in the cluster.

```mermaid
flowchart LR
    DEV["Developer / Operator"]
    API["argocd-server<br/>(API + Web UI)"]
    DEX["dex-server<br/>(SSO / OIDC)"]
    REDIS[("Redis<br/>manifest cache")]
    REPO["argocd-repo-server<br/>(manifest renderer)"]
    GIT[("Git / Helm /<br/>OCI source")]
    CTRL["argocd-application-controller<br/>(reconciler)"]
    NOTIF["notifications-controller"]
    K8S["Target Kubernetes<br/>cluster(s)"]

    DEV -->|"login via browser or CLI"| API
    API -->|"authenticate via OIDC"| DEX
    DEX -->|"token"| API
    API -->|"request manifests"| REPO
    REPO -->|"check cache"| REDIS
    REPO -->|"cache miss:<br/>clone / fetch"| GIT
    GIT -->|"raw manifests"| REPO
    REPO -->|"rendered manifests"| CTRL
    CTRL -->|"request manifests"| REPO
    CTRL -->|"compare vs live state"| K8S
    CTRL -->|"apply diff (sync)"| K8S
    CTRL -->|"emit sync event"| NOTIF
    NOTIF -->|"Slack / email / webhook"| DEV
```

Two things to note: First, `argocd-repo-server` is the CPU-intensive component — it runs `helm template`, `kustomize build`, and custom plugins for every diff and sync. Sizing it correctly matters. Second, `argocd-application-controller` is the component that compares and syncs resources in target clusters. The API server also reads cluster resources (for the UI, logs and manual actions), but it does not run the reconcile loop.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Sync Flow Sequence

Understanding the full lifecycle of a change — from a developer's `git push` to a healthy Kubernetes deployment — helps you interpret ArgoCD's UI status and know which component to investigate when things go wrong.

```mermaid
sequenceDiagram
    participant Dev as "Developer"
    participant Git as "Git Repository"
    participant CTRL as "argocd-application-controller"
    participant REPO as "argocd-repo-server"
    participant K8S as "Kubernetes Cluster"
    participant UI as "ArgoCD UI / CLI"

    Dev->>Git: git push (new image tag or config change)

    Note over CTRL: polls every ~3 min (or webhook)
    CTRL->>REPO: fetch + render manifests for app
    REPO->>Git: git clone / pull latest commit
    Git-->>REPO: manifests at HEAD
    REPO-->>CTRL: rendered manifest set

    CTRL->>K8S: get live resource state
    K8S-->>CTRL: live manifest set

    CTRL->>CTRL: diff desired vs live
    CTRL->>UI: status = OutOfSync

    alt Manual sync policy
        Dev->>UI: clicks SYNC button
        UI->>CTRL: trigger sync
    else Automated sync policy
        CTRL->>CTRL: auto-triggers sync
    end

    CTRL->>K8S: kubectl apply (client-side apply by default, server-side is opt-in)
    K8S-->>CTRL: resources created / updated

    loop Health check polling
        CTRL->>K8S: check Deployment.status
        K8S-->>CTRL: availableReplicas / conditions
    end

    CTRL->>UI: status = Synced + Healthy
```

The `OutOfSync` state does not mean something is broken — it simply means ArgoCD has detected a diff and is waiting to apply it. With `automated` sync policy this happens transparently; with manual sync policy it waits for human approval, making it useful as a lightweight deployment gate for production environments.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Application CR Fields Overview

The `Application` custom resource is the central object in ArgoCD. Every field has a specific role in the GitOps pipeline.

```mermaid
graph TD
    APP["Application CR<br/>argoproj.io/v1alpha1"]

    APP --> META["metadata<br/>name, namespace, finalizers"]
    APP --> SPEC["spec"]

    SPEC --> PROJECT["project<br/>RBAC boundary"]
    SPEC --> SOURCE["source<br/>(or sources[])"]
    SPEC --> DEST["destination<br/>server + namespace"]
    SPEC --> POLICY["syncPolicy"]
    SPEC --> IGNORE["ignoreDifferences"]
    SPEC --> INFO["info[]<br/>UI links / annotations"]

    SOURCE --> REPO_URL["repoURL<br/>Git or Helm repo"]
    SOURCE --> REV["targetRevision<br/>branch / tag / SHA"]
    SOURCE --> PATH["path<br/>(for Git sources)"]
    SOURCE --> HELM_CFG["helm<br/>values, valueFiles, parameters"]
    SOURCE --> KUST_CFG["kustomize<br/>images, namePrefix, patches"]

    DEST --> SERVER["server<br/>https://kubernetes.default.svc<br/>or external cluster URL"]
    DEST --> NS["namespace"]

    POLICY --> AUTO["automated<br/>prune + selfHeal"]
    POLICY --> OPTS["syncOptions<br/>CreateNamespace, PruneLast, ..."]
    POLICY --> RETRY["retry<br/>limit + backoff"]

    style APP fill:#6366f1,color:#fff
    style SPEC fill:#0f766e,color:#fff
    style SOURCE fill:#0f766e,color:#fff
    style DEST fill:#0f766e,color:#fff
    style POLICY fill:#0f766e,color:#fff
```

The `ignoreDifferences` field is frequently overlooked but critical for real-world usage. Without it, resources managed by controllers (HPA changing `spec.replicas`, cert-manager updating certificate annotations) will constantly show `OutOfSync`, creating noise that obscures genuine drift.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing ArgoCD via Helm

> **4 GB node:** Argo CD needs about 0.6-1.0 GB with the values file below (more without it). Uninstall Flux (Lesson 02, `flux uninstall --silent`) and kube-prometheus-stack (Module 10) before you install it. See the sizing table in [Module 10, Fitting Modules 10-13 on one 4 GB node](../10_monitoring/01_prometheus_stack.md#fitting-modules-10-13-on-one-4-gb-node), and check `free -m` first (at least 1.5 GB available).

Skipped the teardown at the end of the [Lesson 02 lab](02_flux_install_and_setup.md#lab)? Run it now: it removes the lab apps first, then Flux. This block only checks that Flux is gone, and uninstalls it if not (apps Flux deployed would stay):

```bash
command -v flux >/dev/null && kubectl get ns flux-system >/dev/null 2>&1 && flux uninstall --silent || echo "Flux not installed"
free -m
```

### Add the Helm repo

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
```

### Create the namespace

```bash
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
```

### Install

There are two ways to install. **Choose ONE**; the values-file variant is the recommended one on a 4 GB node, and the `--set` block only runs if you set `USE_SET_FLAGS=yes` in it. Each block skips the install if the release `argocd` already exists. The [Lab](#lab) also installs Argo CD, but skips that step if the release already exists.

**With `--set` flags (choose ONE):**

```bash
# No resource limits: on a 4 GB node use the values-file block below instead.
( USE_SET_FLAGS=REPLACE_ME
[ "$USE_SET_FLAGS" = yes ] || { echo "Skipped: using the values-file install below"; exit 0; }
# --version pins the chart: argo-cd chart 10.20.4 = Argo CD v3.6.4
helm status argocd -n argocd >/dev/null 2>&1 && echo "Argo CD already installed" || \
helm install argocd argo/argo-cd \
  --namespace argocd \
  --version 10.20.4 \
  --set server.service.type=NodePort \
  --set server.service.nodePortHttp=30080 \
  --set server.service.nodePortHttps=30443 )
```

**With a values file (choose ONE), recommended on a 4 GB node** because it sets resource requests and limits. Note that `server.insecure: true` makes argocd-server speak plain HTTP; use `--plaintext` instead of `--insecure` with `argocd login` then. The block writes the file, then installs:

```bash
cat > argocd-values.yaml <<'EOF'
server:
  service:
    type: NodePort
    nodePortHttp: 30080
    nodePortHttps: 30443
  resources:
    requests:
      cpu: 50m
      memory: 128Mi
    limits:
      cpu: 500m
      memory: 256Mi

configs:
  params:
    server.insecure: true   # serve plain HTTP from argocd-server (let Traefik terminate TLS)

repoServer:
  resources:
    requests:
      cpu: 50m
      memory: 128Mi
    limits:
      cpu: 500m
      memory: 256Mi

applicationSet:
  resources:
    requests:
      cpu: 20m
      memory: 64Mi
    limits:
      cpu: 200m
      memory: 128Mi

controller:
  resources:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      cpu: 1000m
      memory: 512Mi

redis:
  resources:
    requests:
      cpu: 20m
      memory: 32Mi
    limits:
      cpu: 100m
      memory: 64Mi
EOF

helm status argocd -n argocd >/dev/null 2>&1 && echo "Argo CD already installed" || \
helm install argocd argo/argo-cd \
  --namespace argocd \
  --version 10.20.4 \
  --values argocd-values.yaml
```

### Verify

```bash
kubectl get pods -n argocd
# NAME                                              READY   STATUS    RESTARTS
# argocd-server-xxxx                                1/1     Running   0
# argocd-repo-server-xxxx                           1/1     Running   0
# argocd-application-controller-0                   1/1     Running   0
# argocd-notifications-controller-xxxx              1/1     Running   0
# argocd-dex-server-xxxx                            1/1     Running   0
# argocd-redis-xxxx                                 1/1     Running   0
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Accessing the UI

### Port-forward (quick access)

The port-forward runs in the background, so you can keep using this terminal; the later blocks reuse `localhost:8080`. Stop it when you are done with `kill %1` (or `pkill -f "port-forward svc/argocd-server"`; the Lab teardown does this).

```bash
kubectl port-forward svc/argocd-server -n argocd 8080:443 >/dev/null 2>&1 &
sleep 2
# Access at https://localhost:8080 (self-signed cert warning is expected;
# with the values-file install, server.insecure: true, it is plain http://localhost:8080)
```

### NodePort access

If you set `server.service.type=NodePort`:

```
https://<node-ip>:30443
```

### Expose via Traefik IngressRoute

```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: argocd
  namespace: argocd
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`argocd.example.com`)
      kind: Rule
      services:
        - name: argocd-server
          port: 80          # use port 80 if argocd-server runs with --insecure
  tls:
    certResolver: letsencrypt
```

> Set `configs.params."server.insecure": true` (the `--insecure` flag) when TLS is terminated at the ingress layer.

### Standard Kubernetes Ingress

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: argocd-server
  namespace: argocd
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
    cert-manager.io/cluster-issuer: letsencrypt-prod
spec:
  ingressClassName: traefik
  tls:
    - hosts:
        - argocd.example.com
      secretName: argocd-server-tls
  rules:
    - host: argocd.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: argocd-server
                port:
                  number: 80
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Initial Admin Password

ArgoCD auto-generates an initial admin password and stores it in a Secret:

```bash
# Get the initial admin password
kubectl get secret argocd-initial-admin-secret \
  -n argocd \
  -o jsonpath="{.data.password}" | base64 --decode
echo   # add newline
```

Login with username `admin` and the decoded password.

### Change the password

This needs the `argocd` CLI: [install it](#install-the-cli) first. Set your new password on the first line. The initial secret is only deleted if the login and the password change both succeed, so you can't lose the only copy of the password.

```bash
NEW_PW="REPLACE_ME"
ARGOCD_PW=$(kubectl get secret argocd-initial-admin-secret -n argocd \
  -o jsonpath="{.data.password}" | base64 -d)

# Port-forward in the background (stop it later with: kill %1)
kubectl port-forward svc/argocd-server -n argocd 8080:443 >/dev/null 2>&1 &
sleep 3

if [ "$NEW_PW" = REPLACE_ME ]; then
  echo "set NEW_PW first"
elif ! command -v argocd >/dev/null; then
  echo "install the argocd CLI first"
else
  # --plaintext if argocd-server serves plain HTTP (values-file install), else --insecure
  ARGO_TLS=$([ "$(kubectl get cm argocd-cmd-params-cm -n argocd -o jsonpath='{.data.server\.insecure}' 2>/dev/null)" = true ] && echo --plaintext || echo --insecure)
  argocd login localhost:8080 --username admin --password "$ARGOCD_PW" $ARGO_TLS &&
  argocd account update-password --current-password "$ARGOCD_PW" --new-password "$NEW_PW" &&
  kubectl delete secret argocd-initial-admin-secret -n argocd
fi
```

**Lost the admin password?** Remove the stored hash and restart argocd-server; it then generates a new initial password in `argocd-initial-admin-secret`. Only run this if you really lost it: set `RESET=yes` on the first line. The restart ends any running port-forward to argocd-server, so the block starts a new one:

```bash
( RESET=REPLACE_ME
  [ "$RESET" = yes ] || { echo "Skipped: set RESET=yes only if you lost the password"; exit 0; }
  kubectl -n argocd patch secret argocd-secret \
    -p '{"data": {"admin.password": null, "admin.passwordMtime": null}}'
  kubectl -n argocd rollout restart deployment/argocd-server
  kubectl -n argocd rollout status deployment/argocd-server --timeout=180s
  pkill -f "port-forward svc/argocd-server" || true
  kubectl port-forward svc/argocd-server -n argocd 8080:443 >/dev/null 2>&1 &
  sleep 3
  echo "New password: $(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)" )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Creating an Application via the UI

1. Click **+ NEW APP** in the top left of the ArgoCD UI.
2. Fill in the form:

| Field | Value |
|---|---|
| **Application Name** | `nginx-demo` |
| **Project** | `default` |
| **Sync Policy** | `Automatic` (or Manual) |
| **Repository URL** | `https://github.com/your-org/your-repo` |
| **Revision** | `HEAD` |
| **Path** | `deploy/nginx` |
| **Cluster** | `https://kubernetes.default.svc` (in-cluster) |
| **Namespace** | `default` |

3. Click **CREATE**.
4. ArgoCD fetches the manifests, shows a **diff**, and syncs if automated.
5. Click into the application to see the resource graph.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Creating an Application via YAML

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: nginx-demo
  namespace: argocd
  # Finalizer ensures ArgoCD deletes managed resources when the Application is deleted
  # (foreground cascading delete; use .../background to not wait for them)
  finalizers:
    - resources-finalizer.argocd.argoproj.io/foreground
spec:
  project: default

  # ---- Source: where to get the manifests from ----
  source:
    repoURL: https://github.com/my-org/my-infra-repo
    targetRevision: main
    path: deploy/nginx

  # Alternative: Helm chart source
  # source:
  #   repoURL: https://stefanprodan.github.io/podinfo
  #   chart: podinfo
  #   targetRevision: 6.17.0
  #   helm:
  #     values: |
  #       replicaCount: 2

  # ---- Destination: where to deploy ----
  destination:
    server: https://kubernetes.default.svc   # in-cluster
    namespace: default

  # ---- Sync policy ----
  syncPolicy:
    automated:
      prune: true        # delete resources removed from Git
      selfHeal: true     # re-sync if cluster state drifts from Git
      allowEmpty: false  # never sync an empty set of resources
    syncOptions:
      - CreateNamespace=true     # create destination namespace if missing
      - PrunePropagationPolicy=foreground
      - PruneLast=true           # delete removed resources last (safer)
    retry:
      limit: 5
      backoff:
        duration: 5s
        factor: 2
        maxDuration: 3m

  # ---- Health ignore rules ----
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers:
        - /spec/replicas   # ignore manual replica scaling
```

Apply (**explanation only:** the example points at a placeholder repo and is not saved as a file; the [Lab](#lab) applies a real Application from `labs/argocd-application.yaml`):

```text
kubectl apply -f my-application.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Sync Policies

### Manual sync

The application is not synced automatically. You trigger sync via:
- ArgoCD UI → click **SYNC**
- `argocd app sync nginx-demo`
- A webhook event

Use manual sync when:
- You want human approval before deploying to production.
- You are deploying stateful workloads that need careful ordering.

### Automated sync

```yaml
syncPolicy:
  automated:
    prune: true       # IMPORTANT: without this, deleted resources are never removed
    selfHeal: true    # re-sync if someone manually modifies the cluster
```

With `automated`, ArgoCD syncs:
- When a new commit is pushed to the source repository.
- When drift is detected (with `selfHeal: true`).
- Every 3 minutes as a fallback poll (configurable).

### `prune: true` — important consideration

Without `prune: true`, if you delete a resource from Git, it **remains in the cluster**. Always enable prune unless you have a specific reason not to.

### `selfHeal: true` — important consideration

With `selfHeal: true`, **any manual change to the cluster is immediately reverted**. This is the true GitOps model but can surprise operators who are used to ad-hoc `kubectl edit`. Only enable in environments where Git is truly the single source of truth.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## App Health and Sync Status

### Sync status

| Status | Meaning |
|---|---|
| **Synced** | Cluster state matches Git |
| **OutOfSync** | Diff detected between Git and cluster |
| **Unknown** | Cannot determine (usually a permissions issue) |

### Health status

| Status | Meaning |
|---|---|
| **Healthy** | All resources pass health checks (Deployments ready, Services up, etc.) |
| **Progressing** | Resources are being created or updated |
| **Degraded** | Resources failed health check (e.g., Deployment not available) |
| **Suspended** | The resource is suspended, for example a paused Rollout or a suspended CronJob |
| **Missing** | Resources defined in Git do not exist in the cluster |
| **Unknown** | Health cannot be determined |

### Resource-level health

ArgoCD has built-in health checks for common resource types:
- `Deployment` — checks `status.availableReplicas >= spec.replicas`
- `StatefulSet` — checks ready replicas
- `DaemonSet` — checks desired == ready
- `Ingress` — checks load balancer IP is assigned
- `PersistentVolumeClaim` — checks `Bound` phase

Custom health checks can be written in Lua.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Useful argocd CLI Commands

### Install the CLI

```bash
# Linux (pinned to v3.6.4; newer releases: https://github.com/argoproj/argo-cd/releases)
curl -sSL -o argocd https://github.com/argoproj/argo-cd/releases/download/v3.6.4/argocd-linux-amd64
chmod +x argocd
sudo mv argocd /usr/local/bin/
argocd version --client
```

### Authentication

> **Explanation only: don't run this block.** `argocd.example.com` is a placeholder Ingress host. The [Lab](#lab) logs in through the port-forward.

```text
# The password: the initial one (if not changed yet) or the one you set
ARGOCD_PW=$(kubectl get secret argocd-initial-admin-secret -n argocd \
  -o jsonpath="{.data.password}" | base64 -d)

# Login through an Ingress (replace the host with yours)
argocd login argocd.example.com --username admin --password "$ARGOCD_PW"

# Login with port-forward
argocd login localhost:8080 --insecure --username admin --password "$ARGOCD_PW"

# Logout
argocd logout argocd.example.com
```

### Managing applications

> **Explanation only: don't run this block.** `nginx-demo` is the example app from the UI section, which the course doesn't create; `argocd app delete` also asks for confirmation. Try the same commands on the Lab's `podinfo-helm-demo` app instead.

```text
# List all applications
argocd app list
kubectl get pods -n podinfo   # podinfo listens on 9898

# Get detailed status of an app
argocd app get nginx-demo

# Sync an app (deploy now)
argocd app sync nginx-demo

# Sync with prune (delete removed resources)
argocd app sync nginx-demo --prune

# Sync a specific resource within an app
argocd app sync nginx-demo --resource apps:Deployment:nginx

# Diff — show what would change
argocd app diff nginx-demo

# Delete an app (and its resources if finalizer is set)
argocd app delete nginx-demo
```

### Managing repositories

> **Explanation only: don't run this block.** The repo URL and token are placeholders.

```text
# Add a private repo
argocd repo add https://github.com/my-org/my-private-repo \
  --username git \
  --password ghp_xxxxx

# List configured repos
argocd repo list
```

### Managing clusters

```bash
# List clusters ArgoCD manages
argocd cluster list

# Add an external cluster: use a context name from `kubectl config get-contexts`
CONTEXT="REPLACE_ME"
if [ "$CONTEXT" = REPLACE_ME ]; then echo "set CONTEXT first"; else argocd cluster add "$CONTEXT"; fi
```

### Viewing logs and events

> **Explanation only: don't run this block.** It uses the example `nginx-demo` app, which the course doesn't create.

```text
# View application events
argocd app get nginx-demo --show-operation

# View resource logs (pod logs via ArgoCD)
argocd app logs nginx-demo --kind Pod --name nginx-xxxx
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
cd ~/course_k3s/11_gitops   # the lab files are in labs/

# 1. Install ArgoCD (skipped if you already installed it above)
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm status argocd -n argocd >/dev/null 2>&1 || \
  helm install argocd argo/argo-cd \
    --namespace argocd \
    --create-namespace \
    --version 10.20.4 \
    --set server.service.type=NodePort \
    --set server.service.nodePortHttps=30443

# 2. Wait for pods to be ready
kubectl rollout status deployment/argocd-server -n argocd --timeout=300s

# 3. Install the argocd CLI if it is missing (see "Install the CLI" above)
command -v argocd >/dev/null || {
  curl -sSL -o argocd https://github.com/argoproj/argo-cd/releases/download/v3.6.4/argocd-linux-amd64
  chmod +x argocd && sudo mv argocd /usr/local/bin/
}

# 4. Get the admin password. If you already changed it, set ARGOCD_PW to
#    your new password instead.
ARGOCD_PW=$(kubectl get secret argocd-initial-admin-secret -n argocd \
  -o jsonpath="{.data.password}" | base64 -d)

# 5. Port-forward and login
kubectl port-forward svc/argocd-server -n argocd 8080:443 >/dev/null 2>&1 &
sleep 3
# --plaintext if argocd-server serves plain HTTP (values-file install), else --insecure
ARGO_TLS=$([ "$(kubectl get cm argocd-cmd-params-cm -n argocd -o jsonpath='{.data.server\.insecure}' 2>/dev/null)" = true ] && echo --plaintext || echo --insecure)
argocd login localhost:8080 \
  --username admin \
  --password "$ARGOCD_PW" \
  $ARGO_TLS

# 6. Apply the lab Application from labs/argocd-application.yaml
#    Expected on Kubernetes 1.37+: one "Warning: metadata.finalizers: ... prefer a
#    domain-qualified finalizer name" line. It comes from the AppProject, whose
#    finalizer Argo CD only recognises in that exact form. It is harmless.
kubectl apply -f labs/argocd-application.yaml

# 7. Wait for sync and health (`argocd app get` has no --watch flag)
argocd app wait podinfo-helm-demo --sync --health --timeout 300

# 8. Check health
argocd app list
kubectl get pods -n podinfo   # podinfo listens on 9898
```

**Tear down when you finish the lab.** Run this before you move on: Argo CD takes 0.6-1.0 GB, and [Module 19](../19_end_to_end_lab/02_platform_setup.md) deploys its own podinfo into the same `podinfo` namespace with Flux, so a leftover Argo CD Application (with `selfHeal`) would fight it. Delete the Application first, while the Argo CD controller still runs, so its finalizer removes podinfo too:

```bash
cd ~/course_k3s/11_gitops
# Application and AppProject first: the controller cascades the delete to the
# podinfo resources. Argo CD leaves the namespace it created, so delete it too.
kubectl delete -f labs/argocd-application.yaml --ignore-not-found --wait=true
kubectl delete ns podinfo --ignore-not-found

# Stop any Argo CD port-forwards from this lesson
pkill -f "port-forward svc/argocd-server" || true

# Then Argo CD itself. The chart keeps its CRDs on uninstall (crds.keep=true), so delete them too.
helm uninstall argocd -n argocd --ignore-not-found
kubectl delete ns argocd --ignore-not-found
kubectl delete crd applications.argoproj.io applicationsets.argoproj.io appprojects.argoproj.io --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Argo CD — Getting Started](https://argo-cd.readthedocs.io/en/stable/getting_started/)
- [Argo CD — Declarative Setup](https://argo-cd.readthedocs.io/en/stable/operator-manual/declarative-setup/)
- [Argo CD — Application Specification](https://argo-cd.readthedocs.io/en/stable/user-guide/application-specification/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

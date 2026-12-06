# Gitea + Act Runner (On-Premises)
> Module 12 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Gitea Overview](#gitea-overview)
  - [Gitea vs GitHub vs GitLab](#gitea-vs-github-vs-gitlab)
- [Installing Gitea with Helm on k3s](#installing-gitea-with-helm-on-k3s)
  - [Add the Helm repository](#add-the-helm-repository)
  - [Create namespace](#create-namespace)
  - [Create values file](#create-values-file)
  - [Install](#install)
  - [Verify](#verify)
  - [Expose via Traefik IngressRoute (optional)](#expose-via-traefik-ingressroute-optional)
- [Act Runner Overview](#act-runner-overview)
  - [Compatibility](#compatibility)
- [Installing Act Runner](#installing-act-runner)
  - [Step 1: Register a runner token in Gitea](#step-1-register-a-runner-token-in-gitea)
  - [Step 2: Create a ConfigMap and Secret for the runner](#step-2-create-a-configmap-and-secret-for-the-runner)
  - [Step 3: Deploy Act Runner as a Deployment](#step-3-deploy-act-runner-as-a-deployment)
  - [Step 4: Verify registration](#step-4-verify-registration)
- [Writing a Gitea Actions Workflow](#writing-a-gitea-actions-workflow)
  - [Basic workflow structure](#basic-workflow-structure)
  - [Context variable mapping](#context-variable-mapping)
- [Air-Gapped Environments](#air-gapped-environments)
  - [Pre-pulling action images](#pre-pulling-action-images)
  - [Using a local container registry](#using-a-local-container-registry)
  - [Pre-caching runner base images](#pre-caching-runner-base-images)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

For teams that cannot use GitHub (for security, compliance, or network reasons), Gitea provides a self-hosted, lightweight Git service. Its **Act Runner** is compatible with GitHub Actions workflow syntax, enabling you to reuse the same CI/CD patterns from Lesson 02 on your own infrastructure.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Gitea Overview

Gitea is an open-source, self-hosted Git service written in Go. It provides:

- Git repository hosting (push, pull, fork, PR workflow)
- Issue tracking, project boards, wikis
- Container registry (built-in, compatible with Docker push/pull)
- **Actions** — GitHub Actions-compatible CI/CD (introduced in Gitea 1.19+)
- Package registry (npm, PyPI, Helm, Maven, etc.)

### Gitea vs GitHub vs GitLab

| Feature | Gitea | GitHub | GitLab |
|---|---|---|---|
| Self-hosted | Yes (primary use case) | No | Yes |
| Resource usage | ~50 MB RAM | N/A | ~4 GB RAM (full install) |
| Actions compatibility | GitHub Actions syntax | Native | GitLab CI syntax |
| Container registry | Built-in | GHCR | Built-in |
| Air-gap friendly | Excellent | No | Yes (complex) |
| License | MIT | Proprietary | MIT CE / Proprietary EE |

```mermaid
flowchart TD
    subgraph Cluster["k3s Cluster"]
        subgraph Gitea["Gitea (namespace: gitea)"]
            GIT["Gitea Server Git + UI + API"]
            REG[Container Registry port 5000]
            DB[(PostgreSQL)]
        end

        subgraph Runner["Act Runner (namespace: gitea)"]
            AR[Act Runner workflow executor]
        end

        subgraph Apps["Application Namespace"]
            DEPLOY[Your App Deployment]
        end

        AR -->|git clone| GIT
        AR -->|push image| REG
        AR -->|helm upgrade| DEPLOY
        DEPLOY -->|imagePull| REG
        GIT --> DB
    end

    subgraph Developer
        DEV[Developer] -->|git push| GIT
        GIT -->|webhook trigger| AR
    end
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Gitea with Helm on k3s

> **Versions:** this lesson uses the Gitea Helm chart 12.7.0, which deploys Gitea 1.27.0 (the chart's `appVersion`). Gitea is moving to a new version scheme (28.x); those releases ship with the 13.x chart line, which is still a release candidate at the time of writing. Tutorials that mention 1.2x or 28.x describe the same product. The runner is now `gitea/runner` (source: gitea.com/gitea/runner, binary `gitea-runner`, tested here with 6.1.0); the old `gitea/act_runner` image is deprecated. Check dl.gitea.com/charts and Docker Hub for newer versions.

### Add the Helm repository

```bash
helm repo add gitea-charts https://dl.gitea.com/charts/
helm repo update
```

### Create namespace

```bash
kubectl create namespace gitea
```

### Create values file

```yaml
# gitea-values.yaml
gitea:
  admin:
    username: gitea-admin
    password: "CHANGE_ME"       # placeholder: use gitea.admin.existingSecret or --set from a variable
    email: "admin@example.com"
  config:
    server:
      DOMAIN: gitea.example.com
      ROOT_URL: "http://gitea.example.com"
      SSH_DOMAIN: gitea.example.com
    database:
      DB_TYPE: postgres
    repository:
      DEFAULT_BRANCH: main
    # Enable Actions (Gitea CI/CD)
    actions:
      ENABLED: true

service:
  http:
    type: NodePort
    nodePort: 30380
  ssh:
    type: NodePort
    nodePort: 30022

# PostgreSQL dependency
postgresql-ha:
  enabled: true
  postgresql:
    resources:
      requests:
        cpu: 50m
        memory: 128Mi
      limits:
        cpu: 200m
        memory: 256Mi

# Persistence
persistence:
  enabled: true
  storageClass: local-path
  size: 10Gi

resources:
  requests:
    cpu: 100m
    memory: 256Mi
  limits:
    cpu: 500m
    memory: 512Mi
```

### Install

```bash
helm install gitea gitea-charts/gitea \
  --namespace gitea \
  --values gitea-values.yaml \
  --version 12.7.0
```

### Verify

```bash
kubectl get pods -n gitea
# gitea-<hash>               1/1     Running   0   (the chart runs Gitea as a Deployment)
# gitea-postgresql-ha-0      1/1     Running   0

# Access via NodePort
# http://<node-ip>:30380
```

### Expose via Traefik IngressRoute (optional)

```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: gitea
  namespace: gitea
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`gitea.example.com`)
      kind: Rule
      services:
        - name: gitea-http
          port: 3000
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Act Runner Overview

Act Runner is Gitea's native CI runner. It:

- Polls Gitea for pending workflow jobs.
- Executes jobs in Docker containers (or on the host for rootless setups).
- Is compatible with most GitHub Actions syntax and many marketplace actions.
- Can run entirely air-gapped using local Docker images.

### Compatibility

| GitHub Actions feature | Act Runner support |
|---|---|
| `on: push`, `on: pull_request` | Full |
| `runs-on: ubuntu-latest` | Maps to a local Docker image |
| `uses: actions/checkout@v7` | Supported (uses local copy or fetches from GitHub) |
| `uses: docker/build-push-action@v7` | Supported |
| `jobs.<job>.needs` | Full |
| `jobs.<job>.environment` | Partial (no approval gates) |
| `concurrency` | Supported |
| GitHub Actions Cache | Supported (with Gitea cache provider) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Act Runner

### Step 1: Register a runner token in Gitea

1. Log in to Gitea as admin.
2. Go to **Site Administration → Actions → Runners → Create new runner**.
3. Copy the registration token.

Or via API:

```bash
# Create a runner registration token via API
curl -X POST \
  -H "Content-Type: application/json" \
  -u "gitea-admin:${GITEA_ADMIN_PASSWORD}" \
  http://gitea.example.com/api/v1/admin/actions/runners/registration-token
# Response: {"token":"<runner-registration-token>"}
```

### Step 2: Create a ConfigMap and Secret for the runner

```yaml
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: act-runner-config
  namespace: gitea
data:
  config.yaml: |
    log:
      level: info
    runner:
      file: .runner
      capacity: 2             # number of concurrent jobs
      timeout: 3h
      insecure: false
    cache:
      enabled: true
      dir: /cache
    container:
      network: bridge
      privileged: false
      options: ""
      workdir_parent: /workspace
      # Use local Docker images for common actions
      # (pre-pull these in air-gapped environments)
      valid_volumes:
        - /workspace
        - /cache
    host:
      workdir_parent: /workspace
---
apiVersion: v1
kind: Secret
metadata:
  name: act-runner-secret
  namespace: gitea
type: Opaque
stringData:
  GITEA_RUNNER_REGISTRATION_TOKEN: "REPLACE_WITH_ACTUAL_TOKEN"
```

### Step 3: Deploy Act Runner as a Deployment

```yaml
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: act-runner
  namespace: gitea
spec:
  replicas: 1
  selector:
    matchLabels:
      app: act-runner
  template:
    metadata:
      labels:
        app: act-runner
    spec:
      # k3s nodes run containerd, NOT Docker — there is no /var/run/docker.sock to mount.
      # The runner's `docker://` job labels need a Docker daemon, so we run one as a
      # privileged docker:dind sidecar and point the runner at it over TCP.
      # DinD is needed here because the runner starts each job in its own container.
      # (For a daemonless alternative, build with Kaniko or rootless Buildah in the workflow.)
      volumes:
        - name: dind-storage
          emptyDir: {}
        - name: runner-config
          configMap:
            name: act-runner-config
        # emptyDir: registration data is lost on a pod restart, so the runner registers
        # again and shows up as a new runner. For a long-lived runner use a PVC here.
        - name: runner-data
          emptyDir: {}
        - name: cache
          emptyDir: {}
      containers:
        - name: act-runner
          image: gitea/runner:6.1.0
          command:
            - sh
            - -c
            - |
              gitea-runner register \
                --no-interactive \
                --instance http://gitea-http.gitea.svc.cluster.local:3000 \
                --token ${GITEA_RUNNER_REGISTRATION_TOKEN} \
                --name k3s-runner \
                --labels ubuntu-latest:docker://node:26-trixie,ubuntu-24.04:docker://node:26-trixie \
              && gitea-runner daemon --config /config/config.yaml
          env:
            - name: GITEA_RUNNER_REGISTRATION_TOKEN
              valueFrom:
                secretKeyRef:
                  name: act-runner-secret
                  key: GITEA_RUNNER_REGISTRATION_TOKEN
            - name: GITEA_INSTANCE_URL
              value: "http://gitea-http.gitea.svc.cluster.local:3000"
            - name: DOCKER_HOST            # talk to the dind sidecar, not a host socket
              value: "tcp://localhost:2375"
          volumeMounts:
            - name: runner-config
              mountPath: /config
            - name: runner-data
              mountPath: /data
            - name: cache
              mountPath: /cache
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: 1000m
              memory: 1Gi

        # Docker-in-Docker sidecar — the Docker daemon the runner builds against.
        - name: dind
          image: docker:29-dind
          securityContext:
            privileged: true            # dind requires a privileged container
          env:
            - name: DOCKER_TLS_CERTDIR   # disable TLS; daemon listens on tcp://localhost:2375
              value: ""
          volumeMounts:
            - name: dind-storage
              mountPath: /var/lib/docker
```

### Step 4: Verify registration

```bash
kubectl rollout status deployment/act-runner -n gitea --timeout=300s
kubectl logs -n gitea deployment/act-runner -c act-runner --tail=50
# Look for: "Runner registered successfully"
# To follow the log live, run it with -f on its own and stop with Ctrl+C

# Also check in Gitea UI:
# Site Administration → Actions → Runners
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Writing a Gitea Actions Workflow

Gitea Actions workflows live in `.gitea/workflows/` (not `.github/workflows/`).

### Basic workflow structure

```yaml
# .gitea/workflows/deploy.yml
name: Build and Deploy

on:
  push:
    branches: [main]

jobs:
  build:
    runs-on: ubuntu-latest   # maps to the label you set in the runner

    steps:
      - uses: actions/checkout@v7

      - name: Build image
        run: docker build -t registry.example.com/my-app:${{ gitea.sha }} .

      - name: Push image
        run: docker push registry.example.com/my-app:${{ gitea.sha }}
```

> **Why `docker` here:** job steps talk to the runner's Docker-in-Docker sidecar (Step 3), so they use the `docker` CLI. The job image must include the Docker CLI. Outside the runner, use `podman` for the same commands.

> **Note:** In Gitea Actions, use `${{ gitea.sha }}` instead of `${{ github.sha }}`. Most other context variables follow the same pattern with `gitea.` prefix.

### Context variable mapping

| GitHub Actions | Gitea Actions |
|---|---|
| `github.sha` | `gitea.sha` |
| `github.ref` | `gitea.ref` |
| `github.actor` | `gitea.actor` |
| `github.repository` | `gitea.repository` |
| `github.server_url` | `gitea.server_url` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Air-Gapped Environments

One of Gitea's strongest advantages is operating in fully air-gapped networks.

### Pre-pulling action images

In an air-gapped environment, `uses: actions/checkout@v7` would fail because it tries to pull from GitHub. Solutions:

#### Option 1: Mirror actions to Gitea

Clone popular actions to your Gitea instance:

```bash
# On a machine with internet access
git clone https://github.com/actions/checkout.git
git clone https://github.com/docker/build-push-action.git
git clone https://github.com/docker/login-action.git
git clone https://github.com/docker/metadata-action.git

# Push to your Gitea instance
# (create an "actions" organisation in Gitea first)
cd checkout
git remote add gitea http://gitea.example.com/actions/checkout.git
git push gitea --all
git push gitea --tags    # `uses: actions/checkout@v7` resolves the v7 tag
```

Then reference local actions:

```yaml
steps:
  - uses: actions/checkout@v7    # Gitea resolves this against its local mirror
```

Configure Gitea to use the local mirror:

```ini
# app.ini → [actions] section
[actions]
DEFAULT_ACTIONS_URL = self   # resolve `uses: org/repo` against this Gitea (valid values: github, self)
```

#### Option 2: Use shell steps instead of Actions

For maximum air-gap compatibility, avoid `uses:` entirely:

```yaml
steps:
  - name: Checkout
    run: |
      git clone http://gitea.example.com/my-org/my-app.git .
      git checkout ${{ gitea.sha }}

  - name: Build
    run: docker build -t registry.example.com/my-app:${{ gitea.sha }} .
```

### Using a local container registry

In air-gapped environments, all images come from your local registry:

```yaml
# .gitea/workflows/deploy.yml
env:
  REGISTRY: registry.example.com   # local registry, no internet needed
  IMAGE_NAME: my-app

steps:
  - name: Login to local registry
    run: |
      echo "${{ secrets.REGISTRY_PASSWORD }}" | \
        docker login ${{ env.REGISTRY }} \
        -u ${{ secrets.REGISTRY_USER }} \
        --password-stdin

  - name: Build and push
    run: |
      docker build -t ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ gitea.sha }} .
      docker push ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ gitea.sha }}
```

### Pre-caching runner base images

Pull the images you need on a machine with internet access, save them, and load them into the runner's DinD daemon (jobs pull from there, not from containerd):

```bash
# On a machine with internet access
podman pull docker.io/library/node:26-trixie       # for ubuntu-latest label
podman pull docker.io/library/golang:1.27-alpine   # for Go builds
podman pull docker.io/library/python:3.14-slim     # for Python builds
podman pull docker.io/library/busybox:1.38         # used by the lab workflow's smoke test

# Save to a tar for offline transfer
podman save docker.io/library/node:26-trixie | gzip > node-26-trixie.tar.gz

# On the air-gapped cluster: load the tar into the DinD sidecar
gunzip -c node-26-trixie.tar.gz \
  | kubectl exec -i -n gitea deploy/act-runner -c dind -- docker load
```

Loaded images are lost when the runner pod restarts, because `dind-storage` is an `emptyDir`. Use a PVC there if you need them to persist.

The `docker:29-dind` and `gitea/runner` images themselves are pulled by k3s (containerd). Import those on each node with `sudo /usr/local/bin/k3s ctr images import IMAGE.tar` (full path: `/usr/local/bin` is not in sudo's PATH, see [Module 02](../02_installation/01_single_node_quickstart.md)), or serve them from your local registry.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
# 1. Install Gitea (generate the admin password; do not reuse a known one)
export GITEA_ADMIN_PASSWORD="$(openssl rand -base64 18)"
helm repo add gitea-charts https://dl.gitea.com/charts/
helm repo update
kubectl create namespace gitea
helm install gitea gitea-charts/gitea \
  --namespace gitea \
  --version 12.7.0 \
  --set gitea.admin.username=gitea-admin \
  --set gitea.admin.password="${GITEA_ADMIN_PASSWORD}" \
  --set service.http.type=NodePort \
  --set service.http.nodePort=30380 \
  --set 'gitea.config.actions.ENABLED=true' \
  --set persistence.storageClass=local-path

# 2. Wait for Gitea to start
kubectl rollout status deployment/gitea -n gitea --timeout=600s

# 3. Access Gitea at http://<node-ip>:30380
#    Login with gitea-admin and the password you generated in step 1

# 4. Create a test repository in the Gitea UI
#    New Repository → name: "my-app"

# 5. Get a runner registration token and keep it in RUNNER_TOKEN
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
RUNNER_TOKEN=$(curl -s -X POST \
  -H "Content-Type: application/json" \
  -u "gitea-admin:${GITEA_ADMIN_PASSWORD}" \
  "http://${NODE_IP}:30380/api/v1/admin/actions/runners/registration-token" \
  | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[ -n "$RUNNER_TOKEN" ] && echo "got a runner token" || echo "no token: check Gitea is up and the admin password, or copy it from the UI (Step 1) into RUNNER_TOKEN"
```

**Step 6: store the token and deploy the runner.** If step 5 printed "no token", set `RUNNER_TOKEN` by hand first. The runner manifests are the YAML blocks earlier in this lesson: save the **ConfigMap** from [Step 2](#step-2-create-a-configmap-and-secret-for-the-runner) (not its Secret, which holds a placeholder) as `act-runner-config.yaml`, and the Deployment from [Step 3](#step-3-deploy-act-runner-as-a-deployment) as `act-runner.yaml`, in your current directory.

```bash
if [ -z "${RUNNER_TOKEN:-}" ]; then
  echo "set RUNNER_TOKEN first (step 5)"
elif [ ! -f act-runner-config.yaml ] || [ ! -f act-runner.yaml ]; then
  echo "save act-runner-config.yaml and act-runner.yaml first (see above)"
else
  kubectl create secret generic act-runner-secret -n gitea \
    --from-literal=GITEA_RUNNER_REGISTRATION_TOKEN="$RUNNER_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
  kubectl apply -f act-runner-config.yaml -f act-runner.yaml
  kubectl rollout status deployment/act-runner -n gitea --timeout=300s
  kubectl logs -n gitea deployment/act-runner -c act-runner --tail=20
fi
```

**Step 7: add the workflow and push.** Run this inside a local git repository holding your application code (with a `Containerfile` and the Helm chart the workflow expects). Set `COURSE_DIR` to where this course is checked out. Before the workflow can build and deploy, edit `REGISTRY`/`IMAGE_FULL` in the copied file to point at a registry your node can pull from (see [Using a local container registry](#using-a-local-container-registry)).

```bash
sudo dnf install -y git
COURSE_DIR="REPLACE_ME"     # e.g. ~/course_k3s
if [ "$COURSE_DIR" = REPLACE_ME ]; then
  echo "set COURSE_DIR first"
else
  NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
  mkdir -p .gitea/workflows
  cp "$COURSE_DIR"/12_cicd/labs/gitea-workflow.yml .gitea/workflows/deploy.yml
  git add .gitea/workflows/deploy.yml
  git commit -m "ci: add Gitea Actions workflow"
  git remote add gitea "http://${NODE_IP}:30380/gitea-admin/my-app.git" 2>/dev/null || true
  git push gitea main    # log in as gitea-admin with the password from step 1
fi
```

Watch the run in the Gitea UI under **my-app → Actions**. The test job runs as is; the build and deploy jobs also need the repository secrets listed at the top of `gitea-workflow.yml` (`REGISTRY_USER`, `REGISTRY_PASSWORD`, `KUBECONFIG_BASE64`; build the kubeconfig as in [Lesson 02, Lab step 2](02_github_actions_deploy.md#lab), with the node's IP as `K3S_SERVER`) and a reachable registry.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Gitea Actions Documentation](https://docs.gitea.com/usage/actions/overview)
- [Gitea — Act Runner](https://docs.gitea.com/usage/actions/act-runner)
- [act — Run GitHub Actions locally](https://github.com/nektos/act)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

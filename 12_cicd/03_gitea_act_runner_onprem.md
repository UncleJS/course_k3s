# Gitea + Act Runner (On-Premises)
> Module 12 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Gitea Overview](#gitea-overview)
  - [Gitea vs GitHub vs GitLab](#gitea-vs-github-vs-gitlab)
- [Installing Gitea with Helm on k3s](#installing-gitea-with-helm-on-k3s)
  - [Memory and disk budget](#memory-and-disk-budget)
  - [Add the Helm repository](#add-the-helm-repository)
  - [Create the namespace and admin Secret](#create-the-namespace-and-admin-secret)
  - [Create values file](#create-values-file)
  - [Install](#install)
  - [Verify](#verify)
  - [Expose via Traefik IngressRoute (optional)](#expose-via-traefik-ingressroute-optional)
- [Act Runner Overview](#act-runner-overview)
  - [Compatibility](#compatibility)
- [Installing Act Runner](#installing-act-runner)
  - [Step 1: Get a runner registration token](#step-1-get-a-runner-registration-token)
  - [Step 2: Store the token in a Secret](#step-2-store-the-token-in-a-secret)
  - [Step 3: Deploy the runner with a Docker-in-Docker sidecar](#step-3-deploy-the-runner-with-a-docker-in-docker-sidecar)
  - [Step 4: Verify registration](#step-4-verify-registration)
- [Using the Gitea Container Registry from k3s](#using-the-gitea-container-registry-from-k3s)
  - [Create registry tokens](#create-registry-tokens)
  - [Configure k3s registries.yaml](#configure-k3s-registriesyaml)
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

This lesson fits everything on the single 4 GB course VM: Gitea with SQLite (no database cluster), one runner with a Docker-in-Docker sidecar, and Gitea's built-in container registry, which k3s pulls from.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Gitea Overview

Gitea is an open-source, self-hosted Git service written in Go. It provides:

- Git repository hosting (push, pull, fork, PR workflow)
- Issue tracking, project boards, wikis
- Container registry (built-in, served on the same address as the web UI)
- **Actions** — GitHub Actions-compatible CI/CD (introduced in Gitea 1.19+)
- Package registry (npm, PyPI, Helm, Maven, etc.)

### Gitea vs GitHub vs GitLab

| Feature | Gitea | GitHub | GitLab |
|---|---|---|---|
| Self-hosted | Yes (primary use case) | No | Yes |
| Resource usage | ~150-250 MB RAM (SQLite, small team) | N/A | ~4 GB RAM (full install) |
| Actions compatibility | GitHub Actions syntax | Native | GitLab CI syntax |
| Container registry | Built-in | GHCR | Built-in |
| Air-gap friendly | Excellent | No | Yes (complex) |
| License | MIT | Proprietary | MIT CE / Proprietary EE |

What this lesson builds:

```mermaid
flowchart TD
    subgraph Cluster["k3s Cluster (one VM)"]
        subgraph Gitea["namespace: gitea"]
            GIT["Gitea: Git + UI + API<br/>+ container registry<br/>NodePort 30380"]
            DB[("SQLite on a 2Gi PVC")]
            subgraph RunnerPod["Pod: gitea-runner"]
                AR["runner<br/>gitea/runner"]
                DIND["dind sidecar<br/>docker:29-dind"]
            end
        end

        subgraph Apps["namespace: gitea-demo"]
            DEPLOY["Your App Deployment"]
        end

        GIT --> DB
        AR -->|"poll for jobs"| GIT
        AR -->|"job containers"| DIND
        DIND -->|"git clone, push image"| GIT
        DIND -->|"helm upgrade (CI kubeconfig)"| DEPLOY
        DEPLOY -->|"image pull (registries.yaml)"| GIT
    end

    DEV["Developer"] -->|"git push"| GIT
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Gitea with Helm on k3s

> **Versions:** this lesson uses the Gitea Helm chart 12.7.0, which deploys Gitea 1.27.0 (the chart's `appVersion`). Gitea is moving to a new version scheme (28.x); those releases ship with the 13.x chart line, which is still a release candidate at the time of writing. Tutorials that mention 1.2x or 28.x describe the same product. The runner is now `gitea/runner` (source: gitea.com/gitea/runner, binary `gitea-runner`, version 6.2.0 here); the old `gitea/act_runner` image is deprecated. Check dl.gitea.com/charts and Docker Hub for newer versions.

### Memory and disk budget

The chart's defaults install a PostgreSQL HA cluster and a Valkey cluster next to Gitea: about a dozen pods, far too much for a single 4 GB VM. This lesson turns all of that off and uses Gitea's built-in **SQLite** database, in-memory session and cache, and an on-disk queue. That is a development setup: fine for the course, not for a team.

| Component | Memory (request / limit) | Disk |
|---|---|---|
| Gitea (SQLite, one pod) | 192 Mi / 512 Mi | 2 Gi PVC (repositories, packages, database) |
| Runner (`gitea/runner`) | 32 Mi / 128 Mi | 64 Mi PVC (registration) |
| Docker-in-Docker sidecar plus the job containers it runs | 128 Mi / 1.5 Gi | about 3 Gi on the node (`emptyDir`: job image, build layers) |

> **Free memory first.** On a 4 GB VM, uninstall the monitoring stack (Module 10), Argo CD and Flux (Module 11) before you start; check with `free -m` that at least 2 GB is available. The first job pulls the ~600 MB `gitea/runner-images:ubuntu-24.04` image, so also keep about 4 GB of disk free (`df -h /var/lib/rancher`).

### Add the Helm repository

Install the tools this lesson uses, then add the chart repository:

```bash
sudo dnf install -y git jq openssl
helm repo add gitea-charts https://dl.gitea.com/charts/
helm repo update
```

### Create the namespace and admin Secret

The admin password is generated once and stored in a Secret, so you can always read it back. The chart's `gitea.admin.existingSecret` points Gitea at it, and `passwordMode: keepUpdated` makes Gitea reset the admin password to the Secret's value on every start: if you lose it, read the Secret; to change it, change the Secret and restart Gitea.

```bash
kubectl create namespace gitea --dry-run=client -o yaml | kubectl apply -f -
if kubectl get secret gitea-admin -n gitea >/dev/null 2>&1; then
  echo "gitea-admin Secret already exists: keeping its password"
else
  kubectl create secret generic gitea-admin -n gitea \
    --from-literal=username=gitea-admin \
    --from-literal=password="$(openssl rand -hex 16)"
fi

# Read the password back at any time:
kubectl get secret gitea-admin -n gitea -o jsonpath='{.data.password}' | base64 -d; echo
```

### Create values file

`ROOT_URL` must be an address that browsers, `git`, the CI jobs and k3s's image puller can all reach, because Gitea puts it into clone URLs and into the container registry's login redirect. On the lab VM that is the node's IP and the NodePort `30380`:

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
echo "Gitea will be at http://${NODE_IP}:30380/"

cat > ~/gitea-values.yaml <<EOF
gitea:
  admin:
    existingSecret: gitea-admin        # keys: username, password
    email: "gitea-admin@local.domain"
    passwordMode: keepUpdated
  config:
    server:
      DOMAIN: "${NODE_IP}"
      ROOT_URL: "http://${NODE_IP}:30380/"
    database:
      DB_TYPE: sqlite3                 # no PostgreSQL pods
    session:
      PROVIDER: memory
    cache:
      ADAPTER: memory                  # no Valkey pods
    queue:
      TYPE: level
    repository:
      DEFAULT_BRANCH: main
    service:
      DISABLE_REGISTRATION: true       # only the admin creates accounts
    actions:
      ENABLED: true
    packages:
      ENABLED: true                    # container registry at ROOT_URL

# Turn off every bundled dependency
valkey-cluster:
  enabled: false
valkey:
  enabled: false
postgresql:
  enabled: false
postgresql-ha:
  enabled: false

# One pod with a SQLite file: never run two at once
strategy:
  type: Recreate

service:
  http:
    type: NodePort
    nodePort: 30380                    # web UI, git over HTTP, API and registry

persistence:
  enabled: true
  storageClass: local-path
  size: 2Gi

resources:
  requests:
    cpu: 100m
    memory: 192Mi
  limits:
    memory: 512Mi
EOF
```

Git over SSH stays inside the cluster (the chart's default `ClusterIP` SSH service); this lesson uses HTTP only.

### Install

```bash
helm upgrade --install gitea gitea-charts/gitea \
  --namespace gitea \
  --values ~/gitea-values.yaml \
  --version 12.7.0 \
  --wait --timeout 10m
```

### Verify

```bash
kubectl get pods,pvc -n gitea
# gitea-<hash>   1/1   Running   (one pod: no postgresql-ha, no valkey)

NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
curl -s "http://${NODE_IP}:30380/api/v1/version"; echo     # {"version":"1.27.0"}
```

Open `http://NODE_IP:30380/` in a browser and log in as `gitea-admin` with the password from the Secret. From another machine, open the NodePort range in firewalld first ([Module 02](../02_installation/01_single_node_quickstart.md)).

### Expose via Traefik IngressRoute (optional)

With a DNS name for Gitea you can serve it through Traefik instead. Then set `DOMAIN` and `ROOT_URL` in the values file to that name (for example `http://gitea.example.com/`), run `helm upgrade` again, and use that name everywhere this lesson uses `NODE_IP:30380`, including the registry host.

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

Act Runner (now `gitea/runner`) is Gitea's native CI runner. It:

- Polls Gitea for pending workflow jobs.
- Executes each job in a container started through a Docker daemon (or directly on the host).
- Is compatible with most GitHub Actions syntax and many marketplace actions.
- Can run entirely air-gapped using local images.

k3s nodes run containerd, not Docker, so there is no Docker daemon for the runner to use. This lesson runs one next to the runner as a **Docker-in-Docker (DinD) sidecar** in the same pod. The runner hands the sidecar's socket to every job container, so job steps can use `docker build` and `docker push` too.

> **Security: the DinD sidecar is privileged.** A privileged container can take over the node, and every job can reach the Docker socket. Anyone who can push a workflow to any repository on this Gitea can therefore get root on the node. Keep registration disabled (done in the values file), give write access only to people you would give `sudo`, and run CI on a separate node or VM in real use. For unprivileged image builds, look at rootless BuildKit or Buildah.

### Compatibility

| GitHub Actions feature | Act Runner support |
|---|---|
| `on: push`, `on: pull_request` | Full |
| `runs-on: ubuntu-latest` | Maps to a container image through the runner's labels |
| `uses: actions/checkout@v7` | Supported (fetched from GitHub by default, or from a local mirror) |
| `uses: docker/build-push-action@v7` | Supported (needs a Docker daemon, such as the DinD sidecar) |
| `jobs.<job>.needs` | Full |
| `jobs.<job>.environment` | Partial (no approval gates) |
| `vars` and `secrets` contexts | Supported (repository, organisation and user level) |
| GitHub Actions Cache | Supported (with the runner's built-in cache server) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Act Runner

Each step below is its own block. The registration token only ever lives in a shell variable and a Secret; no file with a placeholder token is applied.

### Step 1: Get a runner registration token

From the API, as the admin (or in the UI: **Site Administration → Actions → Runners → Create new runner**, then set `RUNNER_TOKEN="..."` by hand):

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
GITEA_PASS=$(kubectl get secret gitea-admin -n gitea -o jsonpath='{.data.password}' | base64 -d)

RUNNER_TOKEN=$(curl -fsS -X POST -u "gitea-admin:${GITEA_PASS}" \
  "http://${NODE_IP}:30380/api/v1/admin/actions/runners/registration-token" | jq -r .token)

if [ -n "$RUNNER_TOKEN" ] && [ "$RUNNER_TOKEN" != null ]; then
  echo "got a runner registration token"
else
  echo "no token: check that Gitea is up (kubectl get pods -n gitea)"
fi
```

### Step 2: Store the token in a Secret

```bash
if [ -z "${RUNNER_TOKEN:-}" ] || [ "$RUNNER_TOKEN" = null ]; then
  echo "run Step 1 first"
else
  kubectl create secret generic gitea-runner-token -n gitea \
    --from-literal=token="$RUNNER_TOKEN" \
    --dry-run=client -o yaml | kubectl apply -f -
  unset RUNNER_TOKEN
fi
```

### Step 3: Deploy the runner with a Docker-in-Docker sidecar

The pod has two containers:

- **`dind`** (`docker:29-dind`, privileged) runs `dockerd`. It is a native sidecar (`initContainers` with `restartPolicy: Always`), so it is up before the runner starts. It listens only on Unix sockets, never on TCP: a `tcp://0.0.0.0:2375` daemon would be reachable, without authentication, from every pod in the cluster. `--insecure-registry=$(HOST_IP):30380` lets jobs push to Gitea's registry over plain HTTP; `HOST_IP` is the node's IP from the downward API.
- **`runner`** (`gitea/runner:6.2.0`) registers on first start with the token from Step 2 (the image's entrypoint reads the `GITEA_*` variables), stores its registration in a small PVC so a restart doesn't register a duplicate runner, then polls Gitea for jobs. `DOCKER_HOST` points at the shared socket, which the runner also mounts into every job container.

The `ubuntu-latest` label runs jobs in `gitea/runner-images:ubuntu-24.04`, which contains the `docker` CLI, `git`, `curl` and `jq`. (Its `-slim` variant has no `docker`; the full variant is about 19 GB, too big for the lab VM.)

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: gitea-runner-config
  namespace: gitea
data:
  config.yaml: |
    log:
      level: info
    runner:
      file: .runner            # in /data, the PVC
      capacity: 1              # one job at a time on a 4 GB VM
      timeout: 1h
    cache:
      enabled: false           # the lab workflow uses no actions/cache
    container:
      network: ""              # a fresh Docker network per job
      privileged: false        # job containers are not privileged
      force_pull: false
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: gitea-runner-data
  namespace: gitea
spec:
  accessModes: ["ReadWriteOnce"]
  storageClassName: local-path
  resources:
    requests:
      storage: 64Mi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gitea-runner
  namespace: gitea
spec:
  replicas: 1
  strategy:
    type: Recreate             # one registration, one RWO volume
  selector:
    matchLabels:
      app: gitea-runner
  template:
    metadata:
      labels:
        app: gitea-runner
    spec:
      automountServiceAccountToken: false   # jobs get no Kubernetes credentials from the pod
      volumes:
        - name: dind-sock
          emptyDir: {}
        - name: dind-storage
          emptyDir: {}         # images and build layers; lost when the pod is replaced
        - name: runner-config
          configMap:
            name: gitea-runner-config
        - name: runner-data
          persistentVolumeClaim:
            claimName: gitea-runner-data
      initContainers:
        - name: dind
          image: docker:29-dind
          restartPolicy: Always            # native sidecar: starts first, runs alongside
          securityContext:
            privileged: true               # dockerd needs it
          env:
            - name: HOST_IP
              valueFrom:
                fieldRef:
                  fieldPath: status.hostIP
          args:
            - dockerd
            - --host=unix:///dind-sock/docker.sock
            - --host=unix:///var/run/docker.sock
            - --insecure-registry=$(HOST_IP):30380
          startupProbe:
            exec:
              command: ["docker", "info"]
            periodSeconds: 2
            failureThreshold: 60
          volumeMounts:
            - name: dind-sock
              mountPath: /dind-sock
            - name: dind-storage
              mountPath: /var/lib/docker
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              memory: 1536Mi               # dockerd plus every job container
      containers:
        - name: runner
          image: gitea/runner:6.2.0
          env:
            - name: GITEA_INSTANCE_URL
              value: "http://gitea-http.gitea.svc.cluster.local:3000"
            - name: GITEA_RUNNER_REGISTRATION_TOKEN
              valueFrom:
                secretKeyRef:
                  name: gitea-runner-token
                  key: token
            - name: GITEA_RUNNER_NAME
              value: k3s-runner
            - name: GITEA_RUNNER_LABELS
              value: "ubuntu-latest:docker://gitea/runner-images:ubuntu-24.04,ubuntu-24.04:docker://gitea/runner-images:ubuntu-24.04"
            - name: CONFIG_FILE
              value: /config/config.yaml
            - name: DOCKER_HOST
              value: unix:///dind-sock/docker.sock
          volumeMounts:
            - name: runner-config
              mountPath: /config
            - name: runner-data
              mountPath: /data
            - name: dind-sock
              mountPath: /dind-sock
          resources:
            requests:
              cpu: 50m
              memory: 32Mi
            limits:
              memory: 128Mi
EOF
```

### Step 4: Verify registration

```bash
kubectl rollout status deployment/gitea-runner -n gitea --timeout=300s
kubectl logs -n gitea deployment/gitea-runner -c runner --tail=20
# Look for "SUCCESS" (registered) and "declare successfully"
# To follow the log live, run it with -f on its own and stop with Ctrl+C
```

The runner also appears as **Idle** under **Site Administration → Actions → Runners**. If you ever delete its PVC, it registers again with the token in `gitea-runner-token`; registration tokens can be reused until you create a new one.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Using the Gitea Container Registry from k3s

Gitea's container registry is served on the same address as the web UI: images are named `NODE_IP:30380/OWNER/IMAGE:TAG`. Two parties use it:

- **CI jobs push** through the DinD daemon, which already trusts `NODE_IP:30380` as an insecure registry (Step 3 above). They log in with a token that has the `write:package` scope.
- **k3s pulls** with containerd, configured in `/etc/rancher/k3s/registries.yaml`: plain HTTP for this host, and a token with only `read:package`.

```mermaid
flowchart LR
    JOB["CI job<br/>docker build + push"] -->|"unix socket"| DIND["DinD sidecar<br/>--insecure-registry"]
    DIND -->|"HTTP push<br/>write:package token"| REG[("Gitea registry<br/>NODE_IP:30380")]
    CTRD["k3s containerd"] -->|"HTTP pull<br/>read:package token<br/>registries.yaml"| REG
    CTRD --> POD["App pod"]
```

### Create registry tokens

Tokens are created for `gitea-admin` through the API (Gitea returns a new token's value only once, as `sha1`). Re-running the block replaces both tokens.

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
GITEA_PASS=$(kubectl get secret gitea-admin -n gitea -o jsonpath='{.data.password}' | base64 -d)
API="http://${NODE_IP}:30380/api/v1"

for T in ci-push k3s-pull; do
  curl -s -o /dev/null -X DELETE -u "gitea-admin:${GITEA_PASS}" "$API/users/gitea-admin/tokens/$T"
done
PUSH_TOKEN=$(curl -fsS -u "gitea-admin:${GITEA_PASS}" -H "Content-Type: application/json" \
  -d '{"name":"ci-push","scopes":["write:package"]}' "$API/users/gitea-admin/tokens" | jq -r .sha1)
PULL_TOKEN=$(curl -fsS -u "gitea-admin:${GITEA_PASS}" -H "Content-Type: application/json" \
  -d '{"name":"k3s-pull","scopes":["read:package"]}' "$API/users/gitea-admin/tokens" | jq -r .sha1)

if [ -n "$PUSH_TOKEN" ] && [ "$PUSH_TOKEN" != null ] && [ -n "$PULL_TOKEN" ] && [ "$PULL_TOKEN" != null ]; then
  echo "got both tokens"
else
  echo "token creation failed: check the admin password and that Gitea is up"
fi
```

### Configure k3s registries.yaml

This writes `/etc/rancher/k3s/registries.yaml` with a marker comment. If the file already exists for something else (for example the local registry from [Lesson 01](01_cicd_patterns_for_k3s.md#local-registry-air-gapped--on-prem)), the block does not overwrite it and prints the lines to merge by hand.

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
if [ -z "${PULL_TOKEN:-}" ] || [ "$PULL_TOKEN" = null ]; then
  echo "run 'Create registry tokens' first"
else
  REG_YAML=$(cat <<EOF
# gitea-lab: Gitea registry for Module 12 Lesson 03
mirrors:
  "${NODE_IP}:30380":
    endpoint:
      - "http://${NODE_IP}:30380"
configs:
  "${NODE_IP}:30380":
    auth:
      username: gitea-admin
      password: "${PULL_TOKEN}"
EOF
)
  if sudo test -f /etc/rancher/k3s/registries.yaml \
     && ! sudo grep -q '^# gitea-lab:' /etc/rancher/k3s/registries.yaml; then
    echo "/etc/rancher/k3s/registries.yaml already exists: merge these entries into its mirrors: and configs: sections by hand"
    echo "$REG_YAML" | sed 's/password: .*/password: "<PULL_TOKEN>"/'
  else
    echo "$REG_YAML" | sudo tee /etc/rancher/k3s/registries.yaml >/dev/null
    sudo chmod 600 /etc/rancher/k3s/registries.yaml
    echo "wrote /etc/rancher/k3s/registries.yaml"
  fi
fi
```

k3s reads `registries.yaml` only at startup. Restart it on **every node** that will run the app (on a multi-node cluster, copy the file to each node first).

**Warning: the next block restarts k3s on this node.** Running pods, including Gitea and the runner, keep running, but the API server is unavailable for a few seconds.

```bash
if systemctl is-active --quiet k3s; then
  sudo systemctl restart k3s
  until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 2; done   # wait for the API server
  kubectl wait --for=condition=Ready node --all --timeout=120s
elif systemctl is-active --quiet k3s-agent; then
  sudo systemctl restart k3s-agent
else
  echo "no running k3s or k3s-agent service on this node"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Writing a Gitea Actions Workflow

Gitea Actions workflows live in `.gitea/workflows/` (Gitea also reads `.github/workflows/` when there is no `.gitea/workflows/`).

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

      - name: Build and push image
        env:
          REGISTRY: ${{ vars.REGISTRY }}               # repository variable, e.g. 192.168.1.50:30380
          REGISTRY_TOKEN: ${{ secrets.REGISTRY_TOKEN }}
        run: |
          echo "$REGISTRY_TOKEN" | docker login "$REGISTRY" -u gitea-admin --password-stdin
          docker build -f Containerfile -t "$REGISTRY/gitea-admin/my-app:${{ gitea.sha }}" .
          docker push "$REGISTRY/gitea-admin/my-app:${{ gitea.sha }}"
```

> **Why `docker` here:** job steps talk to the runner's Docker-in-Docker sidecar (Step 3), so they use the `docker` CLI from the job image. Outside the runner, use `podman` for the same commands.

> **Note:** In Gitea Actions, use `${{ gitea.sha }}` instead of `${{ github.sha }}`. Most other context variables follow the same pattern with `gitea.` prefix (the `github.` names also work, for compatibility).

The complete workflow used in the Lab is [`labs/gitea-workflow.yml`](labs/gitea-workflow.yml): test, build and push to the Gitea registry, then deploy with Helm.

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

One of Gitea's strongest advantages is operating in fully air-gapped networks. The lab setup above still downloads from the internet in three places: the job image (`gitea/runner-images`), `actions/checkout` from GitHub, and kubectl/Helm in the workflow. Each has an offline replacement.

### Pre-pulling action images

In an air-gapped environment, `uses: actions/checkout@v7` would fail because it tries to pull from GitHub. Solutions:

#### Option 1: Mirror actions to Gitea

Clone the actions you use on a machine with internet access, carry them over, and push them to an `actions` organisation in your Gitea (create it in the UI first). Run this where both are reachable; `GITEA_URL` is your Gitea address:

```bash
GITEA_URL="REPLACE_ME"      # e.g. http://192.168.1.50:30380
if [ "$GITEA_URL" = REPLACE_ME ]; then
  echo "set GITEA_URL first"
else
  git clone https://github.com/actions/checkout.git
  cd checkout
  git remote add gitea "${GITEA_URL}/actions/checkout.git"
  git push gitea --all
  git push gitea --tags    # `uses: actions/checkout@v7` resolves the v7 tag
  cd ..
fi
```

Then reference local actions:

```yaml
steps:
  - uses: actions/checkout@v7    # Gitea resolves this against its local mirror
```

Configure Gitea to use the local mirror. With the Helm chart, add this to `gitea.config` in `~/gitea-values.yaml` and run `helm upgrade` again:

```yaml
gitea:
  config:
    actions:
      ENABLED: true
      DEFAULT_ACTIONS_URL: self   # resolve `uses: org/repo` against this Gitea (valid values: github, self)
```

#### Option 2: Use shell steps instead of Actions

For maximum air-gap compatibility, avoid `uses:` entirely. The job image has `git`; the token Gitea gives each job can read the repository:

```yaml
steps:
  - name: Checkout
    run: |
      git clone "http://oauth2:${{ gitea.token }}@${{ vars.REGISTRY }}/${{ gitea.repository }}.git" .
      git checkout ${{ gitea.sha }}

  - name: Build
    run: docker build -f Containerfile -t "${{ vars.REGISTRY }}/gitea-admin/my-app:${{ gitea.sha }}" .
```

### Using a local container registry

In air-gapped environments, all images come from a local registry. Gitea's built-in registry (see [Using the Gitea Container Registry from k3s](#using-the-gitea-container-registry-from-k3s)) already is one: the lab workflow pushes to `vars.REGISTRY` and k3s pulls from it, with no internet involved. To use a different registry instead, change the `REGISTRY` variable, the `REGISTRY_TOKEN` secret, the DinD `--insecure-registry` flag (or give the registry a trusted TLS certificate) and the entry in `registries.yaml`.

Base images in your `Containerfile` (such as `nginx:1.30-alpine`) must also come from there: push them to the local registry once and change the `FROM` line to that address.

### Pre-caching runner base images

Pull the job image on a machine with internet access, save it, and load it into the runner's DinD daemon (jobs are started by DinD, not by containerd).

**Explanation only, for an air-gapped cluster:** the course node pulls from the internet and does not need this; the job image is about 1.7 GB.

```bash
# On a machine with internet access
podman pull docker.io/gitea/runner-images:ubuntu-24.04
podman save docker.io/gitea/runner-images:ubuntu-24.04 | gzip > runner-images-ubuntu-24.04.tar.gz
```

```bash
# On the air-gapped cluster: load the tar into the DinD sidecar
gunzip -c runner-images-ubuntu-24.04.tar.gz \
  | kubectl exec -i -n gitea deploy/gitea-runner -c dind -- docker load
kubectl exec -n gitea deploy/gitea-runner -c dind -- docker images
```

Loaded images are lost when the runner pod is replaced, because `dind-storage` is an `emptyDir`. Use a PVC there if you need them to persist (budget the disk: the job image alone is about 1.7 GB unpacked). Also set `container.force_pull: false` in the runner config (already the case in Step 3) so jobs use the loaded copy.

The `docker:29-dind`, `gitea/runner` and Gitea images themselves are pulled by k3s (containerd). Import those on each node with `sudo /usr/local/bin/k3s ctr images import IMAGE.tar` (full path: `/usr/local/bin` is not in sudo's PATH, see [Module 02](../02_installation/01_single_node_quickstart.md)), or serve them from your local registry.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

In this lab everything runs on your k3s VM: Gitea hosts the repository and the image registry, the runner builds the image, and Helm deploys it to the `gitea-demo` namespace.

**Step 1: install Gitea and the runner.** Work through these sections in order, pasting each block:

1. [Memory and disk budget](#memory-and-disk-budget): free memory first.
2. [Installing Gitea with Helm on k3s](#installing-gitea-with-helm-on-k3s): tools, admin Secret, values file, install, verify.
3. [Installing Act Runner](#installing-act-runner): Steps 1 to 4.
4. [Using the Gitea Container Registry from k3s](#using-the-gitea-container-registry-from-k3s): tokens, `registries.yaml` and the k3s restart.

Keep the same shell open: the next steps use `PUSH_TOKEN` from "Create registry tokens". If you opened a new shell, run that block again (and the `registries.yaml` block, since the old pull token is deleted).

**Step 2: deploy target, repository, secrets and variables.** This creates the `gitea-demo` namespace with the least-privilege `ci-deployer` account from [Lesson 01](01_cicd_patterns_for_k3s.md#rbac-for-ci-service-accounts), a private `my-app` repository owned by `gitea-admin`, and the repository's Actions variables and secrets. The kubeconfig points at `https://NODE_IP:6443`, which job containers can reach and which is in the k3s certificate.

```bash
NS=gitea-demo
kubectl apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${NS}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ci-deployer
  namespace: ${NS}
---
apiVersion: v1
kind: Secret
metadata:
  name: ci-deployer-token
  namespace: ${NS}
  annotations:
    kubernetes.io/service-account.name: ci-deployer
type: kubernetes.io/service-account-token
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ci-deployer
  namespace: ${NS}
rules:
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods", "pods/log", "events"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["networking.k8s.io"]
    resources: ["ingresses"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: ["autoscaling"]
    resources: ["horizontalpodautoscalers"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ci-deployer
  namespace: ${NS}
subjects:
  - kind: ServiceAccount
    name: ci-deployer
    namespace: ${NS}
roleRef:
  kind: Role
  name: ci-deployer
  apiGroup: rbac.authorization.k8s.io
EOF
kubectl wait secret ci-deployer-token -n "$NS" --for=jsonpath='{.data.token}' --timeout=30s
kubectl auth can-i get secrets -n "$NS" --as "system:serviceaccount:${NS}:ci-deployer"   # no
```

```bash
if [ -z "${PUSH_TOKEN:-}" ] || [ "$PUSH_TOKEN" = null ]; then
  echo "run 'Create registry tokens' first (Step 1)"
else
  NS=gitea-demo
  NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
  GITEA_PASS=$(kubectl get secret gitea-admin -n gitea -o jsonpath='{.data.password}' | base64 -d)
  API="http://${NODE_IP}:30380/api/v1"
  REPO_API="$API/repos/gitea-admin/my-app"

  # Namespaced kubeconfig for the CI account, base64 for the secret
  K3S_CA=$(kubectl get secret ci-deployer-token -n "$NS" -o jsonpath='{.data.ca\.crt}')
  CI_TOKEN=$(kubectl get secret ci-deployer-token -n "$NS" -o jsonpath='{.data.token}' | base64 -d)
  KUBECONFIG_B64=$(base64 -w 0 <<EOF
apiVersion: v1
kind: Config
clusters:
  - cluster:
      certificate-authority-data: ${K3S_CA}
      server: https://${NODE_IP}:6443
    name: k3s
contexts:
  - context:
      cluster: k3s
      user: ci-deployer
      namespace: ${NS}
    name: ci-context
current-context: ci-context
users:
  - name: ci-deployer
    user:
      token: ${CI_TOKEN}
EOF
)

  # Private, empty repository "my-app" (ignore "already exists" on a re-run)
  curl -s -o /dev/null -w "create repo: HTTP %{http_code}\n" -u "gitea-admin:${GITEA_PASS}" \
    -H "Content-Type: application/json" \
    -d '{"name":"my-app","private":true,"default_branch":"main"}' "$API/user/repos"

  # Actions secrets (PUT creates or updates)
  for PAIR in "REGISTRY_TOKEN=${PUSH_TOKEN}" "KUBECONFIG_BASE64=${KUBECONFIG_B64}"; do
    NAME=${PAIR%%=*}; VALUE=${PAIR#*=}
    jq -n --arg v "$VALUE" '{data: $v}' | curl -fsS -o /dev/null -w "secret $NAME: HTTP %{http_code}\n" \
      -X PUT -u "gitea-admin:${GITEA_PASS}" -H "Content-Type: application/json" \
      --data @- "$REPO_API/actions/secrets/$NAME"
  done

  # Actions variables (POST creates; PUT updates an existing one)
  for PAIR in "REGISTRY=${NODE_IP}:30380" "REGISTRY_USER=gitea-admin"; do
    NAME=${PAIR%%=*}; VALUE=${PAIR#*=}
    BODY=$(jq -n --arg v "$VALUE" '{value: $v}')
    curl -fsS -o /dev/null -u "gitea-admin:${GITEA_PASS}" -H "Content-Type: application/json" \
      -X POST -d "$BODY" "$REPO_API/actions/variables/$NAME" \
    || curl -fsS -o /dev/null -u "gitea-admin:${GITEA_PASS}" -H "Content-Type: application/json" \
      -X PUT -d "$BODY" "$REPO_API/actions/variables/$NAME"
    echo "variable $NAME = $VALUE"
  done
  unset CI_TOKEN KUBECONFIG_B64
fi
```

**Step 3: create the app and push it.** The same tiny app as in Lesson 02: one HTML page served by nginx, a `Containerfile`, a chart from `helm create`, and the workflow from this course. Set `COURSE_DIR` to where this course is checked out on the VM. The push uses the admin password once on the command line; it is not stored in the repository's config.

```bash
( COURSE_DIR="REPLACE_ME"   # e.g. $HOME/course_k3s (a ~ inside quotes is not expanded)
if [ "$COURSE_DIR" = REPLACE_ME ] || [ ! -f "$COURSE_DIR/12_cicd/labs/gitea-workflow.yml" ]; then
  echo "set COURSE_DIR to the course checkout first"
elif [ -e ~/gitea-my-app ]; then
  echo "~/gitea-my-app already exists: remove it or push from it by hand"
else
  NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
  GITEA_PASS=$(kubectl get secret gitea-admin -n gitea -o jsonpath='{.data.password}' | base64 -d)

  mkdir -p ~/gitea-my-app && cd ~/gitea-my-app
  git init -q -b main

  cat > index.html <<'EOF'
<!doctype html>
<html><head><title>k3s CI/CD lab</title></head>
<body><h1>Hello from Gitea Actions on k3s</h1></body></html>
EOF

  cat > Containerfile <<'EOF'
FROM docker.io/library/nginx:1.30-alpine
COPY index.html /usr/share/nginx/html/index.html
EOF

  mkdir -p charts .gitea/workflows
  helm create charts/my-app >/dev/null
  cp "$COURSE_DIR"/12_cicd/labs/gitea-workflow.yml .gitea/workflows/deploy.yml
  helm lint charts/my-app

  git add .
  git -c user.name="gitea-admin" -c user.email="gitea-admin@local.domain" \
    commit -q -m "Add static app, Helm chart and Gitea workflow"
  git remote add origin "http://${NODE_IP}:30380/gitea-admin/my-app.git"
  git push "http://gitea-admin:${GITEA_PASS}@${NODE_IP}:30380/gitea-admin/my-app.git" main
fi
)   # the subshell keeps your directory and drops GITEA_PASS afterwards
```

**Step 4: watch the pipeline and check the result.** Open `http://NODE_IP:30380/gitea-admin/my-app/actions`. The first run takes a few minutes, because the runner pulls the job image (~600 MB) into the DinD sidecar. Follow the runner with `kubectl logs -n gitea deploy/gitea-runner -c runner -f` (Ctrl+C to stop). When all three jobs are green:

```bash
kubectl get deploy,pods,svc -n gitea-demo
kubectl get pod -n gitea-demo -l app.kubernetes.io/instance=my-app \
  -o jsonpath='{.items[0].spec.containers[0].image}'; echo    # NODE_IP:30380/gitea-admin/my-app:sha-...

# containerd pulled it through registries.yaml; you can also pull it by hand:
IMAGE=$(kubectl get pod -n gitea-demo -l app.kubernetes.io/instance=my-app -o jsonpath='{.items[0].spec.containers[0].image}')
sudo /usr/local/bin/k3s crictl pull "$IMAGE"

# Reach the app through a short-lived port-forward
kubectl port-forward -n gitea-demo svc/my-app 8080:80 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
curl -s http://127.0.0.1:8080/ | grep "Hello from Gitea Actions"
kill "$PF_PID"
```

If a pod shows `ImagePullBackOff`, check `kubectl describe pod -n gitea-demo` and the `registries.yaml` step: the host must be exactly `NODE_IP:30380` and k3s must have been restarted afterwards.

Change `index.html`, then `git commit -am "..."` and push again with the same `git push "http://gitea-admin:...@..." main` command to watch a new tag roll out.

**Step 5: clean up.**

**Warning: the next block deletes the demo app, Gitea, the runner and all their data** (repositories, packages, database and runner volumes).

```bash
HELM_DRIVER=configmap helm uninstall my-app -n gitea-demo 2>/dev/null || true
kubectl delete namespace gitea-demo --ignore-not-found
helm uninstall gitea -n gitea 2>/dev/null || true
kubectl delete namespace gitea --ignore-not-found     # also deletes the PVCs and Secrets
rm -rf ~/gitea-my-app ~/gitea-values.yaml
```

**Warning: the next block removes the Gitea entry from `registries.yaml` and restarts k3s.** It only deletes the file if this lesson wrote it (marker comment); otherwise remove the Gitea lines by hand.

```bash
if sudo grep -q '^# gitea-lab:' /etc/rancher/k3s/registries.yaml 2>/dev/null; then
  sudo rm -f /etc/rancher/k3s/registries.yaml
  if systemctl is-active --quiet k3s; then
    sudo systemctl restart k3s
    until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 2; done
    kubectl wait --for=condition=Ready node --all --timeout=120s
  elif systemctl is-active --quiet k3s-agent; then
    sudo systemctl restart k3s-agent
  fi
else
  echo "registries.yaml was not written by this lesson: edit it by hand if needed"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Gitea Actions Documentation](https://docs.gitea.com/usage/actions/overview)
- [Gitea — Act Runner](https://docs.gitea.com/usage/actions/act-runner)
- [Gitea Helm chart](https://gitea.com/gitea/helm-gitea) (values reference in its README)
- [Gitea container registry](https://docs.gitea.com/usage/packages/container)
- [gitea/runner-images](https://gitea.com/gitea/runner-images) (job images and their tools)
- [k3s private registry configuration](https://docs.k3s.io/installation/private-registry)
- [act — Run GitHub Actions locally](https://github.com/nektos/act)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

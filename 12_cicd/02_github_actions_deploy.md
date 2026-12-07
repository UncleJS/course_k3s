# GitHub Actions Deploy
> Module 12 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [GitHub Actions Architecture](#github-actions-architecture)
  - [Key concepts](#key-concepts)
- [Full Pipeline Flow](#full-pipeline-flow)
- [Deploy-to-k3s Sequence](#deploy-to-k3s-sequence)
- [Runner Options for k3s](#runner-options-for-k3s)
  - [Self-hosted runner in a rootless Podman container (recommended)](#self-hosted-runner-in-a-rootless-podman-container-recommended)
  - [Self-hosted runner security](#self-hosted-runner-security)
  - [Using a GitHub-hosted runner instead](#using-a-github-hosted-runner-instead)
  - [Actions Runner Controller (ARC) on k3s](#actions-runner-controller-arc-on-k3s)
- [Setting Up the KUBECONFIG Secret](#setting-up-the-kubeconfig-secret)
  - [Step 1: Create a dedicated CI ServiceAccount on the k3s cluster](#step-1-create-a-dedicated-ci-serviceaccount-on-the-k3s-cluster)
  - [Step 2: Build and base64-encode the kubeconfig](#step-2-build-and-base64-encode-the-kubeconfig)
  - [Step 3: Add to GitHub repository secrets](#step-3-add-to-github-repository-secrets)
- [Building and Pushing to GHCR](#building-and-pushing-to-ghcr)
- [Deploying to k3s with kubectl and Helm](#deploying-to-k3s-with-kubectl-and-helm)
  - [kubectl deploy](#kubectl-deploy)
  - [Helm deploy](#helm-deploy)
- [Caching Docker Layers](#caching-docker-layers)
  - [GitHub Actions Cache (recommended)](#github-actions-cache-recommended)
  - [Registry cache (useful for self-hosted runners)](#registry-cache-useful-for-self-hosted-runners)
- [Running Tests](#running-tests)
  - [Unit tests](#unit-tests)
  - [Container-level integration tests](#container-level-integration-tests)
- [Environment Approvals](#environment-approvals)
  - [Create a protected environment](#create-a-protected-environment)
  - [Use the environment in a workflow job](#use-the-environment-in-a-workflow-job)
- [Complete End-to-End Workflow](#complete-end-to-end-workflow)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

GitHub Actions is a CI/CD platform built into GitHub. Workflows are YAML files stored in `.github/workflows/` and trigger on repository events (push, PR, release, schedule). Each workflow runs on GitHub-hosted or self-hosted runners.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## GitHub Actions Architecture

```mermaid
flowchart TD
    subgraph GitHub
        REPO[("Repository<br/>.github/workflows/")] -->|"on: push"| EVENT["Workflow trigger event"]
        EVENT --> QUEUE["Job queue"]
    end

    subgraph "GitHub-Hosted Runner (ubuntu-latest)"
        QUEUE --> JOB1["Job: test<br/>Run unit tests"]
        JOB1 -->|"needs: test"| JOB2["Job: build<br/>Docker build + push to GHCR"]
        JOB2 -->|"needs: build"| JOB3["Job: deploy<br/>Helm upgrade → k3s"]
        JOB3 --> JOB4["Job: notify<br/>Slack / GitHub status"]
    end

    subgraph "k3s Cluster"
        JOB3 -->|"kubectl / helm via KUBECONFIG secret"| K3S["k3s API Server"]
        K3S --> DEPLOY["Updated Deployment"]
    end

    subgraph Registry
        JOB2 -->|"docker push"| GHCR[("GHCR<br/>ghcr.io")]
        GHCR -->|"imagePullSecrets"| DEPLOY
    end
```

### Key concepts

| Concept | Description |
|---|---|
| **Workflow** | A YAML file defining the full CI/CD process |
| **Event** | What triggers the workflow (`push`, `pull_request`, `schedule`) |
| **Job** | A group of steps running on a single runner |
| **Step** | A single command or action within a job |
| **Action** | A reusable unit (from marketplace or local `./`) |
| **Runner** | The machine that executes jobs |
| **Secret** | Encrypted key/value stored at repo or org level |
| **Environment** | A deployment target with optional protection rules |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Full Pipeline Flow

The architecture diagram above shows infrastructure relationships; this diagram shows the **temporal flow** — what happens in order during a typical production deploy, including failure paths.

```mermaid
flowchart LR
    PUSH["Code push<br/>to main branch"]
    TRIGGER["Workflow trigger<br/>on: push branches: main"]
    TEST["test job<br/>unit + integration tests"]
    TEST_FAIL{{"tests pass?"}}
    BUILD["build job<br/>docker build + push to GHCR"]
    BUILD_FAIL{{"build success?"}}
    DEPLOY["deploy job<br/>helm upgrade --install"]
    ROLLOUT["rollout status<br/>kubectl rollout status --timeout=5m"]
    ROLLOUT_OK{{"rollout healthy?"}}
    NOTIFY_OK["notify job<br/>Slack: deployment succeeded"]
    NOTIFY_FAIL["notify job<br/>Slack: deployment FAILED"]
    CANCEL["workflow cancelled<br/>no deploy"]

    PUSH --> TRIGGER
    TRIGGER --> TEST
    TEST --> TEST_FAIL
    TEST_FAIL -->|"yes"| BUILD
    TEST_FAIL -->|"no"| CANCEL
    BUILD --> BUILD_FAIL
    BUILD_FAIL -->|"yes"| DEPLOY
    BUILD_FAIL -->|"no"| CANCEL
    DEPLOY --> ROLLOUT
    ROLLOUT --> ROLLOUT_OK
    ROLLOUT_OK -->|"yes"| NOTIFY_OK
    ROLLOUT_OK -->|"no — helm --rollback-on-failure rolls back"| NOTIFY_FAIL

    style NOTIFY_OK fill:#16a34a,color:#fff
    style NOTIFY_FAIL fill:#dc2626,color:#fff
    style CANCEL fill:#6b7280,color:#fff
```

The `--rollback-on-failure` flag on `helm upgrade` is critical for production pipelines: if the rollout fails its health checks within the timeout, Helm automatically rolls back to the previous release and the job exits with a non-zero status. This guarantees the deploy job only succeeds when the new version is actually healthy.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Deploy-to-k3s Sequence

The deploy step is where most pipeline issues originate. Understanding the exact sequence of operations — and which component is responsible at each stage — accelerates debugging.

```mermaid
sequenceDiagram
    participant GHA as "GitHub Actions Runner"
    participant GHCR as "GHCR (ghcr.io)"
    participant K3S as "k3s API Server"
    participant HELM as "Helm (on runner)"
    participant DEP as "Deployment Controller"
    participant SLACK as "Slack Webhook"

    Note over GHA: deploy job starts after build job succeeds

    GHA->>GHA: decode KUBECONFIG_BASE64 secret
    GHA->>GHA: write ~/.kube/config (chmod 600)

    GHA->>K3S: kubectl auth can-i patch deployments -n production<br/>(connectivity + permission check)
    K3S-->>GHA: yes

    GHA->>HELM: helm upgrade --install my-app<br/>--set image.tag=<sha><br/>--rollback-on-failure --timeout 5m --wait

    HELM->>K3S: get current release state
    K3S-->>HELM: current release manifest

    HELM->>K3S: apply new manifests<br/>(Deployment with new image tag)
    K3S->>DEP: trigger rollout

    loop Pod readiness check (--wait)
        DEP->>GHCR: pull new image
        GHCR-->>DEP: image layers
        DEP-->>K3S: pod Running + Ready
        K3S-->>HELM: availableReplicas updated
    end

    alt rollout succeeds within timeout
        HELM-->>GHA: exit 0 (success)
        GHA->>SLACK: POST deployment succeeded
    else rollout fails (CrashLoopBackOff, timeout, etc.)
        HELM->>K3S: helm rollback (--rollback-on-failure)
        K3S-->>DEP: restore previous Deployment
        HELM-->>GHA: exit 1 (failure)
        GHA->>SLACK: POST deployment FAILED — rolled back
    end
```

Three things to note in this sequence:

1. **Connectivity check first** — a quick `kubectl auth can-i patch deployments -n production` before the Helm command gives you a clear error message if the KUBECONFIG is wrong, the cluster is unreachable or the CI account lacks rights, rather than a confusing Helm timeout. (`kubectl cluster-info` and `kubectl get nodes` need cluster-wide rights, so they fail for a namespaced CI account.)
2. **`--wait` vs `--rollback-on-failure`** — `--wait` blocks until pods are ready; `--rollback-on-failure` adds automatic rollback on failure. Always use both in production pipelines.
3. **Image pull happens on the node**, not the runner — if the GHCR image is private, the cluster needs an `imagePullSecret` with GHCR credentials, not just the runner's `GITHUB_TOKEN`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Runner Options for k3s

Choosing the right runner type for k3s deployments involves trade-offs between cost, network access, and maintenance overhead.

```mermaid
graph TD
    ROOT{{"Which runner<br/>for k3s deploys?"}}

    GH["GitHub-Hosted Runner<br/>(ubuntu-latest)"]
    SH["Self-Hosted Runner<br/>(runs on your infra)"]

    GH_PROS["Pros:<br/>• Zero maintenance<br/>• Fresh environment per job<br/>• Built-in secrets isolation<br/>• Free for public repos"]
    GH_CONS["Cons:<br/>• k3s must be internet-accessible<br/>• Network egress charges<br/>• 6h job timeout<br/>• Slower cold starts"]

    GH_EXPOSE["k3s exposure options:<br/>A) Public IP + firewall rules<br/>B) Tailscale / WireGuard VPN<br/>C) Cloudflare Tunnel (no public port)"]

    SH_PROS["Pros:<br/>• Private network access to k3s<br/>• Faster (no cold start)<br/>• Persistent caches (Docker layers)<br/>• No egress charges"]
    SH_CONS["Cons:<br/>• You maintain the runner VM<br/>• Security: runner has cluster access<br/>• Must handle runner updates<br/>• Shared state between runs"]

    SH_WHERE["Where to run self-hosted:<br/>A) VM on same network as k3s<br/>B) Pod inside k3s itself<br/>C) Raspberry Pi / homelab node"]

    ROOT -->|"k3s is internet-accessible<br/>or simple setup"| GH
    ROOT -->|"k3s is private / on-prem<br/>or high build frequency"| SH

    GH --> GH_PROS
    GH --> GH_CONS
    GH_CONS --> GH_EXPOSE

    SH --> SH_PROS
    SH --> SH_CONS
    SH_CONS --> SH_WHERE

    style GH fill:#1d4ed8,color:#fff
    style SH fill:#0f766e,color:#fff
```

### Self-hosted runner in a rootless Podman container (recommended)

For a k3s node on a private network (the course VM), the simplest working setup is a **self-hosted runner on the VM itself**, in a rootless Podman container managed by a Quadlet unit. The runner opens an outbound HTTPS connection to GitHub and waits for jobs, so nothing on the VM has to be reachable from the internet. Only the **deploy** job runs on it; test and build stay on GitHub-hosted runners.

| Item | Value |
|---|---|
| Image | `ghcr.io/actions/actions-runner:2.338.2` (official, Ubuntu-based, includes `git`, `curl`, `jq`) |
| State | Named volume `gh-runner-home` at `/home/runner` (registration and work directory survive restarts) |
| Network | `host`, so the runner reaches the API server on the node's IP, port 6443 |
| Labels | `self-hosted`, `linux`, `x64`, plus our own label `k3s`; the deploy job uses `runs-on: [self-hosted, k3s]` |
| Memory | About 150 MB idle; a deploy job adds the `helm` and `kubectl` downloads |

The full, pasteable steps are in the [Lab](#lab) (Step 3). Check for newer runner versions on the [actions/runner releases page](https://github.com/actions/runner/releases); a registered runner also updates itself.

The runner image has no `kubectl` or `helm`, and no container engine. The deploy job installs `kubectl` and `helm` with the `azure/setup-kubectl` and `azure/setup-helm` actions, and image builds stay on GitHub-hosted runners, which do have Docker.

### Self-hosted runner security

A self-hosted runner executes whatever the workflow files in the repository tell it to, on your machine, with your network access. Before you register one:

- **Use it only with private repositories.** In a public repository, anyone can open a pull request whose workflow runs on your runner. GitHub's own guidance is to never use self-hosted runners with public repositories.
- **Restrict who can trigger jobs.** Only people with write access to the private repository can push workflow changes. Review changes to `.github/workflows/` like any other code that runs with production credentials.
- **The runner can reach everything the VM can.** With host networking it can talk to the API server, the node's other ports, and your LAN. Run it as an unprivileged user (rootless Podman, as here), never as root, and never give it the Podman socket.
- **Credentials live on the runner during a job.** The deploy job writes the CI kubeconfig into the runner's home volume. That kubeconfig is namespaced (see [Lesson 01](01_cicd_patterns_for_k3s.md#rbac-for-ci-service-accounts)), so a compromised job can damage that namespace but not the cluster.
- **Remove runners you no longer use** (Lab, Step 8).

### Using a GitHub-hosted runner instead

A GitHub-hosted runner (`ubuntu-latest`) runs in GitHub's cloud. It can deploy to k3s only if the API server is reachable from the internet:

- The node needs a **public IP or DNS name** that forwards to port 6443. A NAT'd home or lab VM is not reachable.
- That name or IP must be in the API server certificate: add it with `--tls-san` (the `tls-san:` list in `/etc/rancher/k3s/config.yaml`) and restart k3s. See [Lesson 01: Getting the kubeconfig](01_cicd_patterns_for_k3s.md#getting-the-kubeconfig).
- Restrict port 6443 in firewalld to the address ranges GitHub publishes at `https://api.github.com/meta` (the `actions` list). These ranges are large and change often, which is why a VPN (WireGuard, Tailscale) between runner and cluster, or a self-hosted runner, is the safer choice.
- Never expose the API server through an anonymous public tunnel such as ngrok.

### Actions Runner Controller (ARC) on k3s

On a larger cluster, GitHub's official **Actions Runner Controller** runs runners as pods inside k3s and scales them with demand.

> **Not for the 4 GB lab VM.** ARC adds a controller, a listener pod and one pod per runner, and each runner pod reserves memory. On a single 4 GB node that also runs the course workloads, use the Podman runner above.

> **Which ARC?** GitHub's official Actions Runner Controller (ARC) is `gha-runner-scale-set` (chart version 0.15.1), installed from OCI charts and configured with a runner scale set. The older community ARC (`actions.summerwind.dev`, `RunnerDeployment`) is legacy; do not use it for new setups.

Both blocks do nothing until you set `INSTALL_ARC=yes` in their first line. On the 4 GB course node, leave it unset.

```bash
( INSTALL_ARC=REPLACE_ME   # set to yes to install ARC (not on the 4 GB course node)
[ "$INSTALL_ARC" = yes ] || { echo "Skipped: set INSTALL_ARC=yes"; exit 0; }
# 1. Install the ARC controller (OCI chart, pinned)
helm upgrade --install arc \
  --namespace arc-systems \
  --create-namespace \
  --version 0.15.1 \
  oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set-controller
)
```

```bash
( INSTALL_ARC=REPLACE_ME   # set to yes to install the runner scale set
[ "$INSTALL_ARC" = yes ] || { echo "Skipped: set INSTALL_ARC=yes"; exit 0; }
# 2. Create a Secret with a GitHub PAT (or use a GitHub App; see the ARC docs)
GITHUB_PAT="REPLACE_ME"                                  # PAT with access to the repository
GITHUB_REPO_URL="REPLACE_ME"                             # e.g. https://github.com/my-org/my-repo
if [ "$GITHUB_PAT" = REPLACE_ME ] || [ "$GITHUB_REPO_URL" = REPLACE_ME ]; then
  echo "set GITHUB_PAT and GITHUB_REPO_URL first"
else
  kubectl create namespace arc-runners --dry-run=client -o yaml | kubectl apply -f -
  kubectl create secret generic arc-github-pat \
    --namespace arc-runners \
    --from-literal=github_token="$GITHUB_PAT" \
    --dry-run=client -o yaml | kubectl apply -f -

  # 3. Install a runner scale set; the release name becomes the runner label
  helm upgrade --install k3s-runner \
    --namespace arc-runners \
    --version 0.15.1 \
    --set githubConfigUrl="$GITHUB_REPO_URL" \
    --set githubConfigSecret=arc-github-pat \
    --set minRunners=0 \
    --set maxRunners=2 \
    oci://ghcr.io/actions/actions-runner-controller-charts/gha-runner-scale-set
fi
)
```

To remove ARC again (the scale set first, then the controller):

```bash
helm uninstall k3s-runner -n arc-runners --ignore-not-found --wait
helm uninstall arc -n arc-systems --ignore-not-found --wait
kubectl delete namespace arc-runners arc-systems --ignore-not-found
```

Find newer chart versions on the [ARC releases page](https://github.com/actions/actions-runner-controller/releases).

Then in your workflow, target the scale set:

```yaml
jobs:
  deploy:
    runs-on: k3s-runner   # the scale set's release name is the runner label
```

The runner pod can reach the k3s API server from inside the cluster, so it needs no network exposure. It does **not** get deploy rights or tools for free:

- By default the runner pod runs as the namespace's `default` ServiceAccount, which has no RBAC permissions. Either give the runner a ServiceAccount bound to the `ci-deployer` Role (set `template.spec.serviceAccountName` in the scale set values), or keep using a `KUBECONFIG_BASE64` secret as below.
- The default runner image has no `kubectl` or `helm`. Keep the `azure/setup-kubectl` and `azure/setup-helm` steps in the workflow.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Setting Up the KUBECONFIG Secret

### Step 1: Create a dedicated CI ServiceAccount on the k3s cluster

See [Lesson 01: RBAC for CI Service Accounts](01_cicd_patterns_for_k3s.md#rbac-for-ci-service-accounts) for the details. Apply the `production` Namespace, the `ci-deployer` Role (no access to Secrets or ServiceAccounts) and the RoleBinding from that lesson first; the snippet below only adds the ServiceAccount and its token. Quick summary:

```bash
# The namespace from Lesson 01 (created here too if it does not exist yet)
kubectl create namespace production --dry-run=client -o yaml | kubectl apply -f -

# Apply the CI RBAC resources
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ci-deployer
  namespace: production
---
apiVersion: v1
kind: Secret
metadata:
  name: ci-deployer-token
  namespace: production
  annotations:
    kubernetes.io/service-account.name: ci-deployer
type: kubernetes.io/service-account-token
EOF

# Wait for the token to be populated
kubectl wait secret ci-deployer-token -n production \
  --for=jsonpath='{.data.token}' --timeout=30s
```

### Step 2: Build and base64-encode the kubeconfig

Set `K3S_SERVER` to the address the **runner** uses: `https://127.0.0.1:6443` for a runner on the server node with host networking (as in the Lab), the node's LAN IP for a runner elsewhere on your network, or a public name that is in the certificate's `--tls-san` list for a GitHub-hosted runner ([Using a GitHub-hosted runner instead](#using-a-github-hosted-runner-instead)).

```bash
K3S_SERVER="REPLACE_ME"    # e.g. https://127.0.0.1:6443 or https://192.168.1.50:6443
if [ "$K3S_SERVER" = REPLACE_ME ]; then
  echo "set K3S_SERVER first"
else
K3S_CA=$(kubectl get secret ci-deployer-token -n production \
  -o jsonpath='{.data.ca\.crt}')
CI_TOKEN=$(kubectl get secret ci-deployer-token -n production \
  -o jsonpath='{.data.token}' | base64 -d)

cat <<EOF | base64 -w 0
apiVersion: v1
kind: Config
clusters:
  - cluster:
      certificate-authority-data: ${K3S_CA}
      server: ${K3S_SERVER}
    name: k3s-production
contexts:
  - context:
      cluster: k3s-production
      user: ci-deployer
      namespace: production
    name: ci-context
current-context: ci-context
users:
  - name: ci-deployer
    user:
      token: ${CI_TOKEN}
EOF
echo
fi
```

### Step 3: Add to GitHub repository secrets

1. Repository → Settings → Secrets and variables → Actions → New repository secret.
2. Name: `KUBECONFIG_BASE64`
3. Value: the output from Step 2.

Other secrets to add:

| Secret | Value |
|---|---|
| `SLACK_WEBHOOK_URL` | Slack Incoming Webhook URL |
| `REGISTRY_TOKEN` | (Optional) if using a private registry other than GHCR |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Building and Pushing to GHCR

GitHub Container Registry (GHCR) is built into GitHub and is free for public repositories.

```yaml
- name: Log in to GHCR
  uses: docker/login-action@v4
  with:
    registry: ghcr.io
    username: ${{ github.actor }}
    password: ${{ secrets.GITHUB_TOKEN }}   # automatically available in all workflows

- name: Extract metadata for Docker
  id: meta
  uses: docker/metadata-action@v6
  with:
    images: ghcr.io/${{ github.repository }}
    tags: |
      type=sha,prefix=,format=long        # ghcr.io/org/repo:<full commit SHA> = ${{ github.sha }} (deploy this)
      type=ref,event=branch                    # ghcr.io/org/repo:main
      type=semver,pattern={{version}}          # ghcr.io/org/repo:1.2.3 (on tags)

- name: Build and push Docker image
  uses: docker/build-push-action@v7
  with:
    context: .
    push: true
    tags: ${{ steps.meta.outputs.tags }}
    labels: ${{ steps.meta.outputs.labels }}
    cache-from: type=gha            # GitHub Actions cache
    cache-to: type=gha,mode=max
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Deploying to k3s with kubectl and Helm

### kubectl deploy

```yaml
- name: Set up kubeconfig
  env:
    KUBECONFIG_BASE64: ${{ secrets.KUBECONFIG_BASE64 }}
  run: |
    mkdir -p "$HOME/.kube"
    ( umask 077; echo "$KUBECONFIG_BASE64" | base64 -d > "$HOME/.kube/config" )

- name: Deploy with kubectl
  run: |
    # Set the new image tag (GHCR image names must be lower case)
    kubectl set image deployment/my-app \
      my-app="ghcr.io/${GITHUB_REPOSITORY,,}:${{ github.sha }}" \
      -n production

    # Wait for rollout to complete
    kubectl rollout status deployment/my-app -n production --timeout=5m
```

### Helm deploy

```yaml
- name: Install Helm
  uses: azure/setup-helm@v5
  with:
    version: v4.3.2

- name: Deploy with Helm
  env:
    HELM_DRIVER: configmap   # release history in ConfigMaps: the CI Role needs no Secret access
  run: |
    # GHCR image names must be lower case
    helm upgrade --install my-app ./charts/my-app \
      --namespace production \
      --set image.repository="ghcr.io/${GITHUB_REPOSITORY,,}" \
      --set image.tag=${{ github.sha }} \
      --set serviceAccount.create=false \
      --set "imagePullSecrets[0].name=ghcr-pull" \
      --set replicaCount=2 \
      --rollback-on-failure \
      --timeout 5m \
      --wait
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Caching Docker Layers

Caching dramatically speeds up image builds (from minutes to seconds for small changes).

### GitHub Actions Cache (recommended)

```yaml
- name: Set up Docker Buildx
  uses: docker/setup-buildx-action@v4

- name: Build and push
  uses: docker/build-push-action@v7
  with:
    context: .
    push: true
    tags: ghcr.io/${{ github.repository }}:${{ github.sha }}
    cache-from: type=gha
    cache-to: type=gha,mode=max   # mode=max caches all layers, not just final
```

### Registry cache (useful for self-hosted runners)

```yaml
- name: Build and push with registry cache
  uses: docker/build-push-action@v7
  with:
    context: .
    push: true
    tags: ghcr.io/${{ github.repository }}:${{ github.sha }}
    cache-from: type=registry,ref=ghcr.io/${{ github.repository }}:buildcache
    cache-to: type=registry,ref=ghcr.io/${{ github.repository }}:buildcache,mode=max
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Running Tests

### Unit tests

```yaml
- name: Run unit tests
  run: |
    # Python example
    pip install -r requirements-test.txt
    pytest tests/unit/ --junit-xml=test-results/unit.xml

    # Go example
    # go test ./... -v -coverprofile=coverage.out

    # Node example
    # npm ci && npm test

- name: Upload test results
  uses: actions/upload-artifact@v7
  if: always()   # upload even if tests fail
  with:
    name: unit-test-results
    path: test-results/
```

### Container-level integration tests

```yaml
- name: Run integration tests against built image
  run: |
    # Start the container (podman is preinstalled on GitHub's Ubuntu runners;
    # pull the image first if this job did not build it)
    podman run -d --name app-test \
      -p 8080:8080 \
      -e DATABASE_URL=sqlite:///:memory: \
      ghcr.io/${{ github.repository }}:${{ github.sha }}

    # Wait for it to be ready
    timeout 30 bash -c 'until curl -sf http://localhost:8080/healthz; do sleep 1; done'

    # Run tests
    curl -sf http://localhost:8080/healthz | grep '"status":"ok"'
    curl -sf http://localhost:8080/api/v1/status

    # Cleanup
    podman rm -f app-test
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Environment Approvals

GitHub Environments let you require human approval before deploying to sensitive targets.

> **Plan limits.** On GitHub Free, Environments (and their secrets and protection rules) work only in **public** repositories. Private repositories need GitHub Pro, Team or Enterprise. Because a self-hosted runner must only serve private repositories, the [Lab](#lab) uses plain repository secrets and a manual dispatch for production instead.

### Create a protected environment

1. Repository → Settings → Environments → New environment.
2. Name: `production`.
3. Enable **Required reviewers** — add your ops team.
4. Optionally set **Deployment branches** to `main` only.
5. Add environment-specific secrets (e.g., production KUBECONFIG).

### Use the environment in a workflow job

```yaml
jobs:
  deploy-production:
    runs-on: ubuntu-latest
    environment:
      name: production               # must match the environment name in Settings
      url: https://app.example.com   # shown as a link in the GitHub UI
    steps:
      - name: Deploy to production
        run: helm upgrade --install ...
```

When this job runs, GitHub pauses and sends a notification to the required reviewers. The deployment only proceeds after approval.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Complete End-to-End Workflow

The complete workflow is at `labs/github-actions-deploy.yml`. Here is a structural overview:

```yaml
name: Build, Test, and Deploy

on:
  push:
    branches: [main]
  workflow_dispatch:   # allow manual trigger

# Prevent concurrent deploys to the same environment
concurrency:
  group: deploy-${{ github.ref }}
  cancel-in-progress: false

jobs:
  test:      # Run tests first
  build:     # Build and push image (needs: test)
  deploy:    # Helm deploy to k3s (needs: build, environment: production)
  notify:    # Slack notification (if: always(), needs: deploy)
```

Key points:
- `needs:` creates a dependency chain.
- `environment: production` triggers the approval gate.
- `if: always()` in the notify job ensures Slack gets both success and failure messages.
- `concurrency` prevents two deployments running simultaneously.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

In this lab you build a complete pipeline for a tiny static web app: GitHub-hosted runners test it and build the image into GHCR, and a **self-hosted runner on your k3s VM** deploys it with Helm. The VM never has to be reachable from the internet.

```mermaid
flowchart LR
    DEV["git push<br/>(private repo)"] --> GH["GitHub Actions"]
    GH --> T["test + build jobs<br/>ubuntu-latest (GitHub cloud)"]
    T -->|"docker push"| GHCR[("ghcr.io")]
    GH -->|"deploy job<br/>runs-on: self-hosted, k3s"| R["actions-runner<br/>rootless Podman on the VM"]
    R -->|"helm upgrade<br/>namespaced kubeconfig"| K3S["k3s API<br/>127.0.0.1:6443"]
    K3S -->|"pull with ghcr-pull Secret"| GHCR
```

**Before you start:**

- The k3s VM from earlier modules, with `kubectl` and `helm` ([Module 08](../08_helm/01_helm_basics.md)) working.
- Free memory: the deploy pods and the runner need roughly 300 MB. If you still run the monitoring stack, Argo CD or Flux from earlier modules, uninstall them first on a 4 GB VM.
- A GitHub account. Create a new, empty, **private** repository (GitHub → New repository → Private, no README), for example `k3s-cicd-lab`. Keep it private: Step 3 attaches a self-hosted runner to it (see [Self-hosted runner security](#self-hosted-runner-security)).
- A way to push to that repository from the VM: an SSH key added to your GitHub account, or HTTPS with a personal access token that has the `repo` and `workflow` scopes.

> **GitHub plan note.** On GitHub Free, private repositories cannot use Environments, environment secrets or required reviewers. This lab therefore stores one **repository secret per environment** (`KUBECONFIG_STAGING_BASE64`, `KUBECONFIG_PRODUCTION_BASE64`). With GitHub Pro or Team you can switch to Environment secrets and add required reviewers to `production`; see the comments at the top of `labs/github-actions-deploy.yml`.

**Step 1: install git.**

```bash
sudo dnf install -y git
git --version
```

**Step 2: RBAC for both environments.** The workflow deploys to `staging` on every push and to `production` on manual dispatch, so each gets its own Namespace, ServiceAccount, token, Role and RoleBinding. The Role is the one from [Lesson 01](01_cicd_patterns_for_k3s.md#rbac-for-ci-service-accounts): no access to Secrets or ServiceAccounts, because the workflow runs Helm with `HELM_DRIVER=configmap` and the chart is installed with `serviceAccount.create=false`.

```bash
for NS in staging production; do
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
    resources: ["deployments", "statefulsets", "daemonsets", "replicasets"]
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
done

# Check the permissions: expect yes, yes, no, no
SA=system:serviceaccount:staging:ci-deployer
kubectl auth can-i patch deployments -n staging --as "$SA"
kubectl auth can-i create configmaps -n staging --as "$SA"
kubectl auth can-i get secrets -n staging --as "$SA"
kubectl auth can-i patch deployments -n production --as "$SA"
```

**Step 3: register the self-hosted runner.** Get a registration token: in your repository go to **Settings → Actions → Runners → New self-hosted runner** and copy the token from the `./config.sh --url ... --token XXXX` line (it is valid for one hour). With the `gh` CLI you can instead run `gh api -X POST repos/OWNER/REPO/actions/runners/registration-token --jq .token`. Set both values:

```bash
GH_REPO="REPLACE_ME"        # owner/name, e.g. my-user/k3s-cicd-lab
RUNNER_TOKEN="REPLACE_ME"   # the registration token from the Runners page
if [ "$GH_REPO" = REPLACE_ME ] || [ "$RUNNER_TOKEN" = REPLACE_ME ]; then
  echo "set GH_REPO and RUNNER_TOKEN first"
else
  echo "OK: will register a runner for https://github.com/$GH_REPO"
fi
```

Register the runner. Its state goes into the named volume `gh-runner-home`, which Podman fills with the runner files from the image on first use:

```bash
if [ -z "${RUNNER_TOKEN:-}" ] || [ "$RUNNER_TOKEN" = REPLACE_ME ]; then
  echo "run the previous block first"
else
  podman pull ghcr.io/actions/actions-runner:2.338.2
  podman volume create --ignore gh-runner-home
  podman run --rm --network host \
    -v gh-runner-home:/home/runner \
    ghcr.io/actions/actions-runner:2.338.2 \
    ./config.sh --unattended --replace \
      --url "https://github.com/$GH_REPO" \
      --token "$RUNNER_TOKEN" \
      --name "k3s-lab-runner" \
      --labels k3s
  unset RUNNER_TOKEN
fi
```

Run the runner as a Quadlet-managed user service, so it restarts with the VM. `enable-linger` lets your user services run without an open login session:

```bash
sudo loginctl enable-linger "$USER"
mkdir -p ~/.config/containers/systemd

cat > ~/.config/containers/systemd/gh-runner-home.volume <<'EOF'
[Volume]
VolumeName=gh-runner-home
EOF

cat > ~/.config/containers/systemd/gh-runner.container <<'EOF'
[Unit]
Description=GitHub Actions self-hosted runner (k3s lab)

[Container]
Image=ghcr.io/actions/actions-runner:2.338.2
ContainerName=gh-runner
Volume=gh-runner-home.volume:/home/runner
Network=host
Exec=/home/runner/run.sh

[Service]
Restart=always

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user start gh-runner.service
sleep 10
systemctl --user --no-pager status gh-runner.service | head -n 5
podman logs --tail 5 gh-runner    # expect "Listening for Jobs"
```

The runner now shows as **Idle** under **Settings → Actions → Runners**. If `systemctl --user` says it cannot connect to the bus, you switched user with `su`; log in over SSH as that user instead.

**Step 4: one kubeconfig per environment.** The runner shares the VM's network, so it reaches the API server at `https://127.0.0.1:6443`, which is already in the k3s certificate. (A runner on another machine would use the node's LAN IP instead.) The files are written with mode 600 because they hold tokens; don't commit them.

```bash
K3S_SERVER="https://127.0.0.1:6443"
for NS in staging production; do
  K3S_CA=$(kubectl get secret ci-deployer-token -n "$NS" -o jsonpath='{.data.ca\.crt}')
  CI_TOKEN=$(kubectl get secret ci-deployer-token -n "$NS" -o jsonpath='{.data.token}' | base64 -d)
  ( umask 077; cat > ~/ci-kubeconfig-"$NS".yaml <<EOF
apiVersion: v1
kind: Config
clusters:
  - cluster:
      certificate-authority-data: ${K3S_CA}
      server: ${K3S_SERVER}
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
  # Expect "yes" then "no"
  kubectl --kubeconfig ~/ci-kubeconfig-"$NS".yaml auth can-i patch deployments
  kubectl --kubeconfig ~/ci-kubeconfig-"$NS".yaml auth can-i get secrets
done
ls -l ~/ci-kubeconfig-*.yaml
```

**Step 5: store the kubeconfigs as repository secrets.** Print each file as base64:

```bash
for NS in staging production; do
  echo "=== KUBECONFIG_${NS^^}_BASE64 ==="
  base64 -w 0 ~/ci-kubeconfig-"$NS".yaml; echo
done
```

In the repository go to **Settings → Secrets and variables → Actions → New repository secret** and create `KUBECONFIG_STAGING_BASE64` and `KUBECONFIG_PRODUCTION_BASE64` with those values. (With the `gh` CLI: `base64 -w 0 ~/ci-kubeconfig-staging.yaml | gh secret set KUBECONFIG_STAGING_BASE64 -R OWNER/REPO`.) Then delete the local files:

```bash
rm -f ~/ci-kubeconfig-*.yaml
```

**Step 6: let k3s pull the private image.** Images that a private repository pushes to GHCR are private. The cluster pulls them with a token, not the workflow's `GITHUB_TOKEN`. Create a **classic** personal access token with only the `read:packages` scope (GitHub → Settings → Developer settings → Personal access tokens → Tokens (classic)); GHCR does not accept fine-grained tokens. You create this Secret as admin, once per namespace; the CI account cannot read or change it.

```bash
GHCR_USER="REPLACE_ME"      # your GitHub username
GHCR_PAT="REPLACE_ME"       # classic PAT with read:packages only
if [ "$GHCR_USER" = REPLACE_ME ] || [ "$GHCR_PAT" = REPLACE_ME ]; then
  echo "set GHCR_USER and GHCR_PAT first"
else
  for NS in staging production; do
    kubectl create secret docker-registry ghcr-pull -n "$NS" \
      --docker-server=ghcr.io \
      --docker-username="$GHCR_USER" \
      --docker-password="$GHCR_PAT" \
      --dry-run=client -o yaml | kubectl apply -f -
  done
  unset GHCR_PAT
fi
```

**Step 7: create the app and push it.** First clone your empty repository. This block may ask for credentials, so run it on its own:

```bash
REPO_URL="REPLACE_ME"       # e.g. git@github.com:my-user/k3s-cicd-lab.git
if [ "$REPO_URL" = REPLACE_ME ]; then
  echo "set REPO_URL first"
else
  [ -d ~/k3s-cicd-lab ] && echo "~/k3s-cicd-lab already exists: using it" || git clone "$REPO_URL" ~/k3s-cicd-lab
fi
```

Then create the app: one HTML page served by nginx, a `Containerfile`, a Helm chart generated by `helm create`, and the workflow from this course. Set `COURSE_DIR` to where this course is checked out on the VM.

```bash
( COURSE_DIR="REPLACE_ME"   # e.g. $HOME/course_k3s (a ~ inside quotes is not expanded)
if [ "$COURSE_DIR" = REPLACE_ME ] || [ ! -f "$COURSE_DIR/12_cicd/labs/github-actions-deploy.yml" ]; then
  echo "set COURSE_DIR to the course checkout first"
elif [ -z "$(git -C ~/k3s-cicd-lab config user.email)" ]; then
  echo "set your git identity first: git config --global user.name 'Your Name'; git config --global user.email you@example.com"
else
  cd ~/k3s-cicd-lab
  git symbolic-ref HEAD refs/heads/main     # make sure the branch is called main

  cat > index.html <<'EOF'
<!doctype html>
<html><head><title>k3s CI/CD lab</title></head>
<body><h1>Hello from k3s CI/CD</h1></body></html>
EOF

  cat > Containerfile <<'EOF'
FROM docker.io/library/nginx:1.30-alpine
COPY index.html /usr/share/nginx/html/index.html
EOF

  mkdir -p charts
  helm create charts/my-app >/dev/null
  mkdir -p .github/workflows
  cp "$COURSE_DIR"/12_cicd/labs/github-actions-deploy.yml .github/workflows/deploy.yml

  helm lint charts/my-app
  git add .
  git commit -m "Add static app, Helm chart and deploy workflow"
  git push -u origin main
fi
)   # the subshell keeps your shell in its current directory
```

**Step 8: watch the pipeline and check the result.** Open the repository's **Actions** tab. The `test` and `build` jobs run on GitHub's runners, then `deploy` is picked up by `k3s-lab-runner` (`podman logs -f gh-runner` shows it; press Ctrl+C to stop following). When it is green:

```bash
kubectl get deploy,pods,svc -n staging
kubectl get configmaps -n staging -l owner=helm    # Helm release history (HELM_DRIVER=configmap)

# Reach the app through a short-lived port-forward
kubectl port-forward -n staging svc/my-app 8080:80 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
curl -s http://127.0.0.1:8080/ | grep "Hello from k3s CI/CD"
kill "$PF_PID"
```

To deploy the same commit to production, use **Actions → Build, Test, and Deploy → Run workflow** and choose `production`.

Edit `index.html`, commit and push again, and watch a new image tag roll out to `staging`.

**Step 9: clean up.**

**Warning: the next block deletes the lab namespaces and everything in them** (both deployments, the CI accounts and the `ghcr-pull` Secrets).

```bash
for NS in staging production; do
  HELM_DRIVER=configmap helm uninstall my-app -n "$NS" 2>/dev/null || true
  kubectl delete namespace "$NS" --ignore-not-found
done
```

To remove the runner, get a removal token from **Settings → Actions → Runners → k3s-lab-runner → Remove** (or `gh api -X POST repos/OWNER/REPO/actions/runners/remove-token --jq .token`):

```bash
REMOVE_TOKEN="REPLACE_ME"   # the removal token from the Runners page
if [ "$REMOVE_TOKEN" = REPLACE_ME ]; then
  echo "set REMOVE_TOKEN first"
else
  systemctl --user stop gh-runner.service
  podman run --rm --network host -v gh-runner-home:/home/runner \
    ghcr.io/actions/actions-runner:2.338.2 ./config.sh remove --token "$REMOVE_TOKEN"
  unset REMOVE_TOKEN
fi
```

**Warning: the next block deletes the runner's Quadlet units, its volume and its image.**

```bash
systemctl --user stop gh-runner.service 2>/dev/null || true
rm -f ~/.config/containers/systemd/gh-runner.container ~/.config/containers/systemd/gh-runner-home.volume
systemctl --user daemon-reload
podman volume rm --force gh-runner-home
podman rmi --ignore ghcr.io/actions/actions-runner:2.338.2
```

If the runner still shows as offline under **Settings → Actions → Runners**, remove it there. Delete the `read:packages` token on GitHub when you no longer need it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [GitHub Actions Documentation](https://docs.github.com/en/actions)
- [Actions Runner Controller (official ARC)](https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners-with-actions-runner-controller)
- [GitHub — Deploying with Actions](https://docs.github.com/en/actions/deployment/about-deployments/deploying-with-github-actions)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

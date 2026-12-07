# CI/CD Patterns for k3s
> Module 12 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [CI/CD Pipeline Phases](#cicd-pipeline-phases)
  - [Phase breakdown](#phase-breakdown)
- [Push vs Pull Deployment Models](#push-vs-pull-deployment-models)
- [Common Deployment Patterns](#common-deployment-patterns)
  - [Pattern 1: Direct kubectl deploy](#pattern-1-direct-kubectl-deploy)
  - [Pattern 2: Helm upgrade --install](#pattern-2-helm-upgrade---install)
  - [Pattern 3: GitOps commit (push model → GitOps handoff)](#pattern-3-gitops-commit-push-model--gitops-handoff)
- [Container Registry Options](#container-registry-options)
  - [GHCR (recommended for GitHub-hosted projects)](#ghcr-recommended-for-github-hosted-projects)
  - [Local registry (air-gapped / on-prem)](#local-registry-air-gapped--on-prem)
- [kubeconfig in CI](#kubeconfig-in-ci)
  - [Getting the kubeconfig](#getting-the-kubeconfig)
  - [Storing in GitHub Actions](#storing-in-github-actions)
  - [Using in a workflow step](#using-in-a-workflow-step)
  - [Security: use a dedicated CI kubeconfig](#security-use-a-dedicated-ci-kubeconfig)
- [RBAC for CI Service Accounts](#rbac-for-ci-service-accounts)
  - [Generate a long-lived token (Kubernetes 1.24+)](#generate-a-long-lived-token-kubernetes-124)
- [Security Considerations](#security-considerations)
  - [Never commit secrets to source code](#never-commit-secrets-to-source-code)
  - [Rotate credentials regularly](#rotate-credentials-regularly)
  - [Pin image versions in CI](#pin-image-versions-in-ci)
  - [Verify image signatures (advanced)](#verify-image-signatures-advanced)
  - [Use concurrency controls](#use-concurrency-controls)
  - [Separate CI and CD credentials](#separate-ci-and-cd-credentials)
- [Further Reading](#further-reading)

---

## Overview

CI/CD (Continuous Integration / Continuous Delivery) is the practice of automatically building, testing, and deploying code changes. For k3s clusters, CI/CD connects your source code repository to your running workloads with minimal manual intervention.

This lesson covers the patterns and building blocks. Lessons 02 and 03 implement them concretely with GitHub Actions and Gitea.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CI/CD Pipeline Phases

```mermaid
flowchart LR
    subgraph CI["Continuous Integration"]
        A([Code Push]) --> B["Lint & Static Analysis"]
        B --> C[Unit Tests]
        C --> D[Build Container Image]
        D --> E[Integration Tests in container]
        E --> F[Push Image to Registry]
    end

    subgraph CD["Continuous Delivery"]
        F --> G{Deployment Model}
        G -->|Push| H["kubectl / helm in pipeline"]
        G -->|Pull GitOps| I[Update image tag in Git repo]
        H --> J[(k3s Cluster)]
        I --> K[(Git Repo)] --> L[GitOps Agent] --> J
    end

    subgraph Post["Post-Deploy"]
        J --> M["Smoke Tests / Health Checks"]
        M --> N["Notify Slack / GitHub Status"]
    end

    style A fill:#22c55e,color:#fff
    style J fill:#6366f1,color:#fff
```

### Phase breakdown

| Phase | Tools | Output |
|---|---|---|
| **Code push** | Git (GitHub, GitLab, Gitea) | Trigger event |
| **Lint / static analysis** | golangci-lint, eslint, hadolint | Feedback to developer |
| **Unit tests** | pytest, go test, jest | Test pass/fail |
| **Build image** | `podman build`, `buildah`, Kaniko | Container image |
| **Integration tests** | `podman compose`, kind, a throwaway k3s | End-to-end coverage |
| **Push image** | `podman push`, `skopeo`, `crane` | Image in registry |
| **Deploy** | kubectl, helm, GitOps commit | Updated cluster |
| **Verify** | `kubectl rollout status`, curl | Health confirmation |
| **Notify** | Slack webhook, GitHub API | Visibility |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Push vs Pull Deployment Models

See Module 11 (GitOps Concepts) for a detailed comparison. In summary:

| | Push (CI deploys directly) | Pull (GitOps) |
|---|---|---|
| **Complexity** | Lower — one pipeline, one kubeconfig | Higher — requires GitOps tooling |
| **Security** | Pipeline must have cluster access | Cluster only needs Git access |
| **Drift detection** | None | Built-in (reconciler detects drift) |
| **Rollback** | Re-run pipeline with old image tag | `git revert` |
| **Best for** | Small teams, fast iteration | Production, multi-cluster, compliance |

**Recommendation:** Start with push-based CI/CD for simplicity. Migrate to GitOps as the team and compliance requirements grow.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Deployment Patterns

### Pattern 1: Direct kubectl deploy

Simplest approach. The CI pipeline applies YAML manifests directly.

**Explanation only:** this runs in a CI job, with the job's repository checked out; the course node has no `deploy/deployment.yaml`.

```bash
# In your CI pipeline
kubectl apply -f deploy/deployment.yaml
kubectl rollout status deployment/my-app --timeout=3m
```

**Pros:** Simple, no Helm required.
**Cons:** No templating, no release tracking, no rollback history.

### Pattern 2: Helm upgrade --install

Deploy or upgrade a Helm release from CI.

**Explanation only:** this runs in a CI job that has `GIT_SHA`, a `Containerfile` and the `charts/my-app` chart; the course node has none of them.

```bash
# Build and push image (reads ./Containerfile)
podman build -t "ghcr.io/my-org/my-app:${GIT_SHA}" .
podman push "ghcr.io/my-org/my-app:${GIT_SHA}"

# Deploy with Helm (--rollback-on-failure rolls back automatically if the deploy fails)
helm upgrade --install my-app ./charts/my-app \
  --namespace production \
  --set image.tag=$GIT_SHA \
  --set image.repository=ghcr.io/my-org/my-app \
  --rollback-on-failure \
  --timeout 3m \
  --wait
```

**Pros:** Templating, `--rollback-on-failure` rollback, release history.
**Cons:** Pipeline still needs kubeconfig, no drift detection.

### Pattern 3: GitOps commit (push model → GitOps handoff)

The CI pipeline updates an image tag in the Git repository. The GitOps agent (Flux/ArgoCD) does the actual deployment.

```bash
( # After pushing the image
NEW_TAG="ghcr.io/my-org/my-app:$GIT_SHA"

# Update the image tag in the kustomize overlay
# (uses kustomize CLI or sed/yq to update the file)
# (kustomize edit works on the kustomization.yaml in the current directory)
# Stop here if the directory is missing, so git never commits in another checkout
cd infra-repo/overlays/production || { echo "infra-repo/overlays/production not found: nothing committed"; exit 0; }
kustomize edit set image my-app=$NEW_TAG
# OR: yq -i ".images[0].newTag = \"$GIT_SHA\"" kustomization.yaml

git add .
git commit -m "chore: update my-app to $GIT_SHA"
git push

# The GitOps agent detects the commit and deploys automatically
)
```

**Pros:** Full GitOps benefits, pipeline has no cluster access.
**Cons:** Requires a Git repository for manifests, slightly higher complexity.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Container Registry Options

| Registry | Access | Best for |
|---|---|---|
| **Docker Hub** | Public free, private paid | Open-source projects |
| **GHCR (GitHub Container Registry)** | Free with GitHub account | GitHub-hosted projects |
| **GitLab Container Registry** | Included with GitLab | GitLab-hosted projects |
| **AWS ECR** | AWS-native, IAM auth | AWS deployments |
| **Google Artifact Registry** | GCP-native | GCP deployments |
| **Azure Container Registry** | Azure-native | Azure deployments |
| **Local registry** | Self-hosted, no auth by default | Air-gapped, on-prem |

### GHCR (recommended for GitHub-hosted projects)

**Explanation only:** this runs in a GitHub Actions job, which sets `GITHUB_TOKEN`, `GITHUB_ACTOR`, `GITHUB_REPOSITORY_OWNER` and `GITHUB_SHA`.

```bash
# Login (in CI, use ${{ secrets.GITHUB_TOKEN }})
echo "$GITHUB_TOKEN" | podman login ghcr.io -u "$GITHUB_ACTOR" --password-stdin

# Build and tag (reads ./Containerfile)
podman build -t "ghcr.io/$GITHUB_REPOSITORY_OWNER/my-app:$GITHUB_SHA" .

# Push
podman push "ghcr.io/$GITHUB_REPOSITORY_OWNER/my-app:$GITHUB_SHA"

# Optionally add a human-friendly release tag (deploy the immutable SHA tag, not a moving one)
podman tag "ghcr.io/$GITHUB_REPOSITORY_OWNER/my-app:$GITHUB_SHA" \
           "ghcr.io/$GITHUB_REPOSITORY_OWNER/my-app:1.0.0"
podman push "ghcr.io/$GITHUB_REPOSITORY_OWNER/my-app:1.0.0"
```

### Local registry (air-gapped / on-prem)

Run a local registry alongside k3s:

```bash
# Run a local registry (skipped if it already exists)
podman container exists registry || podman run -d \
  --restart=always \
  --name registry \
  -p 5000:5000 \
  docker.io/library/registry:3

# Push to local registry (plain HTTP, so skip TLS verification).
# Needs an image called my-app:1.0.0 built with podman first.
if podman image exists my-app:1.0.0; then
  podman tag my-app:1.0.0 localhost:5000/my-app:1.0.0
  podman push --tls-verify=false localhost:5000/my-app:1.0.0
else
  echo "no my-app:1.0.0 image: build one with podman first"
fi
```

When you no longer need the registry, remove it with its stored images:

```bash
podman rm -f -v registry 2>/dev/null   # -v also removes its anonymous storage volume
podman rmi -f localhost:5000/my-app:1.0.0 docker.io/library/registry:3 2>/dev/null || true
```

Configure k3s to trust the local registry by creating `/etc/rancher/k3s/registries.yaml`:

```yaml
# Use the same host you pushed to above (localhost:5000)
mirrors:
  "localhost:5000":
    endpoint:
      - "http://localhost:5000"
configs:
  "localhost:5000":
    tls:
      insecure_skip_verify: true   # only for HTTP registries
```

Put the same registries.yaml on **every** node that pulls images, then restart k3s on each one. On a multi-node cluster use the registry host's name or IP instead of `localhost`: `localhost` on an agent is the agent itself.

**Warning: the next block restarts k3s on this node.** Pods keep running, but the node's API server (on a server node) is unavailable for a few seconds. On a multi-node cluster run it on one node at a time.

```bash
# Restart whichever k3s service this node runs (server: k3s, agent: k3s-agent)
if systemctl is-active --quiet k3s; then
  sudo systemctl restart k3s
elif systemctl is-active --quiet k3s-agent; then
  sudo systemctl restart k3s-agent
else
  echo "no running k3s or k3s-agent service on this node"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubeconfig in CI

CI pipelines need a kubeconfig to authenticate with the k3s API server. That kubeconfig must belong to a **dedicated, namespaced ServiceAccount**, never to the cluster admin.

### Getting the kubeconfig

Do **not** copy `/etc/rancher/k3s/k3s.yaml` into CI. It holds the cluster-admin client certificate: anyone who can read the CI secret, or run a workflow that prints it, owns the whole cluster. Instead:

1. Create the `ci-deployer` ServiceAccount, Role and RoleBinding from [RBAC for CI Service Accounts](#rbac-for-ci-service-accounts).
2. Build a kubeconfig from that ServiceAccount's token, as shown in [Generate a long-lived token](#generate-a-long-lived-token-kubernetes-124).
3. Store that kubeconfig (base64) as the CI secret.

The `server:` address in that kubeconfig must be one the **runner** can reach:

| Runner | Address to use | Notes |
|---|---|---|
| Self-hosted runner on your LAN (recommended for this course) | The node's LAN IP, e.g. `https://192.168.1.50:6443` | Already in the k3s certificate: k3s adds the node IPs automatically |
| GitHub-hosted (cloud) runner | A **public** IP or DNS name that forwards to port 6443 | Needs port forwarding or a public VM, plus `--tls-san` (below). A NAT'd home or lab VM is not reachable from GitHub's cloud |

> **Exposing the API server to the internet is a real risk.** Prefer a self-hosted runner on the same network (Lesson 02 shows one in a rootless Podman container), or a VPN such as WireGuard or Tailscale between runner and cluster. If you must open 6443 publicly, restrict it in firewalld to the CI provider's published IP ranges.

**Public IP or DNS name: add it to the certificate with `--tls-san`.** The k3s serving certificate only lists the names and IPs it knows about. A client that connects through a public IP or DNS name that is not in the list fails with `x509: certificate is valid for ..., not <name>`. Add the extra names on the **server** node in `/etc/rancher/k3s/config.yaml`:

```bash
# Set the public IP or DNS name the CI runner will use
PUBLIC_NAME="REPLACE_ME"    # e.g. k3s.example.com or 203.0.113.10
if [ "$PUBLIC_NAME" = REPLACE_ME ]; then
  echo "set PUBLIC_NAME first"
else
  # Append to the k3s config file (creates it if missing).
  # If the file already has a tls-san: list, add the name to that list by hand instead.
  if sudo grep -q '^tls-san:' /etc/rancher/k3s/config.yaml 2>/dev/null; then
    echo "tls-san already set in /etc/rancher/k3s/config.yaml: add $PUBLIC_NAME to it by hand"
  else
    printf 'tls-san:\n  - "%s"\n' "$PUBLIC_NAME" | sudo tee -a /etc/rancher/k3s/config.yaml
  fi
fi
```

**Warning: the next block restarts k3s.** Running pods keep running, but the API server is unavailable for a few seconds. On a multi-server cluster, add the same `tls-san` on every server and restart them one at a time.

```bash
# Restart the k3s server so it reissues its serving certificate with the new name
# (only when a tls-san list exists, that is, after the block above added it)
( sudo grep -q '^tls-san:' /etc/rancher/k3s/config.yaml 2>/dev/null \
    || { echo "no tls-san in /etc/rancher/k3s/config.yaml: no restart needed"; exit 0; }
  sudo systemctl restart k3s
  for i in $(seq 60); do kubectl get --raw /readyz >/dev/null 2>&1 && break; sleep 2; done   # wait up to 2 min
  kubectl wait --for=condition=Ready node --all --timeout=120s )

# Check that the certificate now lists the name (look for it under "Subject Alternative Name")
echo | openssl s_client -connect 127.0.0.1:6443 2>/dev/null \
  | openssl x509 -noout -ext subjectAltName
```

### Storing in GitHub Actions

1. Go to your repository → Settings → Secrets and variables → Actions (or, better, Settings → Environments → *environment* → secrets, so only jobs for that environment can read it).
2. Click **New repository secret** (or **Add environment secret**).
3. Name: `KUBECONFIG_BASE64`
4. Value: the base64-encoded **ServiceAccount** kubeconfig from the RBAC section.

### Using in a workflow step

```yaml
- name: Set up kubeconfig
  env:
    KUBECONFIG_BASE64: ${{ secrets.KUBECONFIG_BASE64 }}
  run: |
    mkdir -p "$HOME/.kube"
    echo "$KUBECONFIG_BASE64" | base64 -d > "$HOME/.kube/config"
    chmod 600 "$HOME/.kube/config"
    # Namespaced check: the least-privilege CI account cannot run cluster-info
    kubectl auth can-i patch deployments -n production
```

### Security: use a dedicated CI kubeconfig

Never use the `admin` kubeconfig in CI. Use the ServiceAccount token kubeconfig from the next section: it can only touch the objects its Role allows, in one namespace, and you can revoke it by deleting its token Secret without touching anything else.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## RBAC for CI Service Accounts

Create a least-privilege ServiceAccount for CI deployments. The Role below deliberately grants **no access to Secrets or ServiceAccounts**:

- Helm normally stores its release history in Secrets. Run Helm with `HELM_DRIVER=configmap` in CI so release history goes to ConfigMaps instead, and the CI account never needs Secret access.
- The chart must not create its own ServiceAccount: install with `--set serviceAccount.create=false` (the default `helm create` chart supports this), or have an admin create it once.
- Image pull Secrets and application Secrets are created once by an admin (you), not by the pipeline.

Write the manifest and apply it:

```bash
cat > ci-deployer-rbac.yaml <<'EOF'
---
# Namespace for the application
apiVersion: v1
kind: Namespace
metadata:
  name: production

---
# ServiceAccount for the CI pipeline
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ci-deployer
  namespace: production

---
# Role: minimal permissions for deploying
# `delete` is needed: Helm removes objects dropped from a chart, and
# --rollback-on-failure rollbacks delete what the failed release created
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ci-deployer
  namespace: production
rules:
  # Allow managing Deployments, StatefulSets, DaemonSets
  - apiGroups: ["apps"]
    resources: ["deployments", "statefulsets", "daemonsets", "replicasets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # Allow managing Services and ConfigMaps (ConfigMaps also hold Helm
  # release state when HELM_DRIVER=configmap)
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # Allow reading pods, logs and events (for health checks and debugging)
  - apiGroups: [""]
    resources: ["pods", "pods/log", "events"]
    verbs: ["get", "list", "watch"]
  # Allow managing Ingress
  - apiGroups: ["networking.k8s.io"]
    resources: ["ingresses"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # No "secrets" and no "serviceaccounts" on purpose (see above)

---
# Bind the Role to the ServiceAccount
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ci-deployer
  namespace: production
subjects:
  - kind: ServiceAccount
    name: ci-deployer
    namespace: production
roleRef:
  kind: Role
  name: ci-deployer
  apiGroup: rbac.authorization.k8s.io
EOF
kubectl apply -f ci-deployer-rbac.yaml
```

> **This Role is still powerful.** Anyone who can create or patch a Deployment in a namespace can start a pod that mounts **any Secret** in that namespace and runs as **any ServiceAccount** in it. Treat the CI kubeconfig as access to everything in `production`: keep real secrets for other apps out of that namespace, and never bind the namespace's ServiceAccounts to cluster-wide roles.

Check what the account can and cannot do (as admin, by impersonation):

```bash
SA=system:serviceaccount:production:ci-deployer
kubectl auth can-i patch deployments -n production --as "$SA"    # yes
kubectl auth can-i create configmaps -n production --as "$SA"    # yes
kubectl auth can-i get secrets -n production --as "$SA"          # no
kubectl auth can-i create serviceaccounts -n production --as "$SA"  # no
kubectl auth can-i get pods -n kube-system --as "$SA"            # no
```

### Generate a long-lived token (Kubernetes 1.24+)

```bash
cat > ci-deployer-token.yaml <<'EOF'
# ServiceAccount token secret (explicit for CI use)
apiVersion: v1
kind: Secret
metadata:
  name: ci-deployer-token
  namespace: production
  annotations:
    kubernetes.io/service-account.name: ci-deployer
type: kubernetes.io/service-account-token
EOF
kubectl apply -f ci-deployer-token.yaml
```

```bash
# Wait (up to 60 s) until the token controller has filled in the token, then show it
for i in $(seq 30); do
  [ -n "$(kubectl get secret ci-deployer-token -n production -o jsonpath='{.data.token}' 2>/dev/null)" ] && break
  sleep 2
done
kubectl get secret ci-deployer-token -n production \
  -o jsonpath='{.data.token}' | base64 -d; echo
```

Build a kubeconfig using this token. Set `K3S_SERVER` to the address the runner will use (see [Getting the kubeconfig](#getting-the-kubeconfig)); do not read it from `k3s.yaml`, which says `https://127.0.0.1:6443`.

```bash
K3S_SERVER="REPLACE_ME"    # e.g. https://192.168.1.50:6443 (node LAN IP) or https://k3s.example.com:6443
if [ "$K3S_SERVER" = REPLACE_ME ]; then
  echo "set K3S_SERVER first"
else
  K3S_CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  CI_TOKEN=$(kubectl get secret ci-deployer-token -n production -o jsonpath='{.data.token}' | base64 -d)

  # Write the kubeconfig to a private file (umask only inside the subshell)
  (umask 077; cat > "$HOME/ci-kubeconfig-production.yaml") <<EOF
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

  # Test it: should print "yes", then "no"
  kubectl --kubeconfig "$HOME/ci-kubeconfig-production.yaml" auth can-i patch deployments
  kubectl --kubeconfig "$HOME/ci-kubeconfig-production.yaml" auth can-i get secrets

  # Base64 for the CI secret
  base64 -w 0 "$HOME/ci-kubeconfig-production.yaml"; echo
fi
```

Store the base64 output as your `KUBECONFIG_BASE64` CI secret, then delete the local file (`rm ~/ci-kubeconfig-production.yaml`). To revoke the credential, delete the token Secret: `kubectl delete secret ci-deployer-token -n production`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Security Considerations

### Never commit secrets to source code

- Store sensitive values (registry credentials, kubeconfig, API keys) in your CI provider's secret store.
- Use `.gitignore` aggressively and add `git-secrets` or `trufflehog` pre-commit hooks.

### Rotate credentials regularly

- Registry tokens: rotate every 90 days.
- kubeconfig / service account tokens: rotate on team member departure.
- Enable audit logging on the k3s API server to detect unauthorized access.

### Pin image versions in CI

```yaml
# Bad — uses a mutable tag
image: ubuntu:latest

# Good — pinned to a specific digest
image: ubuntu:24.04@sha256:abc123...
```

### Verify image signatures (advanced)

Use `cosign` to sign images in CI and verify before deployment:

```bash
# Sign in CI (after push)
cosign sign --key cosign.key ghcr.io/my-org/my-app:$GIT_SHA

# Verify in deployment step (or admission controller)
cosign verify --key cosign.pub ghcr.io/my-org/my-app:$GIT_SHA
```

### Use concurrency controls

Prevent parallel deploys to the same environment:

```yaml
# GitHub Actions
concurrency:
  group: deploy-production
  cancel-in-progress: false  # don't cancel in-progress deploys; queue instead
```

### Separate CI and CD credentials

- CI (build + push): needs only registry write access.
- CD (deploy): needs only k3s namespace RBAC.
- Never give a CI token cluster-admin permissions.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — Private Registry Configuration](https://docs.k3s.io/installation/private-registry)
- [Kaniko — Build Images in Kubernetes](https://github.com/GoogleContainerTools/kaniko) (archived upstream; community forks continue it)
- [Buildah Documentation](https://buildah.io/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

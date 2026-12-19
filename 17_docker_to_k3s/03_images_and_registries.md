# Images and Registries: From Docker to k3s
> Module 17 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [How k3s Pulls Images vs Docker](#how-k3s-pulls-images-vs-docker)
- [Building Images with Docker and BuildKit](#building-images-with-docker-and-buildkit)
  - [Multi-Stage Dockerfiles](#multi-stage-dockerfiles)
  - [docker buildx: Multi-Arch Builds](#docker-buildx-multi-arch-builds)
  - [BuildKit Cache Mounts](#buildkit-cache-mounts)
- [Docker Hub: Rate Limits and Alternatives](#docker-hub-rate-limits-and-alternatives)
  - [Hub vs GHCR vs ECR vs GCR](#hub-vs-ghcr-vs-ecr-vs-gcr)
  - [Hub Automated Builds → CI/CD Pipelines](#hub-automated-builds--cicd-pipelines)
  - [Authenticating to Docker Hub from k3s](#authenticating-to-docker-hub-from-k3s)
- [FROM scratch and Distroless Images](#from-scratch-and-distroless-images)
- [Layer Caching in CI](#layer-caching-in-ci)
- [Pushing to a Remote Registry](#pushing-to-a-remote-registry)
- [Image Signing with cosign](#image-signing-with-cosign)
- [Vulnerability Scanning with Trivy](#vulnerability-scanning-with-trivy)
- [docker save / load → ctr import](#docker-save--load--ctr-import)
- [Official Images Policy and Provenance](#official-images-policy-and-provenance)
- [Configuring k3s for Private and Insecure Registries](#configuring-k3s-for-private-and-insecure-registries)
- [imagePullPolicy in Rolling Deploys](#imagepullpolicy-in-rolling-deploys)
- [Credential Rotation](#credential-rotation)
- [Pre-loading Images for Air-Gapped Environments](#pre-loading-images-for-air-gapped-environments)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)
- [Lab](#lab)
  - [Prerequisites](#prerequisites)
  - [Exercise 1: Multi-Stage Build and Scan](#exercise-1-multi-stage-build-and-scan)
  - [Exercise 2: Multi-Arch Build and Push to GHCR](#exercise-2-multi-arch-build-and-push-to-ghcr)
  - [Exercise 3: Import Image into k3s Without a Registry](#exercise-3-import-image-into-k3s-without-a-registry)
  - [Exercise 4: Configure a Private Registry in k3s](#exercise-4-configure-a-private-registry-in-k3s)

---

## Overview

> **Where Docker runs:** never install Docker CE on the course node. Run `docker buildx` and other Docker-host commands on a separate Docker host; on the course node use `podman-docker` (`sudo dnf install -y podman-docker`). See [Lesson 01](01_mental_model_shift.md#overview).

When you run `docker run myimage`, Docker pulls and stores the image in its daemon-managed local store at `/var/lib/docker`. k3s works completely differently: it uses **containerd** as its container runtime, with its own separate image store at `/var/lib/rancher/k3s/agent/containerd`. Images in Docker's store are invisible to k3s and vice versa.

This lesson covers the full image lifecycle from a Docker background: how BuildKit works under the hood, Docker Hub rate limits and alternatives, multi-arch builds with `docker buildx`, CI layer caching, and how to get your Docker-built images reliably into k3s — including signing, scanning, and credential rotation.

```mermaid
flowchart LR
    A[Dockerfile] -->|docker build docker buildx| B["Docker local store /var/lib/docker"]
    B -->|docker push cosign sign| C["Remote Registry Hub / GHCR / ECR / GCR"]
    C -->|imagePullPolicy| D["k3s containerd store /var/lib/rancher/k3s"]
    B -->|docker save ctr import| D
    E[trivy scan] -.->|gate on CRITICAL| C
    style B fill:#2d3748,color:#e2e8f0
    style D fill:#2d3748,color:#e2e8f0
    style C fill:#1a365d,color:#e2e8f0
    style E fill:#744210,color:#e2e8f0
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## How k3s Pulls Images vs Docker

k3s uses **containerd** (not Docker daemon) as its CRI. When a Pod is scheduled, containerd fetches the image from a registry using the `imagePullPolicy` defined in the manifest. Docker images you have locally are **not automatically available** to k3s.

| `imagePullPolicy` | Behaviour | When to use |
|---|---|---|
| `IfNotPresent` (default when tag ≠ `latest`) | Pull only if not cached | Production — faster, deterministic |
| `Always` (default when tag = `latest`) | Pull on every Pod start | Dev/staging with mutable tags |
| `Never` | Never pull — must already be imported | Air-gapped environments |

```mermaid
flowchart TD
    A[Pod scheduled] --> B{"Image in containerd store?"}
    B -->|"Yes + IfNotPresent"| C[Use cached image]
    B -->|No| D[Pull from registry]
    B -->|Always policy| D
    D --> E{"Pull secret present?"}
    E -->|Yes| F["Authenticate + pull"]
    E -->|No| G{"Public registry?"}
    G -->|Yes| F
    G -->|No| H[ImagePullBackOff]
    F --> C
    style H fill:#7f1d1d,color:#fca5a5
    style C fill:#14532d,color:#86efac
```

> **Key difference from Docker:** Docker daemon handles auth via `docker login` which writes to `~/.docker/config.json`. k3s uses Kubernetes `imagePullSecrets` attached to the ServiceAccount or Pod spec. Your `docker login` credentials are not used by k3s at all.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Building Images with Docker and BuildKit

### Multi-Stage Dockerfiles

Multi-stage Dockerfiles are the standard approach to producing small, production-ready images. BuildKit (enabled by default since Docker 23.x) runs stages in parallel where possible.

```dockerfile
# Stage 1: build dependencies (cached unless package files change)
FROM node:26-alpine AS deps
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev

# Stage 2: build the app (cached unless source changes)
FROM node:26-alpine AS builder
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY . .
RUN npm run build

# Stage 3: minimal runtime image
FROM node:26-alpine AS runtime
WORKDIR /app
ENV NODE_ENV=production
COPY --from=deps /app/node_modules ./node_modules
COPY --from=builder /app/dist ./dist
COPY --from=builder /app/package.json .
EXPOSE 3000
# Numeric UID: the "node" user in node:*-alpine is 1000. Kubernetes can only
# verify runAsNonRoot when the image user is numeric.
USER 1000:1000
CMD ["node", "dist/index.js"]
```

> **Why this matters for k3s:** Smaller images = faster pulls, smaller containerd store, reduced attack surface. The `USER 1000:1000` directive (the `node` user) prevents the container from running as root. Use the numeric ID: with `runAsNonRoot: true`, the kubelet refuses to start a container whose image user is a name such as `node`, because it cannot prove the name is not root (`container has runAsNonRoot and image has non-numeric user`). Alternatively keep `USER node` and set `runAsUser: 1000` in the pod's `securityContext`.

### docker buildx: Multi-Arch Builds

Docker Hub and other registries support **multi-architecture manifests**. When you push a multi-arch image, k3s automatically selects the correct variant for your node architecture (amd64, arm64, etc.).

> **Docker host only:** `docker buildx` builders, multi-platform `--push` and `imagetools` do not work under `podman-docker`. On the course node, read this block; run it on a Docker host.

```bash
# Create a builder that supports cross-compilation
docker buildx create --name multiarch --driver docker-container --bootstrap
docker buildx use multiarch

# Build and push for both amd64 and arm64 in one step
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --tag ghcr.io/myorg/taskr-web:1.2.3 \
  --push \
  .

# Inspect the resulting manifest list
docker buildx imagetools inspect ghcr.io/myorg/taskr-web:1.2.3
```

```mermaid
flowchart LR
    A["docker buildx build --platform amd64,arm64"] --> B[BuildKit cross-compile]
    B --> C["ghcr.io/myorg/taskr-web:1.2.3 manifest list"]
    C --> D[amd64 layer]
    C --> E[arm64 layer]
    D -->|k3s on amd64 node| F[containerd pulls amd64]
    E -->|k3s on arm64 node| G[containerd pulls arm64]
    style C fill:#1a365d,color:#e2e8f0
```

> **Tip:** If you use `--load` instead of `--push`, the image is loaded into Docker's local store (single-platform only). Use `--push` for multi-arch.

### BuildKit Cache Mounts

BuildKit's `--mount=type=cache` dramatically speeds up repeated builds by caching package manager directories between builds. This is especially important in CI pipelines.

```dockerfile
# syntax=docker/dockerfile:1
FROM node:26-alpine AS builder
WORKDIR /app
COPY package*.json ./

# Cache npm's module store between builds — not committed to the image layer
RUN --mount=type=cache,target=/root/.npm \
    npm ci

COPY . .
RUN npm run build
```

```dockerfile
# Python example
FROM python:3.14-slim AS builder
WORKDIR /app
COPY requirements.txt .

RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --no-cache-dir -r requirements.txt

COPY . .
```

```bash
# Enable BuildKit for older Docker versions
export DOCKER_BUILDKIT=1
docker build -t myapp:1.0.0 .

# With docker buildx (always uses BuildKit)
docker buildx build -t myapp:1.0.0 .
```

> **vs Podman/Buildah:** Podman also supports `--mount=type=cache` in Containerfiles. The syntax is identical — this is an OCI spec feature. See Module 16 Lesson 03 for Podman-specific cache details.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Docker Hub: Rate Limits and Alternatives

### Hub vs GHCR vs ECR vs GCR

Docker Hub's free tier enforces pull rate limits. In k3s, every Pod restart may trigger a pull — rate limits become a production concern.

| Registry | Free tier pulls | Auth method | Best for |
|---|---|---|---|
| **Docker Hub** | 100/6h anon, 200/6h free account | `docker login` → k8s Secret | Public images; personal projects |
| **GHCR** (GitHub Container Registry) | Unlimited for public; generous for private | PAT → k8s Secret | Open-source; GitHub Actions CI |
| **AWS ECR** | Pay per storage/transfer | IAM role or access key | AWS-hosted workloads |
| **GCR / Artifact Registry** | Pay per storage/transfer | Workload Identity or SA key | GCP-hosted workloads |
| **Self-hosted Harbor** | Unlimited | TLS + robot account | Air-gapped; compliance |

```mermaid
flowchart LR
    A["CI/CD pipeline"] -->|docker push| B{Registry choice}
    B -->|open-source| C["GHCR ghcr.io"]
    B -->|AWS infra| D["ECR *.dkr.ecr.*.amazonaws.com"]
    B -->|self-hosted| E["Harbor harbor.internal"]
    B -->|"simple/public"| F["Docker Hub docker.io"]
    C --> G[k3s pulls]
    D --> G
    E --> G
    F -->|rate limit risk| G
    style F fill:#7c2d12,color:#fed7aa
    style G fill:#14532d,color:#86efac
```

### Hub Automated Builds → CI/CD Pipelines

Docker Hub's legacy "Automated Builds" feature linked a GitHub repo to a Hub build. This is now deprecated. The modern replacement is a GitHub Actions (or GitLab CI) workflow that builds with `docker buildx` and pushes to your registry of choice.

```yaml
# .github/workflows/build-push.yml
name: Build and Push

on:
  push:
    tags: ["v*"]

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write   # needed to push to GHCR

    steps:
      - uses: actions/checkout@v7

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v4

      - name: Log in to GHCR
        uses: docker/login-action@v4
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - name: Build and push
        uses: docker/build-push-action@v7
        with:
          context: .
          platforms: linux/amd64,linux/arm64
          push: true
          tags: ghcr.io/${{ github.repository }}:${{ github.ref_name }}
          cache-from: type=gha
          cache-to: type=gha,mode=max
```

### Authenticating to Docker Hub from k3s

If you must use Docker Hub, create a pull secret to avoid rate limit `ImagePullBackOff` errors:

```bash
# Create a pull secret from Docker Hub credentials
kubectl create secret docker-registry dockerhub-pull \
  --docker-server=https://index.docker.io/v1/ \
  --docker-username=MYUSER \
  --docker-password=MYTOKEN \
  --docker-email=me@example.com \
  -n taskr
```

```yaml
# Attach to a ServiceAccount so all Pods in the namespace use it automatically
apiVersion: v1
kind: ServiceAccount
metadata:
  name: default
  namespace: taskr
imagePullSecrets:
  - name: dockerhub-pull
```

> **Tip:** Use a Docker Hub **access token** (not your password) — you can scope it read-only and rotate it without changing your password.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## FROM scratch and Distroless Images

`FROM scratch` produces the absolute minimal image — just your binary. `distroless` images (from Google) sit one step above: they include libc and CA certs but no shell, package manager, or other attack surface.

```dockerfile
# FROM scratch — pure static binary (Go example)
FROM golang:1.27-alpine AS builder
WORKDIR /app
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o taskr-web .

FROM scratch
COPY --from=builder /app/taskr-web /taskr-web
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
EXPOSE 3000
ENTRYPOINT ["/taskr-web"]
```

```dockerfile
# distroless — Node.js app with no shell
# Use the same Node major version as the distroless runtime image
FROM node:24-alpine AS builder
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY . .
RUN npm run build && npm prune --omit=dev

FROM gcr.io/distroless/nodejs24-debian13
WORKDIR /app
COPY --from=builder /app/node_modules ./node_modules
COPY --from=builder /app/dist ./dist
EXPOSE 3000
CMD ["dist/index.js"]
```

> **k3s security context alignment:**
> ```yaml
> securityContext:
>   runAsNonRoot: true
>   runAsUser: 1000
>   allowPrivilegeEscalation: false
>   readOnlyRootFilesystem: true
>   capabilities:
>     drop: ["ALL"]
> ```
> Distroless images pair naturally with `readOnlyRootFilesystem: true` — there's nothing to write to.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Layer Caching in CI

Layer caching is critical for fast CI pipelines. Docker BuildKit supports several cache backends:

```mermaid
flowchart TD
    A[docker buildx build] --> B{Cache backend}
    B -->|GitHub Actions| C["type=gha GitHub cache API"]
    B -->|Registry| D["type=registry cache image in registry"]
    B -->|Local dir| E["type=local /tmp/buildkit-cache"]
    B -->|"S3/GCS"| F["type=s3 or gcs"]
    C --> G[Fast CI rebuild only changed layers]
    D --> G
    E --> G
    F --> G
```

> **Docker host only:** `docker buildx` builders, multi-platform `--push` and `imagetools` do not work under `podman-docker`. On the course node, read this block; run it on a Docker host.

```bash
# GitHub Actions cache (most common for public repos)
docker buildx build \
  --cache-from type=gha \
  --cache-to type=gha,mode=max \
  -t ghcr.io/myorg/taskr-web:1.0.0 \
  --push .

# Registry-based cache (works in any CI)
docker buildx build \
  --cache-from type=registry,ref=ghcr.io/myorg/taskr-web:buildcache \
  --cache-to type=registry,ref=ghcr.io/myorg/taskr-web:buildcache,mode=max \
  -t ghcr.io/myorg/taskr-web:1.2.3 \
  --push .
```

> **mode=max vs mode=min:**
> - `mode=min` — only cache the final stage layers (default, smaller cache)
> - `mode=max` — cache all intermediate stage layers (larger cache, faster rebuilds for multi-stage Dockerfiles)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pushing to a Remote Registry

```bash
# Docker Hub
docker login                                    # prompts for credentials
docker tag taskr-web:1.0.0 myuser/taskr-web:1.2.3
docker push myuser/taskr-web:1.2.3

# GHCR
echo $GITHUB_TOKEN | docker login ghcr.io -u USERNAME --password-stdin
docker tag taskr-web:1.0.0 ghcr.io/myorg/taskr-web:1.2.3
docker push ghcr.io/myorg/taskr-web:1.2.3

# AWS ECR
aws ecr get-login-password --region us-east-1 \
  | docker login --username AWS --password-stdin \
    123456789.dkr.ecr.us-east-1.amazonaws.com
docker tag taskr-web:1.0.0 \
  123456789.dkr.ecr.us-east-1.amazonaws.com/taskr-web:1.2.3
docker push \
  123456789.dkr.ecr.us-east-1.amazonaws.com/taskr-web:1.2.3
```

> **Credential storage:** `docker login` writes credentials to `~/.docker/config.json` (base64-encoded, not encrypted on Linux unless a credential helper is configured). Use `docker-credential-secretservice` or `pass` as a credential helper for production workstations.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Image Signing with cosign

`cosign` from Sigstore signs OCI images with a keyless (OIDC-based) or key-based signature stored in the registry alongside the image.

```bash
# Install cosign (Linux amd64, pinned; newer: https://github.com/sigstore/cosign/releases)
sudo curl -fL https://github.com/sigstore/cosign/releases/download/v3.1.6/cosign-linux-amd64 \
  -o /usr/local/bin/cosign && sudo chmod +x /usr/local/bin/cosign

# Keyless signing (in CI with OIDC — GitHub Actions, etc.)
cosign sign ghcr.io/myorg/taskr-web:1.2.3

# Key-based signing
cosign generate-key-pair              # creates cosign.key + cosign.pub
cosign sign --key cosign.key ghcr.io/myorg/taskr-web:1.2.3

# Verify
cosign verify --key cosign.pub ghcr.io/myorg/taskr-web:1.2.3
```

```yaml
# Enforce signature verification in k3s with Kyverno
apiVersion: policies.kyverno.io/v1
kind: ImageValidatingPolicy
metadata:
  name: verify-image-signatures
spec:
  validationActions: [Deny]
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [pods]
  matchImageReferences:
    - glob: "ghcr.io/myorg/*"
  attestors:
    - name: cosign
      cosign:
        key:
          data: |
            -----BEGIN PUBLIC KEY-----
            <cosign.pub contents>
            -----END PUBLIC KEY-----
  validations:
    - expression: >-
        images.containers.map(image, verifyImageSignatures(image, [attestors.cosign])).all(e, e > 0)
      message: "Image is not signed with the team's cosign key"
```

> Kyverno v1.20 no longer enforces the older `kyverno.io/v1` `ClusterPolicy` with `verifyImages`; use `ImageValidatingPolicy` as above ([Kyverno docs](https://kyverno.io/docs/policy-types/image-validating-policy/)). Module 09 Lesson 03 shows how to install Kyverno.

> **vs Podman signing:** Podman uses `podman image sign` with GPG keys and a separate sigstore. `cosign` works identically regardless of whether images were built with Docker or Podman — it operates on the registry digest, not the build tool.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Vulnerability Scanning with Trivy

```bash
# Scan a local image before pushing
trivy image taskr-web:1.0.0

# Scan a remote image
trivy image ghcr.io/myorg/taskr-web:1.2.3

# Output as SARIF for GitHub Security tab
trivy image --format sarif --output trivy-results.sarif ghcr.io/myorg/taskr-web:1.2.3

# Fail CI if CRITICAL vulnerabilities found
trivy image --exit-code 1 --severity CRITICAL ghcr.io/myorg/taskr-web:1.2.3
```

```yaml
# GitHub Actions integration
- name: Scan image with Trivy
  uses: aquasecurity/trivy-action@v0.36.0
  with:
    image-ref: ghcr.io/myorg/taskr-web:${{ github.ref_name }}
    format: sarif
    output: trivy-results.sarif
    severity: CRITICAL,HIGH
    exit-code: "1"

- name: Upload Trivy scan results
  uses: github/codeql-action/upload-sarif@v3
  with:
    sarif_file: trivy-results.sarif
```

> **Tip:** Add Trivy to your CI pipeline *before* pushing to the registry. A CRITICAL finding gates the push — k3s never sees the vulnerable image.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## docker save / load → ctr import

When you need to transfer a Docker-built image directly into the k3s containerd store (e.g., for air-gapped testing or when no registry is available):

```bash
# Save the image from Docker to a tar archive
docker save taskr-web:1.2.3 -o taskr-web.tar

# Import directly into k3s's containerd store
sudo /usr/local/bin/k3s ctr -n k8s.io images import taskr-web.tar

# Verify it's available to k3s
sudo /usr/local/bin/k3s ctr -n k8s.io images list | grep taskr-web

# crictl (higher-level) can pull from a registry instead of importing a tar:
# sudo /usr/local/bin/k3s crictl pull --creds "$REG_USER:$REG_TOKEN" docker.io/myuser/taskr-web:1.2.3
sudo /usr/local/bin/k3s crictl images | grep taskr-web
```

> **Important namespace:** Always use `ctr -n k8s.io` — k3s keeps its images in the `k8s.io` containerd namespace, not the default namespace.
>
> **Use `sudo /usr/local/bin/k3s ctr`, never a bare `sudo ctr`.** sudo's `secure_path` on RHEL leaves out `/usr/local/bin` (see [Module 02](../02_installation/01_single_node_quickstart.md)). With Docker installed, a bare `sudo ctr` then runs Docker's `/usr/bin/ctr`, which talks to **Docker's** containerd, so the import "succeeds" into the wrong image store and k3s never sees it.

```mermaid
flowchart LR
    A[Docker local store] -->|docker save| B["taskr-web.tar"]
    B -->|"scp / rsync"| C[k3s node]
    C -->|"ctr -n k8s.io images import"| D["containerd k8s.io namespace"]
    D -->|"imagePullPolicy: Never"| E[Pod uses imported image]
    style D fill:#14532d,color:#86efac
    style E fill:#14532d,color:#86efac
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Official Images Policy and Provenance

Docker "Official Images" (e.g., `nginx`, `postgres`, `node`) are maintained by Docker, Inc. and the community under strict security guidelines. When migrating to k3s, be aware:

| Source | Provenance | Recommendation |
|---|---|---|
| `docker.io/library/nginx` | Docker Official Image | ✅ Use — well-maintained, frequent CVE patches |
| `docker.io/myorg/myapp` | Your own | ✅ Use — you control it |
| `docker.io/randomuser/tool` | Unknown | ⚠️ Audit before use — check stars, last push, Dockerfile |
| `ghcr.io/org/tool` | GitHub org | ✅ Generally trustworthy if org is reputable |

> **Docker host only:** `docker buildx` builders, multi-platform `--push` and `imagetools` do not work under `podman-docker`. On the course node, read this block; run it on a Docker host.

```bash
# Docker Content Trust (`docker trust`) is deprecated; verify signatures with cosign instead
# (only works for images that are signed, for example your own).

# View image build attestations (BuildKit provenance)
docker buildx imagetools inspect --format \
  '{{json .Provenance}}' ghcr.io/myorg/taskr-web:1.2.3
```

> **SBOM (Software Bill of Materials):** Generate an SBOM for compliance:
> ```bash
> # Generate SBOM with Syft
> syft ghcr.io/myorg/taskr-web:1.2.3 -o spdx-json > sbom.spdx.json
> # Attach SBOM as OCI attestation
> cosign attest --predicate sbom.spdx.json --type spdxjson \
>   ghcr.io/myorg/taskr-web:1.2.3
> ```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuring k3s for Private and Insecure Registries

k3s reads `/etc/rancher/k3s/registries.yaml` at startup. This is the equivalent of Docker's `/etc/docker/daemon.json` registry configuration.

```yaml
# /etc/rancher/k3s/registries.yaml
# Holds credentials in plain text: keep it root-only (sudo chmod 600) and
# prefer read-only tokens (GHCR PAT with read:packages, Harbor robot accounts).

mirrors:
  # Mirror Docker Hub through a local proxy to avoid rate limits
  "docker.io":
    endpoint:
      - "https://harbor.internal"
    rewrite:
      "^(.*)$": "dockerhub-proxy/$1"   # Harbor proxy-cache project name
  # Use a local registry without TLS (dev only)
  "registry.local:5000":
    endpoint:
      - "http://registry.local:5000"

configs:
  # Private registry credentials
  "ghcr.io":
    auth:
      username: myuser
      password: ghp_xxxxxxxxxxxxxxxx
  # Self-signed TLS registry
  "harbor.internal":
    auth:
      username: robot$taskr
      password: ROBOT_TOKEN
    tls:
      ca_file: /etc/rancher/k3s/harbor-ca.crt
  # Insecure registry (skip TLS verify — dev only)
  "registry.local:5000":
    tls:
      insecure_skip_verify: true
```

```bash
# After editing registries.yaml, restart k3s
sudo systemctl restart k3s

# Verify k3s can reach the registry
sudo /usr/local/bin/k3s crictl pull harbor.internal/myorg/taskr-web:1.2.3
```

> **vs Docker daemon.json:** Docker's `"insecure-registries"` daemon setting is a global list. k3s's `registries.yaml` is more granular — you can set credentials, TLS config, and mirrors per registry hostname.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## imagePullPolicy in Rolling Deploys

Mutable tags (`:latest`, `:main`) combined with `imagePullPolicy: IfNotPresent` means nodes that already have the image cached will **not** pick up the new version during a rolling update. Always use immutable tags in production.

```yaml
# ❌ Bad — nodes with a cached :latest won't pull the new version
spec:
  containers:
    - name: web
      image: ghcr.io/myorg/taskr-web:latest
      imagePullPolicy: IfNotPresent   # a node that already has :latest keeps its old copy

# ✅ Good — immutable tag forces fresh pull on new rollout
spec:
  containers:
    - name: web
      image: ghcr.io/myorg/taskr-web:1.2.3
      imagePullPolicy: IfNotPresent   # safe with immutable tags
```

```bash
# Trigger a rollout with a new image tag (CI pattern)
kubectl set image deployment/taskr-web \
  web=ghcr.io/myorg/taskr-web:1.2.4 \
  -n taskr

# (Alternative, not in addition: update the image tag in your manifest and
#  run `kubectl apply -f k3s/deployment-web.yaml`.)

# Wait for the rolling update
kubectl rollout status deployment/taskr-web -n taskr --timeout=180s

# Roll back if needed
kubectl rollout undo deployment/taskr-web -n taskr
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Credential Rotation

When a registry credential (Docker Hub token, GHCR PAT, ECR key) is rotated, you need to update both the Kubernetes Secret and (if using `registries.yaml`) the k3s node config.

```bash
# Rotate a pull secret
kubectl create secret docker-registry ghcr-pull \
  --docker-server=ghcr.io \
  --docker-username=myuser \
  --docker-password=NEW_TOKEN \
  --dry-run=client -o yaml \
  | kubectl apply -f - -n taskr

# If using registries.yaml — update file, then restart k3s
sudo sed -i 's/password: OLD_TOKEN/password: NEW_TOKEN/' \
  /etc/rancher/k3s/registries.yaml
sudo systemctl restart k3s

# Verify new credentials work
sudo /usr/local/bin/k3s crictl pull ghcr.io/myorg/taskr-web:1.2.3
```

> **Zero-downtime rotation:** Running Pods are not affected by credential rotation — they've already pulled their images. New Pod starts (during a rollout or node restart) will use the updated credentials.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pre-loading Images for Air-Gapped Environments

For nodes without internet access, pre-load images into the k3s containerd store:

```bash
# On a machine WITH internet access:
# 1. Pull the images with Docker
docker pull ghcr.io/myorg/taskr-web:1.2.3
docker pull postgres:18-alpine
docker pull redis:8-alpine

# 2. Save all images to a single archive
docker save \
  ghcr.io/myorg/taskr-web:1.2.3 \
  postgres:18-alpine \
  redis:8-alpine \
  -o taskr-images.tar

# 3. Transfer to the air-gapped node
scp taskr-images.tar node1:/tmp/

# On the air-gapped node:
# 4. Import into k3s containerd
sudo /usr/local/bin/k3s ctr -n k8s.io images import /tmp/taskr-images.tar

# 5. Verify
sudo /usr/local/bin/k3s ctr -n k8s.io images list | grep -E 'taskr|postgres|redis'

# 6. Deploy with imagePullPolicy: Never
kubectl apply -f k3s/
```

> **k3s built-in import directory:** k3s automatically imports any `.tar` files placed in `/var/lib/rancher/k3s/agent/images/` on startup. This is the recommended approach for k3s node bootstrapping.
>
> ```bash
> # Copy to the auto-import directory
> sudo cp taskr-images.tar /var/lib/rancher/k3s/agent/images/
> sudo systemctl restart k3s   # k3s imports on startup
> ```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Issue | Symptom | Fix |
|---|---|---|
| Docker local image not visible to k3s | `ErrImageNeverPull` or `ImagePullBackOff` with `Never` policy | Use `docker save` + `ctr -n k8s.io images import`, or push to a registry |
| Docker Hub rate limit hit | `ImagePullBackOff` with `429 Too Many Requests` | Create pull secret with Hub account, or mirror via GHCR/Harbor |
| `:latest` tag not updated on all nodes | Stale image runs after rollout | Use immutable tags; set `imagePullPolicy: Always` only for dev |
| `ctr import` wrong namespace | Image appears in `ctr images list` but not in `ctr -n k8s.io images list` | Always use `ctr -n k8s.io images import` |
| Multi-arch build loaded locally | `docker buildx build --load --platform linux/amd64,linux/arm64` fails | `--load` only supports single platform; use `--push` for multi-arch |
| Distroless image debugging | `kubectl exec` has no shell | Use ephemeral debug containers: `kubectl debug -it pod/NAME --image=busybox` |
| BuildKit cache mount not working | Cache ignored between builds | Ensure BuildKit is enabled (`DOCKER_BUILDKIT=1`) and builder is persistent (`docker buildx`) |
| `registries.yaml` changes ignored | k3s still uses old registry config | Restart k3s after any `registries.yaml` changes: `sudo systemctl restart k3s` |
| Private registry pull fails in k3s | `ImagePullBackOff` with auth error | Ensure pull secret is attached to the Pod's ServiceAccount, not just created in namespace |
| ECR tokens expire | `ImagePullBackOff` after 12 hours | ECR tokens expire every 12h — use [ECR Credential Helper](https://github.com/awslabs/amazon-ecr-credential-helper) or a renewal CronJob |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Docker BuildKit documentation](https://docs.docker.com/build/buildkit/)
- [docker buildx reference](https://docs.docker.com/reference/cli/docker/buildx/)
- [Docker Hub rate limits](https://docs.docker.com/docker-hub/download-rate-limit/)
- [GitHub Container Registry docs](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry)
- [cosign — Sigstore](https://docs.sigstore.dev/cosign/overview/)
- [Trivy vulnerability scanner](https://aquasecurity.github.io/trivy/)
- [k3s Private Registry Configuration](https://docs.k3s.io/installation/private-registry)
- [containerd namespaces](https://github.com/containerd/containerd/blob/main/docs/namespaces.md)
- [Google Distroless images](https://github.com/GoogleContainerTools/distroless)
- [Syft SBOM generator](https://github.com/anchore/syft)
- [Module 16 Lesson 03 — Podman equivalent](../16_podman_to_k3s/03_images_and_registries.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Prerequisites

Exercises 1 and 3 run on the course node with `podman-docker` (never Docker CE there, see [Lesson 01](01_mental_model_shift.md#overview)). Exercise 2 needs a real Docker host with `buildx`.

```bash
# Install tools
# A "docker" command backed by Podman (on a Docker host, use its Docker instead)
sudo dnf install -y podman-docker
docker version

# cosign (Linux amd64, pinned; newer: https://github.com/sigstore/cosign/releases)
sudo curl -fL https://github.com/sigstore/cosign/releases/download/v3.1.6/cosign-linux-amd64 \
  -o /usr/local/bin/cosign && sudo chmod +x /usr/local/bin/cosign

# Trivy (pinned; newer: https://github.com/aquasecurity/trivy/releases)
curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh \
  | sudo sh -s -- -b /usr/local/bin v0.77.0
```

### Exercise 1: Multi-Stage Build and Scan

```bash
# Clone the Taskr app (from earlier lessons) or use a simple Node app
mkdir -p ~/lab-taskr-web && cd ~/lab-taskr-web

cat > package.json <<'EOF'
{"name": "taskr-web", "version": "1.0.0", "main": "index.js"}
EOF
cat > package-lock.json <<'EOF'
{"name": "taskr-web", "version": "1.0.0", "lockfileVersion": 3, "requires": true,
 "packages": {"": {"name": "taskr-web", "version": "1.0.0"}}}
EOF
cat > index.js <<'EOF'
require('http').createServer((req, res) => res.end('ok\n')).listen(3000);
EOF

cat > Dockerfile <<'EOF'
# syntax=docker/dockerfile:1
FROM docker.io/library/node:26-alpine AS deps
WORKDIR /app
COPY package*.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --omit=dev

FROM docker.io/library/node:26-alpine AS builder
WORKDIR /app
COPY package*.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci
COPY . .
RUN npm run build 2>/dev/null || echo "No build step"

FROM docker.io/library/node:26-alpine AS runtime
WORKDIR /app
ENV NODE_ENV=production
COPY --from=deps /app/node_modules ./node_modules
COPY --from=builder /app .
EXPOSE 3000
USER node
CMD ["node", "index.js"]
EOF

# Build (BuildKit on Docker; Buildah under podman-docker, which also
# supports the cache mounts). podman-docker names it localhost/taskr-web:lab.
DOCKER_BUILDKIT=1 docker build -t taskr-web:lab .

# Inspect image size
docker images taskr-web:lab

# Save it to a tar (Exercise 3 imports this file) and scan the tar:
# Trivy cannot read Podman's image store without the Podman socket
docker save taskr-web:lab -o /tmp/taskr-web-lab.tar
trivy image --severity HIGH,CRITICAL --input /tmp/taskr-web-lab.tar
```

### Exercise 2: Multi-Arch Build and Push to GHCR

> **Docker host only:** this exercise needs a real Docker with `buildx`. On the course node with `podman-docker`, read it; run it on a Docker host (copy `~/lab-taskr-web` there first).

```bash
# Requires: GitHub account + PAT with write:packages scope.
# Run in ~/lab-taskr-web from Exercise 1. Set your GitHub login first.
GITHUB_USER="REPLACE_ME"
if [ "$GITHUB_USER" = "REPLACE_ME" ]; then
  echo "Set GITHUB_USER first"
else
  # GHCR image names must be lower case
  GHCR_OWNER=$(printf '%s' "$GITHUB_USER" | tr '[:upper:]' '[:lower:]')
  # Read the token without echoing it or saving it in shell history
  read -rsp "GHCR token (write:packages): " GITHUB_TOKEN; echo

  # Login to GHCR
  echo "$GITHUB_TOKEN" | docker login ghcr.io -u "$GITHUB_USER" --password-stdin
  unset GITHUB_TOKEN

  # Create a multi-arch builder (once)
  docker buildx inspect lab-builder >/dev/null 2>&1 || \
    docker buildx create --name lab-builder --driver docker-container --bootstrap
  docker buildx use lab-builder

  # Build and push multi-arch (arm64 builds use QEMU emulation and are slow)
  docker buildx build \
    --platform linux/amd64,linux/arm64 \
    --tag "ghcr.io/$GHCR_OWNER/taskr-web:lab-1.0.0" \
    --push \
    .

  # Verify the manifest list
  docker buildx imagetools inspect "ghcr.io/$GHCR_OWNER/taskr-web:lab-1.0.0"
fi
```

### Exercise 3: Import Image into k3s Without a Registry

```bash
# Save from Docker (podman-docker): the tar from Exercise 1, written again here
docker save taskr-web:lab -o /tmp/taskr-web-lab.tar

# Import into k3s containerd
sudo /usr/local/bin/k3s ctr -n k8s.io images import /tmp/taskr-web-lab.tar

# Verify
sudo /usr/local/bin/k3s ctr -n k8s.io images list | grep taskr-web

# Deploy using the local image
kubectl create namespace taskr-lab --dry-run=client -o yaml | kubectl apply -f -

# podman-docker saved the image as localhost/taskr-web:lab, and that is the
# name containerd stores. (A tar from real Docker imports as
# docker.io/library/taskr-web:lab instead: check the grep output above.)
kubectl run taskr-web-test \
  --image=localhost/taskr-web:lab \
  --image-pull-policy=Never \
  -n taskr-lab \
  --port=3000

# Check it started (Never = no pull: it must come from the import above)
kubectl wait pod/taskr-web-test -n taskr-lab --for=condition=Ready --timeout=60s
kubectl get pod taskr-web-test -n taskr-lab
```

**Warning: the next block deletes the `taskr-lab` namespace.** Run it when you are done with Exercise 3.

```bash
kubectl get namespace taskr-lab >/dev/null 2>&1 && \
  kubectl delete namespace taskr-lab --timeout=120s
rm -f /tmp/taskr-web-lab.tar
```

### Exercise 4: Configure a Private Registry in k3s

**Warning: the next block overwrites `/etc/rancher/k3s/registries.yaml` and restarts k3s.** It backs up an existing file first, and the block after it puts the backup back. `registries.yaml` stores the token in plain text, so use a **read-only** token here (a PAT with only `read:packages`).

```bash
GITHUB_USER="REPLACE_ME"
if [ "$GITHUB_USER" = "REPLACE_ME" ]; then
  echo "Set GITHUB_USER first"
else
  GHCR_OWNER=$(printf '%s' "$GITHUB_USER" | tr '[:upper:]' '[:lower:]')
  read -rsp "GHCR read-only token (read:packages): " GHCR_READ_TOKEN; echo

  # Back up an existing file (once: never overwrite an earlier backup)
  if [ -f /etc/rancher/k3s/registries.yaml ] && [ ! -f /etc/rancher/k3s/registries.yaml.bak ]; then
    sudo cp -p /etc/rancher/k3s/registries.yaml /etc/rancher/k3s/registries.yaml.bak
  fi
  # Write the file root-only (umask 077 → mode 600), then drop the token
  sudo sh -c 'umask 077; cat > /etc/rancher/k3s/registries.yaml' <<EOF
configs:
  "ghcr.io":
    auth:
      username: $GITHUB_USER
      password: $GHCR_READ_TOKEN
EOF
  unset GHCR_READ_TOKEN
  sudo ls -l /etc/rancher/k3s/registries.yaml   # expect -rw-------

  # Restart k3s to pick up the new config, then wait for the API and node
  sudo systemctl restart k3s
  timeout 120 sh -c 'until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 2; done'
  kubectl wait --for=condition=Ready nodes --all --timeout=120s

  # Pull using the registry config (no imagePullSecret needed)
  sudo /usr/local/bin/k3s crictl pull "ghcr.io/$GHCR_OWNER/taskr-web:lab-1.0.0"
fi
```

When you are done, take the token off the node again: put back the backup (or remove the file if there was none) and restart k3s.

```bash
if [ -f /etc/rancher/k3s/registries.yaml.bak ]; then
  sudo mv /etc/rancher/k3s/registries.yaml.bak /etc/rancher/k3s/registries.yaml
else
  sudo rm -f /etc/rancher/k3s/registries.yaml
fi
sudo systemctl restart k3s
timeout 120 sh -c 'until kubectl get --raw /readyz >/dev/null 2>&1; do sleep 2; done'
kubectl wait --for=condition=Ready nodes --all --timeout=120s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

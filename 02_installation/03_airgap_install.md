# Air-Gap Install

> Module 02 · Lesson 03 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [What is an Air-Gap Install?](#what-is-an-air-gap-install)
- [Why Air-Gap?](#why-air-gap)
  - [Regulatory and Compliance Reasons](#regulatory-and-compliance-reasons)
  - [Security Reasons](#security-reasons)
  - [Operational Reasons](#operational-reasons)
- [Air-Gap Architecture](#air-gap-architecture)
- [Required Artifacts Checklist](#required-artifacts-checklist)
  - [Architecture Variants](#architecture-variants)
- [Air-Gap Install Workflow](#air-gap-install-workflow)
- [Step 1: Download Artifacts (Online Machine)](#step-1-download-artifacts-online-machine)
  - [What you're downloading](#what-youre-downloading)
- [Step 2: Transfer Artifacts to Air-Gapped Host](#step-2-transfer-artifacts-to-air-gapped-host)
- [Step 3: Load Container Images](#step-3-load-container-images)
  - [What's in the Airgap Images Tarball?](#whats-in-the-airgap-images-tarball)
- [Step 4: Run the Installer](#step-4-run-the-installer)
  - [What `INSTALL_K3S_SKIP_DOWNLOAD=true` does](#what-install_k3s_skip_downloadtrue-does)
- [Step 5: Verify Installation](#step-5-verify-installation)
- [Private Registry Setup](#private-registry-setup)
  - [Option A: Load images directly into containerd](#option-a-load-images-directly-into-containerd)
  - [Option B: Run a local registry mirror](#option-b-run-a-local-registry-mirror)
- [Registries.yaml Configuration](#registriesyaml-configuration)
  - [How Mirror Resolution Works](#how-mirror-resolution-works)
  - [Applying Registry Changes](#applying-registry-changes)
- [Updating an Air-Gapped Cluster](#updating-an-air-gapped-cluster)
  - [Update Considerations](#update-considerations)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## What is an Air-Gap Install?

An **air-gapped** environment has no internet access. This includes:

- Secure government or military networks
- Industrial control systems
- Healthcare systems with strict data isolation
- Offshore or remote infrastructure
- High-security corporate environments

k3s supports air-gap installs by allowing you to pre-download all artifacts and load them before running the installer.

> **Sizing note:** If you are following this lesson as a single-node setup, this host is a **server node**. Plan for server minimums (2 CPU / 2 GB RAM). The 512 MB minimum is for agent-only nodes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Why Air-Gap?

The air-gap installation model exists to satisfy requirements that go beyond technical preference. Understanding these motivations helps you design the right solution for your environment.

### Regulatory and Compliance Reasons

Many regulated industries mandate that production systems have no direct internet connectivity:

- **FISMA / FedRAMP** — US federal systems must demonstrate controlled network boundaries. Pulling container images from a public registry is prohibited without an approved proxy.
- **HIPAA** — Healthcare systems containing patient data must restrict data flows. A node that can reach the public internet is harder to audit.
- **PCI-DSS** — Payment systems must limit inbound and outbound connections to the minimum necessary.
- **IEC 62443** — Industrial control system security standards require isolated operational networks.

### Security Reasons

Even without a regulatory requirement, air-gapping provides genuine security benefits:

- **Supply chain attack prevention** — An air-gapped cluster cannot pull a compromised image version published after the last authorized update.
- **Exfiltration prevention** — Compromised workloads cannot reach command-and-control servers on the internet.
- **Reduced attack surface** — No ingress or egress to the public internet means fewer attack vectors.
- **Predictable behavior** — Images and binaries are fixed to known-good versions. A dependency cannot change unexpectedly.

### Operational Reasons

- **Unreliable connectivity** — Edge locations (ships, oil rigs, remote facilities) may have intermittent or expensive satellite connectivity. The cluster must function without it.
- **Latency** — Pulling a 500 MB image over a 1 Mbps link takes 70+ minutes. Pre-loading images eliminates this.
- **Bandwidth cost** — Cellular data at edge sites can be expensive. Image pulls would consume the entire budget.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Air-Gap Architecture

```mermaid
flowchart LR
    subgraph "Internet Zone"
        GH["GitHub Releases<br/>k3s binary + images"]
        DOCKERHUB["Docker Hub / registry.k8s.io<br/>App images"]
    end

    subgraph "Build Machine (internet access)"
        DL["download-airgap.sh<br/>Downloads all artifacts"]
        BUNDLE["Artifact Bundle<br/>k3s binary<br/>k3s-airgap-images.tar.zst<br/>install.sh<br/>App image tars<br/>Helm charts<br/>SHA256SUMS"]
    end

    subgraph "Transfer Mechanism"
        TRANS["USB drive / SCP via jump host<br/>Approved file transfer system<br/>Data diode (write-only)"]
    end

    subgraph "Air-Gapped Zone (no internet)"
        REG["Private Registry<br/>(Harbor / Nexus / Gitea)"]
        NODE1["k3s server node"]
        NODE2["k3s agent node"]
        NODE3["k3s agent node"]
    end

    GH --> DL
    DOCKERHUB --> DL
    DL --> BUNDLE
    BUNDLE -->|"Approved transfer"| TRANS
    TRANS --> REG
    TRANS --> NODE1
    REG --> NODE1
    REG --> NODE2
    REG --> NODE3
    NODE1 --> NODE2
    NODE1 --> NODE3

    style BUNDLE fill:#6366f1,color:#fff
    style REG fill:#f59e0b,color:#fff
    style NODE1 fill:#22c55e,color:#fff
```

The key insight is that all preparation happens on an internet-connected machine. The air-gapped nodes never need internet access — they receive everything they need as a pre-packaged bundle.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Required Artifacts Checklist

Before initiating the air-gap transfer, verify you have every required file. Missing even one file will cause a failed or incomplete installation.

| File | Approx. Size | Source | Purpose |
|------|-------------|--------|---------|
| `k3s` binary | ~100 MB | GitHub Releases | The k3s runtime |
| `k3s-airgap-images-<arch>.tar.zst` | ~200–300 MB | GitHub Releases | All system container images |
| `install.sh` | ~30 KB | `get.k3s.io` | Official installer script |
| `SHA256SUMS` | Tiny | GitHub Releases (`sha256sum-<arch>.txt`) | Official checksum file for verification |
| Helm chart archives (if using custom apps) | Varies | Your chart repos | Application Helm charts |
| App container image tars | Varies | Your registry | Application images |
| `registries.yaml` | Tiny | Your config | Private registry config |
| `config.yaml` | Tiny | Your config | k3s server configuration |

### Architecture Variants

| Arch flag | Target hardware |
|-----------|----------------|
| `amd64` | Standard x86_64 servers, VMs |
| `arm64` | ARM servers, Raspberry Pi 4 (64-bit), AWS Graviton |
| `arm` | ARMv7, Raspberry Pi 3, 32-bit ARM |

> **Note:** k3s also publishes `s390x` builds. The download script below covers only `amd64`, `arm64` and `arm`; extend its `case` if you need s390x.

> **Tip:** Always verify checksums after transfer. Corruption during USB or SCP transfer is more common than you might expect, especially for large files.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Air-Gap Install Workflow

```mermaid
sequenceDiagram
    participant BM as "Build Machine (online)"
    participant GH as "GitHub Releases"
    participant USB as "Transfer Medium"
    participant AG as "Air-Gapped Node"
    participant CTR as "containerd"
    participant K3S as "k3s process"

    BM->>GH: Download k3s binary
    GH-->>BM: k3s (~100 MB)
    BM->>GH: Download airgap images tarball
    GH-->>BM: k3s-airgap-images-amd64.tar.zst (~270 MB)
    BM->>GH: Download install.sh
    GH-->>BM: install.sh (~30 KB)
    BM->>BM: Verify against SHA256SUMS, write BUNDLE_SHA256SUMS
    BM->>USB: Copy artifact bundle

    USB->>AG: Transfer artifacts
    AG->>AG: sha256sum -c BUNDLE_SHA256SUMS (verify)
    AG->>AG: cp k3s /usr/local/bin/k3s
    AG->>AG: mkdir -p /var/lib/rancher/k3s/agent/images/
    AG->>AG: cp k3s-airgap-images*.tar.zst to agent/images/
    AG->>AG: INSTALL_K3S_SKIP_DOWNLOAD=true ./install.sh
    K3S->>CTR: Start containerd
    CTR->>CTR: Import images from agent/images/ dir
    K3S->>K3S: Start kube-apiserver + control plane
    K3S-->>AG: Cluster ready (no internet used)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1: Download Artifacts (Online Machine)

```bash
#!/usr/bin/env bash
# download-airgap.sh — run on a machine WITH internet access

K3S_VERSION="YOUR_K3S_VERSION"   # Example: v1.37.3+k3s1
ARCH="amd64"   # or arm64 for ARM servers, arm for ARMv7

# The k3s release binary asset name differs by architecture:
#   amd64 -> k3s, arm64 -> k3s-arm64, arm (ARMv7) -> k3s-armhf
case "$ARCH" in
  amd64) K3S_BIN="k3s" ;;
  arm64) K3S_BIN="k3s-arm64" ;;
  arm)   K3S_BIN="k3s-armhf" ;;
  *) echo "Unsupported ARCH: $ARCH" >&2; exit 1 ;;
esac

OUTPUT_DIR="./k3s-airgap-${K3S_VERSION}"
mkdir -p "$OUTPUT_DIR"

echo "=== Downloading k3s binary ==="
# Always save it locally as 'k3s' (the install expects that name)
curl -Lo "${OUTPUT_DIR}/k3s" \
  "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}/${K3S_BIN}"

echo "=== Downloading air-gap images ==="
# These are all the container images k3s needs pre-loaded
curl -Lo "${OUTPUT_DIR}/k3s-airgap-images-${ARCH}.tar.zst" \
  "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}/k3s-airgap-images-${ARCH}.tar.zst"

echo "=== Downloading install script ==="
curl -Lo "${OUTPUT_DIR}/install.sh" \
  "https://get.k3s.io"
chmod +x "${OUTPUT_DIR}/install.sh"

echo "=== Downloading checksum file ==="
curl -Lo "${OUTPUT_DIR}/SHA256SUMS" \
  "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}/sha256sum-${ARCH}.txt"

echo "=== Verifying downloads against the official checksums ==="
# SHA256SUMS lists every release asset; check only the two we downloaded.
# The binary was saved as 'k3s', so rename the arm64/armhf entry to match.
(
  cd "$OUTPUT_DIR" || exit 1
  grep -E "  (${K3S_BIN}|k3s-airgap-images-${ARCH}\.tar\.zst)\$" SHA256SUMS \
    | sed "s/  ${K3S_BIN}\$/  k3s/" \
    | sha256sum -c -
) || { echo "Checksum verification FAILED" >&2; exit 1; }

echo "=== Creating checksums for transferred files ==="
# Relative names, so 'sha256sum -c' works from inside the folder after transfer
(
  cd "$OUTPUT_DIR" || exit 1
  sha256sum k3s ./*.tar.* install.sh SHA256SUMS > BUNDLE_SHA256SUMS
)

echo "=== Package contents ==="
ls -lh "${OUTPUT_DIR}/"
echo "Done! Transfer the '${OUTPUT_DIR}' directory to your air-gapped host."
```

### What you're downloading

| File | Size (~) | Purpose |
|------|----------|---------|
| `k3s` | ~100 MB | The k3s binary |
| `k3s-airgap-images-amd64.tar.zst` | ~270 MB | All required container images |
| `install.sh` | ~30 KB | Official installer script |
| `SHA256SUMS` | ~4 KB | Official checksums from GitHub |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2: Transfer Artifacts to Air-Gapped Host

```bash
# Via SCP (if the host is reachable by SSH from a jump host)
scp -r k3s-airgap-YOUR_K3S_VERSION/ user@airgap-host:/tmp/

# Via USB drive (physical transfer)
# Copy files to USB, then on the air-gapped host:
cp -r /media/usb/k3s-airgap-* /tmp/

# Verify checksums on the air-gapped host
cd /tmp/k3s-airgap-YOUR_K3S_VERSION/
sha256sum -c BUNDLE_SHA256SUMS
```

> **Security note:** In high-security environments, use a one-way data diode or the facility's approved data transfer mechanism. Do not bypass physical security controls by introducing USB drives without authorization.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3: Load Container Images

k3s's containerd reads images from a special directory at startup. Place the image tarball there:

```bash
# Create the images directory
sudo mkdir -p /var/lib/rancher/k3s/agent/images/

# Copy the images tarball
sudo cp /tmp/k3s-airgap-YOUR_K3S_VERSION/k3s-airgap-images-amd64.tar.zst \
  /var/lib/rancher/k3s/agent/images/

# Set correct permissions
sudo chmod 755 /var/lib/rancher/k3s/agent/images/
```

> **How it works:** When k3s's containerd starts, it automatically imports all `.tar`, `.tar.gz`, `.tar.zst`, and `.tar.lz4` files from `/var/lib/rancher/k3s/agent/images/`. This populates the local image cache before any pods are scheduled.

### What's in the Airgap Images Tarball?

The airgap images tarball contains all container images needed to run k3s's built-in components:

| Image | Component |
|-------|-----------|
| `rancher/mirrored-pause` | Pod sandbox (infra container) |
| `rancher/mirrored-coredns-coredns` | CoreDNS |
| `rancher/mirrored-metrics-server` | Metrics Server |
| `rancher/klipper-helm` | Helm controller jobs (install the bundled Traefik charts) |
| `rancher/klipper-lb` | Klipper LoadBalancer (ServiceLB) |
| `rancher/local-path-provisioner` | local-path storage provisioner |
| `rancher/mirrored-library-busybox` | Helper pods that create and delete local-path volumes |
| `rancher/mirrored-library-traefik` | Traefik ingress controller |

The exact list for a release is in the `k3s-images.txt` asset on the GitHub release page.

Application images (your workloads) are **not** included. You must pre-load those separately.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4: Run the Installer

```bash
cd /tmp/k3s-airgap-YOUR_K3S_VERSION/

# Make binary executable and place it
chmod +x k3s
sudo cp k3s /usr/local/bin/k3s

# Run the installer with SKIP_DOWNLOAD — uses the binary we placed manually
sudo INSTALL_K3S_SKIP_DOWNLOAD=true \
     INSTALL_K3S_VERSION="YOUR_K3S_VERSION" \
     ./install.sh

# Or with custom options
sudo INSTALL_K3S_SKIP_DOWNLOAD=true \
     INSTALL_K3S_VERSION="YOUR_K3S_VERSION" \
     ./install.sh server \
     --write-kubeconfig-mode 600 \
     --tls-san 192.168.1.10
```

> **SELinux hosts (RHEL, Rocky, Fedora):** the installer tries to install the `k3s-selinux` RPM from the internet. In an air gap, install `k3s-selinux` (and `container-selinux`) from your internal mirror first, or set `INSTALL_K3S_SKIP_SELINUX_RPM=true` and install the policy yourself before you start k3s.

### What `INSTALL_K3S_SKIP_DOWNLOAD=true` does

```mermaid
flowchart TD
    SKIP{"INSTALL_K3S_SKIP_DOWNLOAD<br/>= true?"}
    SKIP -->|"Yes"| USE["Use existing<br/>/usr/local/bin/k3s binary"]
    SKIP -->|"No"| DL["Download k3s binary<br/>from GitHub (BLOCKED in air-gap)"]
    USE --> SYSTEMD["Create systemd service"]
    DL --> SYSTEMD
    SYSTEMD --> START["Start k3s"]
    START --> IMG["containerd imports images<br/>from agent/images/ dir"]
    IMG --> READY(["Cluster ready — no internet needed"])

    style READY fill:#22c55e,color:#fff
    style DL fill:#fee2e2
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5: Verify Installation

Use `sudo` only for system-level operations. Run `kubectl` as your regular user after configuring kubeconfig (see Lesson 01, Configure kubectl Access).

```bash
# Check service started
systemctl status k3s

# Wait for the node to register, then to be Ready (images load takes 30-60s)
timeout 180 sh -c 'until kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready node --all --timeout=180s

# Verify all system pods are Running
kubectl get pods -n kube-system

# Confirm no external image pulls happened (all from local cache)
sudo /usr/local/bin/k3s crictl images
# All system images should be present with recent import timestamps

# Check for any ImagePullBackOff (indicates missing images)
kubectl get pods -A | grep -v Running | grep -v Completed
# Should show nothing if all images were in the tarball
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Private Registry Setup

For custom application images in an air-gapped environment, you have two main options.

### Option A: Load images directly into containerd

This is the simplest approach for small numbers of custom images:

```bash
# Export an image with Podman on an online machine
podman pull docker.io/library/nginx:1.30-alpine
podman save --format docker-archive -o nginx-alpine.tar docker.io/library/nginx:1.30-alpine

# Transfer to air-gapped host, then import
sudo /usr/local/bin/k3s ctr images import nginx-alpine.tar

# Verify
sudo /usr/local/bin/k3s crictl images | grep nginx
# docker.io/library/nginx   1.30-alpine   sha256:...   17.5MB
```

This approach works but does not scale well for many images or frequent updates.

### Option B: Run a local registry mirror

A private registry running inside the air-gapped zone provides a scalable, manageable solution. Options include:

| Registry | License | Best for |
|----------|---------|---------|
| **Harbor** | Apache 2.0 | Enterprise; has vulnerability scanning, RBAC, replication |
| **Gitea with registry** | MIT | Small teams; combined git + registry |
| **Nexus Repository** | OSS / Pro | Organizations already using Nexus for artifacts |
| **Distribution registry** (`registry:3`) | Apache 2.0 | Minimal, simple setup |

```bash
# Run a basic Distribution registry in the air-gapped zone
# (requires a node with containerd — use k3s itself or a separate node)

# Load the registry image (must be pre-loaded in the air-gap bundle,
# e.g. podman save --format docker-archive -o registry-3.tar docker.io/library/registry:3)
sudo /usr/local/bin/k3s ctr images import registry-3.tar

# Create a registry PVC, Deployment and Service
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: registry-data
  namespace: kube-system
spec:
  accessModes:
  - ReadWriteOnce
  storageClassName: local-path
  resources:
    requests:
      storage: 20Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: registry
  namespace: kube-system
spec:
  replicas: 1
  selector:
    matchLabels:
      app: registry
  template:
    metadata:
      labels:
        app: registry
    spec:
      containers:
      - name: registry
        image: registry:3
        ports:
        - containerPort: 5000
        volumeMounts:
        - name: data
          mountPath: /var/lib/registry
      volumes:
      - name: data
        persistentVolumeClaim:
          claimName: registry-data
---
apiVersion: v1
kind: Service
metadata:
  name: registry
  namespace: kube-system
spec:
  type: NodePort
  selector:
    app: registry
  ports:
  - port: 5000
    nodePort: 30500
EOF
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Registries.yaml Configuration

The `/etc/rancher/k3s/registries.yaml` file controls how k3s's containerd resolves image references. It supports mirrors (redirecting pulls to a different registry) and authentication configuration.

```yaml
# /etc/rancher/k3s/registries.yaml
# Restart k3s after any change: sudo systemctl restart k3s

mirrors:
  # Redirect all docker.io pulls to the internal registry
  "docker.io":
    endpoint:
      - "https://registry.corp.internal:443"
      - "https://registry-backup.corp.internal:443"  # fallback

  # Redirect k8s system images
  "registry.k8s.io":
    endpoint:
      - "https://registry.corp.internal:443"

  # Redirect quay.io images
  "quay.io":
    endpoint:
      - "https://registry.corp.internal:443"

  # Your own private registry (direct)
  "registry.corp.internal:443":
    endpoint:
      - "https://registry.corp.internal:443"

configs:
  # TLS configuration for the internal registry
  "registry.corp.internal:443":
    tls:
      # Path to the corporate CA certificate
      ca_file: "/etc/ssl/certs/corp-root-ca.crt"
      # Optionally: client cert + key for mTLS
      # cert_file: "/etc/ssl/certs/k3s-client.crt"
      # key_file: "/etc/ssl/private/k3s-client.key"
      insecure_skip_verify: false   # Never true in production

    auth:
      # Service account credentials for k3s to pull from the registry
      username: "k3s-puller"
      password: "supersecretpassword"
      # Or use a token:
      # auth: "base64(username:password)"

  # Insecure local registry (for dev/test only)
  "localhost:5000":
    tls:
      insecure_skip_verify: true
```

### How Mirror Resolution Works

When a pod requests `nginx:1.30-alpine`, containerd resolves it as follows:

1. Check if `docker.io` has a mirror configured in `registries.yaml`
2. If yes, try each endpoint in order until one succeeds
3. If all mirror endpoints fail, fall back to the original registry (`registry-1.docker.io`), which is unreachable in an air gap
4. If no mirror is configured, go straight to the original registry

k3s always adds the upstream registry as the last endpoint. To stop that fallback (often a compliance requirement), start k3s with `--disable-default-registry-endpoint` (or `disable-default-registry-endpoint: true` in `config.yaml`). Then a failed mirror pull simply fails.

### Applying Registry Changes

```bash
# After editing registries.yaml
sudo systemctl restart k3s

# Verify the configuration was loaded (check containerd config)
sudo /usr/local/bin/k3s ctr namespaces ls
sudo /usr/local/bin/k3s crictl info | python3 -m json.tool | grep -A5 registry
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Updating an Air-Gapped Cluster

Updating an air-gapped k3s cluster requires the same bundle-and-transfer process as the initial install. There is no automatic update mechanism — which is actually a security feature.

```mermaid
flowchart TD
    A["New k3s version released"] --> B["Download new binary + airgap images<br/>on online build machine"]
    B --> C["Verify checksums<br/>against SHA256SUMS"]
    C --> D["Transfer bundle to air-gapped zone<br/>(USB / approved transfer)"]
    D --> E["Replace image tarball in<br/>/var/lib/rancher/k3s/agent/images/"]
    E --> F["Stop k3s service<br/>systemctl stop k3s"]
    F --> G["Replace /usr/local/bin/k3s binary"]
    G --> H["Start k3s service<br/>systemctl start k3s"]
    H --> I{"kubectl get nodes<br/>shows Ready?"}
    I -->|"Yes"| DONE(["Update complete!"])
    I -->|"No"| LOGS["Check logs:<br/>journalctl -u k3s -f"]
    LOGS --> FIX["Fix issue, retry"]
    FIX --> H

    style DONE fill:#22c55e,color:#fff
    style LOGS fill:#fee2e2
```

```bash
# On air-gapped host — update k3s binary and images

NEW_VERSION="YOUR_NEW_VERSION"
BUNDLE="/tmp/k3s-airgap-${NEW_VERSION}"

# 0. Verify the bundle before touching the running cluster.
#    Every line must say OK; if any fails, stop here and re-transfer.
(cd "$BUNDLE" && sha256sum -c BUNDLE_SHA256SUMS)

# 1. Place new images tarball (remove old one first to free disk space)
sudo rm -f /var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.zst
sudo cp "${BUNDLE}/k3s-airgap-images-amd64.tar.zst" \
  /var/lib/rancher/k3s/agent/images/

# 2. Stop the service
sudo systemctl stop k3s

# 3. Replace binary
sudo cp "${BUNDLE}/k3s" /usr/local/bin/k3s
sudo chmod +x /usr/local/bin/k3s

# 4. Start the service
sudo systemctl start k3s

# 5. Verify
kubectl get nodes
k3s --version
```

### Update Considerations

**Before updating:**
- Back up the datastore. Embedded etcd: `sudo /usr/local/bin/k3s etcd-snapshot save --name pre-update-$(date +%F)`. SQLite (single server without `--cluster-init`): `etcd-snapshot` fails there, so stop k3s and copy `/var/lib/rancher/k3s/server/db/` instead
- Review the k3s changelog for breaking changes
- Test on a non-production cluster first if possible
- For multi-node clusters, update one server at a time

**After updating:**
- Verify all system pods reach `Running` or `Completed` state
- Check that your application pods are still healthy
- Verify DNS resolution still works
- Verify storage and networking still function

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Wrong architecture tarball | Pods stuck `ImagePullBackOff` or containerd fails to start | Download the correct arch: `amd64`, `arm64`, or `arm` |
| Images tarball in wrong directory | Pods can't start, all images show as missing | Place in `/var/lib/rancher/k3s/agent/images/` (not anywhere else) |
| Forgot to set `SKIP_DOWNLOAD` | Installer tries to download and fails | Add `INSTALL_K3S_SKIP_DOWNLOAD=true` |
| Version mismatch between binary and images | Unexpected pod failures | Ensure binary version matches images tarball version |
| Private registry TLS errors | `ImagePullBackOff` with TLS cert errors | Provide the CA cert in `registries.yaml` |
| Custom app images not pre-loaded | App pods `ImagePullBackOff` | Load app images via `k3s ctr images import` or set up registry mirror |
| Corrupted transfer | Checksum mismatch or containerd fails to import | Re-transfer and re-verify `sha256sum -c` |
| Old images tarball left behind | containerd imports stale version | Remove old tarball before placing new one |
| Missing pause image | All pods fail to start | The pause image must be in the airgap tarball; verify with `k3s crictl images` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s Air-Gap Install Docs](https://docs.k3s.io/installation/airgap)
- [k3s Private Registry Config](https://docs.k3s.io/installation/private-registry)
- [Harbor — Enterprise Registry](https://goharbor.io/)
- [k3s GitHub Releases](https://github.com/k3s-io/k3s/releases)
- [Containerd Hosts Configuration](https://github.com/containerd/containerd/blob/main/docs/hosts.md)
- [NIST SP 800-53 — Air-Gap Controls](https://csrc.nist.gov/publications/detail/sp/800-53/rev-5/final)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

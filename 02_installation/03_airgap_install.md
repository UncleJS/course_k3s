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
- [Lab Setup on One VM](#lab-setup-on-one-vm)
- [Step 1: Download Artifacts (Online Machine)](#step-1-download-artifacts-online-machine)
  - [What you're downloading](#what-youre-downloading)
- [Step 2: Transfer Artifacts to Air-Gapped Host](#step-2-transfer-artifacts-to-air-gapped-host)
- [Step 3: Install the SELinux Policy (RHEL Family)](#step-3-install-the-selinux-policy-rhel-family)
- [Step 4: Supply the System Images (Choose ONE)](#step-4-supply-the-system-images-choose-one)
  - [Option A: Image tarball (this lab)](#option-a-image-tarball-this-lab)
  - [Option B: Private registry](#option-b-private-registry)
  - [What's in the Airgap Images Tarball?](#whats-in-the-airgap-images-tarball)
- [Step 5: Run the Installer](#step-5-run-the-installer)
  - [What `INSTALL_K3S_SKIP_DOWNLOAD=true` does](#what-install_k3s_skip_downloadtrue-does)
- [Step 6: Verify Installation](#step-6-verify-installation)
- [Application Images](#application-images)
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

Before initiating the air-gap transfer, verify you have every required file. Missing even one file will cause a failed or incomplete installation. The versions below are pinned: the binary, the images tarball and `install.sh` must all come from the **same** k3s release.

| File | Approx. Size | Source | Purpose |
|------|-------------|--------|---------|
| `k3s` binary | ~100 MB | GitHub release `v1.37.3+k3s1` (asset `k3s`, `k3s-arm64` or `k3s-armhf`) | The k3s runtime |
| `k3s-airgap-images-amd64.tar.zst` | ~200–300 MB | Same GitHub release | All system container images |
| `k3s-images.txt` | Tiny | Same GitHub release | The list of images in the tarball (needed for the private-registry path) |
| `SHA256SUMS` | Tiny | Same GitHub release (`sha256sum-amd64.txt`) | Official checksums for the binary and the tarball |
| `install.sh` | ~30 KB | `install.sh` at the `v1.37.3+k3s1` tag in the k3s GitHub repo | Official installer script, same version as the binary |
| `k3s-selinux-1.6-1.el9.noarch.rpm` | ~25 KB | GitHub release `v1.6.stable.1` of `k3s-io/k3s-selinux` | SELinux policy for k3s (RHEL/Rocky/Alma/Fedora only) |
| `container-selinux`, `selinux-policy-base` | — | Your distro's repositories (internal mirror in a real air gap) | Dependencies of `k3s-selinux` |
| App container image tars | Varies | Your registry | Application images |
| `registries.yaml` | Tiny | Your config | Private registry config (Option B only) |
| `config.yaml` | Tiny | Your config | k3s server configuration |

> **Why the el9 SELinux RPM on RHEL 10?** There is no stable EL10 build of `k3s-selinux` yet (only testing builds). The k3s installer itself picks the el9 package on RHEL 10, and it installs cleanly there: it needs `container-selinux >= 2.191` and `selinux-policy-base`, both in the EL10 repositories.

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

    BM->>GH: Download k3s binary, images tarball, SHA256SUMS
    GH-->>BM: k3s + k3s-airgap-images-amd64.tar.zst
    BM->>GH: Download install.sh (same tag) + k3s-selinux RPM
    GH-->>BM: install.sh + k3s-selinux-1.6-1.el9.noarch.rpm
    BM->>BM: Verify every file, write BUNDLE_SHA256SUMS
    BM->>USB: Copy artifact bundle

    USB->>AG: Transfer artifacts
    AG->>AG: sha256sum -c BUNDLE_SHA256SUMS (verify)
    AG->>AG: dnf install container-selinux + k3s-selinux RPM
    AG->>AG: Option A: copy tarball to agent/images/
    AG->>AG: install k3s to /usr/local/bin, restorecon
    AG->>AG: INSTALL_K3S_SKIP_DOWNLOAD=true ./install.sh
    K3S->>CTR: Start containerd
    CTR->>CTR: Import images from agent/images/ dir
    K3S->>K3S: Start kube-apiserver + control plane
    K3S-->>AG: Cluster ready (no internet used)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab Setup on One VM

The install steps (Steps 3 to 6) need a host **where k3s is not installed**. Your course VM already runs k3s from Lessons 01 and 02, so pick one:

1. **A second, fresh VM** (recommended): Rocky/RHEL 10, 2 vCPU, 2 GB RAM or more. Run Step 1 on the course VM (or any online machine) and copy the bundle over.
2. **The course VM, with k3s uninstalled**: run the uninstall in [Lesson 04](04_uninstall_and_cleanup.md), but **not** the reinstall at the end of that lesson (or run `sudo /usr/local/bin/k3s-uninstall.sh` now if you already reinstalled). Then this VM plays both roles: it is the "online machine" in Step 1, and from Step 3 on it installs only from the bundle. Skip Step 2.
3. **Read only**: Step 1 is safe to run anywhere (it only downloads files into your home directory), but stop before Step 3.

The install block in Step 5 refuses to run where k3s is already installed, so a whole-block paste cannot replace your working cluster.

> **Why the home directory and not `/tmp`?** On RHEL 10, `/tmp` is a RAM-backed tmpfs that is emptied at reboot. A 300 MB bundle there uses memory on a 4 GB VM and is gone after a restart.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1: Download Artifacts (Online Machine)

Run this on a machine **with** internet access (on one VM: the course VM itself). It downloads about 400 MB into `~/k3s-airgap-v1.37.3+k3s1/`, checks every file, and stops at the first error. It runs in a subshell, so a failure does not close your SSH session.

```bash
# download-airgap: run on a machine WITH internet access
(
set -euo pipefail
K3S_VERSION="v1.37.3+k3s1"      # pinned: binary, images and install.sh must match
ARCH="amd64"                    # amd64 | arm64 | arm
SELINUX_TAG="v1.6.stable.1"     # k3s-selinux release (RHEL family only)
SELINUX_RPM="k3s-selinux-1.6-1.el9.noarch.rpm"
# SHA-256 of install.sh at the v1.37.3+k3s1 tag (no official checksum file exists for it)
INSTALL_SH_SHA256="ed01f89fd977bf20ac1516bbebf8370bf3ddbaa55dac8aba610956a4c78cc00b"

# The k3s release binary asset name differs by architecture
case "$ARCH" in
  amd64) K3S_BIN="k3s" ;;
  arm64) K3S_BIN="k3s-arm64" ;;
  arm)   K3S_BIN="k3s-armhf" ;;
  *) echo "Unsupported ARCH: $ARCH" >&2; exit 1 ;;
esac

TAG_URL="${K3S_VERSION//+/%2B}"   # '+' must be URL-encoded
REL="https://github.com/k3s-io/k3s/releases/download/${TAG_URL}"
OUT="$HOME/k3s-airgap-${K3S_VERSION}"
mkdir -p "$OUT"
cd "$OUT"

echo "=== k3s binary, images tarball, image list, checksums ==="
# -f: fail on HTTP errors instead of saving an error page as the file
curl -fL -o k3s "${REL}/${K3S_BIN}"     # always saved as 'k3s'
curl -fL -o "k3s-airgap-images-${ARCH}.tar.zst" "${REL}/k3s-airgap-images-${ARCH}.tar.zst"
curl -fL -o k3s-images.txt "${REL}/k3s-images.txt"
curl -fL -o SHA256SUMS "${REL}/sha256sum-${ARCH}.txt"

echo "=== Verify against the official checksums ==="
# SHA256SUMS lists several assets; check the two we use. The binary was
# saved as 'k3s', so rename the arm64/armhf entry to match.
grep -E "  (${K3S_BIN}|k3s-airgap-images-${ARCH}\.tar\.zst)\$" SHA256SUMS \
  | sed "s/  ${K3S_BIN}\$/  k3s/" > official.sha256
[ "$(wc -l < official.sha256)" -eq 2 ] || { echo "SHA256SUMS does not list both files" >&2; exit 1; }
sha256sum -c official.sha256

echo "=== install.sh from the same release tag ==="
# get.k3s.io always serves the newest installer; this one matches the binary
curl -fL -o install.sh "https://raw.githubusercontent.com/k3s-io/k3s/${TAG_URL}/install.sh"
echo "${INSTALL_SH_SHA256}  install.sh" | sha256sum -c -
chmod +x install.sh k3s

echo "=== k3s-selinux policy RPM (RHEL/Rocky/Alma/Fedora) ==="
SEL_REL="https://github.com/k3s-io/k3s-selinux/releases/download/${SELINUX_TAG}"
curl -fL -o "$SELINUX_RPM" "${SEL_REL}/${SELINUX_RPM}"
curl -fL -o selinux.sha256 "${SEL_REL}/sha256sum-centos9-noarch.txt"
grep "  ${SELINUX_RPM}\$" selinux.sha256 | sha256sum -c -

echo "=== Bundle checksums (verified again after transfer) ==="
sha256sum k3s "k3s-airgap-images-${ARCH}.tar.zst" k3s-images.txt install.sh "$SELINUX_RPM" \
  > BUNDLE_SHA256SUMS
ls -lh
echo "Bundle ready: $OUT"
)
```

> **If Step 1 stops at a checksum or a 404.** The values at the top of the block are pinned to this course's versions. To use another k3s release, or if `k3s-selinux` has a newer release, refresh them:
> - `INSTALL_SH_SHA256`: download `https://raw.githubusercontent.com/k3s-io/k3s/<K3S_VERSION>/install.sh`, read it, then take `sha256sum install.sh`. There is no official checksum file for it, so reading it yourself is the check.
> - `SELINUX_TAG` and `SELINUX_RPM`: take the newest `vX.Y.stable.N` tag and its `el9` RPM name from the [k3s-selinux releases](https://github.com/k3s-io/k3s-selinux/releases). The checksum file name (`sha256sum-centos9-noarch.txt`) is listed with the same release; if it differs there, change it in the block too.

### What you're downloading

| File | Size (~) | Purpose |
|------|----------|---------|
| `k3s` | ~100 MB | The k3s binary |
| `k3s-airgap-images-amd64.tar.zst` | ~270 MB | All required system container images |
| `k3s-images.txt` | < 1 KB | Names of the images in the tarball |
| `install.sh` | ~40 KB | Official installer script for this release |
| `k3s-selinux-1.6-1.el9.noarch.rpm` | ~25 KB | SELinux policy for k3s |
| `SHA256SUMS`, `selinux.sha256`, `BUNDLE_SHA256SUMS` | Tiny | Checksums |

> **Ubuntu/Debian air-gapped hosts** do not use SELinux: you can delete the RPM and skip Step 3.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2: Transfer Artifacts to Air-Gapped Host

**One-VM setup (option 2 in [Lab Setup](#lab-setup-on-one-vm)): skip this step**, the bundle is already in place.

Otherwise copy the whole folder to the air-gapped host's home directory with your approved transfer method. Over SSH through a jump host (set `AIRGAP_HOST` first):

```bash
AIRGAP_HOST="REPLACE_ME"   # e.g. rocky@192.168.1.20
if [ "$AIRGAP_HOST" = REPLACE_ME ]; then
  echo "Set AIRGAP_HOST first"
else
  scp -r ~/k3s-airgap-v1.37.3+k3s1 "${AIRGAP_HOST}:"
fi
```

With a USB drive, copy `~/k3s-airgap-v1.37.3+k3s1` onto the drive, and on the air-gapped host copy it back into the home directory (`cp -r /run/media/$USER/USBNAME/k3s-airgap-v1.37.3+k3s1 ~/`).

Then verify the bundle **on the air-gapped host**. Every line must say `OK`:

```bash
cd ~/k3s-airgap-v1.37.3+k3s1 && sha256sum -c BUNDLE_SHA256SUMS
```

> **Security note:** In high-security environments, use a one-way data diode or the facility's approved data transfer mechanism. Do not bypass physical security controls by introducing USB drives without authorization.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3: Install the SELinux Policy (RHEL Family)

With `INSTALL_K3S_SKIP_DOWNLOAD=true` the installer **does not** install `k3s-selinux` (it would need the internet). On an SELinux host you must install it yourself, **before** k3s, or k3s cannot run its containers with SELinux enforcing.

`container-selinux` and `selinux-policy-base` come from your distribution's repositories. In a real air gap that is your internal mirror (Red Hat Satellite, a Pulp or local `dnf` repository, or the installation DVD). On the one-VM setup, the normal Rocky/RHEL repositories are fine.

```bash
# On the AIR-GAPPED host (RHEL/Rocky/Alma/Fedora with SELinux)
cd ~/k3s-airgap-v1.37.3+k3s1
sudo dnf install -y container-selinux selinux-policy-base
sudo dnf install -y ./k3s-selinux-1.6-1.el9.noarch.rpm
rpm -q container-selinux k3s-selinux
getenforce   # Enforcing is fine: the policy now covers k3s
```

**Firewall and kernel modules (firewalld hosts).** A fresh VM (option 1 in [Lab Setup](#lab-setup-on-one-vm)) does not have the rules from [Lesson 01](01_single_node_quickstart.md#firewall-and-kernel-modules-before-the-first-install) yet. Without them CoreDNS stays at `0/1` and the Step 6 wait times out. Re-running these on the course VM is harmless:

```bash
# On the AIR-GAPPED host, before Step 5 (kernel-modules-extra comes from your mirror)
sudo dnf install -y kernel-modules-extra
sudo firewall-cmd --permanent --add-port=6443/tcp
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --reload
sudo firewall-cmd --zone=trusted --list-sources   # expect: 10.42.0.0/16 10.43.0.0/16
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4: Supply the System Images (Choose ONE)

k3s needs its system images (pause, CoreDNS, Traefik, ...) before any pod can start. **Choose ONE** of these two ways. For this lesson's lab, use **Option A**.

### Option A: Image tarball (this lab)

k3s's containerd reads images from a special directory at startup. Place the image tarball there:

```bash
# On the AIR-GAPPED host
sudo mkdir -p /var/lib/rancher/k3s/agent/images/
sudo install -m 644 ~/k3s-airgap-v1.37.3+k3s1/k3s-airgap-images-amd64.tar.zst \
  /var/lib/rancher/k3s/agent/images/
ls -lh /var/lib/rancher/k3s/agent/images/
```

> **How it works:** When k3s's containerd starts, it automatically imports all `.tar`, `.tar.gz`, `.tar.zst` and `.tar.lz4` files from `/var/lib/rancher/k3s/agent/images/`. This populates the local image cache before any pods are scheduled.

### Option B: Private registry

Use this instead of Option A when your air-gapped site already runs an OCI registry (Harbor, Nexus, Gitea, a Distribution `registry:3`). It is **not** part of the one-VM lab. The steps are:

1. On the online machine, copy every image in `k3s-images.txt` into your registry, under the same path (for example `docker.io/rancher/mirrored-pause:3.10.2` becomes `registry.corp.internal/rancher/mirrored-pause:3.10.2`). `skopeo` does this without a container engine, but the registry must be reachable from that machine; otherwise copy to a staging registry and replicate it into the air gap.
2. On every air-gapped node, write `/etc/rancher/k3s/registries.yaml` **before** installing k3s, so that `docker.io` is mirrored to your registry. See [Registries.yaml Configuration](#registriesyaml-configuration).
3. Do **not** place the tarball in `agent/images/`, then run Step 5.

```bash
# Option B, step 1: on the ONLINE machine, push the k3s system images to your registry.
REGISTRY="REPLACE_ME"   # e.g. registry.corp.internal (your registry, without https://)
if [ "$REGISTRY" = REPLACE_ME ]; then
  echo "Set REGISTRY first"
else
  sudo dnf install -y skopeo
  skopeo login "$REGISTRY"
  while read -r img; do
    [ -n "$img" ] || continue
    # docker.io/rancher/mirrored-pause:3.10.2 -> $REGISTRY/rancher/mirrored-pause:3.10.2
    skopeo copy --all "docker://${img}" "docker://${REGISTRY}/${img#docker.io/}" \
      || echo "FAILED: $img"
  done < ~/k3s-airgap-v1.37.3+k3s1/k3s-images.txt
fi
```

### What's in the Airgap Images Tarball?

The airgap images tarball (and `k3s-images.txt`) contains all container images needed to run k3s's built-in components:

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

Application images (your workloads) are **not** included. You must pre-load those separately (see [Application Images](#application-images)).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5: Run the Installer

This block refuses to run if k3s is already installed or if `/etc/rancher/k3s/config.yaml` already exists, so it cannot overwrite a working cluster. It installs the binary with the right SELinux label, writes a small `config.yaml`, and runs the installer with `INSTALL_K3S_SKIP_DOWNLOAD=true`.

```bash
# On the AIR-GAPPED host
(
set -euo pipefail
B="$HOME/k3s-airgap-v1.37.3+k3s1"
[ ! -e /usr/local/bin/k3s-uninstall.sh ] || { echo "k3s is already installed here: use a fresh VM or uninstall first (Lesson 04)"; exit 1; }
[ ! -e /etc/rancher/k3s/config.yaml ] || { echo "/etc/rancher/k3s/config.yaml exists: not overwriting it"; exit 1; }
cd "$B"
sha256sum -c --quiet BUNDLE_SHA256SUMS
# k3s needs a default route to pick the node IP, even in an air gap
[ -n "$(ip route show default)" ] || { echo "No default route: add one first (see Common Pitfalls)"; exit 1; }

# 1. Place the binary (install sets owner root and mode 755)
sudo install -m 755 -o root -g root k3s /usr/local/bin/k3s

# 2. SELinux: label the binary and turn on k3s's SELinux support
SELINUX_LINE=""
if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then
  rpm -q --quiet k3s-selinux || { echo "k3s-selinux is not installed: do Step 3 first"; exit 1; }
  sudo restorecon -v /usr/local/bin/k3s
  SELINUX_LINE="selinux: true"
fi

# 3. Minimal server config (the installer has no flags here; k3s reads this file)
sudo mkdir -p /etc/rancher/k3s
printf 'write-kubeconfig-mode: "0600"\n%s\n' "$SELINUX_LINE" \
  | sudo tee /etc/rancher/k3s/config.yaml >/dev/null
sudo chmod 600 /etc/rancher/k3s/config.yaml

# 4. Run the installer from the bundle: no download, uses /usr/local/bin/k3s
INSTALL_K3S_SKIP_DOWNLOAD=true ./install.sh
)
```

The installer creates the `k3s` systemd service, the `kubectl`, `crictl` and `ctr` links and the `k3s-uninstall.sh` script, then starts k3s. For extra server options, add them to `/etc/rancher/k3s/config.yaml` before this block, or pass them with `INSTALL_K3S_EXEC` (for example `INSTALL_K3S_EXEC="server --tls-san 192.168.1.10"`).

### What `INSTALL_K3S_SKIP_DOWNLOAD=true` does

```mermaid
flowchart TD
    SKIP{"INSTALL_K3S_SKIP_DOWNLOAD<br/>= true?"}
    SKIP -->|"Yes"| USE["Use existing<br/>/usr/local/bin/k3s binary<br/>skip the k3s-selinux RPM"]
    SKIP -->|"No"| DL["Download k3s binary and k3s-selinux RPM<br/>from the internet (BLOCKED in air-gap)"]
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

## Step 6: Verify Installation

Set up `kubectl` for your user first (the same steps as Lesson 01, Configure kubectl Access):

```bash
mkdir -p ~/.kube
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
export KUBECONFIG=~/.kube/config
```

```bash
# Service is active
systemctl is-active k3s

# Wait for the node to register, then to be Ready (the image import takes 30-60s)
timeout 180 sh -c 'until kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl get nodes   # ROLES: control-plane

# System pods (CoreDNS appears a few seconds after the node)
timeout 180 sh -c 'until kubectl get pods -n kube-system -l k8s-app=kube-dns --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready pod -n kube-system -l k8s-app=kube-dns --timeout=180s
kubectl get pods -n kube-system

# The system images came from the tarball
sudo /usr/local/bin/k3s crictl images

# No image was pulled from a registry: expect no "Pulling" events
kubectl get events -A --field-selector reason=Pulling
# "No resources found" means every image was already present

# Anything not Running/Completed points to a missing image
kubectl get pods -A | grep -v -E 'Running|Completed' || echo "All pods Running or Completed"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Application Images

For your own application images in an air-gapped environment, either load them straight into containerd, or push them to the private registry from [Option B](#option-b-private-registry) and let `registries.yaml` redirect the pulls.

Loading directly is the simplest approach for a few images:

```bash
# On an ONLINE machine: export an image with Podman
podman pull docker.io/library/nginx:1.30-alpine
podman save --format docker-archive -o nginx-alpine.tar docker.io/library/nginx:1.30-alpine
sha256sum nginx-alpine.tar > nginx-alpine.tar.sha256
```

```bash
# On the AIR-GAPPED host, after the transfer
sha256sum -c nginx-alpine.tar.sha256 && sudo /usr/local/bin/k3s ctr images import nginx-alpine.tar
sudo /usr/local/bin/k3s crictl images | grep nginx
# docker.io/library/nginx   1.30-alpine   sha256:...   17.5MB
```

This approach works but does not scale well for many images or frequent updates. For more than a handful of images, run a registry inside the air-gapped zone. It must run **outside** the k3s cluster it serves (k3s needs its images before any in-cluster registry could start):

| Registry | License | Best for |
|----------|---------|---------|
| **Harbor** | Apache 2.0 | Enterprise; has vulnerability scanning, RBAC, replication |
| **Gitea with registry** | MIT | Small teams; combined git + registry |
| **Nexus Repository** | OSS / Pro | Organizations already using Nexus for artifacts |
| **Distribution registry** (`registry:3`) | Apache 2.0 | Minimal, simple setup |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Registries.yaml Configuration

The `/etc/rancher/k3s/registries.yaml` file controls how k3s's containerd resolves image references. It supports mirrors (redirecting pulls to a different registry) and authentication configuration. You need it only for [Option B](#option-b-private-registry) or for application images in a private registry; the tarball path (Option A) does not use it.

Write it before you install k3s, or restart k3s after any change. It holds a password, so keep it mode 600. This is a reference example: replace the host names, CA path and credentials with your own.

```yaml
# /etc/rancher/k3s/registries.yaml   (sudo chmod 600 /etc/rancher/k3s/registries.yaml)
mirrors:
  # Redirect all docker.io pulls (this includes the k3s system images) to the internal registry
  "docker.io":
    endpoint:
      - "https://registry.corp.internal"
      - "https://registry-backup.corp.internal"  # fallback

  # Redirect k8s system images
  "registry.k8s.io":
    endpoint:
      - "https://registry.corp.internal"

  # Redirect quay.io images
  "quay.io":
    endpoint:
      - "https://registry.corp.internal"

configs:
  # TLS and credentials for the internal registry
  "registry.corp.internal":
    tls:
      # Path to the corporate CA certificate
      ca_file: "/etc/pki/ca-trust/source/anchors/corp-root-ca.crt"
      # Optionally: client cert + key for mTLS
      # cert_file: "/etc/rancher/k3s/k3s-client.crt"
      # key_file: "/etc/rancher/k3s/k3s-client.key"
      insecure_skip_verify: false   # Never true in production
    auth:
      # Read-only service account for pulling
      username: "k3s-puller"
      password: "REPLACE_ME"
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
sudo chmod 600 /etc/rancher/k3s/registries.yaml
sudo systemctl restart k3s

# k3s writes one hosts.toml per mirrored registry from registries.yaml
sudo ls /var/lib/rancher/k3s/agent/etc/containerd/certs.d/
sudo cat /var/lib/rancher/k3s/agent/etc/containerd/certs.d/docker.io/hosts.toml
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
    D --> V{"sha256sum -c<br/>all OK?"}
    V -->|"No"| D
    V -->|"Yes"| E["Replace image tarball in<br/>/var/lib/rancher/k3s/agent/images/"]
    E --> F["Stop k3s service<br/>systemctl stop k3s"]
    F --> G["Replace /usr/local/bin/k3s binary"]
    G --> H["Start k3s service<br/>systemctl start k3s"]
    H --> I{"kubectl get nodes<br/>shows Ready?"}
    I -->|"Yes"| DONE(["Update complete!"])
    I -->|"No"| LOGS["Check logs:<br/>journalctl -u k3s"]
    LOGS --> FIX["Fix issue, retry"]
    FIX --> H

    style DONE fill:#22c55e,color:#fff
    style LOGS fill:#fee2e2
```

Run Step 1 again on the online machine with the new `K3S_VERSION` (and that tag's `install.sh` checksum), transfer the bundle, and back up the datastore first (see [Update Considerations](#update-considerations)). Then, on the air-gapped host:

```bash
# On the AIR-GAPPED host: update k3s binary and images.
# Stops at the first error and touches nothing if the bundle check fails.
(
set -euo pipefail
NEW_VERSION="REPLACE_ME"   # e.g. v1.37.4+k3s1 (must match the bundle folder name)
ARCH="amd64"
[ "$NEW_VERSION" != REPLACE_ME ] || { echo "Set NEW_VERSION first"; exit 1; }
BUNDLE="$HOME/k3s-airgap-${NEW_VERSION}"
IMG_DIR=/var/lib/rancher/k3s/agent/images/

# 0. Verify the bundle before touching the running cluster
cd "$BUNDLE"
sha256sum -c BUNDLE_SHA256SUMS

# 1. Replace the images tarball (the old one would be re-imported on every start)
#    (k3s imports it at the next start)
sudo install -m 644 "k3s-airgap-images-${ARCH}.tar.zst" "${IMG_DIR}/"

# 2. Stop k3s, replace the binary, restore its SELinux label, start k3s
sudo systemctl stop k3s
sudo install -m 755 -o root -g root k3s /usr/local/bin/k3s
if command -v restorecon >/dev/null; then sudo restorecon /usr/local/bin/k3s; fi
sudo systemctl start k3s

# 3. Verify
/usr/local/bin/k3s --version
kubectl wait --for=condition=Ready node --all --timeout=180s
)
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
| Custom app images not pre-loaded | App pods `ImagePullBackOff` | Load app images via `sudo /usr/local/bin/k3s ctr images import` or set up a registry mirror |
| Corrupted transfer | Checksum mismatch or containerd fails to import | Re-transfer and re-verify `sha256sum -c` |
| Old images tarball left behind | containerd imports stale version | Remove old tarball before placing new one |
| SELinux denials, k3s or pods fail to start on RHEL | `avc: denied` in `ausearch -m avc`, containers fail with permission errors | Install `container-selinux` and the `k3s-selinux` RPM (Step 3) **before** k3s, then `sudo restorecon -v /usr/local/bin/k3s`; with `INSTALL_K3S_SKIP_DOWNLOAD=true` the installer does not do this for you |
| No default route | k3s fails to start: cannot detect the node IP | Air-gapped hosts often have no gateway. Add a default route (a dummy gateway on the host's subnet is enough), or set `node-ip:` in `config.yaml` |
| Bundle kept in `/tmp` | Bundle gone after a reboot, memory used up | On RHEL 10, `/tmp` is a RAM-backed tmpfs: keep the bundle in your home directory |
| install.sh from `get.k3s.io` instead of the release tag | Installer and binary from different releases | Download `install.sh` from the same tag as the binary (Step 1) |
| Missing pause image | All pods fail to start | The pause image must be in the airgap tarball; verify with `sudo /usr/local/bin/k3s crictl images` |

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

# Single-Node Quickstart

> Module 02 · Lesson 01 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Prerequisites](#prerequisites)
  - [Firewall and kernel modules (before the first install)](#firewall-and-kernel-modules-before-the-first-install)
  - [Supported Operating Systems](#supported-operating-systems)
  - [Installation decision tree](#installation-decision-tree)
- [Installation Methods](#installation-methods)
- [Method 1: Official Installer Script](#method-1-official-installer-script)
  - [Watch the install happen](#watch-the-install-happen)
- [What the Install Script Does](#what-the-install-script-does)
  - [Step-by-Step Breakdown](#step-by-step-breakdown)
- [Method 2: Manual Binary Install](#method-2-manual-binary-install)
- [Configure kubectl Access](#configure-kubectl-access)
- [Accessing the Cluster Remotely](#accessing-the-cluster-remotely)
  - [Using Multiple Kubeconfigs](#using-multiple-kubeconfigs)
- [Verifying the Installation](#verifying-the-installation)
- [Understanding the Default Configuration](#understanding-the-default-configuration)
  - [What Runs by Default](#what-runs-by-default)
  - [Important File Locations](#important-file-locations)
  - [Auto-Deploying Manifests](#auto-deploying-manifests)
- [First kubectl Commands](#first-kubectl-commands)
  - [Expected Output Walkthrough](#expected-output-walkthrough)
- [Deploy Your First App](#deploy-your-first-app)
- [Uninstalling k3s](#uninstalling-k3s)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## Prerequisites

Before installing, verify your system meets the minimum requirements:

> **Important:** This lesson installs a **single-node server** cluster. That one machine runs the control plane, datastore, and workloads, so use **server** sizing guidance (2 CPU / 2 GB RAM minimum). The 512 MB minimum applies to **agent-only** nodes.

```bash
# Check OS
cat /etc/os-release

# Check kernel version (4.15+ required, 5.x+ recommended)
uname -r

# Check CPU cores (2 cores minimum for a server node)
nproc

# Check available RAM (2 GB minimum for a server node)
free -h

# Check available disk (5 GB minimum)
df -h /

# Check cgroup support
stat -fc %T /sys/fs/cgroup/   # must print "cgroup2fs": k3s v1.35+ needs cgroup v2

# Swap guidance: recommended to disable for predictable behavior.
# Older k3s/kubelet versions require swap off.
sudo swapoff -a
# Optional: make it permanent if this host is dedicated to k3s.
( SWAP_OFF_PERMANENT=REPLACE_ME   # set to yes to comment out swap in /etc/fstab
  [ "$SWAP_OFF_PERMANENT" = yes ] || { echo "Skipped: set SWAP_OFF_PERMANENT=yes"; exit 0; }
  sudo sed -i '/^[^#].* swap / s/^\(.*\)$/#\1/' /etc/fstab )
```

### Firewall and kernel modules (before the first install)

Do this **before** you run the installer. If a host firewall is on, pods cannot reach the API server (`10.43.0.1` is translated to the node's port 6443) or each other, and CoreDNS and metrics-server stay at `0/1` Ready. These are the rules from the [k3s requirements page](https://docs.k3s.io/installation/requirements#operating-systems).

**RHEL / Rocky / AlmaLinux 10 with firewalld** (keeps firewalld on):

```bash
# RHEL 10 needs extra kernel modules for k3s networking
sudo dnf install -y kernel-modules-extra

# API server port, plus pod (10.42.0.0/16) and service (10.43.0.0/16) networks as trusted
sudo firewall-cmd --permanent --add-port=6443/tcp
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --reload
sudo firewall-cmd --zone=trusted --list-sources   # expect: 10.42.0.0/16 10.43.0.0/16
```

**Ubuntu / Debian with ufw active** (skip if `sudo ufw status` says inactive):

```bash
sudo ufw allow 6443/tcp
sudo ufw allow from 10.42.0.0/16 to any
sudo ufw allow from 10.43.0.0/16 to any
```

> If you change `--cluster-cidr` or `--service-cidr`, change these rules to match. NodePort services (30000-32767/tcp) are usually reachable from other machines without a rule, because firewalld accepts traffic that kube-proxy has already DNAT'd (see [Module 09, Lesson 05](../09_security/05_hardening_guide.md)). If another machine can't reach a NodePort on your node, open the range: `sudo firewall-cmd --permanent --add-port=30000-32767/tcp && sudo firewall-cmd --reload`. Multi-node ports are covered in [Module 06](../06_multi_node_cluster/01_adding_agent_nodes.md).

### Supported Operating Systems

| OS | Versions | Notes |
|----|----------|-------|
| Ubuntu | 22.04, 24.04, 26.04 | LTS recommended |
| Debian | 12, 13 | |
| RHEL / Rocky / AlmaLinux | 9, 10 | SELinux support available |
| Fedora | Current release | |
| Raspberry Pi OS | Bookworm, Trixie (64-bit) | arm64 binary |
| openSUSE / SLES | 15.x, 16 | Native SUSE support |
| Alpine Linux | 3.22+ | |

### Installation decision tree

```mermaid
flowchart TD
    A(["Start Install"]) --> B{"Internet access?"}
    B -->|"Yes"| C{"Root or sudo?"}
    B -->|"No"| AIRGAP["See Air-Gap Install<br/>Module 02 Lesson 03"]

    C -->|"Yes"| D{"Specific version<br/>required?"}
    C -->|"No"| ROOTLESS["Rootless Mode<br/>(Advanced — see docs)"]

    D -->|"Latest stable"| SCRIPT["Method 1: Installer Script"]
    D -->|"Specific version"| MANUAL["Method 2: Manual Binary"]

    SCRIPT --> VERIFY["Verify Installation"]
    MANUAL --> VERIFY
    VERIFY --> DONE(["Cluster Ready!"])

    style DONE fill:#22c55e,color:#fff
    style AIRGAP fill:#f59e0b,color:#fff
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installation Methods

k3s can be installed several ways:

| Method | Best for | Pros | Cons |
|--------|---------|------|------|
| Installer script | Most users | Automatic, handles systemd | Requires internet |
| Manual binary | Air-gap, custom | Full control | More steps |
| k3sup (third party) | Multi-node automation | Fast for clusters | Requires SSH |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Method 1: Official Installer Script

The official installer script downloads the binary, creates the systemd service, and starts k3s in one step.

**On RHEL, Rocky and Alma with SELinux enabled, do this first.** The installer adds the `k3s-selinux` policy package, but k3s only uses it when `selinux: true` is set ([k3s Advanced: SELinux](https://docs.k3s.io/advanced)). Put it in the config file before installing, and every option below picks it up:

```bash
(
if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then
  [ ! -e /etc/rancher/k3s/config.yaml ] || { echo "config.yaml already exists: add 'selinux: true' to it by hand"; exit 0; }
  sudo mkdir -p /etc/rancher/k3s
  echo 'selinux: true' | sudo tee /etc/rancher/k3s/config.yaml >/dev/null
  echo "Wrote /etc/rancher/k3s/config.yaml with selinux: true"
else
  echo "SELinux is disabled here: nothing to do"
fi
)
```

The three blocks below are **alternatives. Choose ONE and run it once.** Running a second one reinstalls the cluster with different settings. For this course, use **Option A**: later lessons expect the defaults (Traefik on, the node named after the host).

**Option A (recommended for this course): latest stable, defaults**

```bash
curl -sfL https://get.k3s.io | sh -
```

**Option B: a specific version** (choose ONE)

```bash
K3S_VERSION="REPLACE_ME"   # e.g. v1.37.3+k3s1, from https://github.com/k3s-io/k3s/releases
if [ "$K3S_VERSION" = REPLACE_ME ]; then
  echo "Set K3S_VERSION first"
else
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -
fi
```

**Option C: custom options** (choose ONE; shown as an example of passing flags, not for this course)

```bash
# Disables Traefik, renames the node and makes the kubeconfig world-readable.
# Later lessons assume Traefik is installed, so don't use this on your course VM.
curl -sfL https://get.k3s.io | sh -s - \
  --write-kubeconfig-mode 644 \
  --disable traefik \
  --node-name my-server-01
```

On an SELinux host, check that k3s runs confined once it is up: `ps -eZ | grep k3s` should show the k3s processes as `container_runtime_t` (not `unconfined_service_t`), and `ps -eZ | grep -m3 pause` should show `container_t` for pod processes.

### Watch the install happen

```bash
# In a second terminal, watch the service come up (Ctrl-C to stop watching)
sudo journalctl -u k3s -f
```

Expected output:
```
k3s[1234]: time="..." level=info msg="Starting k3s YOUR_K3S_VERSION"
k3s[1234]: time="..." level=info msg="Starting containerd"
k3s[1234]: time="..." level=info msg="containerd is now running"
k3s[1234]: time="..." level=info msg="Running kube-apiserver"
k3s[1234]: time="..." level=info msg="Node controller sync successful"
k3s[1234]: time="..." level=info msg="k3s is up and running"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What the Install Script Does

The installer script (`get.k3s.io`) performs a well-defined sequence of steps. Understanding this helps you debug failed installs and customize the process for air-gap or corporate environments.

```mermaid
sequenceDiagram
    participant Dev as "Developer"
    participant Script as "install.sh"
    participant GitHub as "GitHub Releases"
    participant FS as "Filesystem"
    participant Systemd as "systemd"
    participant K3S as "k3s process"

    Dev->>Script: curl -sfL https://get.k3s.io | sh -
    Script->>Script: Detect OS, arch, init system
    Script->>GitHub: Download k3s binary (if not SKIP_DOWNLOAD)
    GitHub-->>Script: k3s binary (~100 MB)
    Script->>FS: Install to /usr/local/bin/k3s
    Script->>FS: Create symlinks (kubectl, crictl, ctr)
    Script->>FS: Write /etc/systemd/system/k3s.service
    Script->>Systemd: systemctl daemon-reload
    Script->>Systemd: systemctl enable k3s
    Script->>Systemd: systemctl start k3s
    Systemd->>K3S: Start k3s server process
    K3S->>K3S: Start containerd
    K3S->>K3S: Start kube-apiserver
    K3S->>K3S: Start controller-manager
    K3S->>K3S: Start kube-scheduler
    K3S->>K3S: Initialize SQLite datastore
    K3S->>K3S: Apply built-in manifests (Traefik, CoreDNS, etc.)
    K3S->>FS: Write kubeconfig to /etc/rancher/k3s/k3s.yaml
    K3S-->>Dev: API ready on :6443
```

### Step-by-Step Breakdown

**Step 1: Detect environment**
The script detects your OS, CPU architecture (amd64/arm64/arm), init system (systemd/openrc), and package manager. This determines which binary to download and how to install it.

**Step 2: Download binary**
The `k3s` binary is downloaded from `github.com/k3s-io/k3s/releases`. If `INSTALL_K3S_SKIP_DOWNLOAD=true`, this step is skipped (air-gap mode).

**Step 3: Install binary and symlinks**
The binary is installed to `INSTALL_K3S_BIN_DIR` (default `/usr/local/bin`). Symlinks are created:
- `/usr/local/bin/kubectl` → `k3s`
- `/usr/local/bin/crictl` → `k3s`
- `/usr/local/bin/ctr` → `k3s`

**Step 4: Create systemd service**
The installer writes `/etc/systemd/system/k3s.service` with appropriate resource limits (`LimitNOFILE=1048576`, `TasksMax=infinity`), restarts on failure, and the `Delegate=yes` setting required for cgroup management.

**Step 5: Enable and start**
`systemctl enable k3s` creates the WantedBy symlink so k3s starts on boot. `systemctl start k3s` starts the process immediately.

**Step 6: k3s initialization**
The k3s process starts its embedded components in order: containerd → datastore (SQLite) → kube-apiserver → controller-manager → scheduler. The API server is typically ready in 15–30 seconds on a modern machine.

**Step 7: Write kubeconfig**
Once the API is ready, k3s writes the kubeconfig to `/etc/rancher/k3s/k3s.yaml` (mode `0600` by default, or the value of `--write-kubeconfig-mode`).

**Step 8: Apply built-in manifests**
k3s watches `/var/lib/rancher/k3s/server/manifests/` and applies YAML files automatically. Built-in components (Traefik, CoreDNS, Klipper, local-path, metrics-server) are applied via files in this directory.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Method 2: Manual Binary Install

Use this when you need full control over the install or are doing an air-gap setup.

> **Warning: Method 2 is an alternative to Method 1, for a fresh host only.** If you already installed k3s with Method 1, do not run this block: it replaces `/usr/local/bin/k3s` and overwrites the installer's `k3s.service`. The block stops by itself if k3s is already installed.

```bash
(
set -euo pipefail
# 0. Refuse to run on a host that already has k3s
if [ -e /usr/local/bin/k3s ] || [ -e /etc/systemd/system/k3s.service ]; then
  echo "k3s is already installed here: Method 2 is for a fresh host only"; exit 1
fi

# 1. Download the binary and its checksum (-f makes curl fail on a 404)
K3S_VERSION="REPLACE_ME"   # e.g. v1.37.3+k3s1
[ "$K3S_VERSION" != REPLACE_ME ] || { echo "Set K3S_VERSION first"; exit 1; }
BASE="https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION}"
curl -fLO "${BASE}/k3s"
curl -fLO "${BASE}/sha256sum-amd64.txt"
grep ' k3s$' sha256sum-amd64.txt | sha256sum -c -

# 2. Make it executable and move to PATH
chmod +x k3s
sudo mv k3s /usr/local/bin/k3s
sudo restorecon -v /usr/local/bin/k3s 2>/dev/null || true   # SELinux label on RHEL

# 3. Verify binary
/usr/local/bin/k3s --version

# 4. Create the systemd unit file
sudo tee /etc/systemd/system/k3s.service <<'EOF'
[Unit]
Description=Lightweight Kubernetes
Documentation=https://k3s.io
Wants=network-online.target
After=network-online.target

[Service]
Type=notify
EnvironmentFile=-/etc/default/k3s
EnvironmentFile=-/etc/sysconfig/k3s
ExecStartPre=-/sbin/modprobe br_netfilter
ExecStartPre=-/sbin/modprobe overlay
ExecStart=/usr/local/bin/k3s server
KillMode=process
Delegate=yes
LimitNOFILE=1048576
LimitNPROC=infinity
LimitCORE=infinity
TasksMax=infinity
TimeoutStartSec=0
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

# 5. Enable and start
sudo systemctl daemon-reload
sudo systemctl enable k3s
sudo systemctl start k3s

# 6. Create the kubectl, crictl and ctr links (the installer script does this for you)
for cmd in kubectl crictl ctr; do
  sudo ln -sf /usr/local/bin/k3s "/usr/local/bin/${cmd}"
done
)
```

The block runs in a subshell `( ... )` with `set -e`, so a failed download stops it without closing your terminal. The checksum file shown is for amd64; on arm64 use `sha256sum-arm64.txt`.

> **Note:** The manual method does not create `/usr/local/bin/k3s-uninstall.sh`. If you want the uninstall script and the links without downloading again, run the installer against the binary you placed: `curl -sfL https://get.k3s.io | INSTALL_K3S_SKIP_DOWNLOAD=true sh -`. The installer rewrites `/etc/systemd/system/k3s.service` and its env file, so move any flags from your hand-written unit into `/etc/rancher/k3s/config.yaml` first.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configure kubectl Access

By default, the kubeconfig requires root. The options below are **alternatives: choose ONE**. Option C is the one this course uses.

**Option A: use sudo** (k3s.yaml is root:root, mode 600)

```bash
# On RHEL-family systems sudo's secure_path leaves out /usr/local/bin, so
# "sudo k3s" says "command not found". Always use the full path with sudo:
sudo /usr/local/bin/k3s kubectl get nodes
```

**Option B: make the kubeconfig world-readable** (not recommended: every local user becomes cluster-admin)

```bash
sudo chmod 644 /etc/rancher/k3s/k3s.yaml
```

**Option C (recommended): copy the kubeconfig to your home directory**

```bash
mkdir -p ~/.kube
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config

# Add to your shell profile for persistence (only once, safe to re-run)
grep -qxF 'export KUBECONFIG=~/.kube/config' ~/.bashrc || echo 'export KUBECONFIG=~/.kube/config' >> ~/.bashrc
export KUBECONFIG=~/.kube/config

# Verify
kubectl get nodes
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Accessing the Cluster Remotely

By default, the k3s API server listens on **all interfaces** on port 6443, but the generated kubeconfig points at `https://127.0.0.1:6443`. To access the cluster from a remote machine, copy the kubeconfig and change the server address to the server's IP. Because the API is reachable from the network, keep port 6443 firewalled to trusted hosts.

**Run ON THE k3s SERVER:** make a copy your user can read (k3s.yaml is root-only).

```bash
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/k3s-config
```

**Run ON YOUR OTHER (local) MACHINE, not on the server:** copy it, then replace 127.0.0.1 with the server's IP.

```bash
SERVER_IP="REPLACE_ME"      # the server's IP address
SERVER_USER="REPLACE_ME"    # your login on the server
if [ "$SERVER_IP" = REPLACE_ME ] || [ "$SERVER_USER" = REPLACE_ME ]; then
  echo "Set SERVER_IP and SERVER_USER first"
else
  mkdir -p ~/.kube
  scp "${SERVER_USER}@${SERVER_IP}:k3s-config" ~/.kube/k3s-config
  ssh "${SERVER_USER}@${SERVER_IP}" 'rm ~/k3s-config'
  sed -i "s/127.0.0.1/${SERVER_IP}/" ~/.kube/k3s-config
  KUBECONFIG=~/.kube/k3s-config kubectl get nodes
fi
```

> **TLS certificate requirement:** Remote access requires the server's IP or hostname to be included in the API server's TLS certificate SAN list. If you get a TLS error, you need to add the IP as a TLS SAN when installing k3s:
> ```bash
> SERVER_PUBLIC_IP="REPLACE_ME"
> if [ "$SERVER_PUBLIC_IP" = REPLACE_ME ]; then
>   echo "set SERVER_PUBLIC_IP first"
> else
>   curl -sfL https://get.k3s.io | sh -s - --tls-san "$SERVER_PUBLIC_IP"
> fi
> ```
> Or if already installed, add it to `/etc/rancher/k3s/config.yaml` and rotate certificates:
> ```bash
> # Add to config.yaml first (edit with: sudo vi /etc/rancher/k3s/config.yaml):
> # tls-san:
> #   - 203.0.113.10        # your server's address
> ( ROTATE=REPLACE_ME   # set to yes once tls-san is in config.yaml (k3s restarts)
>   [ "$ROTATE" = yes ] || { echo "Skipped: set ROTATE=yes"; exit 0; }
>   sudo systemctl stop k3s        # rotate requires the service stopped
>   sudo /usr/local/bin/k3s certificate rotate
>   sudo systemctl start k3s
>   # The admin client certificate changed: copy the new kubeconfig
>   sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config )
> ```

### Using Multiple Kubeconfigs

If you manage multiple clusters, use `KUBECONFIG` with multiple files or merge them. **Explanation only:** the context names below are examples, so type the commands with your own names:

```text
# Point to multiple kubeconfigs
export KUBECONFIG=~/.kube/config:~/.kube/k3s-config

# List all contexts
kubectl config get-contexts

# Switch between clusters
kubectl config use-context k3s-context-name

# Or use kubectx for easy switching
kubectx k3s-home
kubectx production
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Verifying the Installation

A successful installation requires verifying multiple layers. Use this systematic checklist:

```mermaid
flowchart TD
    START(["Installation complete"]) --> S1{"systemd service<br/>active?"}
    S1 -->|"No — check logs"| FIX1["journalctl -u k3s -f"]
    S1 -->|"Yes"| S2{"API server<br/>responding?"}
    FIX1 --> S1

    S2 -->|"No — wait 30s"| S2
    S2 -->|"Yes"| S3{"Node shows<br/>Ready?"}

    S3 -->|"No — check kubelet"| FIX3["kubectl describe node<br/>k3s logs for kubelet"]
    S3 -->|"Yes"| S4{"kube-system pods<br/>all Running?"}
    FIX3 --> S3

    S4 -->|"Some Pending/Error"| FIX4["kubectl describe pod -n kube-system"]
    S4 -->|"Yes"| S5{"kubectl can<br/>deploy?"}
    FIX4 --> S4

    S5 -->|"Yes"| DONE(["Cluster verified!"])
    S5 -->|"No"| FIX5["Check RBAC and kubeconfig"]

    style DONE fill:#22c55e,color:#fff
    style FIX1 fill:#fee2e2
    style FIX3 fill:#fee2e2
    style FIX4 fill:#fee2e2
    style FIX5 fill:#fee2e2
```

```bash
# 1. Check service status
systemctl status k3s --no-pager
# Expected: Active: active (running)

# 2. Check k3s version
k3s --version
kubectl version
# Both should show matching Kubernetes versions

# 3. Check node is Ready
kubectl get nodes
# Expected:
# NAME         STATUS   ROLES                  AGE   VERSION
# my-server    Ready    control-plane          1m    v1.37.3+k3s1

# 4. Check all system pods are Running
kubectl get pods -n kube-system
# Expected: coredns, traefik, local-path-provisioner, metrics-server all Running

# 5. Check cluster info
kubectl cluster-info
# Expected:
# Kubernetes control plane is running at https://127.0.0.1:6443
# CoreDNS is running at .../api/v1/namespaces/kube-system/services/kube-dns:dns/proxy

# 6. Verify API server health endpoint
kubectl get --raw /healthz
# Expected: ok

# 7. Check node resource usage
kubectl top nodes
# Expected: CPU and memory usage shown

# 8. Verify DNS works
kubectl run dns-test --image=busybox:1.38 --restart=Never -- nslookup kubernetes.default
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/dns-test --timeout=120s
kubectl logs dns-test
# Expected: kubernetes.default resolved successfully
kubectl delete pod dns-test
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Understanding the Default Configuration

After installation, k3s runs several components by default. Understanding what runs and where files live is essential for debugging and customization.

### What Runs by Default

| Component | Namespace | Purpose |
|-----------|-----------|---------|
| `traefik` | `kube-system` | HTTP/HTTPS ingress controller |
| `coredns` | `kube-system` | Cluster DNS for service discovery |
| `local-path-provisioner` | `kube-system` | Automatic PVC provisioning on the node |
| `metrics-server` | `kube-system` | Resource metrics API (for `kubectl top`) |
| `svclb-traefik` | `kube-system` | Klipper DaemonSet exposing Traefik ports |

### Important File Locations

| Path | Purpose |
|------|---------|
| `/usr/local/bin/k3s` | k3s binary |
| `/etc/rancher/k3s/k3s.yaml` | Kubeconfig (root-owned by default) |
| `/etc/rancher/k3s/config.yaml` | k3s server configuration file |
| `/etc/rancher/k3s/registries.yaml` | Private registry configuration |
| `/var/lib/rancher/k3s/server/db/` | SQLite database (single-node datastore) |
| `/var/lib/rancher/k3s/server/manifests/` | Auto-applied YAML manifests |
| `/var/lib/rancher/k3s/server/tls/` | Cluster TLS certificates |
| `/var/lib/rancher/k3s/agent/images/` | Pre-loaded container images (air-gap) |
| `/var/lib/rancher/k3s/agent/containerd/` | Containerd state and images |
| `/run/k3s/containerd/containerd.sock` | Containerd socket |
| `/etc/systemd/system/k3s.service` | Systemd unit file |

### Auto-Deploying Manifests

k3s watches `/var/lib/rancher/k3s/server/manifests/` and applies any YAML files there automatically. Built-in components are loaded from here:

```bash
sudo ls /var/lib/rancher/k3s/server/manifests/
# ccm.yaml          (cloud controller manager)
# coredns.yaml      (CoreDNS)
# local-storage.yaml (local-path-provisioner)
# metrics-server/   (metrics-server)
# rolebindings.yaml (default RBAC)
# traefik.yaml      (Traefik ingress)
```

You can add your own manifests here for automatic application. This is k3s's native GitOps mechanism for system-level components.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## First kubectl Commands

Run these ten commands immediately after installation to orient yourself in the cluster:

```bash
# 1. What version is running?
kubectl version
# Client Version: v1.37.3+k3s1
# Server Version: v1.37.3+k3s1

# 2. What nodes are in the cluster?
kubectl get nodes -o wide
# Shows node name, status, roles, age, version, IP, OS, kernel, container runtime

# 3. What namespaces exist?
kubectl get namespaces
# default, kube-node-lease, kube-public, kube-system

# 4. What's running in kube-system?
kubectl get pods -n kube-system -o wide
# Shows all system pods, their nodes, IPs, and status

# 5. What storage classes are available?
kubectl get storageclass
# local-path (default) — rancher.io/local-path

# 6. What services are running?
kubectl get svc -A
# Includes kubernetes (API), kube-dns (CoreDNS), traefik

# 7. What API resources are available?
kubectl api-resources | head -30
# Lists all resource types with their API groups and scope

# 8. What are the resource usages?
kubectl top nodes
kubectl top pods -A

# 9. What events have occurred recently?
kubectl get events -A --sort-by='.lastTimestamp' | tail -20
# Recent cluster events — useful for spotting issues

# 10. What is the full cluster info?
kubectl cluster-info dump | head -100
# Detailed cluster state snapshot (useful for bug reports)
```

### Expected Output Walkthrough

After a clean install, `kubectl get pods -n kube-system` should show something like:

```
NAME                                     READY   STATUS    RESTARTS   AGE
coredns-7b98449c4-abcde                  1/1     Running   0          2m
helm-install-traefik-crd-xyz12           0/1     Completed 0          2m
helm-install-traefik-abc34               0/1     Completed 0          2m
local-path-provisioner-6c86858495-xyz    1/1     Running   0          2m
metrics-server-54fd9b65b-abcde           1/1     Running   0          2m
svclb-traefik-12345-abc                  2/2     Running   0          2m
traefik-d7c9c5778-abcde                  1/1     Running   0          2m
```

The `helm-install-*` pods show `Completed` — this is normal. They are one-shot Jobs that install Traefik and its CRDs via the HelmChart controller.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Deploy Your First App

Let's deploy nginx to verify the cluster works end-to-end:

```bash
# Create a simple nginx deployment
kubectl create deployment nginx --image=nginx:1.30-alpine --dry-run=client -o yaml | kubectl apply -f -

# Expose it
kubectl expose deployment nginx --port=80 --type=NodePort --dry-run=client -o yaml | kubectl apply -f -

# Wait for the pod to come up
kubectl rollout status deployment/nginx --timeout=120s
kubectl get pods
# NAME                     READY   STATUS    RESTARTS   AGE
# nginx-7d96c7c456-abc12   1/1     Running   0          30s

# Find the NodePort
kubectl get svc nginx
# NAME    TYPE       CLUSTER-IP    EXTERNAL-IP   PORT(S)        AGE
# nginx   NodePort   10.43.0.123   <none>        80:31234/TCP   10s

# Test it on the NodePort k3s picked
NODE_PORT=$(kubectl get svc nginx -o jsonpath='{.spec.ports[0].nodePort}')
curl -s "http://localhost:${NODE_PORT}" | head -5
# Expected: nginx welcome page HTML

# Clean up
kubectl delete deployment nginx
kubectl delete svc nginx
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstalling k3s

k3s ships with uninstall scripts for quick removal.

> **Warning: do NOT run this now.** You need this cluster for the rest of the course. Uninstall deletes the cluster, its datastore, certificates and images from the host, with no undo. This is reference only; the full procedure is in [Uninstall & Cleanup](04_uninstall_and_cleanup.md).

| Node type | Uninstall script (reference only) |
|-----------|-----------------------------------|
| Server | `sudo /usr/local/bin/k3s-uninstall.sh` |
| Agent | `sudo /usr/local/bin/k3s-agent-uninstall.sh` |

For full uninstall guidance (pre-flight backups, multi-node tear-down order, manual cleanup fallback, and post-uninstall audit), see [Uninstall & Cleanup](04_uninstall_and_cleanup.md).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Swap configuration mismatch | `kubelet` startup errors on older versions | Disable swap with `sudo swapoff -a` or configure kubelet swap behavior for your k3s version |
| Firewall blocking 6443 or pod traffic | `kubectl` connection refused from remote; CoreDNS/metrics-server stuck at `0/1` | Apply the [firewall rules](#firewall-and-kernel-modules-before-the-first-install): 6443/tcp plus 10.42.0.0/16 and 10.43.0.0/16 in the trusted zone (firewalld) or `ufw allow from` (ufw) |
| SELinux enforcing without policy, or policy installed but `selinux: true` not set | Pods crash, permission denied in logs; `ps -eZ \| grep k3s` shows the k3s processes unconfined and pods not `container_t` | Install the `k3s-selinux` policy package (the installer does this on RHEL-family hosts) **and** set `selinux: true` in `/etc/rancher/k3s/config.yaml`, then `sudo systemctl restart k3s`; keep SELinux enforcing |
| cgroup v1 host | kubelet refuses to start (k3s v1.35+ needs cgroup v2) | Boot with cgroup v2 (`systemd.unified_cgroup_hierarchy=1`) or use a newer distro |
| Low disk space | Pods fail to pull images, API errors | Ensure 5 GB free on the partition with `/var/lib/rancher` |
| Kubeconfig permissions | `kubectl` permission denied | `sudo chmod 644 /etc/rancher/k3s/k3s.yaml` or copy to `~/.kube/config` |
| Wrong server IP in kubeconfig | `kubectl` times out from remote | Edit kubeconfig: replace `127.0.0.1` with the server's real IP |
| Missing TLS SAN for remote access | x509 certificate error | Add the IP to `tls-san` and rotate certs |
| Hostname or load-balancer address not in TLS certificate | x509 error when you connect by DNS name or through a load balancer | Add every name and address clients use to `--tls-san` before remote access |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s Quick Start Guide](https://docs.k3s.io/quick-start)
- [k3s Installation Options](https://docs.k3s.io/installation/configuration)
- [k3s Releases on GitHub](https://github.com/k3s-io/k3s/releases)
- [k3sup — Multi-node k3s installer](https://github.com/alexellis/k3sup)
- [Containerd Documentation](https://containerd.io/docs/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

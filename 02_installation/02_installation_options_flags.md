# Installation Options & Flags

> Module 02 · Lesson 02 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Configuration Methods](#configuration-methods)
- [Configuration Precedence](#configuration-precedence)
- [Environment Variables](#environment-variables)
- [The k3s Config File](#the-k3s-config-file)
  - [Config File for Agent Nodes](#config-file-for-agent-nodes)
  - [Config File Discovery](#config-file-discovery)
- [Server Flags Reference](#server-flags-reference)
  - [Cluster management flags](#cluster-management-flags)
  - [Server networking flags](#server-networking-flags)
  - [Component disable flags](#component-disable-flags)
  - [Data & TLS flags](#data--tls-flags)
  - [etcd flags (HA mode)](#etcd-flags-ha-mode)
- [Agent Flags Reference](#agent-flags-reference)
- [Disabling Built-in Components](#disabling-built-in-components)
  - [Consequences of Disabling Each Component](#consequences-of-disabling-each-component)
- [Networking Flags](#networking-flags)
  - [CIDR Overlap Pitfall](#cidr-overlap-pitfall)
  - [Flannel Backend Selection](#flannel-backend-selection)
- [TLS and Certificate Flags](#tls-and-certificate-flags)
  - [tls-san — Subject Alternative Names](#tls-san--subject-alternative-names)
  - [Adding SANs to an Existing Cluster](#adding-sans-to-an-existing-cluster)
  - [cluster-domain](#cluster-domain)
  - [Custom CA Certificates](#custom-ca-certificates)
  - [Certificate Rotation](#certificate-rotation)
- [Custom CNI Configuration](#custom-cni-configuration)
- [Registry Configuration](#registry-configuration)
- [Node Labels and Taints at Install](#node-labels-and-taints-at-install)
- [Common Configurations by Use Case](#common-configurations-by-use-case)
  - [Minimal dev cluster (no ingress, no storage)](#minimal-dev-cluster-no-ingress-no-storage)
  - [Production single-node](#production-single-node)
  - [Edge/IoT minimal footprint](#edgeiot-minimal-footprint)
  - [CI/CD cluster (fast startup)](#cicd-cluster-fast-startup)
  - [HA cluster (3 servers)](#ha-cluster-3-servers)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## Configuration Methods

> **Read this lesson as a reference.** Your course VM keeps the default install from [Lesson 01](01_single_node_quickstart.md). Blocks here that install or reconfigure k3s are examples for a **fresh, throwaway host**: each one checks for an existing k3s and stops if it finds one. Running them on your course VM would rename the node, disable components or replace the network, and later lessons would fail.

k3s can be configured in three ways, applied in this order of precedence:

1. **CLI flags** — passed directly to `k3s server` or `k3s agent`
2. **Config file** — `/etc/rancher/k3s/config.yaml` plus drop-ins in `/etc/rancher/k3s/config.yaml.d/`
3. **Environment variables** — `K3S_*` variables set for the service (for example in `/etc/systemd/system/k3s.service.env`)

When the same option is specified in multiple places, the highest-priority source wins. k3s turns config-file values into flags and applies the real CLI flags after them, so the CLI wins over the file. A `K3S_*` environment variable only fills a flag that neither the file nor the CLI set.

```mermaid
flowchart LR
    A["CLI Flags<br/>(highest priority)"] --> MERGE["Merged<br/>Configuration"]
    C["Config File<br/>/etc/rancher/k3s/config.yaml<br/>(medium priority)"] --> MERGE
    B["Environment Variables<br/>(lowest priority)"] --> MERGE
    MERGE --> K3S["k3s server / agent"]

    style A fill:#6366f1,color:#fff
    style B fill:#f59e0b,color:#fff
    style C fill:#22c55e,color:#fff
    style K3S fill:#0f766e,color:#fff
```

**Best practice:** Use the config file for persistent settings. Use env vars for secrets (like tokens). Use CLI flags only for one-off testing.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuration Precedence

The relationship between the config file, systemd unit, and the running k3s process is worth understanding in detail.

```mermaid
graph TD
    YAML["/etc/rancher/k3s/config.yaml<br/>Persistent server config"] --> SERVICE
    ENVFILE["/etc/systemd/system/k3s.service.env<br/>or /etc/default/k3s<br/>Environment variables"] --> SERVICE
    SERVICE["systemd k3s.service<br/>ExecStart=/usr/local/bin/k3s server [CLI flags]"]
    SERVICE --> PROC["k3s server process<br/>Merges all sources at startup"]
    PROC --> RUNTIME["Runtime behavior<br/>All flags resolved"]

    style YAML fill:#22c55e,color:#fff
    style ENVFILE fill:#f59e0b,color:#fff
    style SERVICE fill:#6366f1,color:#fff
    style PROC fill:#0f766e,color:#fff
```

To inspect the fully resolved configuration of a running k3s instance:

```bash
# See the active systemd service definition (including overrides)
systemctl cat k3s

# See environment variables loaded by the service
systemctl show k3s -p Environment

# Check what flags k3s is actually running with
ps aux | grep 'k3s server'
```

If you suspect a mismatch between your config file and what's running, `systemctl cat k3s` shows you the exact `ExecStart` line and any `EnvironmentFile` directives.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Environment Variables

Pass env vars to the installer script to control install behavior:

```bash
# Fresh host only: install with environment variables
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
K3S_VERSION="REPLACE_ME"   # e.g. v1.37.3+k3s1
[ "$K3S_VERSION" != REPLACE_ME ] || { echo "Set K3S_VERSION first"; exit 1; }
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="$K3S_VERSION" \
  INSTALL_K3S_EXEC="server --disable traefik" \
  K3S_TOKEN="$(openssl rand -hex 32)" \
  K3S_KUBECONFIG_MODE="600" \
  sh -
)
```

| Variable | Description | Example |
|----------|-------------|---------|
| `INSTALL_K3S_VERSION` | Specific k3s version to install | `v1.37.3+k3s1` |
| `INSTALL_K3S_CHANNEL` | Release channel: stable, latest, testing | `stable` |
| `INSTALL_K3S_EXEC` | Extra args for the k3s command | `server --disable traefik` |
| `INSTALL_K3S_SKIP_START` | Install but don't start the service | `true` |
| `INSTALL_K3S_SKIP_DOWNLOAD` | Skip binary download (air-gap) | `true` |
| `INSTALL_K3S_BIN_DIR` | Directory for k3s binary | `/usr/local/bin` |
| `INSTALL_K3S_SYSTEMD_DIR` | Directory for systemd unit | `/etc/systemd/system` |
| `K3S_TOKEN` | Cluster join token | `mysecrettoken` |
| `K3S_KUBECONFIG_MODE` | Kubeconfig file permissions (prefer `600`; `644` lets every local user read the admin credentials) | `600` |
| `K3S_NODE_NAME` | Node hostname override | `server-01` |
| `K3S_URL` | Server URL (agent installs) | `https://192.168.1.10:6443` |
| `K3S_DATASTORE_ENDPOINT` | External DB connection string | `postgres://...` |
| `K3S_RESOLV_CONF` | Custom resolv.conf for CoreDNS | `/run/systemd/resolve/resolv.conf` |
| `K3S_SELINUX` | Enable SELinux support | `true` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The k3s Config File

The config file at `/etc/rancher/k3s/config.yaml` is the recommended approach for all non-trivial deployments. It supports all the same options as CLI flags, using YAML syntax: each key is the flag name without the leading `--`, in kebab-case (`write-kubeconfig-mode`, not `writeKubeconfigMode`).

**Create the directory and file before running the installer.** This is a **fresh host only** example: k3s reads `config.yaml` at every start, so writing it on your course VM would rename the node, disable Traefik and change the token at the next restart. The block stops if k3s is already installed, and it generates a random token instead of a guessable one.

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
[ ! -e /etc/rancher/k3s/config.yaml ] || { echo "config.yaml already exists: not overwriting it"; exit 1; }
K3S_TOKEN_VALUE=$(openssl rand -hex 32)
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml >/dev/null <<EOF
# ============================================================
# k3s Server Configuration
# Full reference: https://docs.k3s.io/installation/configuration
# ============================================================

# ── Cluster Identity ──────────────────────────────────────
# Shared secret for joining agents and additional servers (generated above)
token: "${K3S_TOKEN_VALUE}"

# Unique name for this node (default: hostname)
node-name: "server-01"

# ── API Server TLS ────────────────────────────────────────
# Add every IP / hostname that clients will use to reach the API server.
# Without these, remote kubectl will get a TLS certificate error.
tls-san:
  - "192.168.1.10"
  - "k3s.example.com"
  - "10.0.0.1"

# ── SELinux (RHEL / Rocky / Alma) ────────────────────────
# The k3s-selinux RPM only installs the policy; k3s uses it only with this set.
# Leave it out on hosts without SELinux.
selinux: true

# ── Kubeconfig ────────────────────────────────────────────
# File mode for /etc/rancher/k3s/k3s.yaml
# 0600 = root-only (default, more secure)
# 0644 = world-readable (convenient on single-user systems)
write-kubeconfig-mode: "0600"

# ── Disabled Built-in Components ─────────────────────────
# Disable components you want to replace with your own.
# Consequences: see "Disabling Built-in Components" section.
disable:
  - traefik         # replace with your own ingress or Gateway API controller
  # - servicelb     # replace with MetalLB
  # - coredns       # rarely disabled; use upstream CoreDNS instead
  # - metrics-server
  # - local-storage # replace with Longhorn or NFS

# ── Networking ────────────────────────────────────────────
# WARNING: CIDRs cannot be changed after installation without full reset.
# Choose non-overlapping ranges for your environment.
cluster-cidr: "10.42.0.0/16"    # Pod network IP range
service-cidr: "10.43.0.0/16"    # Service ClusterIP range
cluster-dns: "10.43.0.10"       # CoreDNS ClusterIP (must be within service-cidr)
cluster-domain: "cluster.local" # DNS domain for services

# Flannel backend (vxlan, host-gw, wireguard-native, none)
flannel-backend: "vxlan"

# ── Node Configuration ────────────────────────────────────
node-label:
  - "environment=production"
  - "role=server"
  - "topology.kubernetes.io/zone=us-east-1a"

# ── Data & Logging ────────────────────────────────────────
data-dir: "/var/lib/rancher/k3s"

# Optional: write k3s logs to a file in addition to journald
# log: "/var/log/k3s.log"

# ── etcd Snapshots (single-node uses SQLite; HA uses etcd) ──
# etcd-snapshot-schedule-cron: "0 2 * * *"  # 2AM daily
# etcd-snapshot-retention: 7
# etcd-s3: true
# etcd-s3-endpoint: "s3.amazonaws.com"
# etcd-s3-bucket: "my-k3s-backups"
# etcd-s3-region: "us-east-1"
EOF
sudo chmod 600 /etc/rancher/k3s/config.yaml
)
```

### Config File for Agent Nodes

Agent nodes use a simpler configuration:

```yaml
# /etc/rancher/k3s/config.yaml on agent nodes
server: "https://192.168.1.10:6443"
token: "PASTE_THE_SERVER_TOKEN"   # sudo cat /var/lib/rancher/k3s/server/node-token on the server
node-name: "worker-01"
node-label:
  - "environment=production"
  - "role=worker"
node-taint:
  - "dedicated=gpu:NoSchedule"   # optional: restrict pod scheduling
```

### Config File Discovery

k3s reads the config file from:
1. `K3S_CONFIG_FILE` environment variable (if set)
2. `--config` CLI flag (if specified)
3. `/etc/rancher/k3s/config.yaml` (default)

`--config` takes a single file. To split the configuration, add drop-in files to `/etc/rancher/k3s/config.yaml.d/*.yaml`. k3s loads them in alphabetical order after `config.yaml`, and for a key set in several files the last value wins. Append `+` to a key (for example `tls-san+:` or `node-label+:`) to add to a list instead of replacing it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Server Flags Reference

```bash
k3s server [OPTIONS]
```

### Cluster management flags

| Flag | Default | Description |
|------|---------|-------------|
| `--token` / `-t` | Random | Shared secret for agent/server join |
| `--token-file` | — | File containing the token |
| `--cluster-init` | false | Initialize a new cluster with embedded etcd |
| `--cluster-reset` | false | Forget all peers and become sole member |
| `--cluster-reset-restore-path` | — | Path to snapshot to restore from |

### Server networking flags

| Flag | Default | Description |
|------|---------|-------------|
| `--bind-address` | `0.0.0.0` | IP to bind the API server to |
| `--advertise-address` | Node IP | IP advertised by the API server to cluster members |
| `--advertise-port` | `6443` | Port advertised by the API server |
| `--cluster-cidr` | `10.42.0.0/16` | Network CIDR for pod IPs |
| `--service-cidr` | `10.43.0.0/16` | Network CIDR for service IPs |
| `--cluster-dns` | `10.43.0.10` | Cluster DNS IP |
| `--cluster-domain` | `cluster.local` | Cluster domain name |
| `--flannel-backend` | `vxlan` | `vxlan`, `wireguard-native`, `host-gw`, `none` |
| `--flannel-iface` | — | Interface for Flannel (default: host's primary interface) |

### Component disable flags

| Flag | Description |
|------|-------------|
| `--disable traefik` | Disable built-in Traefik ingress |
| `--disable coredns` | Disable built-in CoreDNS |
| `--disable local-storage` | Disable local-path-provisioner |
| `--disable metrics-server` | Disable metrics-server |
| `--disable-network-policy` | Disable built-in network policy controller |
| `--disable-kube-proxy` | Disable kube-proxy (for Cilium) |
| `--disable-cloud-controller` | Disable built-in cloud controller |

### Data & TLS flags

| Flag | Default | Description |
|------|---------|-------------|
| `--data-dir` | `/var/lib/rancher/k3s` | k3s data directory |
| `--tls-san` | — | Additional SANs for the API TLS cert (IP or hostname) |
| `--write-kubeconfig` | `/etc/rancher/k3s/k3s.yaml` | Kubeconfig output path |
| `--write-kubeconfig-mode` | `0600` | File mode for kubeconfig |
| `--selinux` | `false` | Enable SELinux support in containerd (needs the `k3s-selinux` RPM; `selinux: true` in config.yaml) |

### etcd flags (HA mode)

| Flag | Default | Description |
|------|---------|-------------|
| `--etcd-expose-metrics` | false | Expose etcd metrics endpoint |
| `--etcd-disable-snapshots` | false | Disable automatic etcd snapshots |
| `--etcd-snapshot-schedule-cron` | `0 */12 * * *` | Snapshot schedule (cron format) |
| `--etcd-snapshot-retention` | `5` | Number of snapshots to keep |
| `--etcd-snapshot-dir` | `${data-dir}/db/snapshots` | Snapshot storage directory |
| `--etcd-s3` | false | Enable S3-compatible snapshot storage |
| `--etcd-s3-endpoint` | `s3.amazonaws.com` | S3 endpoint |
| `--etcd-s3-bucket` | — | S3 bucket name |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Agent Flags Reference

```bash
k3s agent [OPTIONS]
```

| Flag | Default | Description |
|------|---------|-------------|
| `--server` / `-s` | — | **Required.** URL of the k3s server |
| `--token` / `-t` | — | **Required.** Cluster join token |
| `--token-file` | — | File containing the token |
| `--node-name` | Hostname | Override the node name |
| `--node-label` | — | Labels to add to this node |
| `--node-taint` | — | Taints to add to this node |
| `--node-ip` | — | IP to advertise for this node |
| `--data-dir` | `/var/lib/rancher/k3s` | Agent data directory |
| `--kubelet-arg` | — | Pass extra args to kubelet |
| `--kube-proxy-arg` | — | Pass extra args to kube-proxy |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Disabling Built-in Components

k3s lets you disable its built-in components so you can replace them. Disabling a component removes its manifest from `/var/lib/rancher/k3s/server/manifests/` and prevents k3s from managing it.

| Flag at install | Disables | Replace with |
|-----------------|----------|--------------|
| `--disable traefik` | Traefik ingress | Your own ingress or Gateway API controller |
| `--disable servicelb` | ServiceLB (Klipper) | MetalLB |
| `--disable local-storage` | local-path provisioner | Longhorn or NFS |
| `--disable-kube-proxy` | kube-proxy | Cilium's eBPF replacement |

The same in `config.yaml`:

```yaml
disable:
  - traefik
  - servicelb
```

Example of combining several flags (**fresh host only**; the block stops if k3s is installed):

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
curl -sfL https://get.k3s.io | sh -s - \
  --disable traefik \
  --disable servicelb \
  --disable local-storage
)
```

> **Tip:** You can also disable a component on a running cluster: add it to `disable:` in `config.yaml` and restart k3s. k3s then uninstalls the add-on and deletes its manifest from `/var/lib/rancher/k3s/server/manifests/`. You don't need to delete anything by hand.

### Consequences of Disabling Each Component

| Component | When to Disable | What You Must Replace It With |
|-----------|----------------|-------------------------------|
| `traefik` | You prefer another ingress or Gateway API controller (ingress-nginx is retired) | Install and configure your ingress controller separately |
| `servicelb` | You're installing MetalLB or have a cloud LB | MetalLB in L2 or BGP mode; cloud provider LB |
| `local-storage` | You want replicated or network storage | Longhorn, NFS subdir provisioner, Rook-Ceph |
| `metrics-server` | You're using a different metrics provider | Install standalone metrics-server or Prometheus adapter |
| `coredns` | Rarely needed; custom DNS requirements | Install your own CoreDNS or bind9 deployment |

**Important:** `--disable` actively uninstalls an add-on that is already deployed. For Traefik, k3s removes the `traefik` and `traefik-crd` HelmCharts, and the Helm controller then removes the Traefik Deployment and Service. Check that it is gone after the restart:

```bash
(
RESTART=REPLACE_ME   # set to yes after you added traefik to disable: in config.yaml
[ "$RESTART" = yes ] || { echo "Skipped: set RESTART=yes"; exit 0; }
sudo systemctl restart k3s
kubectl wait --for=condition=Ready node --all --timeout=180s
# the Helm controller removes Traefik in the background: wait for it
kubectl wait --for=delete deploy -n kube-system -l app.kubernetes.io/name=traefik --timeout=180s
kubectl get helmchart -n kube-system
kubectl get deploy,svc -n kube-system -l app.kubernetes.io/name=traefik
)
```

> **Note:** A `.skip` file (for example `traefik.yaml.skip`) is different: it only stops k3s from deploying the manifest on a fresh start. It does not remove anything that already exists.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Networking Flags

Networking flags control the IP address ranges used by the cluster, the DNS configuration, and the overlay network behavior. These are some of the most critical flags because **they cannot be changed after installation** without a full cluster reset.

```mermaid
flowchart TD
    subgraph "k3s Network Spaces"
        NODE_NET["Node Network<br/>(your physical network)<br/>e.g. 192.168.1.0/24"]
        POD_NET["Pod CIDR<br/>--cluster-cidr<br/>default: 10.42.0.0/16<br/>Pod IPs come from here"]
        SVC_NET["Service CIDR<br/>--service-cidr<br/>default: 10.43.0.0/16<br/>ClusterIPs come from here"]
        DNS_IP["Cluster DNS IP<br/>--cluster-dns<br/>default: 10.43.0.10<br/>Must be within service-cidr"]
    end
    NODE_NET --> FLANNEL["Flannel VXLAN<br/>bridges node network to pod network"]
    FLANNEL --> POD_NET
    SVC_NET --> KUBE_PROXY["kube-proxy<br/>routes service IPs to pod IPs"]

    style POD_NET fill:#22c55e,color:#fff
    style SVC_NET fill:#6366f1,color:#fff
    style DNS_IP fill:#f59e0b,color:#fff
```

### CIDR Overlap Pitfall

The single most common networking misconfiguration is choosing CIDRs that overlap with your node network or with each other. k3s will start even if CIDRs overlap, but routing will be broken in unpredictable ways.

**Rules:**
- `cluster-cidr` (Pod CIDR) must not overlap with `service-cidr`
- Neither CIDR must overlap with your node network
- `cluster-dns` must be a single IP within `service-cidr`
- If you run multiple k3s clusters, use different CIDRs for each

```yaml
# Example: corporate network is 10.0.0.0/8
# WRONG — pod CIDR overlaps with corporate network
cluster-cidr: "10.42.0.0/16"   # CONFLICT if your nodes are in 10.x.x.x

# CORRECT — use non-overlapping ranges
cluster-cidr: "172.20.0.0/16"
service-cidr: "172.21.0.0/16"
cluster-dns: "172.21.0.10"
```

### Flannel Backend Selection

| Backend | Overhead | Requirements | Use when |
|---------|----------|-------------|---------|
| `vxlan` | Moderate (UDP encap) | None | Default; works everywhere |
| `host-gw` | Minimal (no encap) | All nodes on same L2 | Performance-sensitive, flat network |
| `wireguard-native` | Low + encryption | WireGuard kernel module | Untrusted network segments |
| `none` | None | Manual CNI install | Installing Calico, Cilium, etc. |

```yaml
# config.yaml examples: choose ONE value, at install time only
# Edge/IoT: host-gw for lowest overhead (flat network)
flannel-backend: "host-gw"
# Encrypted overlay for branch-office or VPN-less setups:
# flannel-backend: "wireguard-native"
# Replace with Cilium (eBPF), then install Cilium separately:
# flannel-backend: "none"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## TLS and Certificate Flags

k3s automatically generates TLS certificates for all cluster components. Understanding the TLS flags lets you customize certificate behavior for production environments.

### tls-san — Subject Alternative Names

The API server certificate is signed for `localhost`, `127.0.0.1`, and the node's primary IP by default. Any client that accesses the API using a different address will receive a TLS certificate validation error.

```bash
# Add SANs at install time (fresh host only)
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
curl -sfL https://get.k3s.io | sh -s - \
  --tls-san 192.168.1.10 \
  --tls-san k3s.example.com \
  --tls-san 10.0.0.1
)
```

Or in `config.yaml`:

```yaml
tls-san:
  - "192.168.1.10"
  - "k3s.example.com"
  - "10.0.0.1"
  - "my-load-balancer.internal"   # for HA setups with a VIP
```

### Adding SANs to an Existing Cluster

If you forget to add a SAN and need to add it later:

```bash
(
NEW_SAN=REPLACE_ME   # the IP or DNS name to add, e.g. k3s.example.com
[ "$NEW_SAN" != REPLACE_ME ] || { echo "Skipped: set NEW_SAN first"; exit 0; }
# 1. Add the new SAN in a drop-in file (tls-san+ appends to the SANs in config.yaml;
#    appending a second tls-san: key to config.yaml would be a duplicate YAML key)
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/50-extra-tls-san.yaml <<EOF
tls-san+:
  - "${NEW_SAN}"
EOF

# 2. Stop k3s, then rotate (rotation requires the service stopped)
sudo systemctl stop k3s
sudo /usr/local/bin/k3s certificate rotate

# 3. Start k3s
sudo systemctl start k3s

# 4. Copy the new kubeconfig
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
)
```

### cluster-domain

The cluster domain affects the DNS suffix for services. Default is `cluster.local`. Only change this if you have a specific reason (e.g., multi-cluster service mesh requiring distinct domains).

```yaml
# All services resolve as: <svc>.<ns>.svc.custom.domain
cluster-domain: "custom.domain"
```

### Custom CA Certificates

For enterprise environments that require all TLS to be issued by a corporate CA, k3s supports custom CA certificates. Place your CA certificate and key in the k3s data directory before first startup:

```bash
# Create custom CA (or use your existing corporate CA)
sudo mkdir -p /var/lib/rancher/k3s/server/tls

# Place ALL of these in /var/lib/rancher/k3s/server/tls before first k3s start:
#   server-ca.crt          server-ca.key
#   client-ca.crt          client-ca.key
#   request-header-ca.crt  request-header-ca.key
#   etcd/peer-ca.crt       etcd/peer-ca.key     (needed even without embedded etcd)
#   etcd/server-ca.crt     etcd/server-ca.key   (needed even without embedded etcd)
#   service.key            (service-account signing key, no certificate)
#
# The k3s repo ships contrib/util/generate-custom-ca-certs.sh to create them
# from your root or intermediate CA. k3s then uses these instead of
# generating self-signed CAs.
```

### Certificate Rotation

k3s client and server certificates are valid for 1 year. Each time k3s **starts**, it renews any certificate that is expired or within 120 days of expiry. A server that never restarts does not renew them, so restart k3s at least once a year (an upgrade counts). To manually rotate:

```bash
# Force certificate rotation (the service must be stopped first)
(
ROTATE=REPLACE_ME   # set to yes to rotate the certificates now (k3s restarts)
[ "$ROTATE" = yes ] || { echo "Skipped: set ROTATE=yes"; exit 0; }
sudo systemctl stop k3s
sudo /usr/local/bin/k3s certificate rotate
sudo systemctl start k3s
# The admin client certificate changed: copy the new kubeconfig
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
)

# Check certificate expiry for all k3s certificates
sudo /usr/local/bin/k3s certificate check --output table

# Or inspect one cert directly:
sudo openssl x509 -enddate -noout \
  -in /var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Custom CNI Configuration

To replace Flannel with Calico or Cilium.

> **Warning: separate throwaway VM only.** The CNI can only be chosen at first install. Don't run these blocks on your course VM: they need a host with no k3s on it, and the guard lines stop them if k3s or flannel is already there. To go back afterwards, uninstall k3s on that VM ([Uninstall & Cleanup](04_uninstall_and_cleanup.md)).

**Step 1: install k3s with Flannel disabled** (throwaway VM only):

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
curl -sfL https://get.k3s.io | sh -s - \
  --flannel-backend=none \
  --disable-network-policy
)
```

**Step 2: install ONE CNI.** Choose ONE of the two blocks below, and set `CNI` in that block only.

**Choice 1: Calico.** The plain manifest defaults to the pool `192.168.0.0/16`, which overlaps many home LANs and doesn't match k3s's `cluster-cidr`. Set it to `10.42.0.0/16` before you apply it:

```bash
(
CNI=REPLACE_ME   # set to calico to install Calico on the throwaway VM
[ "$CNI" = calico ] || { echo "Skipped: set CNI=calico"; exit 0; }
[ ! -e /run/flannel/subnet.env ] || { echo "STOP: flannel is running here (the course node). Fresh VM only."; exit 1; }
set -euo pipefail
curl -fsSLO https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/calico.yaml
sed -i -e 's|# - name: CALICO_IPV4POOL_CIDR|- name: CALICO_IPV4POOL_CIDR|' \
       -e 's|#   value: "192.168.0.0/16"|  value: "10.42.0.0/16"|' calico.yaml
grep -A1 'name: CALICO_IPV4POOL_CIDR' calico.yaml   # expect value: "10.42.0.0/16"
grep -q 'value: "10.42.0.0/16"' calico.yaml || { echo "CIDR edit failed: check calico.yaml by hand"; exit 1; }
kubectl apply -f calico.yaml
)
```

**Choice 2: Cilium.** Needs `helm` (install it first from [helm.sh/docs/intro/install](https://helm.sh/docs/intro/install/)):

```bash
(
CNI=REPLACE_ME   # set to cilium to install Cilium on the throwaway VM
[ "$CNI" = cilium ] || { echo "Skipped: set CNI=cilium"; exit 0; }
[ ! -e /run/flannel/subnet.env ] || { echo "STOP: flannel is running here (the course node). Fresh VM only."; exit 1; }
if ! command -v helm >/dev/null; then
  echo "Install helm first: https://helm.sh/docs/intro/install/"
else
  helm repo add cilium https://helm.cilium.io/ --force-update
  helm upgrade --install cilium cilium/cilium \
    --version 1.20.5 \
    --namespace kube-system \
    --set operator.replicas=1 \
    --set ipam.operator.clusterPoolIPv4PodCIDRList=10.42.0.0/16
fi
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Registry Configuration

Configure private registries or mirrors in `/etc/rancher/k3s/registries.yaml`:

```yaml
# /etc/rancher/k3s/registries.yaml

mirrors:
  # Mirror Docker Hub through a local registry cache
  "docker.io":
    endpoint:
      - "https://my-registry-cache.example.com"

  # Use a private registry for your own images
  "registry.example.com":
    endpoint:
      - "https://registry.example.com"

configs:
  # Auth for private registry
  "registry.example.com":
    auth:
      username: myuser
      password: mypassword
    tls:
      # Skip TLS verification (not recommended for production)
      insecure_skip_verify: false
      # Or provide a custom CA cert
      ca_file: "/etc/ssl/certs/my-registry-ca.crt"
```

Restart k3s after modifying this file:

```bash
sudo systemctl restart k3s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node Labels and Taints at Install

**Run ON A NEW WORKER VM, not on your server.** This installs a k3s **agent**; on the server host it would create a second, crash-looping service. Adding workers is covered in [Module 06](../06_multi_node_cluster/01_adding_agent_nodes.md).

```bash
# Add labels at install (agent) — worker VM only
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
SERVER_IP="REPLACE_ME"      # the server's IP
JOIN_TOKEN="REPLACE_ME"     # on the server: sudo cat /var/lib/rancher/k3s/server/node-token
if [ "$SERVER_IP" = REPLACE_ME ] || [ "$JOIN_TOKEN" = REPLACE_ME ]; then
  echo "Set SERVER_IP and JOIN_TOKEN first"; exit 1
fi
curl -sfL https://get.k3s.io | \
  K3S_URL="https://${SERVER_IP}:6443" \
  K3S_TOKEN="$JOIN_TOKEN" \
  sh -s - \
  --node-label "environment=production" \
  --node-label "zone=us-east-1a" \
  --node-taint "dedicated=gpu:NoSchedule"
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Configurations by Use Case

### Minimal dev cluster (no ingress, no storage)

```yaml
# /etc/rancher/k3s/config.yaml
disable:
  - traefik
  - local-storage
  - metrics-server
write-kubeconfig-mode: "0644"
```

### Production single-node

```yaml
token: "REPLACE_WITH_OUTPUT_OF_openssl_rand_hex_32"
cluster-init: true   # embedded etcd; etcd-snapshot settings do nothing on SQLite
tls-san:
  - "your.domain.com"
  - "192.168.1.10"
write-kubeconfig-mode: "0600"
etcd-snapshot-schedule-cron: "0 2 * * *"
etcd-snapshot-retention: 7
node-label:
  - "environment=production"
```

### Edge/IoT minimal footprint

```yaml
disable:
  - traefik
  - metrics-server
flannel-backend: "host-gw"  # no VXLAN overhead
kubelet-arg:
  - "max-pods=20"
```

### CI/CD cluster (fast startup)

```bash
# Fresh host only (a disposable CI machine)
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
curl -sfL https://get.k3s.io | sh -s - \
  --disable traefik \
  --disable metrics-server \
  --write-kubeconfig-mode 644
)
```

### HA cluster (3 servers)

```yaml
# Server 1 (--cluster-init)
token: "REPLACE_WITH_ONE_RANDOM_SECRET"   # openssl rand -hex 32; same on every server
cluster-init: true
tls-san:
  - "192.168.1.10"   # VIP or load balancer IP
  - "192.168.1.11"
  - "192.168.1.12"
etcd-snapshot-schedule-cron: "0 2 * * *"

# Server 2 and 3 (join existing)
token: "REPLACE_WITH_ONE_RANDOM_SECRET"   # openssl rand -hex 32; same on every server
server: "https://192.168.1.10:6443"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Detail |
|---------|--------|
| Forgetting `--cluster-init` for HA | Without it, the first server uses SQLite and other servers can't join. Fix: restart it with `--cluster-init` to convert SQLite to embedded etcd, then join the others |
| Token mismatch | All servers/agents in a cluster must use the same token |
| Changing CIDR after install | Pod and service CIDRs cannot be changed after install without a full reset |
| TLS SAN too late | If you access the API from a remote host without adding its IP as SAN, you get TLS errors |
| Config file vs CLI flags conflict | CLI flags override config file — if you're confused about which is active, check `systemctl cat k3s` |
| CIDR overlap with node network | Pod/service CIDRs must not overlap with the host network range |
| Forgetting to restart after config change | k3s reads the config file only at startup — always `systemctl restart k3s` after changes |
| Disabling coredns without a replacement | DNS resolution in pods will fail; all service discovery breaks |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s Configuration Reference](https://docs.k3s.io/installation/configuration)
- [k3s Server CLI](https://docs.k3s.io/cli/server)
- [k3s Agent CLI](https://docs.k3s.io/cli/agent)
- [k3s Registry Configuration](https://docs.k3s.io/installation/private-registry)
- [k3s TLS Certificate Management](https://docs.k3s.io/cli/certificate)
- [Flannel Backends](https://github.com/flannel-io/flannel/blob/master/Documentation/backends.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

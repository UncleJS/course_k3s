# k3s Server Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Install Commands](#install-commands)
  - [Online Install](#online-install)
  - [Airgap Install](#airgap-install)
- [k3s CLI Reference](#k3s-cli-reference)
  - [crictl Commands](#crictl-commands)
  - [ctr Commands](#ctr-commands)
- [Service Management](#service-management)
- [Config & File Locations](#config--file-locations)
- [Server Flags Quick Reference](#server-flags-quick-reference)
  - [Cluster Init & HA](#cluster-init--ha)
  - [TLS & Networking](#tls--networking)
  - [Component Control](#component-control)
  - [Datastore](#datastore)
  - [Kubelet & Agent](#kubelet--agent)
- [Config File Format](#config-file-format)
- [Token Operations](#token-operations)
- [etcd-snapshot Commands](#etcd-snapshot-commands)
- [Private Registry Config](#private-registry-config)
- [Useful k3s One-liners](#useful-k3s-one-liners)
- [Uninstall](#uninstall)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## Install Commands

### Online Install

```bash
# Latest server
curl -sfL https://get.k3s.io | sh -

# Specific version
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.37.3+k3s1 sh -
```

> **Fresh install only.** Re-running the installer on a working node rewrites `k3s.service` with the
> new flags. `--cluster-init` on an existing SQLite server migrates it to etcd (one-way), and
> `--disable=traefik` removes Traefik and every Ingress that relies on it. Never paste the blocks
> below on the course node.

```bash
# Server with options (new node only)
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.37.3+k3s1 sh -s - server \
  --cluster-init \
  --tls-san=myserver.example.com \
  --disable=traefik
```

```bash
# Agent (join existing cluster; run on the NEW agent node)
SERVER="REPLACE_ME"      # server IP or DNS name
TOKEN="REPLACE_ME"       # from: sudo cat /var/lib/rancher/k3s/server/token (on the server)
if [ "$SERVER" = REPLACE_ME ] || [ "$TOKEN" = REPLACE_ME ]; then echo "set SERVER and TOKEN first"; else
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.37.3+k3s1 \
    K3S_URL="https://$SERVER:6443" K3S_TOKEN="$TOKEN" sh -
fi
```

```bash
# Server (join HA cluster; run on the NEW server node; the first server must use etcd)
FIRST_SERVER="REPLACE_ME"
TOKEN="REPLACE_ME"
if [ "$FIRST_SERVER" = REPLACE_ME ] || [ "$TOKEN" = REPLACE_ME ]; then echo "set FIRST_SERVER and TOKEN first"; else
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.37.3+k3s1 K3S_TOKEN="$TOKEN" sh -s - server \
    --server "https://$FIRST_SERVER:6443"
fi
```

### Airgap Install

```bash
# 1. Download artifacts on internet-connected machine
curl -fsSLO https://github.com/k3s-io/k3s/releases/download/v1.37.3+k3s1/k3s
curl -fsSLO https://github.com/k3s-io/k3s/releases/download/v1.37.3+k3s1/k3s-airgap-images-amd64.tar.zst
curl -fsSL https://get.k3s.io -o install.sh

# 2. Copy to airgap node
scp k3s k3s-airgap-images-amd64.tar.zst install.sh user@node:~

# 3. Install on airgap node
sudo mkdir -p /var/lib/rancher/k3s/agent/images/
sudo cp k3s-airgap-images-amd64.tar.zst /var/lib/rancher/k3s/agent/images/
sudo cp k3s /usr/local/bin/k3s && sudo chmod +x /usr/local/bin/k3s
sudo INSTALL_K3S_SKIP_DOWNLOAD=true sh install.sh
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## k3s CLI Reference

| Command | Description |
|---------|-------------|
| `k3s server` | Start k3s server |
| `k3s agent` | Start k3s agent |
| `k3s kubectl` | Embedded kubectl |
| `k3s crictl` | CRI CLI (container runtime) |
| `k3s ctr` | containerd CLI |
| `k3s etcd-snapshot` | Snapshot management |
| `k3s secrets-encrypt` | Secrets encryption management |
| `k3s certificate` | Certificate management |
| `k3s token` | Token management |
| `k3s completion bash` | Shell completion |

Run these as root. `sudo k3s ...` fails on RHEL with "command not found" because `/usr/local/bin`
is not in sudo's `secure_path` (see
[Module 02](../02_installation/01_single_node_quickstart.md#configure-kubectl-access)), so the
blocks below use `sudo /usr/local/bin/k3s`.

### crictl Commands

```bash
sudo /usr/local/bin/k3s crictl ps                        # List running containers
sudo /usr/local/bin/k3s crictl ps -a                     # All containers
sudo /usr/local/bin/k3s crictl images                    # List images
sudo /usr/local/bin/k3s crictl pull nginx:1.30-alpine         # Pull image
sudo /usr/local/bin/k3s crictl rmi IMAGE_ID            # Remove image
sudo /usr/local/bin/k3s crictl pods                      # List pods (sandbox)
sudo /usr/local/bin/k3s crictl logs CONTAINER_ID       # Container logs
sudo /usr/local/bin/k3s crictl exec -it ID sh          # Exec into container
sudo /usr/local/bin/k3s crictl inspect CONTAINER_ID    # Container details
sudo /usr/local/bin/k3s crictl inspectp POD_ID         # Pod details
sudo /usr/local/bin/k3s crictl stats                     # Container resource stats
```

### ctr Commands

```bash
sudo /usr/local/bin/k3s ctr images ls                    # List images
sudo /usr/local/bin/k3s ctr images pull docker.io/library/nginx:1.30-alpine
sudo /usr/local/bin/k3s ctr images import myimage.tar    # Import tarball (this node only)
sudo /usr/local/bin/k3s ctr containers ls                # List containers
sudo /usr/local/bin/k3s ctr tasks ls                     # List running tasks
sudo /usr/local/bin/k3s ctr namespaces ls                # List namespaces (k8s.io is default)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Service Management

| Command | Description |
|---------|-------------|
| `systemctl start k3s` | Start k3s server |
| `systemctl stop k3s` | Stop k3s server |
| `systemctl restart k3s` | Restart k3s server |
| `systemctl status k3s` | Service status |
| `systemctl enable k3s` | Enable on boot |
| `systemctl disable k3s` | Disable on boot |
| `journalctl -u k3s -f` | Follow server logs |
| `journalctl -u k3s --since "1 hour ago"` | Recent logs |
| `systemctl status k3s-agent` | Agent service status |
| `journalctl -u k3s-agent -f` | Follow agent logs |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Config & File Locations

| Path | Description |
|------|-------------|
| `/etc/rancher/k3s/k3s.yaml` | kubeconfig (root) |
| `/etc/rancher/k3s/config.yaml` | k3s server config file |
| `/etc/rancher/k3s/registries.yaml` | Private registry config |
| `/var/lib/rancher/k3s/server/` | Server data directory |
| `/var/lib/rancher/k3s/server/db/` | Embedded etcd / SQLite DB |
| `/var/lib/rancher/k3s/server/tls/` | TLS certificates |
| `/var/lib/rancher/k3s/server/token` | Server token (joins servers and agents) |
| `/var/lib/rancher/k3s/server/node-token` | Symlink to `token` (same content) |
| `/var/lib/rancher/k3s/server/agent-token` | Agent token. A symlink to `token` unless k3s was started with `--agent-token`; only a separate agent token is limited to agents |
| `/var/lib/rancher/k3s/agent/` | Agent data directory |
| `/var/lib/rancher/k3s/agent/images/` | Airgap image tarballs |
| `/var/lib/rancher/k3s/storage/` | Local-path provisioner |
| `/etc/rancher/node/password` | Node password file |
| `/usr/local/bin/k3s` | k3s binary |
| `/usr/local/bin/k3s-uninstall.sh` | Server uninstall script |
| `/usr/local/bin/k3s-agent-uninstall.sh` | Agent uninstall script |
| `/etc/systemd/system/k3s.service` | Systemd unit (server) |
| `/etc/systemd/system/k3s-agent.service` | Systemd unit (agent) |
| `/var/lib/rancher/k3s/server/manifests/` | Auto-deploy manifests |
| `/var/lib/rancher/k3s/server/static/` | Static file serving |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Server Flags Quick Reference

### Cluster Init & HA

| Flag | Default | Description |
|------|---------|-------------|
| `--cluster-init` | false | Bootstrap embedded etcd (first server) |
| `--cluster-reset` | false | Reset etcd and become sole member |
| `--server URL` | — | Join URL for additional servers |
| `--token STR` | — | Shared cluster secret |
| `--token-file PATH` | — | Token file path |

### TLS & Networking

| Flag | Default | Description |
|------|---------|-------------|
| `--tls-san HOST` | — | Add SAN to TLS cert (repeat for multiple) |
| `--bind-address IP` | 0.0.0.0 | API server bind address |
| `--advertise-address IP` | — | IP to advertise to agents |
| `--advertise-port PORT` | 6443 | Port to advertise |
| `--https-listen-port PORT` | 6443 | HTTPS listener port |
| `--cluster-cidr CIDR` | 10.42.0.0/16 | Pod CIDR |
| `--service-cidr CIDR` | 10.43.0.0/16 | Service CIDR |
| `--cluster-dns IP` | 10.43.0.10 | CoreDNS IP |
| `--cluster-domain DOMAIN` | cluster.local | Cluster domain |
| `--flannel-backend TYPE` | vxlan | none/host-gw/wireguard-native/vxlan |
| `--flannel-iface IFACE` | — | Override flannel interface |

### Component Control

| Flag | Description |
|------|-------------|
| `--disable=traefik` | Disable Traefik ingress |
| `--disable=servicelb` | Disable ServiceLB (Klipper) |
| `--disable=local-storage` | Disable local-path provisioner |
| `--disable=coredns` | Disable CoreDNS |
| `--disable=metrics-server` | Disable metrics-server |
| `--disable-network-policy` | Disable network policy controller |
| `--disable-helm-controller` | Disable HelmChart controller |

### Datastore

| Flag | Description |
|------|-------------|
| `--datastore-endpoint=URL` | External DB (postgres/mysql) |
| `--datastore-cafile=PATH` | CA cert for external DB TLS |
| `--datastore-certfile=PATH` | Client cert for external DB |
| `--datastore-keyfile=PATH` | Client key for external DB |

### Kubelet & Agent

| Flag | Description |
|------|-------------|
| `--node-label=key=val` | Add label to server node |
| `--node-taint=key=val:Effect` | Add taint to server node |
| `--kubelet-arg=ARG` | Pass arg to kubelet |
| `--kube-apiserver-arg=ARG` | Pass arg to API server |
| `--kube-controller-manager-arg=ARG` | Pass arg to controller manager |
| `--kube-scheduler-arg=ARG` | Pass arg to scheduler |
| `--protect-kernel-defaults` | Fail if kernel params differ from kubelet defaults |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Config File Format

```yaml
# /etc/rancher/k3s/config.yaml
cluster-init: true
tls-san:
  - "myserver.example.com"
  - "192.168.1.100"
disable:
  - traefik
  - servicelb
flannel-backend: wireguard-native
cluster-cidr: 10.42.0.0/16
service-cidr: 10.43.0.0/16
write-kubeconfig-mode: "0644"
node-label:
  - "node-type=server"
secrets-encryption: true      # encrypt Secrets at rest in the datastore
embedded-registry: true       # enable the embedded registry mirror (Spegel); also needs `mirrors:` in registries.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Token Operations

```bash
# Get the server token (node-token is a symlink to the same file)
sudo cat /var/lib/rancher/k3s/server/token

# Get the agent token (agent-only when --agent-token was set)
sudo cat /var/lib/rancher/k3s/server/agent-token

# Rotate token — the current token is required (every node that joins later needs the new one)
NEW_TOKEN="REPLACE_ME"
if [ "$NEW_TOKEN" = REPLACE_ME ]; then echo "set NEW_TOKEN first"; else
  sudo /usr/local/bin/k3s token rotate \
    -t "$(sudo cat /var/lib/rancher/k3s/server/token)" --new-token="$NEW_TOKEN"
fi

# List bootstrap tokens (kubeadm-style; usually empty on a normal k3s cluster —
# the node-join/server token lives at server/node-token, shown above)
sudo /usr/local/bin/k3s token list
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## etcd-snapshot Commands

> **etcd (HA) only.** `k3s etcd-snapshot` and `--cluster-reset` need embedded etcd. On the course's
> single SQLite node, back up `state.db` instead: see the
> [Backup & DR cheatsheet](backup-dr-cheatsheet.md#sqlite-backup-commands).

```bash
# On-demand snapshot
sudo /usr/local/bin/k3s etcd-snapshot save
sudo /usr/local/bin/k3s etcd-snapshot save --name=pre-upgrade

# List snapshots
sudo /usr/local/bin/k3s etcd-snapshot list

# Delete snapshot (set SNAP to a name from the list)
SNAP="REPLACE_ME"
if [ "$SNAP" = REPLACE_ME ]; then echo "set SNAP first"; else sudo /usr/local/bin/k3s etcd-snapshot delete "$SNAP"; fi
```

**Destructive, etcd only:** a restore replaces the whole cluster state with the snapshot. Full
procedure, with the token: [Backup & DR cheatsheet](backup-dr-cheatsheet.md#restore-from-snapshot).

```bash
# Restore the newest local snapshot
SNAP_PATH=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/server/db/snapshots/* 2>/dev/null | head -1')
if [ -z "$SNAP_PATH" ]; then
  echo "no snapshot found: set SNAP_PATH first"
else
  echo "Restoring: $SNAP_PATH"
  sudo systemctl stop k3s &&
  sudo /usr/local/bin/k3s server --cluster-reset --cluster-reset-restore-path="$SNAP_PATH" &&
  sudo systemctl start k3s
fi
```

```bash
# Scheduled snapshots (config.yaml)
# etcd-snapshot-schedule-cron: "0 */6 * * *"
# etcd-snapshot-retention: 5
# etcd-snapshot-dir: /opt/k3s-snapshots
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Private Registry Config

```yaml
# /etc/rancher/k3s/registries.yaml
mirrors:
  "docker.io":
    endpoint:
      - "https://registry.example.com"
configs:
  "registry.example.com":
    auth:
      username: myuser
      password: mypassword
    tls:
      ca_file: /etc/ssl/certs/registry-ca.crt
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Useful k3s One-liners

```bash
# Copy kubeconfig for regular user
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown "$USER" ~/.kube/config

# Check k3s version
k3s --version

# List etcd snapshots (etcd only)
sudo /usr/local/bin/k3s etcd-snapshot list

# Check embedded etcd member list (etcd only; skip on SQLite)
# etcdctl is not bundled with k3s: install it from https://github.com/etcd-io/etcd/releases
# into /usr/local/bin. The client key is root-only, so run it with sudo and the full path.
sudo env ETCDCTL_ENDPOINTS='https://127.0.0.1:2379' \
  ETCDCTL_CACERT='/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt' \
  ETCDCTL_CERT='/var/lib/rancher/k3s/server/tls/etcd/server-client.crt' \
  ETCDCTL_KEY='/var/lib/rancher/k3s/server/tls/etcd/server-client.key' \
  ETCDCTL_API=3 /usr/local/bin/etcdctl member list

# Rotate TLS certificates (stop k3s first, start it again afterwards).
# The admin client cert is rotated too, so re-copy the kubeconfig or kubectl gets x509 errors.
# (only one service's cert: add --service api-server)
sudo systemctl stop k3s && \
sudo /usr/local/bin/k3s certificate rotate && \
sudo systemctl start k3s && \
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config && sudo chown "$USER" ~/.kube/config

# Dump server config
k3s server --help 2>&1 | less

# Check loaded images in containerd
sudo /usr/local/bin/k3s crictl images | sort

# Import an image into this node's containerd only (repeat on every node,
# or drop the tarball into /var/lib/rancher/k3s/agent/images/ on each node)
sudo /usr/local/bin/k3s ctr images import myimage.tar
```

```bash
# Watch k3s startup logs (runs until Ctrl-C)
sudo journalctl -u k3s -f
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Uninstall

> **Destroys the node's cluster.** The uninstall scripts and the manual cleanup delete the
> datastore, every PersistentVolume under `/var/lib/rancher/k3s/storage`, all images and the
> kubeconfig. Run them only on a node you mean to wipe, and back up first. `k3s-killall.sh` alone
> keeps the data but stops every pod on the node. Choose ONE block.

```bash
# Server (run ON the node you are wiping)
sudo /usr/local/bin/k3s-uninstall.sh
```

```bash
# Agent (run ON the agent you are wiping)
sudo /usr/local/bin/k3s-agent-uninstall.sh
```

```bash
# Manual cleanup (only if the scripts are gone)
sudo /usr/local/bin/k3s-killall.sh        # stops k3s, pods, mounts and CNI interfaces
sudo systemctl disable --now k3s k3s-agent 2>/dev/null || true
sudo rm -f /usr/local/bin/k3s
sudo rm -f /etc/systemd/system/k3s*.service
sudo rm -rf /etc/rancher /var/lib/rancher /var/lib/kubelet
sudo systemctl daemon-reload
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

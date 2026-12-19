# Uninstall & Cleanup

> Module 02 · Lesson 04 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [When to Uninstall](#when-to-uninstall)
- [Before You Uninstall](#before-you-uninstall)
- [What Each Uninstall Script Does](#what-each-uninstall-script-does)
  - [k3s-uninstall.sh (Server)](#k3s-uninstallsh-server)
  - [k3s-agent-uninstall.sh (Agent)](#k3s-agent-uninstallsh-agent)
  - [What k3s-killall.sh Does](#what-k3s-killallsh-does)
- [Uninstall a Single-Node Server](#uninstall-a-single-node-server)
- [Uninstall an Agent Node](#uninstall-an-agent-node)
- [Multi-Node Tear-Down Order](#multi-node-tear-down-order)
- [What to Remove Decision Tree](#what-to-remove-decision-tree)
- [Data Directories and What They Contain](#data-directories-and-what-they-contain)
  - [PersistentVolume Data](#persistentvolume-data)
- [Manual / Partial Cleanup](#manual--partial-cleanup)
- [Checking for Lingering Resources After Uninstall](#checking-for-lingering-resources-after-uninstall)
  - [Network Artifacts](#network-artifacts)
  - [Process Artifacts](#process-artifacts)
  - [Filesystem Artifacts](#filesystem-artifacts)
  - [User File Artifacts](#user-file-artifacts)
- [Post-Uninstall Audit](#post-uninstall-audit)
- [Reinstalling After Uninstall](#reinstalling-after-uninstall)
  - [Gotcha 1: Stale TLS Certificates](#gotcha-1-stale-tls-certificates)
  - [Gotcha 2: Stale Node Objects in Another Cluster](#gotcha-2-stale-node-objects-in-another-cluster)
  - [Gotcha 3: Token Conflicts](#gotcha-3-token-conflicts)
  - [Gotcha 4: Leftover CNI State](#gotcha-4-leftover-cni-state)
  - [Gotcha 5: CIDR Overlap on the Same Host](#gotcha-5-cidr-overlap-on-the-same-host)
  - [Clean Reinstall Checklist](#clean-reinstall-checklist)
- [Reuse the Host Safely](#reuse-the-host-safely)
- [Lab Script](#lab-script)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## When to Uninstall

> **Read this lesson; don't run its uninstall steps on your course VM.** Module 03 onward needs the cluster you built in [Lesson 01](01_single_node_quickstart.md). Every block that deletes something is marked with a warning before it. If you want to practise, use a separate throwaway VM, or reinstall with [Lesson 01](01_single_node_quickstart.md) Option A before you start Module 03.

Typical cases:

- Rebuilding a node from scratch
- Moving from single-node to HA cluster design
- Recovering from unrecoverable config drift
- Repurposing a host for non-k3s workloads
- Rotating cluster TLS certificates from scratch (nuclear option)
- Changing pod/service CIDRs (requires full reset and reinstall)

Uninstalling k3s is destructive. It removes cluster state, local images, certificates, and runtime data from the node.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Before You Uninstall

Use this quick pre-flight checklist:

```bash
# 1) Keep the manifests you deploy in Git. `kubectl get all -o yaml` is not a
#    full backup: it skips Secrets, ConfigMaps, PVCs, CRDs and more.

# 2) Save kubeconfig for later access (outside ~/.kube, so cleanup won't touch it)
#    The backup holds the token, kubeconfig and data: keep the folder owner-only
install -d -m 700 ~/k3s-backup
cp ~/.kube/config ~/k3s-backup/kubeconfig-$(date +%F-%H%M%S)

# 3) Back up the token (server nodes)
sudo cp /var/lib/rancher/k3s/server/token ~/k3s-backup/token

# 4) Back up local-path PV data — the uninstall script DELETES it
sudo cp -a /var/lib/rancher/k3s/storage ~/k3s-backup/storage 2>/dev/null || true

# 5) Confirm what node you are on
hostname

# 6) Confirm no critical workloads are running
kubectl get pods -A --field-selector=status.phase=Running
```

Then back up the datastore. Run the block that matches your cluster. **Choose ONE.**

**Default single server (SQLite).** `etcd-snapshot` doesn't work here. Stop k3s so the copy is consistent, copy the whole `db` folder, then start k3s again:

```bash
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db ~/k3s-backup/db-$(date +%F-%H%M%S)
sudo systemctl start k3s
```

**etcd (HA) only** (clusters started with `--cluster-init`). On a single SQLite node, use the block above instead:

```bash
sudo /usr/local/bin/k3s etcd-snapshot save --name pre-uninstall-$(date +%F-%H%M%S)
sudo cp -a /var/lib/rancher/k3s/server/db/snapshots ~/k3s-backup/snapshots-$(date +%F-%H%M%S)
```

If this node is part of a multi-node cluster, drain and delete nodes from the API before uninstalling binaries.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What Each Uninstall Script Does

k3s ships two uninstall scripts. Understanding what they do lets you predict the outcome and identify what manual cleanup (if any) is still needed.

### k3s-uninstall.sh (Server)

```mermaid
sequenceDiagram
    participant Admin as "Admin"
    participant Script as "k3s-uninstall.sh"
    participant Systemd as "systemd"
    participant FS as "Filesystem"
    participant Net as "Network"

    Admin->>Script: sudo /usr/local/bin/k3s-uninstall.sh
    Script->>Script: Run k3s-killall.sh
    Script->>Net: Remove CNI interfaces (cni0, flannel.1, etc.)
    Script->>Net: Flush iptables rules added by k3s
    Script->>Net: Remove IPVS / nftables rules
    Script->>Systemd: systemctl stop k3s
    Script->>Systemd: systemctl disable k3s
    Script->>FS: rm /etc/systemd/system/k3s.service
    Script->>FS: rm /etc/systemd/system/k3s.service.d/
    Script->>Systemd: systemctl daemon-reload
    Script->>FS: rm /usr/local/bin/k3s
    Script->>FS: rm /usr/local/bin/kubectl (symlink)
    Script->>FS: rm /usr/local/bin/crictl (symlink)
    Script->>FS: rm /usr/local/bin/ctr (symlink)
    Script->>FS: rm /usr/local/bin/k3s-killall.sh
    Script->>FS: rm /usr/local/bin/k3s-agent-uninstall.sh
    Script->>FS: rm -rf /etc/rancher/k3s/
    Script->>FS: rm -rf /var/lib/rancher/k3s/
    Script->>FS: rm -rf /run/k3s/
    Script-->>Admin: Uninstall complete
```

### k3s-agent-uninstall.sh (Agent)

The agent uninstall script follows the same sequence but stops the `k3s-agent` service instead of `k3s`, and removes the agent's data directory. Because agents don't run a control plane, there is no database or kubeconfig to remove.

```mermaid
sequenceDiagram
    participant Admin as "Admin"
    participant Script as "k3s-agent-uninstall.sh"
    participant Systemd as "systemd"
    participant FS as "Filesystem"

    Admin->>Script: sudo /usr/local/bin/k3s-agent-uninstall.sh
    Script->>Script: Run k3s-killall.sh (clean pods and network)
    Script->>Systemd: systemctl stop k3s-agent
    Script->>Systemd: systemctl disable k3s-agent
    Script->>FS: rm /etc/systemd/system/k3s-agent.service
    Script->>Systemd: systemctl daemon-reload
    Script->>FS: rm /usr/local/bin/k3s
    Script->>FS: rm /usr/local/bin/k3s-agent-uninstall.sh
    Script->>FS: rm -rf /etc/rancher/k3s/
    Script->>FS: rm -rf /var/lib/rancher/k3s/
    Script->>FS: rm -rf /run/k3s/
    Script-->>Admin: Agent uninstall complete
```

### What k3s-killall.sh Does

Both uninstall scripts call `k3s-killall.sh` first. This script:

1. Kills all containerd-shim processes (stopping running containers)
2. Unmounts k3s-related bind mounts and overlay filesystems
3. Removes CNI network interfaces (`cni0`, `flannel.1`, etc.)
4. Cleans up iptables/nftables rules inserted by kube-proxy and Flannel
5. Removes IPVS virtual server rules if IPVS mode was used

This is why the uninstall scripts are more thorough than simply stopping the systemd service.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstall a Single-Node Server

> **Warning: this destroys the cluster on this host, with no undo.** It deletes the datastore, certificates, images and local-path volume data. Run it only ON THE SERVER YOU MEAN TO REMOVE, after the [backups](#before-you-uninstall). Not on your course VM unless you are finished with the course or about to reinstall.

```bash
# Stops service and removes k3s server data from this host
sudo /usr/local/bin/k3s-uninstall.sh
```

The server uninstall script performs these actions:

1. Stops and disables the `k3s` service
2. Removes `k3s` binaries and helper scripts/symlinks
3. Removes systemd unit files created by installer
4. Removes `/etc/rancher/k3s/` config and cert material
5. Removes `/var/lib/rancher/k3s/` datastore/runtime/images
6. Cleans up networking artifacts where possible

> **Warning:** This operation is irreversible on the local host unless you have external backups.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstall an Agent Node

For joined worker nodes, first remove the node from the cluster. Run this **on the server** (or wherever your kubeconfig works):

```bash
# From a control-plane context
AGENT_NODE="REPLACE_ME"   # the node name from: kubectl get nodes
if [ "$AGENT_NODE" = REPLACE_ME ]; then
  echo "Set AGENT_NODE first"
else
  kubectl drain "$AGENT_NODE" --ignore-daemonsets --delete-emptydir-data
  kubectl delete node "$AGENT_NODE"
fi
```

> **Warning: run this ON THE AGENT HOST you are removing, never on a server.** On a host that also runs the k3s server, the agent uninstall script first runs `k3s-killall.sh`, which stops the server too. The guard line stops the block on a server.

```bash
# Stops service and removes k3s agent data from this host
( systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on the agent host"; exit 1; }
  sudo /usr/local/bin/k3s-agent-uninstall.sh )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Multi-Node Tear-Down Order

```mermaid
flowchart TD
    A(["Start tear-down"]) --> B["Drain all agent nodes<br/>kubectl drain each node"]
    B --> C["Delete agent node objects from API<br/>kubectl delete node"]
    C --> D["Run k3s-agent-uninstall.sh<br/>on each agent host"]
    D --> E{"HA cluster with<br/>multiple servers?"}
    E -->|"Yes"| F["Take etcd snapshot<br/>k3s etcd-snapshot save"]
    F --> G["Drain secondary server nodes<br/>kubectl drain"]
    G --> H["Delete secondary server node objects"]
    H --> I["Run k3s-uninstall.sh<br/>on secondary servers"]
    I --> J["Run k3s-uninstall.sh<br/>on the final server"]
    E -->|"No — single server"| J
    J --> K["Run post-uninstall audit<br/>on each host"]
    K --> L(["All hosts clean"])

    style L fill:#22c55e,color:#fff
```

Recommended order in HA clusters:

- Snapshot etcd first (data protection)
- Remove agents first (avoids workload disruption)
- Remove non-final servers next (reduces quorum disruption)
- Remove final server last (keeps control plane available longest)

> **Warning: this tears down every node of the cluster, with no undo.** The node names below (`agent-01`, `server-02`) are examples: run each step by hand with your own names rather than pasting the block.

```text
# Step 1: List all nodes to understand the topology
kubectl get nodes -o wide

# Step 2: For each agent node
kubectl drain agent-01 --ignore-daemonsets --delete-emptydir-data
kubectl delete node agent-01
ssh user@agent-01 sudo /usr/local/bin/k3s-agent-uninstall.sh

# Step 3: For each non-primary server (HA only)
kubectl drain server-02 --ignore-daemonsets --delete-emptydir-data
kubectl delete node server-02
ssh user@server-02 sudo /usr/local/bin/k3s-uninstall.sh

# Step 4: Final server
sudo /usr/local/bin/k3s-uninstall.sh
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What to Remove Decision Tree

```mermaid
flowchart TD
    START(["What do you want to remove?"]) --> Q1{"Uninstall type?"}

    Q1 -->|"Server node only"| SERVER["Run k3s-uninstall.sh<br/>Removes: binaries, service,<br/>config, data, certs, DB"]
    Q1 -->|"Agent node only"| AGENT["Drain + delete node first<br/>Then run k3s-agent-uninstall.sh<br/>Removes: binaries, service,<br/>agent data, images"]
    Q1 -->|"Everything including<br/>user files"| ALL["Run uninstall script<br/>PLUS:<br/>rm ~/.kube/config<br/>Remove KUBECONFIG from .bashrc"]
    Q1 -->|"Manual cleanup<br/>(scripts missing)"| MANUAL["See Manual Cleanup section<br/>Stop services → remove files<br/>Clean network artifacts"]

    SERVER --> AUDIT["Run post-uninstall audit"]
    AGENT --> AUDIT
    ALL --> AUDIT
    MANUAL --> AUDIT
    AUDIT --> DONE(["Host clean"])

    style DONE fill:#22c55e,color:#fff
    style MANUAL fill:#f59e0b,color:#fff
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Data Directories and What They Contain

Understanding what is in each directory helps you decide what to preserve before uninstalling.

| Path | Contents | Safe to Delete? |
|------|----------|----------------|
| `/var/lib/rancher/k3s/server/db/` | SQLite database (cluster state) | Yes, after backup or if discarding cluster |
| `/var/lib/rancher/k3s/server/db/snapshots/` | etcd snapshot files | Save externally before deleting |
| `/var/lib/rancher/k3s/server/tls/` | Cluster CA, server, and client certificates | Yes — regenerated on reinstall |
| `/var/lib/rancher/k3s/server/manifests/` | Auto-applied YAML manifests for built-in components | Yes — reinstated by k3s on reinstall |
| `/var/lib/rancher/k3s/server/token` | Server token file | Sensitive — delete or rotate |
| `/var/lib/rancher/k3s/agent/images/` | Pre-loaded container image tarballs (air-gap) | Save if reusing for reinstall |
| `/var/lib/rancher/k3s/agent/containerd/` | containerd state, image layers, metadata | Large — safe to delete; images will re-pull |
| `/var/lib/rancher/k3s/agent/pods/` | Running pod data (volumes, etc.) | Delete after draining |
| `/etc/rancher/k3s/k3s.yaml` | Kubeconfig for cluster access | Save before deleting |
| `/etc/rancher/k3s/config.yaml` | k3s server configuration | Save before deleting if reusing config |
| `/etc/rancher/k3s/registries.yaml` | Registry mirror/auth configuration | Save before deleting if reusing |
| `/run/k3s/` | Runtime sockets and state (tmpfs) | Auto-cleaned on reboot |

### PersistentVolume Data

Data in PersistentVolumes provisioned by `local-path-provisioner` is stored under:

```
/var/lib/rancher/k3s/storage/pvc-<uid>_<namespace>_<pvc-name>/
```

> **Warning:** This data **is deleted** by the uninstall scripts. `k3s-uninstall.sh` and `k3s-agent-uninstall.sh` run `rm -rf /var/lib/rancher/k3s`, and `storage/` is inside it. Copy it off **before** you uninstall.

```bash
# List all local PV backing directories
sudo ls /var/lib/rancher/k3s/storage/

# Copy a specific PV's data before uninstall
PV_DIR="REPLACE_ME"   # a directory name from the list above, e.g. pvc-1234..._default_my-data
if [ "$PV_DIR" = REPLACE_ME ]; then
  echo "Set PV_DIR first"
else
  sudo mkdir -p /backup
  sudo cp -a "/var/lib/rancher/k3s/storage/${PV_DIR}/" /backup/
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Manual / Partial Cleanup

Use this when uninstall scripts are missing or failed mid-way.

> **Warning: this deletes all k3s state, config and volume data on this host, with no undo.** Run it only on a host you are removing k3s from, after the [backups](#before-you-uninstall).

```bash
# Stop services
sudo systemctl stop k3s k3s-agent 2>/dev/null || true
sudo systemctl disable k3s k3s-agent 2>/dev/null || true

# Remove unit files
sudo rm -f /etc/systemd/system/k3s.service
sudo rm -f /etc/systemd/system/k3s-agent.service
sudo rm -f /etc/systemd/system/multi-user.target.wants/k3s.service
sudo rm -f /etc/systemd/system/multi-user.target.wants/k3s-agent.service
sudo systemctl daemon-reload

# Run network/process cleanup helper if present
if [ -x /usr/local/bin/k3s-killall.sh ]; then
  sudo /usr/local/bin/k3s-killall.sh
fi

# Remove binaries/scripts
sudo rm -f /usr/local/bin/k3s
sudo rm -f /usr/local/bin/k3s-killall.sh
sudo rm -f /usr/local/bin/k3s-uninstall.sh
sudo rm -f /usr/local/bin/k3s-agent-uninstall.sh

# Remove symlinks created by k3s installer (if they exist)
sudo rm -f /usr/local/bin/kubectl /usr/local/bin/crictl /usr/local/bin/ctr

# Remove k3s state and config
sudo rm -rf /etc/rancher/k3s
sudo rm -rf /var/lib/rancher/k3s
sudo rm -rf /run/k3s

# --- Local user file cleanup (run as the invoking user, not root) ---

# Remove the kubeconfig copy (your pre-flight backups in ~/k3s-backup are kept;
# don't glob-delete ~/.kube: it may hold configs for other clusters)
rm -f ~/.kube/config

# Remove KUBECONFIG export lines from shell profiles
sed -i '/export KUBECONFIG.*\.kube/d' ~/.bashrc ~/.bash_profile 2>/dev/null || true

# If other users on this host also copied the kubeconfig, clean those too:
# sudo rm -f /home/<other-user>/.kube/config
```

> **Note:** Removing `/usr/local/bin/kubectl` is safe only if that file came from k3s installer symlinks. If you installed `kubectl` separately, reinstall it after cleanup.
>
> **Note:** The `sed` command removes lines matching `export KUBECONFIG=.../.kube` from `~/.bashrc` and `~/.bash_profile`. If you used a different path or variable name, remove those lines manually.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checking for Lingering Resources After Uninstall

After running the uninstall script, use these commands to confirm the host is fully clean. Lingering resources can cause problems if you reinstall k3s or reuse the host for other purposes.

### Network Artifacts

Network artifacts left behind are the most common source of problems on reinstall:

```bash
# Check for leftover CNI network interfaces
ip link show | grep -E 'cni0|flannel|vxlan|kube'
# Expected: no output

# Check for leftover iptables rules (may be extensive on a busy cluster)
sudo iptables -L -n | grep -E 'cni|flannel|KUBE|10\.42\.|10\.43\.'
# Expected: no output (or very few rules from other tools)

sudo iptables -t nat -L -n | grep -E 'cni|KUBE|10\.42\.|10\.43\.'
# Expected: no output

# Check for leftover routes
ip route show | grep -E '10\.42\.|10\.43\.'
# Expected: no output

# Check for leftover IPVS rules (if kube-proxy used IPVS mode)
sudo ipvsadm -L 2>/dev/null | grep -v 'IP Virtual'
# Expected: empty table
```

### Process Artifacts

```bash
# Check for running k3s or containerd processes
ps aux | grep -E '[k]3s|[c]ontainerd.*k3s|[k]ubelet|[f]lannel'
# Expected: no output

# Check for listening sockets on k3s ports
sudo ss -tlnp | grep -E '6443|2379|2380|10250|10251|10252'
# Expected: no output
```

### Filesystem Artifacts

```bash
# Check main data directories
ls /etc/rancher/k3s 2>/dev/null && echo "WARN: /etc/rancher/k3s still exists"
ls /var/lib/rancher/k3s 2>/dev/null && echo "WARN: /var/lib/rancher/k3s still exists"
ls /run/k3s 2>/dev/null && echo "WARN: /run/k3s still exists"

# Check for leftover binary
which k3s 2>/dev/null && echo "WARN: k3s binary still in PATH"
ls /usr/local/bin/k3s 2>/dev/null && echo "WARN: /usr/local/bin/k3s still exists"

# Check for leftover systemd unit
ls /etc/systemd/system/k3s*.service 2>/dev/null && echo "WARN: k3s systemd units still exist"

# Check for stale mounts related to k3s
mount | grep -E 'rancher|kubelet|k3s'
# Expected: no output
```

### User File Artifacts

```bash
# Stale kubeconfig copy
ls -l ~/.kube/config 2>/dev/null && echo "WARN: ~/.kube/config still exists" || echo "OK: no kubeconfig copy"

# Stale kubeconfig backups
ls ~/.kube/config.backup.* 2>/dev/null && echo "WARN: kubeconfig backups present" || true

# Stale KUBECONFIG export in shell profiles
grep -s 'KUBECONFIG' ~/.bashrc ~/.bash_profile && echo "WARN: KUBECONFIG still exported in shell profile" || echo "OK: no KUBECONFIG export found"
```

If artifacts remain, rerun the relevant cleanup commands from the Manual Cleanup section.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Post-Uninstall Audit

Use this consolidated checklist to verify the host is clean:

```bash
# Services should be absent or inactive
systemctl status k3s 2>/dev/null || true
systemctl status k3s-agent 2>/dev/null || true

# No running k3s processes
ps aux | grep -E '[k]3s|[c]ontainerd.*k3s' || true

# No leftover state paths
ls -ld /etc/rancher/k3s /var/lib/rancher/k3s /run/k3s 2>/dev/null || true

# No common CNI interfaces
ip link show cni0 2>/dev/null || true
ip link show flannel.1 2>/dev/null || true

# --- Local user file audit ---

# Stale kubeconfig copy
ls -l ~/.kube/config 2>/dev/null && echo "WARN: ~/.kube/config still exists" || echo "OK: no kubeconfig copy"

# Stale kubeconfig backups
ls ~/.kube/config.backup.* 2>/dev/null && echo "WARN: kubeconfig backups present" || true

# Stale KUBECONFIG export in shell profiles
grep -s 'KUBECONFIG' ~/.bashrc ~/.bash_profile && echo "WARN: KUBECONFIG still exported in shell profile" || echo "OK: no KUBECONFIG export found"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Reinstalling After Uninstall

Reinstalling k3s on a host that previously ran k3s is safe if the uninstall was clean. However, there are several gotchas that can cause a confusing failed reinstall.

### Gotcha 1: Stale TLS Certificates

k3s keeps its CA and certificates in `/var/lib/rancher/k3s/server/tls/`. If that folder survives a partial uninstall, the reinstalled server reuses the old CA, and old configs in `/etc/rancher/k3s/` (such as an old `k3s.yaml`) can confuse you. Always verify both are gone:

```bash
# Must be absent before reinstall
sudo ls /var/lib/rancher/k3s/server/tls/ /etc/rancher/k3s/
# Expected: No such file or directory (for both)
```

### Gotcha 2: Stale Node Objects in Another Cluster

If the host was an agent in a cluster that still exists (you're just replacing the node), the old node object might still be in the API server. When the new agent connects, it may conflict.

```bash
# From the control plane — check for stale node
kubectl get nodes

# Delete if present
( OLD_NODE=REPLACE_ME   # the stale node's name from the list above
  [ "$OLD_NODE" != REPLACE_ME ] || { echo "Skipped: set OLD_NODE first"; exit 0; }
  kubectl delete node "$OLD_NODE" --ignore-not-found )
```

### Gotcha 3: Token Conflicts

If you reinstall k3s on a server with a new token but try to rejoin agents that were configured with the old token, they will fail to join with authentication errors. Solutions:

1. Use the same token for the new cluster (if token was preserved)
2. Update agent configuration with the new token and re-install agents
3. Use `k3s token generate` to document the expected token format

### Gotcha 4: Leftover CNI State

If network interfaces were not cleaned up before reinstall, Flannel may fail to initialize. Before reinstalling, verify:

```bash
# No cni0 interface
ip link show cni0 2>/dev/null
# No flannel.1 interface
ip link show flannel.1 2>/dev/null
# If either exists, remove manually:
sudo ip link delete cni0 2>/dev/null
sudo ip link delete flannel.1 2>/dev/null
```

### Gotcha 5: CIDR Overlap on the Same Host

If you reinstall with different CIDRs (e.g., changing from `10.42.0.0/16` to `172.16.0.0/16`), old iptables rules may route traffic incorrectly. Always flush the old rules or reboot before reinstalling with different CIDRs.

### Clean Reinstall Checklist

```bash
# 1. Verify clean state
sudo ls /etc/rancher/k3s     # must not exist
sudo ls /var/lib/rancher/k3s # must not exist
ip link show cni0      # must not exist
ip link show flannel.1 # must not exist

# 2. Verify kernel requirements
uname -r              # 4.15+
stat -fc %T /sys/fs/cgroup/  # must print cgroup2fs (k3s v1.35+ needs cgroup v2)
```

Then reinstall in its own step, after checking the [firewall rules](01_single_node_quickstart.md#firewall-and-kernel-modules-before-the-first-install) are still in place. The guard stops it if k3s is still installed:

```bash
# 3. Reinstall
( [ ! -e /usr/local/bin/k3s ] || { echo "k3s is still installed: uninstall first"; exit 1; }
  # The uninstaller deleted /etc/rancher/k3s, so ask for SELinux support again
  SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
  curl -sfL https://get.k3s.io | sh -s - "${SELINUX[@]}" )

# 4. The new cluster has a new CA: copy its kubeconfig, then wait for the node
mkdir -p ~/.kube
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
timeout 180 sh -c 'until kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready node --all --timeout=180s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Reuse the Host Safely

If you plan to install k3s again on the same host:

- Confirm previous data paths are removed (`/var/lib/rancher/k3s`, `/etc/rancher/k3s`)
- Confirm no stale node object remains in old clusters
- Confirm the host has required CPU/RAM/disk for the new role (server vs agent)
- Re-check swap policy and confirm cgroup v2 (required by k3s v1.35+) before reinstall

If you are repurposing the host for non-k3s tasks:

- Remove leftover kubeconfig files and shell exports
- Remove any firewall rules added specifically for k3s API access
- Reboot once to clear any lingering transient network state

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab Script

Use the companion script to automate uninstall and cleanup with safety checks. It lives in this course's repository, so get a copy first:

```bash
sudo dnf install -y git        # Ubuntu/Debian: sudo apt-get install -y git
[ -d ~/course_k3s ] || git clone https://github.com/UncleJS/course_k3s.git ~/course_k3s
cd ~/course_k3s/02_installation
```

> **Warning: the script uninstalls k3s from this host, with no undo.** The lines below are **alternatives, not a sequence: run ONE**, by typing it, not pasting. The script asks for confirmation unless you pass `--force`; a pasted block would feed the next line to that prompt.

| Goal | Command (choose ONE) |
|------|----------------------|
| Run with a confirmation prompt (recommended) | `sudo ./labs/uninstall.sh` |
| Run without a prompt | `sudo ./labs/uninstall.sh --force` |
| Force the server mode | `sudo ./labs/uninstall.sh --mode server` |
| Force the agent mode | `sudo ./labs/uninstall.sh --mode agent` |
| Manual cleanup mode | `sudo ./labs/uninstall.sh --mode manual` |

Script path: `02_installation/labs/uninstall.sh`

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Uninstalling before draining | Workloads terminate abruptly | Drain and delete nodes first in multi-node clusters |
| Stale node objects remain | Old node still appears in `kubectl get nodes` | Delete node object manually from control plane |
| Leftover CNI interfaces | Networking oddities after reinstall | Run `k3s-killall.sh` (if present) and remove interfaces |
| Removing wrong kubectl binary | `kubectl` missing for other clusters | Reinstall standalone kubectl after cleanup |
| No backup before uninstall | Permanent data loss | Snapshot etcd (or copy the SQLite `db/` folder) and keep manifests in Git first |
| Stale iptables rules | New flannel can't set up routing | Flush iptables or reboot before reinstalling |
| PV data lost silently | Application data gone after reinstall | The uninstall script deletes `/var/lib/rancher/k3s/storage/`; copy it off before uninstall |
| Token forgotten | New agents can't join after reinstall | Always save the cluster token before uninstall |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s Uninstall Docs](https://docs.k3s.io/installation/uninstall)
- [k3s Backup & Restore](https://docs.k3s.io/datastore/backup-restore)
- [k3s CLI Reference](https://docs.k3s.io/cli)
- [Velero — Cluster Backup and Migration](https://velero.io)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

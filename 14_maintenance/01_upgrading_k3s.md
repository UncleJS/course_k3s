# Upgrading k3s
> Module 14 · Lesson 01 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Understanding k3s Version Strings](#understanding-k3s-version-strings)
   - [What the `+k3s1` suffix means](#what-the-k3s1-suffix-means)
   - [Version format in different contexts](#version-format-in-different-contexts)
2. [k3s Versioning and Release Channels](#k3s-versioning-and-release-channels)
   - [Release Channels](#release-channels)
   - [Checking the Current Channel](#checking-the-current-channel)
   - [Release Cadence](#release-cadence)
3. [Pre-Upgrade Checklist](#pre-upgrade-checklist)
   - [Checklist summary](#checklist-summary)
4. [Upgrade Strategy — Decision Tree](#upgrade-strategy--decision-tree)
5. [Manual Upgrade — Single Node](#manual-upgrade--single-node)
   - [Plan for downtime](#plan-for-downtime)
   - [Procedure](#procedure)
   - [Expected output after upgrade](#expected-output-after-upgrade)
6. [Manual Upgrade — HA Cluster](#manual-upgrade--ha-cluster)
   - [Upgrading a Server Node](#upgrading-a-server-node)
   - [Upgrading an Agent Node](#upgrading-an-agent-node)
7. [Automated Upgrade with System Upgrade Controller](#automated-upgrade-with-system-upgrade-controller)
   - [Installing the System Upgrade Controller](#installing-the-system-upgrade-controller)
   - [How SUC Works](#how-suc-works)
8. [The Plan CRD](#the-plan-crd)
   - [Server Plan](#server-plan)
   - [Agent Plan](#agent-plan)
   - [Applying the Plans](#applying-the-plans)
   - [Upgrading to Latest Stable Automatically](#upgrading-to-latest-stable-automatically)
9. [Upgrade Rollback](#upgrade-rollback)
   - [When to use each rollback option](#when-to-use-each-rollback-option)
   - [Option A — Reinstall Previous Binary](#option-a--reinstall-previous-binary)
   - [Option B — Restore the Datastore Backup](#option-b--restore-the-datastore-backup)
   - [Downgrade considerations](#downgrade-considerations)
10. [Upgrading Bundled Components](#upgrading-bundled-components)
   - [Bundled components and their update behaviour](#bundled-components-and-their-update-behaviour)
   - [When bundled components do NOT automatically update](#when-bundled-components-do-not-automatically-update)
   - [Manually updating Traefik after a k3s upgrade](#manually-updating-traefik-after-a-k3s-upgrade)
   - [Checking component health post-upgrade](#checking-component-health-post-upgrade)
11. [Upgrade Best Practices](#upgrade-best-practices)
12. [Version Compatibility Matrix](#version-compatibility-matrix)
   - [k3s and Kubernetes Version Relationship](#k3s-and-kubernetes-version-relationship)
   - [Helm Chart Compatibility](#helm-chart-compatibility)
   - [API Removal Warning](#api-removal-warning)
13. [Further Reading](#further-reading)

---

## Understanding k3s Version Strings

k3s version strings encode both the upstream Kubernetes version and the k3s-specific patch revision. Understanding them prevents confusion when reading release notes or specifying target versions.

```mermaid
flowchart LR
    V["v1.36.7+k3s1"] --> MAJ["1: Kubernetes major version (always 1 currently)"]
    V --> MIN["36: Kubernetes minor version"]
    V --> PAT["7: Kubernetes patch version"]
    V --> REV["k3s1: k3s patch revision (increments with k3s-specific fixes)"]
```

### What the `+k3s1` suffix means

The `+k3s1` (or `+k3s2`, `+k3s3`, etc.) suffix indicates:
- The k3s-specific patch number on top of the upstream Kubernetes release
- Changes that are specific to k3s — packaging, bundled component versions, configuration defaults
- The underlying Kubernetes code is identical to the upstream release of the same major.minor.patch version

For example:
- `v1.36.7+k3s1` — first k3s release on top of Kubernetes 1.36.7
- `v1.36.7+k3s2` — a second k3s release that fixes a k3s-specific bug, same Kubernetes 1.36.7

When a `+k3s2` release exists, prefer it over `+k3s1` as it contains k3s-specific bug fixes.

### Version format in different contexts

```bash
# k3s binary version
k3s --version
# k3s version v1.36.7+k3s1 (HEAD)
# go version go1.26.0 linux/amd64

# Kubernetes node version (kubelet reports this)
kubectl get node -o wide
# VERSION: v1.36.7+k3s1

# API server version
kubectl version
# Server Version: v1.36.7+k3s1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## k3s Versioning and Release Channels

k3s follows the upstream Kubernetes versioning scheme with an additional k3s patch suffix:

### Release Channels

| Channel | Description | Use Case |
|---|---|---|
| `stable` | Latest stable release, updated periodically | Production |
| `latest` | Most recent release including pre-releases | Testing / CI |
| `v1.37` | Tracks the latest patch of a specific minor (currently v1.37.3+k3s1) | Pinned production |
| `v1.36` | Previous minor — still supported | Long-term stability |
| `v1.35`, `v1.34` | Older supported minors | Staged upgrades toward v1.37 |

> As of 2026-12-04 the `stable` and `latest` channels both resolve to v1.37.3+k3s1. Minors v1.33 and older are end of life. Check the live values with `curl -sL https://update.k3s.io/v1-release/channels | jq '.data[] | {name, latest}'`.

### Checking the Current Channel

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
# What version is running?
k3s --version

# What version is the API server running?
kubectl version

# What version is available on the stable channel?
curl -sL https://update.k3s.io/v1-release/channels | jq -r '.data[] | select(.id=="stable") | .latest'
```

### Release Cadence

- Kubernetes releases a new **minor** version every ~4 months
- k3s typically follows within days of the upstream release
- Each minor version receives patch releases for ~14 months (N-2 minor version support)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pre-Upgrade Checklist

Never begin a k3s upgrade without completing this checklist. A failed upgrade on a cluster without a recent backup can be catastrophic.

```bash
# 1. Check current cluster version and node health
kubectl get nodes -o wide
kubectl get nodes   # all nodes should be Ready

# 2. Check for unhealthy pods — fix before upgrading
kubectl get pods -A | grep -Ev 'Running|Completed|Succeeded'

# 3. Back up the datastore (ALWAYS before upgrading)
# Default single-node install (SQLite, the course cluster): stop k3s, copy the
# db directory and the token, then start k3s again
# (see Module 13, Lesson 01 "SQLite Backup for Single-Node Clusters")
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo cp /var/lib/rancher/k3s/server/token /root/k3s-token-pre-upgrade
# cred/: node credentials, plus the secrets-encryption key once Module 09 turned it on
sudo cp -a /var/lib/rancher/k3s/server/cred "/root/k3s-cred-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo systemctl start k3s
sudo sh -c 'ls -ld /root/k3s-db-pre-upgrade-*'   # root expands the glob: /root is root-only
# etcd (HA) only, or a server started with --cluster-init: take a snapshot instead
# (sudo needs the full path: secure_path leaves out /usr/local/bin)
#   sudo /usr/local/bin/k3s etcd-snapshot save --name "pre-upgrade-$(date +%Y%m%d-%H%M%S)"
#   sudo ls -lh /var/lib/rancher/k3s/server/db/snapshots/

# 4. Check disk space — upgrades need room for new binaries + snapshot
df -h /var/lib/rancher/k3s /usr/local/bin

# 5. Review release notes for the target version
# https://github.com/k3s-io/k3s/releases/tag/v1.37.3%2Bk3s1

# 6. Check for deprecated API versions in use
# Install pluto (pinned; find newer versions at https://github.com/FairwindsOps/pluto/releases):
# curl -fsSL https://github.com/FairwindsOps/pluto/releases/download/v5.24.6/pluto_5.24.6_linux_amd64.tar.gz | tar -xz pluto
# ./pluto detect-all-in-cluster --target-versions k8s=v1.37.0

# 7. Check Helm chart compatibility for in-cluster services
helm list -A
# Review each chart's kubeVersion constraint before upgrading

# 8. Notify your team and open a change ticket
# Define your rollback plan before proceeding
```

### Checklist summary

- [ ] All nodes are `Ready`
- [ ] No pods in `Error`, `CrashLoopBackOff`, or `Pending` state
- [ ] etcd snapshot (or SQLite copy) taken and verified
- [ ] Disk space confirmed adequate
- [ ] Release notes reviewed for breaking changes
- [ ] Deprecated API usage checked with pluto or similar
- [ ] Helm chart `kubeVersion` constraints verified
- [ ] Team notified, rollback plan documented

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrade Strategy — Decision Tree

```mermaid
flowchart TD
    START(["Plan your upgrade"]) --> Q1{"Cluster topology?"}

    Q1 -->|"Single node"| SINGLE["In-place upgrade<br/>binary replacement + restart"]
    Q1 -->|"HA cluster (3+ servers)"| HA["Rolling upgrade<br/>one node at a time"]

    SINGLE --> Q2{"Automate or manual?"}
    HA --> Q3{"Automate or manual?"}

    Q2 -->|"Manual"| MAN_SINGLE["Manual single-node procedure<br/>drain → install → verify"]
    Q2 -->|"Automated"| SUC_SINGLE["System Upgrade Controller<br/>Plan with concurrency: 1"]

    Q3 -->|"Manual"| MAN_HA["Manual HA procedure<br/>servers first one at a time<br/>then agents"]
    Q3 -->|"Automated"| SUC_HA["System Upgrade Controller<br/>server Plan + agent Plan<br/>with prepare dependency"]

    MAN_SINGLE --> SNAP["Back up first<br/>etcd snapshot or SQLite copy"]
    MAN_HA --> SNAP
    SUC_SINGLE --> SNAP
    SUC_HA --> SNAP

    SNAP --> MINOR{"Skipping minor versions?"}
    MINOR -->|"Yes (e.g. 1.34 to 1.37)"| SEQUENTIAL["Upgrade one minor at a time<br/>1.34→1.35→1.36→1.37"]
    MINOR -->|"No (patch only)"| PROCEED["Proceed with upgrade"]
    SEQUENTIAL --> PROCEED
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Manual Upgrade — Single Node

A single-node k3s cluster (one server, no external agents) is the simplest upgrade scenario. Because there is only one node, there is no rolling upgrade — the node goes down briefly during the service restart.

### Plan for downtime

On a single-node cluster, upgrading means the API server and workloads will be unavailable for 30–90 seconds while k3s restarts. Plan this with your users.

### Procedure

> **On the course node this upgrade is a no-op.** Module 02 installed v1.37.3+k3s1, which is already the newest release (see the channel note above). Running the procedure with `TARGET_VERSION="v1.37.3+k3s1"` still teaches the steps: the backup is taken, the installer re-downloads the same binary, rewrites the unit and restarts k3s, and the checks pass. Nothing changes version. To see a real version change, install an older patch on a spare VM first (for example `INSTALL_K3S_VERSION="v1.36.7+k3s1"`), then run this procedure there. Don't downgrade the course node to try it.

```bash
# Target version to upgrade to
TARGET_VERSION="v1.37.3+k3s1"

# Step 1: Verify current state
kubectl get nodes
k3s --version

# Step 2: Back up the datastore
# A default single-node install uses SQLite: copy the db directory
# (etcd-snapshot only works with embedded etcd)
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo cp /var/lib/rancher/k3s/server/token /root/k3s-token-pre-upgrade
# cred/: node credentials, plus the secrets-encryption key once Module 09 turned it on
sudo cp -a /var/lib/rancher/k3s/server/cred "/root/k3s-cred-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo systemctl start k3s
# If this server runs embedded etcd (--cluster-init), use a snapshot instead:
# sudo /usr/local/bin/k3s etcd-snapshot save --name "pre-upgrade-$(date +%Y%m%d-%H%M%S)"

# Step 3: Run the k3s installer with the target version
# The installer downloads the new binary and restarts the service.
# It also rewrites the systemd unit and its env file from what you pass NOW:
# repeat every env var (K3S_*) and flag you used at install time.
# Settings kept in /etc/rancher/k3s/config.yaml are not touched.
curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION="${TARGET_VERSION}" sh -s - server
# Example with install-time flags: ... sh -s - server --disable traefik --tls-san my.host

# Step 4: Verify the upgrade
k3s --version
kubectl get nodes
# Expected: VERSION column now shows the new version

# Step 5: Check all pods recovered
kubectl get pods -A | grep -Ev 'Running|Completed'
# Expected: empty output (all pods running)

# Step 6: Verify core services
kubectl get pods -n kube-system
```

### Expected output after upgrade

```
NAME                      STATUS   ROLES                  AGE   VERSION
my-single-node            Ready    control-plane          10d   v1.37.3+k3s1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Manual Upgrade — HA Cluster

Rolling upgrade of a multi-node HA cluster requires care to maintain etcd quorum and workload availability throughout the process.

> **Multi-node HA clusters only.** The course cluster is a single node: use [Manual Upgrade — Single Node](#manual-upgrade--single-node) instead. Names like `server-1` and `agent-1` below are examples; set them to your own node names.

**Critical rule:** Always upgrade **server nodes first**, then **agent nodes**. Never upgrade agents before servers.

**Critical rule:** Upgrade **one server node at a time**. A 3-node etcd cluster can tolerate only 1 node being unavailable while maintaining quorum.

```mermaid
sequenceDiagram
    actor Op as Operator
    participant S1 as "Server Node 1"
    participant S2 as "Server Node 2"
    participant S3 as "Server Node 3"
    participant A1 as "Agent Node 1"
    participant A2 as "Agent Node 2"

    Op->>S1: etcd snapshot (backup)
    Op->>S1: kubectl drain server-1
    Op->>S1: install k3s TARGET_VERSION
    Op->>S1: systemctl restart k3s
    Op->>S1: kubectl uncordon server-1
    Note over S1: Server 1 upgraded ✓<br/>verify Ready before continuing

    Op->>S2: kubectl drain server-2
    Op->>S2: install k3s TARGET_VERSION
    Op->>S2: systemctl restart k3s
    Op->>S2: kubectl uncordon server-2
    Note over S2: Server 2 upgraded ✓

    Op->>S3: kubectl drain server-3
    Op->>S3: install k3s TARGET_VERSION
    Op->>S3: systemctl restart k3s
    Op->>S3: kubectl uncordon server-3
    Note over S3: Server 3 upgraded ✓<br/>all servers done

    Op->>A1: kubectl drain agent-1
    Op->>A1: install k3s-agent TARGET_VERSION
    Op->>A1: systemctl restart k3s-agent
    Op->>A1: kubectl uncordon agent-1
    Note over A1: Agent 1 upgraded ✓

    Op->>A2: kubectl drain agent-2
    Op->>A2: repeat for all agents
    Note over A2: Agent 2 upgraded ✓
```

### Upgrading a Server Node

```bash
TARGET_VERSION="v1.37.3+k3s1"
NODE="REPLACE_ME"   # this server's node name, from `kubectl get nodes` (e.g. server-1)

# Run this whole block ON the server node being upgraded
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
else
  # 1. Drain the node (reschedule its pods to other nodes); stop if it fails
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --timeout=180s &&

  # 2. Run the installer with the target version on this node.
  # Repeat the env vars and flags used at install time (the installer rewrites
  # the unit and env file); settings in /etc/rancher/k3s/config.yaml are kept.
  # The installer updates the binary and restarts the service automatically.
  curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION="${TARGET_VERSION}" sh -s - server &&

  # 3. Wait for the node to rejoin
  kubectl wait --for=condition=Ready node/"${NODE}" --timeout=120s

  # 4. Verify the upgraded version
  kubectl get node "${NODE}" -o jsonpath='{.status.nodeInfo.kubeletVersion}'; echo
  # Expected: v1.37.3+k3s1

  # 5. Uncordon the node
  kubectl uncordon "${NODE}"

  # 6. WAIT for all nodes to be Ready before upgrading the next one
  kubectl wait --for=condition=Ready nodes --all --timeout=300s
fi
```

### Upgrading an Agent Node

```bash
TARGET_VERSION="v1.37.3+k3s1"
NODE="REPLACE_ME"   # the agent's node name, from `kubectl get nodes`

# 1. Drain the agent
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
else
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --timeout=180s
fi
```

Step 2 runs **ON the agent node**, not on the server. Pass `K3S_URL` and `K3S_TOKEN` again: the installer rewrites `/etc/systemd/system/k3s-agent.service.env` from the current environment, and sudo does not keep your shell's variables. Without them the agent will not start. Skip them only if server and token are in `config.yaml`. Read the token on a server with `sudo cat /var/lib/rancher/k3s/server/node-token`.

```bash
# 2. ON THE AGENT NODE: run the agent installer
( TARGET_VERSION="v1.37.3+k3s1"
  SERVER_IP="REPLACE_ME"      # IP of a server node
  NODE_TOKEN="REPLACE_ME"     # contents of /var/lib/rancher/k3s/server/node-token
  [ "$SERVER_IP" != REPLACE_ME ] && [ "$NODE_TOKEN" != REPLACE_ME ] || { echo "set SERVER_IP and NODE_TOKEN first"; exit 1; }
  ! systemctl is-active --quiet k3s || { echo "wrong host: this is a server node"; exit 1; }
  curl -sfL https://get.k3s.io | \
    sudo INSTALL_K3S_VERSION="${TARGET_VERSION}" \
    K3S_URL="https://${SERVER_IP}:6443" \
    K3S_TOKEN="${NODE_TOKEN}" \
    sh -s - agent )
```

Back on the server (or your workstation), verify and uncordon:

```bash
# 3. Verify and uncordon
NODE="REPLACE_ME"   # the agent's node name, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
else
  kubectl wait --for=condition=Ready node/"${NODE}" --timeout=120s && kubectl uncordon "${NODE}"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Automated Upgrade with System Upgrade Controller

The **System Upgrade Controller (SUC)** is a Kubernetes-native upgrade operator built and maintained by Rancher/SUSE. It reads `Plan` CRs and automatically upgrades k3s nodes without manual SSH.

```mermaid
graph LR
    subgraph "System Upgrade Controller Architecture"
        PLAN["Plan CRD<br/>version: v1.37.3+k3s1<br/>selector: control-plane nodes<br/>concurrency: 1"] --> CTRL["System Upgrade<br/>Controller Pod"]
        CTRL --> WATCH["Watches nodes<br/>matching selector"]
        WATCH --> JOB["Creates upgrade Job<br/>on each matching node"]
        JOB --> DRAIN["Drain node<br/>(if configured)"]
        DRAIN --> IMG["Run rancher/k3s-upgrade<br/>container"]
        IMG --> COPY["Copy new k3s binary<br/>to /usr/local/bin/k3s"]
        COPY --> RESTART["Restart k3s service<br/>via host PID namespace"]
        RESTART --> UNCORDON["Uncordon node"]
        UNCORDON --> NEXT["Process next node<br/>(respects concurrency)"]
    end
```

### Installing the System Upgrade Controller

```bash
# Apply the Plan CRD and the SUC manifest (pinned to v0.21.1;
# newer releases: https://github.com/rancher/system-upgrade-controller/releases)
kubectl apply -f \
  https://github.com/rancher/system-upgrade-controller/releases/download/v0.21.1/crd.yaml
kubectl apply -f \
  https://github.com/rancher/system-upgrade-controller/releases/download/v0.21.1/system-upgrade-controller.yaml

# Verify
kubectl get pods -n system-upgrade
# NAME                                   READY   STATUS    RESTARTS   AGE
# system-upgrade-controller-xxxx-yyyy    1/1     Running   0          30s
```

### How SUC Works

```mermaid
flowchart TD
    PLAN["Plan CR<br/>upgrade k3s servers to v1.37.3+k3s1"] --> SUC["System Upgrade Controller"]
    SUC --> Q{"Node matches<br/>Plan selector?"}
    Q -->|"Yes"| J["Create upgrade Job<br/>for that node"]
    J --> DRAIN["Drain or cordon node<br/>(if drain: or cordon: is set)"]
    DRAIN --> UPGRADE["Run upgrade container<br/>with target version"]
    UPGRADE --> RESTART["Restart k3s service"]
    RESTART --> UNCORDON["Uncordon node"]
    UNCORDON --> NEXT["Next node in queue"]
    Q -->|"No"| SKIP["Skip node"]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The Plan CRD

A `Plan` is a CRD (Custom Resource Definition) that describes what to upgrade, to what version, and on which nodes.

### Server Plan

```yaml
# upgrade-plan-server.yaml
apiVersion: upgrade.cattle.io/v1
kind: Plan
metadata:
  name: k3s-server-upgrade
  namespace: system-upgrade
spec:
  # Service account created by the SUC manifest; the upgrade Job needs its
  # RBAC to drain/cordon the node
  serviceAccountName: system-upgrade

  # Target k3s version — change this to your desired version
  version: v1.37.3+k3s1

  # How many nodes to upgrade at the same time
  # For servers: ALWAYS use 1 to avoid losing etcd quorum
  concurrency: 1

  # Node selector — only apply to server/control-plane nodes
  nodeSelector:
    matchExpressions:
      - key: node-role.kubernetes.io/control-plane
        operator: In
        values: ["true"]

  # Tolerate the control-plane taint so the upgrade Job can run there
  tolerations:
    - key: CriticalAddonsOnly
      operator: Exists
    - key: node-role.kubernetes.io/control-plane
      operator: Exists
      effect: NoSchedule
    - key: node-role.kubernetes.io/etcd
      operator: Exists
      effect: NoExecute

  # Drain the node before upgrading
  drain:
    force: false
    ignoreDaemonSets: true
    deleteEmptydirData: true
    # timeout is optional; leave it unset unless a drain hangs. A duration string
    # such as "timeout: 120s" is passed to kubectl drain (a bare number means ns).

  # The upgrade container — copies the k3s binary and restarts the service
  upgrade:
    image: rancher/k3s-upgrade:v1.37.3-k3s1   # pin the tag; use the tag matching `version:` (+ becomes -)
```

### Agent Plan

```yaml
# upgrade-plan-agent.yaml
apiVersion: upgrade.cattle.io/v1
kind: Plan
metadata:
  name: k3s-agent-upgrade
  namespace: system-upgrade
spec:
  serviceAccountName: system-upgrade
  version: v1.37.3+k3s1
  concurrency: 2   # Upgrade 2 agents at a time (adjust to your tolerance)

  # Wait for the server plan to finish before starting agent upgrades
  prepare:
    image: rancher/k3s-upgrade:v1.37.3-k3s1   # pin the tag; use the tag matching `version:` (+ becomes -)
    args: ["prepare", "k3s-server-upgrade"]   # references the server Plan name

  nodeSelector:
    matchExpressions:
      - key: node-role.kubernetes.io/control-plane
        operator: DoesNotExist

  drain:
    force: false
    ignoreDaemonSets: true
    deleteEmptydirData: true
    # timeout is optional; leave it unset unless a drain hangs. A duration string
    # such as "timeout: 120s" is passed to kubectl drain (a bare number means ns).

  upgrade:
    image: rancher/k3s-upgrade:v1.37.3-k3s1   # pin the tag; use the tag matching `version:` (+ becomes -)
```

### Applying the Plans

```bash
# Apply server plan first
kubectl apply -f upgrade-plan-server.yaml

# Monitor server upgrade progress
kubectl get plans -n system-upgrade
kubectl get jobs -n system-upgrade
kubectl get nodes
# To watch live, run these on their own and press Ctrl-C when done:
#   kubectl get jobs -n system-upgrade -w
#   kubectl get nodes -w

# Once all servers are upgraded, apply agent plan
kubectl apply -f upgrade-plan-agent.yaml

# Describe a plan for detailed status
kubectl describe plan k3s-server-upgrade -n system-upgrade
```

### Upgrading to Latest Stable Automatically

Instead of specifying a version, you can use the `channel` field:

```yaml
spec:
  channel: https://update.k3s.io/v1-release/channels/stable
  # Remove the 'version' field when using channel
```

> **Warning:** Using the channel without version pinning means your cluster will auto-upgrade whenever a new stable release is published. This is appropriate for test clusters, not production.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrade Rollback

k3s does not support automatic rollback. If an upgrade causes problems, you have two recovery paths depending on the severity.

### When to use each rollback option

| Scenario | Recovery Method |
|---|---|
| Binary upgrade broke, node won't start | Option A — reinstall previous binary |
| Application broke due to API version removal | Option A — reinstall previous binary |
| Data corruption or datastore schema change | Option B — restore the datastore backup |
| Wrong upgrade order broke etcd quorum (HA) | Option B2 — restore etcd snapshot |

### Option A — Reinstall Previous Binary

> **Only after a failed upgrade.** This downgrades k3s, and downgrades are unsupported (see [Downgrade considerations](#downgrade-considerations)). On a healthy course node, read it and don't run it: the block runs only if you set `ROLLBACK=yes`.

```bash
( ROLLBACK=REPLACE_ME   # set to yes only after an upgrade failed
  [ "$ROLLBACK" = yes ] || { echo "Skipped: no rollback"; exit 0; }
  # The node to roll back (default: the first node, i.e. the course's single node)
  NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}
  # 1. Drain the affected node (if the API server is still responsive).
  #    Multi-node only: on a single node there is nowhere to move the pods, so skip it.
  if [ "$(kubectl get nodes --no-headers | wc -l)" -gt 1 ]; then
    kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout=180s
  fi

  # 2. On the node, reinstall the old version
  # Same rule as for upgrades: repeat the install-time env vars and flags
  # (on agents: K3S_URL and K3S_TOKEN, and `sh -s - agent`)
  PREVIOUS_VERSION="v1.36.7+k3s1"
  curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION="${PREVIOUS_VERSION}" sh -s - server

  # 3. Verify the node came back at the old version
  k3s --version
  kubectl get node "$NODE"

  # 4. Uncordon
  kubectl uncordon "$NODE" )
```

### Option B — Restore the Datastore Backup

If the upgrade caused data corruption or breaking API changes that affect the entire cluster, roll back the binaries AND the datastore. Restoring the backup alone leaves the cluster on the new version.

How you restore depends on the datastore. The course cluster is a single server with **SQLite** (the default). Use **B1** there. **B2** is for embedded etcd (HA, or a server started with `--cluster-init`) only. Choose ONE.

#### B1 — Single node with SQLite (the course cluster)

This puts back the `db` directory you copied in [Step 2 of the single-node procedure](#procedure) (or in the [Pre-Upgrade Checklist](#pre-upgrade-checklist)). It replaces the live datastore with that copy, so every change made since the backup is lost. The live directory is moved aside, not deleted.

> **Warning — replaces the live datastore.** Only after a failed upgrade: it downgrades k3s and throws away every change made since the backup. Run this on the server itself. The block runs only if you set `ROLLBACK=yes`, and stops if it finds no backup.

```bash
( ROLLBACK=REPLACE_ME   # set to yes only after an upgrade failed
  [ "$ROLLBACK" = yes ] || { echo "Skipped: no rollback"; exit 0; }
  PREVIOUS_VERSION="v1.36.7+k3s1"
  # Pick the newest pre-upgrade copy and check that it holds a database
  # (sorted by name: it holds the timestamp; cp -a keeps the old mtime, so ls -t can mislead)
  BACKUP=$(sudo sh -c 'ls -d /root/k3s-db-pre-upgrade-* 2>/dev/null | sort | tail -1')
  echo "Restoring from: ${BACKUP:-NONE FOUND}"
  [ -n "$BACKUP" ] && sudo test -f "$BACKUP/state.db" || { echo "STOP: no SQLite backup found"; exit 1; }
  sudo systemctl stop k3s
  # Move the current datastore aside (keep it until the cluster works again)
  sudo mv /var/lib/rancher/k3s/server/db "/var/lib/rancher/k3s/server/db.failed-$(date +%Y%m%d-%H%M%S)"
  sudo cp -a "$BACKUP" /var/lib/rancher/k3s/server/db
  # Reinstall the previous version without starting it
  # (repeat the install-time env vars and flags, as in Option A)
  curl -sfL https://get.k3s.io | \
    sudo INSTALL_K3S_VERSION="${PREVIOUS_VERSION}" INSTALL_K3S_SKIP_START=true sh -s - server
  sudo systemctl start k3s )
kubectl wait --for=condition=Ready nodes --all --timeout=180s
k3s --version
```

#### B2 — Embedded etcd (HA) only

> **etcd (HA) only.** On a single SQLite node `--cluster-reset` does not apply: use [B1](#b1--single-node-with-sqlite-the-course-cluster) instead. The steps below run on different machines, so they are in separate blocks. Do not paste them all on one node.

Run on **every** node: stop k3s and reinstall the previous version without starting it.

```bash
( ROLLBACK=REPLACE_ME   # set to yes only after an upgrade failed
  [ "$ROLLBACK" = yes ] || { echo "Skipped: no rollback"; exit 0; }
  # Servers
  sudo systemctl stop k3s
  curl -sfL https://get.k3s.io | \
    sudo INSTALL_K3S_VERSION="v1.36.7+k3s1" INSTALL_K3S_SKIP_START=true sh -s - server )
# Agents instead: sudo systemctl stop k3s-agent, then the same installer with
#   K3S_URL=... K3S_TOKEN=... sh -s - agent (repeat the install-time env vars and flags)
```

Run on **ONE** server: restore the snapshot and start k3s. `sudo` needs the full path to `k3s`, because sudo's `secure_path` leaves out `/usr/local/bin` (see [Module 02](../02_installation/01_single_node_quickstart.md)).

```bash
# k3s appends -<node>-<unix-timestamp> to the name you gave; pick the newest pre-upgrade one
SNAPSHOT=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/server/db/snapshots/pre-upgrade-* 2>/dev/null | head -1')
echo "Snapshot: ${SNAPSHOT:-NONE FOUND}"
[ -n "$SNAPSHOT" ] && \
  sudo /usr/local/bin/k3s server --cluster-reset --cluster-reset-restore-path="${SNAPSHOT}" && \
  sudo systemctl start k3s
```

> **Warning — destroys this server's etcd data.** Run the next block ON EACH OTHER SERVER only, never on the server you restored and never on a single-node cluster. Set `RESTORED_SERVER` to the hostname of the server you restored.

```bash
( RESTORED_SERVER="REPLACE_ME"
  [ "$RESTORED_SERVER" != REPLACE_ME ] || { echo "set RESTORED_SERVER first"; exit 1; }
  [ "$(hostname)" != "$RESTORED_SERVER" ] || { echo "wrong host: this is the restored server"; exit 1; }
  sudo systemctl stop k3s
  sudo rm -rf /var/lib/rancher/k3s/server/db
  sudo systemctl start k3s )   # one server at a time; it rejoins from the restored member
```

Finally start the agents (on each agent node):

```bash
sudo systemctl start k3s-agent
```

See `../13_backup_and_dr/03_cluster_restore.md` for the full restore procedure.

### Downgrade considerations

Downgrading Kubernetes is generally unsupported — API objects written by the new version may not be readable by the old version. This is why the pre-upgrade backup (SQLite copy or etcd snapshot) is critical: you restore the state *before* the new version wrote anything.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrading Bundled Components

k3s bundles several components that are versioned independently from Kubernetes. They are updated when you upgrade k3s, but the timing and version mapping are important to understand.

### Bundled components and their update behaviour

| Component | How it Updates | Notes |
|---|---|---|
| Traefik | Updates with k3s | Only if HelmChart resource is present; pinned to chart version in k3s release |
| CoreDNS | Updates with k3s | Deployed from a packaged manifest with its own image; the image tag changes with the k3s release |
| local-path-provisioner | Updates with k3s | Deployed from a packaged manifest with its own image; the image tag changes with the k3s release |
| Klipper (ServiceLB) | Updates with k3s | Embedded; updates automatically |
| containerd | Updates with k3s | Runtime embedded in k3s binary |
| CNI plugins | Updates with k3s | Flannel CNI binary embedded |

### When bundled components do NOT automatically update

Traefik is the main exception. k3s deploys Traefik via a HelmChart custom resource (`/var/lib/rancher/k3s/server/manifests/traefik.yaml`). If you have customised Traefik via a `HelmChartConfig`, the update behaviour depends on your configuration:

```bash
# Check Traefik version
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik \
  -o jsonpath='{.items[0].spec.containers[0].image}'

# Check the HelmChart resource for Traefik
kubectl get helmchart traefik -n kube-system -o yaml | grep version

# A HelmChartConfig only changes chart values (valuesContent); it cannot pin
# the chart version. Check it for values that pin an older image tag.
kubectl get helmchartconfig traefik -n kube-system -o yaml 2>/dev/null
```

### Manually updating Traefik after a k3s upgrade

```bash
# Check the version k3s wants to deploy
sudo cat /var/lib/rancher/k3s/server/manifests/traefik.yaml | grep version

# k3s rewrites its packaged manifests when the server starts. If the chart
# did not update, restart k3s on a server so the manifest is re-applied;
# helm-controller then runs a new helm-install-traefik Job.
# Only needed then, so it does nothing until you set RESTART_K3S=yes:
( RESTART_K3S=REPLACE_ME   # set to yes if the Traefik chart did not update
  [ "$RESTART_K3S" = yes ] || { echo "Skipped: set RESTART_K3S=yes"; exit 0; }
  sudo systemctl restart k3s
  kubectl wait --for=condition=Ready nodes --all --timeout=180s )
kubectl get jobs -n kube-system | grep helm-install-traefik
```

### Checking component health post-upgrade

```bash
# Verify all core system components are running after upgrade
kubectl get pods -n kube-system

# Check Traefik
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik

# Check CoreDNS
kubectl get pods -n kube-system -l k8s-app=kube-dns

# Check local-path-provisioner
kubectl get pods -n kube-system -l app=local-path-provisioner

# Verify DNS resolution still works
kubectl run dns-test --image=busybox:1.38 --rm --attach --restart=Never \
  -- nslookup kubernetes.default.svc.cluster.local
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrade Best Practices

- **Always back up before upgrading.** A pre-upgrade SQLite copy (single node) or etcd snapshot (HA) is your safety net.
- **Test in staging first.** Mirror your production cluster configuration in a staging cluster and test the upgrade path before applying to production.
- **Upgrade one minor version at a time.** Skipping minor versions (e.g., 1.34 → 1.37) is not supported. Upgrade 1.34 → 1.35 → 1.36 → 1.37 sequentially.
- **Server nodes before agents.** The API server must be at the new version before kubelet on agents is upgraded.
- **Upgrade one server at a time.** Concurrent server upgrades in a 3-node etcd cluster can lose quorum. Set `concurrency: 1` in the server Plan.
- **Read the release notes.** Deprecated APIs, removed features, and changed defaults are documented in Kubernetes and k3s release notes.
- **Maintain a version freeze policy.** Define a process for approving version upgrades — don't auto-upgrade production without review.
- **Check Helm chart compatibility.** Helm charts for in-cluster services (cert-manager, Traefik, etc.) may need updating when the Kubernetes version changes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Version Compatibility Matrix

### k3s and Kubernetes Version Relationship

| k3s Version | Kubernetes Version | Notes |
|---|---|---|
| v1.37.x+k3s1 | v1.37.x | Current stable (as of 2026-12-04) |
| v1.36.x+k3s1 | v1.36.x | Supported |
| v1.35.x+k3s1 | v1.35.x | Supported |
| v1.34.x+k3s1 | v1.34.x | Supported |
| v1.33.x and older | v1.33.x and older | End of life — upgrade required |

### Helm Chart Compatibility

| Tool | Helm Chart | Kubernetes Version Constraint |
|---|---|---|
| Traefik | chart 42.x (bundled with k3s v1.37) | see chart `kubeVersion` |
| cert-manager | `jetstack/cert-manager >= 1.21` | see chart `kubeVersion` |
| Longhorn | `longhorn/longhorn >= 1.13` | `>= 1.34` |
| Velero | `vmware-tanzu/velero 12.x` (app 1.19) | see chart `kubeVersion` |
| Prometheus | `prometheus-community/kube-prometheus-stack >= 94` | see chart `kubeVersion` |
| MetalLB | `metallb/metallb >= 0.16` | see chart `kubeVersion` |

> Always check each chart's `Chart.yaml` for the `kubeVersion` constraint before upgrading.

### API Removal Warning

Kubernetes regularly removes deprecated API versions. Check the official migration guide for each minor version:
- [Kubernetes Deprecated API Migration Guide](https://kubernetes.io/docs/reference/using-api/deprecation-guide/)

```bash
# Use pluto to detect deprecated APIs in your cluster before upgrading
# Install a pinned pluto release (newer versions: https://github.com/FairwindsOps/pluto/releases)
# It is unpacked into a temporary directory and removed afterwards.
( PLUTO_DIR=$(mktemp -d)
  curl -fsSL https://github.com/FairwindsOps/pluto/releases/download/v5.24.6/pluto_5.24.6_linux_amd64.tar.gz \
    | tar -xz -C "$PLUTO_DIR" pluto \
    && "$PLUTO_DIR/pluto" detect-all-in-cluster --target-versions k8s=v1.37.0
  rm -rf "$PLUTO_DIR" )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [k3s — Upgrades (Basics)](https://docs.k3s.io/upgrades/basic)
- [k3s — Automated Upgrades (System Upgrade Controller)](https://docs.k3s.io/upgrades/automated)
- [System Upgrade Controller](https://github.com/rancher/system-upgrade-controller)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

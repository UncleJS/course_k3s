# High Availability with Embedded etcd
> Module 06 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What Is Embedded etcd HA?](#what-is-embedded-etcd-ha)
- [HA Requirements](#ha-requirements)
- [Bootstrapping the First Server](#bootstrapping-the-first-server)
- [Joining Additional Server Nodes](#joining-additional-server-nodes)
- [HA Bootstrap Sequence](#ha-bootstrap-sequence)
- [Raft Quorum Reference](#raft-quorum-reference)
- [The Fixed Registration Address](#the-fixed-registration-address)
  - [Option A — External Load Balancer (production)](#option-a--external-load-balancer-production)
  - [Option B — kube-vip (self-hosted VIP)](#option-b--kube-vip-self-hosted-vip)
  - [Option C — Simple round-robin DNS](#option-c--simple-round-robin-dns)
- [Cluster State and etcd Health](#cluster-state-and-etcd-health)
- [Leader Election and Failover](#leader-election-and-failover)
- [Adding Agent Nodes to an HA Cluster](#adding-agent-nodes-to-an-ha-cluster)
- [Losing a Server Node](#losing-a-server-node)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

A single-server k3s cluster has a single point of failure: if the server goes down, the API is unreachable and no new workloads can be scheduled (running pods keep running, but nothing new can start). **Embedded etcd HA** lets you run multiple k3s server nodes that all share a replicated etcd cluster, eliminating that single point of failure.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What Is Embedded etcd HA?

k3s ships with **etcd compiled in**. When you start a server with `--cluster-init`, k3s initialises a new etcd cluster. Additional servers join that etcd cluster automatically. A load balancer (or virtual IP) in front of the servers gives agents and kubectl a stable endpoint.

```mermaid
graph TD
    LB["Load Balancer / VIP :6443"]
    LB --> S1["k3s server-01 etcd member + API"]
    LB --> S2["k3s server-02 etcd member + API"]
    LB --> S3["k3s server-03 etcd member + API"]
    S1 <-->|etcd Raft| S2
    S2 <-->|etcd Raft| S3
    S3 <-->|etcd Raft| S1
    S1 --- W1[agent-01]
    S2 --- W2[agent-02]
    S3 --- W3[agent-03]
```

**Minimum quorum:** `(n/2)+1` nodes must be healthy.  
With 3 servers you can lose 1; with 5 servers you can lose 2.

| Cluster Size | Can Lose | Quorum |
|---|---|---|
| 1 | 0 | 1 |
| 3 | 1 | 2 |
| 5 | 2 | 3 |

> Always use an **odd** number of server nodes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HA Requirements

| Item | Detail |
|------|--------|
| Server count | 3 or 5 (odd) |
| Ports open between servers | TCP 2379, 2380 (etcd peer), 6443 (API) |
| Ports open between all nodes | UDP 8472 (Flannel VXLAN), TCP 10250 (kubelet); UDP 51820 with WireGuard |
| Fixed registration address | A load balancer or DNS name pointing to all servers |
| Unique hostnames | Each server node must have a unique hostname |
| Time sync | NTP mandatory — clock skew breaks Raft |
| Same k3s version | All nodes must run the same k3s version |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bootstrapping the First Server

> **Needs three fresh VMs.** This lesson builds a new HA cluster. Do not run these installs on your Module 02 single-node server: k3s is already installed there, and the installer would change its service.

```bash
# On server-01 ONLY — initialises the etcd cluster
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
LB_ADDR="REPLACE_ME"   # load balancer / VIP IP or DNS name
[ "$LB_ADDR" != REPLACE_ME ] || { echo "Set LB_ADDR first"; exit 1; }
# On an SELinux host, ask k3s to use the k3s-selinux policy
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | sh -s - "${SELINUX[@]}" \
  --cluster-init \
  --tls-san "$LB_ADDR"
)

# Wait until server-01 has registered, then until it is Ready
timeout 180 sh -c 'until sudo /usr/local/bin/k3s kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
sudo /usr/local/bin/k3s kubectl wait --for=condition=Ready node --all --timeout=180s
```

Key flag: `--cluster-init` — tells k3s to create a new embedded etcd cluster rather than use SQLite.

Retrieve the token:
```bash
sudo cat /var/lib/rancher/k3s/server/node-token
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Joining Additional Server Nodes

```bash
# On server-02 and server-03 (fresh VMs), one at a time
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
SERVER_01_IP="REPLACE_ME"
NODE_TOKEN="REPLACE_ME"   # from server-01: sudo cat /var/lib/rancher/k3s/server/node-token
LB_ADDR="REPLACE_ME"
for v in "$SERVER_01_IP" "$NODE_TOKEN" "$LB_ADDR"; do
  [ "$v" != REPLACE_ME ] || { echo "Set SERVER_01_IP, NODE_TOKEN and LB_ADDR first"; exit 1; }
done
# On an SELinux host, ask k3s to use the k3s-selinux policy
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | sh -s - "${SELINUX[@]}" \
  --server "https://${SERVER_01_IP}:6443" \
  --token "$NODE_TOKEN" \
  --tls-san "$LB_ADDR"
)
```

> **Note:** Use the IP of server-01 initially (not the LB) so nodes can join the existing etcd cluster. Once joined, all nodes appear behind the LB.

Verify all servers joined:
```bash
kubectl get nodes
# All three should show ROLES: control-plane,etcd
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HA Bootstrap Sequence

The bootstrap order matters — the first server with `--cluster-init` creates the etcd cluster, and all subsequent servers join it. Agents should only be added after etcd quorum is established:

```mermaid
sequenceDiagram
    participant S1 as "server-01"
    participant S2 as "server-02"
    participant S3 as "server-03"
    participant ETCD as "etcd Cluster"
    participant A1 as "agent-01"
    participant A2 as "agent-02"

    S1->>ETCD: k3s server --cluster-init<br/>(creates new etcd cluster)
    Note over ETCD: Single-member cluster<br/>Quorum is 1 of 1, no fault tolerance
    S2->>S1: k3s server --server https://S1:6443<br/>--token TOKEN
    S1->>ETCD: Add S2 as etcd member
    Note over ETCD: 2-member cluster<br/>Still no tolerance for failure
    S3->>S1: k3s server --server https://S1:6443<br/>--token TOKEN
    S1->>ETCD: Add S3 as etcd member
    Note over ETCD: 3-member cluster<br/>Quorum = 2, can lose 1 node
    ETCD-->>S1: Cluster healthy
    ETCD-->>S2: Cluster healthy
    ETCD-->>S3: Cluster healthy
    A1->>S1: k3s agent --server https://LB:6443
    A2->>S2: k3s agent --server https://LB:6443
    Note over A1,A2: Agents point to LB,<br/>not individual servers
```

The critical sequence constraint: never bootstrap server-02 and server-03 simultaneously. Join them one at a time, waiting for each to reach `Ready` state before adding the next. Racing joins can corrupt the etcd member list.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Raft Quorum Reference

Raft requires a strict majority of members to be available to accept writes. This is why cluster size must be odd — even-sized clusters gain no additional fault tolerance over the next smaller odd size.

```mermaid
graph LR
    subgraph "1 Server"
        N1["1 node"] -->|"quorum = 1"| Q1["Can lose: 0<br/>No HA"]
    end

    subgraph "3 Servers"
        N3["3 nodes"] -->|"quorum = 2"| Q3["Can lose: 1<br/>Standard HA"]
    end

    subgraph "5 Servers"
        N5["5 nodes"] -->|"quorum = 3"| Q5["Can lose: 2<br/>Stronger HA"]
    end

    subgraph "2 or 4 Servers — avoid"
        NE["2 or 4 nodes"] -->|"same quorum as<br/>next smaller odd"| QE["No extra fault tolerance<br/>vs fewer nodes"]
    end

    style Q1 fill:#fee2e2,color:#ef4444
    style Q3 fill:#fef9c3,color:#854d0e
    style Q5 fill:#dcfce7,color:#166534
    style QE fill:#fee2e2,color:#ef4444
```

For most k3s HA deployments, 3 server nodes is the right choice. Five servers are warranted only when you need the ability to survive 2 simultaneous server failures — typically in very large or mission-critical production clusters. The overhead of 5 servers (double the API server resources, more etcd write latency) rarely justifies the gain for small teams.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The Fixed Registration Address

Agents need a stable endpoint that survives individual server failures. Options:

### Option A — External Load Balancer (production)
```mermaid
flowchart LR
    LB["HAProxy / NGINX / AWS NLB<br/>:6443"] --> S1["server-01:6443"]
    LB --> S2["server-02:6443"]
    LB --> S3["server-03:6443"]
```

### Option B — kube-vip (self-hosted VIP)
kube-vip provides a virtual IP using ARP or BGP — no external LB needed.

On k3s, kube-vip runs as a DaemonSet that k3s auto-deploys from its manifests directory. Do this on the first server **before** you install k3s, and add the VIP to `--tls-san` when you install:

> **Pick a free address.** The VIP must be an unused IP in the servers' subnet, outside your DHCP range. Find the interface name with `ip -br addr` (on RHEL it is often `enp1s0` or `ens18`, not `eth0`).

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
VIP="REPLACE_ME"         # unused IP in the servers' subnet
INTERFACE="REPLACE_ME"   # from: ip -br addr
if [ "$VIP" = REPLACE_ME ] || [ "$INTERFACE" = REPLACE_ME ]; then
  echo "Set VIP and INTERFACE first"; exit 1
fi

# 1. RBAC for kube-vip, auto-applied by k3s at startup
sudo mkdir -p /var/lib/rancher/k3s/server/manifests
curl -sfL https://kube-vip.io/manifests/rbac.yaml | \
  sudo tee /var/lib/rancher/k3s/server/manifests/kube-vip-rbac.yaml > /dev/null

# 2. Generate the DaemonSet manifest (k3s is not installed yet, so use podman)
podman run --rm --network host ghcr.io/kube-vip/kube-vip:v1.3.2 \
  manifest daemonset \
  --interface "$INTERFACE" \
  --address "$VIP" \
  --inCluster \
  --taint \
  --controlplane \
  --arp \
  --leaderElection | \
  sudo tee /var/lib/rancher/k3s/server/manifests/kube-vip.yaml > /dev/null

# 3. Bootstrap the first server as shown above, with the VIP as the TLS SAN
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | sh -s - "${SELINUX[@]}" --cluster-init --tls-san "$VIP"
)
```

### Option C — Simple round-robin DNS
Create a DNS A record with multiple IPs (zone file syntax):
```
k3s-api.example.com.   300   IN   A   192.168.1.10
k3s-api.example.com.   300   IN   A   192.168.1.11
k3s-api.example.com.   300   IN   A   192.168.1.12
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Cluster State and etcd Health

```bash
# Which nodes run an etcd member (from your workstation)
kubectl get nodes -l node-role.kubernetes.io/etcd=true

# etcdctl is NOT shipped with k3s. Install it once on a server node that runs embedded etcd
# (the course node uses SQLite: there is no etcd to talk to, so this is skipped)
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "No embedded etcd on this host: skipped"; exit 0; }
  ETCD_VER=v3.6.17
  cd "$(mktemp -d)" &&
  curl -fsSLO "https://github.com/etcd-io/etcd/releases/download/${ETCD_VER}/etcd-${ETCD_VER}-linux-amd64.tar.gz" &&
  curl -fsSLO "https://github.com/etcd-io/etcd/releases/download/${ETCD_VER}/SHA256SUMS" &&
  grep " etcd-${ETCD_VER}-linux-amd64.tar.gz\$" SHA256SUMS | sha256sum -c - &&
  tar -xzf "etcd-${ETCD_VER}-linux-amd64.tar.gz" &&
  sudo install -m 0755 "etcd-${ETCD_VER}-linux-amd64/etcdctl" /usr/local/bin/etcdctl )

# The etcd client certs are readable by root only, so run etcdctl with sudo
etcdctl_k3s() {
  sudo /usr/local/bin/etcdctl \
    --cacert=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt \
    --cert=/var/lib/rancher/k3s/server/tls/etcd/server-client.crt \
    --key=/var/lib/rancher/k3s/server/tls/etcd/server-client.key \
    --endpoints=https://127.0.0.1:2379 "$@"
}

if sudo test -d /var/lib/rancher/k3s/server/db/etcd; then
  etcdctl_k3s member list --write-out=table
  etcdctl_k3s endpoint health --cluster
  etcdctl_k3s endpoint status --cluster --write-out=table
fi
```

> `sudo /usr/local/bin/k3s etcd-snapshot ls` lists **snapshots**, not etcd members or their health.

Sample output:
```
+------------------+---------+----------+------------------+
|     ENDPOINT     | HEALTH  |  TOOK    |       ERROR      |
+------------------+---------+----------+------------------+
| 127.0.0.1:2379   | true    | 3.42ms   |                  |
| 192.168.1.11:2379| true    | 8.01ms   |                  |
| 192.168.1.12:2379| true    | 12.3ms   |                  |
+------------------+---------+----------+------------------+
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Leader Election and Failover

```mermaid
stateDiagram-v2
    [*] --> Follower : Start
    Follower --> Candidate : Election timeout
    Candidate --> Leader : Majority votes received
    Candidate --> Follower : Another leader elected
    Leader --> Follower : Higher term seen
    Leader --> [*] : Node crash
```

etcd uses the **Raft** consensus algorithm:
- One node is the **leader** at all times
- All writes go through the leader
- Reads are linearizable by default: a member confirms with the leader (ReadIndex) before it answers
- If the leader fails, the remaining nodes elect a new leader in ~150–500ms

The scheduler and controller-manager use their own leader election (via Kubernetes leases), separate from etcd leadership. The API servers have no leader: all of them serve requests at the same time.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Adding Agent Nodes to an HA Cluster

Point agent nodes at the **fixed registration address** (LB or VIP), not at an individual server:

```bash
# On each WORKER VM (not on a server)
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
LB_ADDR="REPLACE_ME"      # LB / VIP IP or DNS name
NODE_TOKEN="REPLACE_ME"   # from a server: sudo cat /var/lib/rancher/k3s/server/node-token
if [ "$LB_ADDR" = REPLACE_ME ] || [ "$NODE_TOKEN" = REPLACE_ME ]; then
  echo "Set LB_ADDR and NODE_TOKEN first"; exit 1
fi
# On an SELinux host, ask k3s to use the k3s-selinux policy
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | \
  K3S_URL="https://${LB_ADDR}:6443" \
  K3S_TOKEN="$NODE_TOKEN" \
  sh -s - "${SELINUX[@]}"
)
```

This ensures that if any one server goes down, the agent can still reach the cluster.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Losing a Server Node

```mermaid
timeline
    title HA Failover Timeline
    0s  : Leader server-01 crashes
    150ms : Raft election timeout triggers
    350ms : server-02 wins election, becomes leader
    500ms : API server on server-02 now handles requests
    LB : Detects server-01 unhealthy, stops routing to it
    Agents : Reconnect to server-02 or server-03 via LB
```

To **remove** a failed server node from the cluster:
```bash
# From a healthy server node of the HA cluster
(
[ "$(kubectl get nodes -l node-role.kubernetes.io/control-plane --no-headers | wc -l)" -ge 3 ] || { echo "Not an HA cluster with 3 servers: nothing deleted"; exit 0; }
kubectl get node server-01 >/dev/null 2>&1 || { echo "No node server-01 (use the failed node's name)"; exit 0; }
[ "$(kubectl get node server-01 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" != True ] || { echo "server-01 is Ready: not deleting a healthy server"; exit 0; }
kubectl delete node server-01

# k3s removes the etcd member of a deleted server node by itself.
# Verify that it is gone (etcdctl_k3s from the section above)
etcdctl_k3s member list --write-out=table
)
```

To **replace** it, provision a new VM with the same hostname and re-join using the same token.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

There is no separate HA script: follow the server steps in this lesson (`cluster-init: true` on the first server, `server: https://FIRST_SERVER_IP:6443` plus the shared token on the others). Use `labs/join-agent.sh` afterwards to add worker (agent) nodes.

Key validation commands after setup:
```bash
# All servers present and Ready
kubectl get nodes -l node-role.kubernetes.io/control-plane

# etcd cluster healthy (etcdctl_k3s from "Cluster State and etcd Health")
if sudo test -d /var/lib/rancher/k3s/server/db/etcd; then
  etcdctl_k3s endpoint health --cluster
else
  echo "etcd datastore only: skipped"
fi
```

**Test failover.** Only on the three-server HA cluster: on a single server, stopping k3s takes the whole cluster down. Run the stop on server-01, the check from your workstation (via the LB), then start server-01 again so the cluster is back to three members:

```bash
# on server-01 (refuses on a host without embedded etcd, such as the single course node)
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "No embedded etcd here: not stopping k3s"; exit 0; }
  sudo systemctl stop k3s )
```

```bash
kubectl get nodes          # from your workstation (via LB): server-01 turns NotReady, the API still answers
```

```bash
sudo systemctl start k3s   # on server-01: bring it back
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — High Availability with Embedded etcd](https://docs.k3s.io/datastore/ha-embedded)
- [k3s — Cluster Datastore Options](https://docs.k3s.io/datastore)
- [etcd Documentation](https://etcd.io/docs/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

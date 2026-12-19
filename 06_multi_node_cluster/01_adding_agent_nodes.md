# Adding Agent Nodes

> Module 06 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Overview](#overview)
- [How k3s Agent Nodes Work](#how-k3s-agent-nodes-work)
- [The WebSocket Tunnel Mechanics](#the-websocket-tunnel-mechanics)
- [Prerequisites](#prerequisites)
- [Retrieve the Node Token](#retrieve-the-node-token)
- [Join an Agent Node](#join-an-agent-node)
- [Verify the Node Joined](#verify-the-node-joined)
- [Agent Node Architecture](#agent-node-architecture)
- [containerd on Agent Nodes](#containerd-on-agent-nodes)
  - [Image pre-pulling (air-gap / slow networks)](#image-pre-pulling-air-gap--slow-networks)
- [Environment Variables vs Flags vs config.yaml](#environment-variables-vs-flags-vs-configyaml)
- [Systemd Service on the Agent](#systemd-service-on-the-agent)
- [Troubleshooting Join Failures](#troubleshooting-join-failures)
  - [Useful diagnostic commands on agent node](#useful-diagnostic-commands-on-agent-node)
- [Removing an Agent Node](#removing-an-agent-node)
- [Lab](#lab)
  - [Manual lab steps](#manual-lab-steps)
- [Further Reading](#further-reading)

---

## Overview

A k3s cluster becomes truly powerful when you add **agent nodes** — worker machines that run your workloads while the server node handles the control plane. Distributing workloads across multiple nodes provides:

- **Horizontal scaling**: run more pods than a single node can handle
- **Node failure tolerance**: if one worker fails, pods reschedule on healthy workers
- **Resource isolation**: pin high-CPU or high-memory workloads to dedicated nodes
- **Geographic distribution**: place nodes in different racks, availability zones, or edge locations

> **You need a second VM for this lesson.** Every agent step runs ON A SEPARATE WORKER VM, never on the server you built in Module 02. Installing an agent on the server host creates a second, crash-looping service, and its uninstall script later stops your server too. Steps that run on the server are labelled "on the SERVER". If you have only one VM, read this lesson without running the worker steps.

This lesson walks through the exact steps to join one or more Linux hosts to an existing k3s server, explains what happens under the hood during join, and gives you a systematic troubleshooting guide for when things go wrong.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## How k3s Agent Nodes Work

A k3s **agent** (worker) node:

- Runs `k3s agent` (not `k3s server`)
- Connects back to the server via a **WebSocket tunnel** (`wss://`)
- Runs the **kubelet** and **kube-proxy** equivalents embedded in the k3s binary
- Does **not** run the API server, scheduler, or controller manager
- Pulls and runs container workloads via the bundled **containerd**
- Manages its own CNI (Flannel VXLAN overlay, same subnet as server)

```mermaid
graph LR
    subgraph "Control Plane (server node)"
        S["k3s server<br/>:6443 supervisor + API<br/>:6444 apiserver (localhost only)<br/>SQLite / etcd"]
    end
    subgraph "Worker Nodes (agent nodes)"
        A1["k3s agent — worker-01<br/>kubelet + containerd<br/>Flannel VXLAN"]
        A2["k3s agent — worker-02<br/>kubelet + containerd<br/>Flannel VXLAN"]
        A3["k3s agent — worker-03<br/>kubelet + containerd<br/>Flannel VXLAN"]
    end
    A1 -->|"wss tunnel"| S
    A2 -->|"wss tunnel"| S
    A3 -->|"wss tunnel"| S
```

The key architectural point is that agents do **not** connect to the API server directly for all operations. Communication flows over a WebSocket tunnel to the server's **supervisor**, which an external agent reaches on **port 6443**. (On a server node the supervisor listens on 6443 and proxies API requests to the kube-apiserver, which is **bound to localhost on 6444** and is never reached from other hosts.) The tunnel also serves as a reverse path for the kubelet's webhook callbacks.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The WebSocket Tunnel Mechanics

k3s uses a custom bidirectional WebSocket tunnel (based on the `remotedialer` library from Rancher) to solve a fundamental problem: the API server needs to reach the kubelet (for exec, logs, port-forward), but in many environments — NAT, firewalls, cloud security groups — the server cannot initiate connections to worker nodes.

The tunnel inverts the connection direction:

```mermaid
sequenceDiagram
    participant W as "Worker (k3s agent)"
    participant S as "Server (k3s server)"
    participant API as "API Server"
    participant USER as "kubectl"

    Note over W,S: Initial connection (outbound from worker)
    W->>S: HTTPS GET /v1-k3s/connect<br/>(token auth, TLS)
    S-->>W: 101 Switching Protocols<br/>(WebSocket upgrade)
    Note over W,S: Persistent bidirectional tunnel established

    Note over W,S: Normal kubelet registration (not through the tunnel)
    W->>S: kubelet to local client LB 127.0.0.1:6444,<br/>then HTTPS to server :6443

    Note over W,S: kubectl exec/logs/port-forward (server to kubelet uses the tunnel)
    USER->>API: kubectl exec my-pod
    API->>S: proxy to kubelet for pod on worker
    S->>W: Route via tunnel to kubelet
    W-->>S: Exec output stream
    S-->>API: Stream
    API-->>USER: Terminal output
```

This design means:
- Only **port 6443** on the server needs to be reachable from workers for the control connection (the supervisor and API share it; 6444 is loopback-only and does **not** need to be opened)
- The tunnel carries control traffic only. Pod-to-pod traffic and kubelet metrics still flow directly between nodes, so every node (server and agent) must accept **UDP 8472** (Flannel VXLAN) and **TCP 10250** (kubelet) from the other nodes. Add **UDP 51820** (and 51821 for IPv6) if you use the WireGuard backend.
- NAT traversal is handled by the outbound connection from the worker

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Prerequisites

Before joining an agent node ensure:

| Requirement | Detail |
|-------------|--------|
| OS | Linux (same distros supported as server) |
| Arch | amd64, arm64, or armv7 |
| Network | Agent can reach server on **port 6443** (API + multiplexed supervisor) |
| Firewall | Server: TCP 6443 from agents. All nodes: UDP 8472 (Flannel VXLAN) and TCP 10250 (kubelet) from the other nodes |
| Hostname | Unique hostname per node (`hostnamectl set-hostname worker-01`) |
| Time sync | NTP/chrony synchronized — clock skew > 5 min breaks TLS certificates |
| No k3s yet | Agent node must **not** already have k3s installed |
| Sufficient memory | Minimum 512 MB RAM; 1 GB+ recommended for running actual workloads |

Open the ports with firewalld. These are the multi-node rules on top of the single-node ones from [Module 02](../02_installation/01_single_node_quickstart.md#firewall-and-kernel-modules-before-the-first-install) (`kernel-modules-extra` and the trusted zone for `10.42.0.0/16` and `10.43.0.0/16` are needed on **every** node, workers included).

**On the SERVER:**

```bash
sudo firewall-cmd --permanent --add-port=6443/tcp     # API + supervisor, from agents
sudo firewall-cmd --permanent --add-port=8472/udp     # Flannel VXLAN
sudo firewall-cmd --permanent --add-port=10250/tcp    # kubelet
sudo firewall-cmd --reload
```

**On each WORKER VM:**

```bash
sudo dnf install -y kernel-modules-extra
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --permanent --add-port=8472/udp
sudo firewall-cmd --permanent --add-port=10250/tcp
sudo firewall-cmd --reload
```

Verify reachability **from the worker VM** before running the installer:

```bash
SERVER_IP="REPLACE_ME"   # the server's IP address
if [ "$SERVER_IP" = REPLACE_ME ]; then
  echo "Set SERVER_IP first"
else
  # TLS check against the unauthenticated /ping endpoint (expected: "pong").
  # Only 6443 matters; 6444 is loopback-only on the server.
  curl -k --connect-timeout 5 "https://${SERVER_IP}:6443/ping"; echo
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Retrieve the Node Token

The node token is a shared secret that authenticates agents to the server. It is stored on the server and never changes unless you rotate it.

```bash
# On the SERVER node
sudo cat /var/lib/rancher/k3s/server/node-token
# K10abc123def456::server:xyz789abc...
```

> **Tip:** Instead of sharing the long-lived node token, you can mint a short-lived join token with `sudo /usr/local/bin/k3s token create --ttl 1h` and use that value as `K3S_TOKEN` on the agent. It expires on its own, and the lab script `labs/join-agent.sh` recommends this approach.

> **Security note:** The node token grants the right to join the cluster. A compromised token allows an attacker to add a rogue node that could intercept pod scheduling, read cluster secrets, or exfiltrate workloads. Treat it like a root password: don't paste it in chat, don't commit it to Git, and rotate it periodically with `k3s token rotate`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Join an Agent Node

> **Warning: run this ON THE WORKER VM, never on the server.** Each block starts with a guard that stops it on a host where the k3s server is running.

The two methods below are **alternatives: choose ONE**. Both use variables you fill in first; the token comes from the server's `node-token` file (see above).

**Method 1: environment variables on the installer command** (recommended for scripting)

```bash
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
SERVER_IP="REPLACE_ME"     # the server's IP
NODE_TOKEN="REPLACE_ME"    # contents of /var/lib/rancher/k3s/server/node-token
if [ "$SERVER_IP" = REPLACE_ME ] || [ "$NODE_TOKEN" = REPLACE_ME ]; then
  echo "Set SERVER_IP and NODE_TOKEN first"; exit 1
fi
# On an SELinux host, ask k3s to use the k3s-selinux policy
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | \
  K3S_URL="https://${SERVER_IP}:6443" \
  K3S_TOKEN="$NODE_TOKEN" \
  sh -s - "${SELINUX[@]}"
)
```

The subshell `( ... )` keeps `K3S_URL` and `K3S_TOKEN` out of your login shell. If they stayed exported, a later `curl -sfL https://get.k3s.io | sh -` in the same shell would install an agent instead of a server.

**Method 2: config file** (best for reproducible infrastructure)

```bash
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
# A file holding only "selinux: true" (from the quickstart) is fine: it is kept below.
if [ -e /etc/rancher/k3s/config.yaml ] && [ "$(sudo cat /etc/rancher/k3s/config.yaml)" != "selinux: true" ]; then
  echo "/etc/rancher/k3s/config.yaml exists: not overwriting it"; exit 1
fi
SELINUX_LINE=""
if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX_LINE="selinux: true"; fi
SERVER_IP="REPLACE_ME"     # the server's IP
NODE_TOKEN="REPLACE_ME"    # contents of /var/lib/rancher/k3s/server/node-token
if [ "$SERVER_IP" = REPLACE_ME ] || [ "$NODE_TOKEN" = REPLACE_ME ]; then
  echo "Set SERVER_IP and NODE_TOKEN first"; exit 1
fi
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml >/dev/null <<EOF
server: "https://${SERVER_IP}:6443"
token: "${NODE_TOKEN}"
node-label:
  - "role=worker"
${SELINUX_LINE}
EOF
sudo chmod 600 /etc/rancher/k3s/config.yaml
# The installer picks server or agent from K3S_URL or the command, not from
# config.yaml. Without K3S_URL, pass "agent" explicitly.
curl -sfL https://get.k3s.io | sh -s - agent
)
```

What the installer does:

1. Downloads the `k3s` binary to `/usr/local/bin/k3s`
2. Creates the systemd unit `/etc/systemd/system/k3s-agent.service`
3. Enables the service to start at boot
4. Starts the agent — it immediately connects to the server

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Verify the Node Joined

Back on the **server** (or from any machine with a valid kubeconfig):

```bash
kubectl get nodes -o wide
```

Expected output:

```
NAME        STATUS   ROLES                  AGE   VERSION        INTERNAL-IP    OS-IMAGE
server-01   Ready    control-plane          10m   v1.37.3+k3s1  192.168.1.10   Rocky Linux 10.1
worker-01   Ready    <none>                 2m    v1.37.3+k3s1  192.168.1.11   Rocky Linux 10.1
worker-02   Ready    <none>                 1m    v1.37.3+k3s1  192.168.1.12   Rocky Linux 10.1
```

Newly joined worker nodes have role `<none>`. This is normal — only control-plane nodes get their role labels set automatically. You can add a role label manually:

```bash
(
kubectl get node worker-01 >/dev/null 2>&1 || { echo "No node worker-01: join a worker first (use your node's name)"; exit 0; }
kubectl label node worker-01 node-role.kubernetes.io/worker=worker --overwrite
kubectl get nodes  # now shows role "worker"
)
```

Check that the new node is `Ready`. If it shows `NotReady`, inspect the agent logs:

```bash
# On the worker node
sudo journalctl -u k3s-agent --since "5 minutes ago" --no-pager
```

To follow the log live, run this on its own (Ctrl-C to stop):

```bash
sudo journalctl -u k3s-agent -f
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Agent Node Architecture

The complete flow from agent startup to ready node:

```mermaid
sequenceDiagram
    participant W as "Worker (k3s agent)"
    participant S as "Server supervisor (:6443)"
    participant API as "API Server (via :6443)"
    participant E as "etcd / SQLite"

    W->>S: HTTPS GET /v1-k3s/connect<br/>(X-K3s-Token: <token>)
    S->>E: Validate token
    E-->>S: Token valid
    S-->>W: 101 WebSocket upgrade

    W->>API: Register Node via tunnel<br/>(kubelet bootstrap)
    API->>E: Create Node object
    API-->>W: Node registered

    API->>W: Watch: pods scheduled on this node
    W->>W: Pull images via containerd
    W->>W: Start containers
    W-->>API: Report pod status = Running

    Note over W,API: Continuous health reporting every 10s
    W-->>API: NodeStatus heartbeat (Ready)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## containerd on Agent Nodes

k3s bundles containerd as its container runtime — no Docker installation required. Each agent node runs its own containerd instance, configured and managed by k3s.

```bash
(
systemctl cat k3s-agent >/dev/null 2>&1 || { echo "No k3s-agent here: run this on a worker node"; exit 0; }
# containerd has no systemd unit of its own: k3s starts it as a child process
sudo systemctl status k3s-agent --no-pager
pgrep -a containerd

# Interact with containerd directly using crictl
sudo /usr/local/bin/k3s crictl ps          # list running containers
sudo /usr/local/bin/k3s crictl images      # list cached images
CID=$(sudo /usr/local/bin/k3s crictl ps -q | head -1)   # first container ID
sudo /usr/local/bin/k3s crictl logs --tail 20 "$CID"   # view container logs

# Or use ctr (lower-level)
sudo /usr/local/bin/k3s ctr containers list
sudo /usr/local/bin/k3s ctr images list

# Containerd data directory on agent
sudo ls /var/lib/rancher/k3s/agent/containerd/
)
```

### Image pre-pulling (air-gap / slow networks)

For air-gapped environments or nodes with slow internet, pre-load images before joining:

```bash
# On the agent node, before joining:
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
[ -f myapp-image.tar ] || { echo "No myapp-image.tar here: save your images to a tarball first"; exit 0; }
# Create the images directory
sudo mkdir -p /var/lib/rancher/k3s/agent/images/

# Copy a tarball of images
sudo cp myapp-image.tar /var/lib/rancher/k3s/agent/images/
)

# k3s will automatically import these when the agent starts
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Environment Variables vs Flags vs config.yaml

Three equivalent ways to configure an agent node, with different trade-offs:

```mermaid
graph TD
    ENV["Environment variables<br/>K3S_URL, K3S_TOKEN<br/>Set before install or in systemd unit"]
    FLAGS["CLI flags<br/>--server, --token, --node-label<br/>Passed to installer or k3s binary"]
    CFG["/etc/rancher/k3s/config.yaml<br/>YAML key-value pairs<br/>Loaded automatically at startup"]

    ENV -->|"Best for"| CI["CI/CD pipelines<br/>ephemeral builds<br/>Ansible/Terraform"]
    FLAGS -->|"Best for"| QUICK["Quick one-off testing<br/>Debugging startup"]
    CFG -->|"Best for"| PERSISTENT["Version-controlled config<br/>Long-lived nodes<br/>GitOps infrastructure"]
```

```yaml
# /etc/rancher/k3s/config.yaml on the worker
server: "https://192.168.1.10:6443"
token: "K10abc123::server:def456..."
node-label:
  - "role=worker"
  - "zone=us-east-1a"
  - "hardware=gpu"
node-taint:
  - "dedicated=gpu:NoSchedule"    # prevent non-GPU pods from landing here
kubelet-arg:
  - "max-pods=110"                # default is 110; increase for dense nodes
  - "eviction-hard=memory.available<200Mi"
```

| Method | Best for |
|--------|----------|
| Environment variables | CI/CD pipelines, ephemeral builds |
| `config.yaml` | Persistent, version-controlled config |
| CLI flags | Quick testing / one-offs |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Systemd Service on the Agent

After installation, the agent runs as a systemd service:

```bash
(
systemctl cat k3s-agent >/dev/null 2>&1 || { echo "No k3s-agent here: run this on a worker node"; exit 0; }
# Check agent service status
sudo systemctl status k3s-agent --no-pager

# View the full service definition
sudo systemctl cat k3s-agent --no-pager

# Restart agent (e.g., after config change)
sudo systemctl restart k3s-agent

# Enable at boot (already done by installer)
sudo systemctl enable k3s-agent

# View recent logs
sudo journalctl -u k3s-agent --since "5 minutes ago" --no-pager
)
```

Follow live logs in their own step (Ctrl-C to stop):

```bash
sudo journalctl -u k3s-agent -f
```

The agent's config and data live at:

```
/etc/rancher/k3s/config.yaml      # agent configuration
/var/lib/rancher/k3s/agent/       # agent state: containerd data, kubelet data
/var/lib/rancher/k3s/agent/containerd/  # container images and layers
/var/lib/kubelet/pods/            # pod volumes (kubelet root dir)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Troubleshooting Join Failures

A systematic approach to diagnosing and fixing agent join failures:

```mermaid
flowchart TD
    FAIL["Node not Ready / join failed"] --> L1["Check agent logs<br/>journalctl -u k3s-agent"]
    L1 --> E1{"connection refused :6443?"}
    E1 -->|Yes| FIX1["Open TCP 6443 on server firewall<br/>Verify server IP is correct"]
    E1 -->|No| E2{"unauthorized / bad credentials?"}
    E2 -->|Yes| FIX2["Re-copy token from server<br/>/var/lib/rancher/k3s/server/node-token"]
    E2 -->|No| E3{"certificate signed by unknown authority?"}
    E3 -->|Yes| FIX3["Use server's actual IP in K3S_URL<br/>Not 127.0.0.1 or wrong hostname"]
    E3 -->|No| E4{"Node shows NotReady after join?"}
    E4 -->|Yes| FIX4["Check time sync: chronyc makestep<br/>Check flannel pods: kubectl get pods -n kube-system"]
    E4 -->|No| FIX5["Check agent logs for specific error"]
```

Full troubleshooting table:

| Symptom | Likely Cause | Fix |
|---------|--------------|-----|
| `connection refused :6443` | Firewall blocking port | Open TCP 6443 on server |
| `unauthorized: bad credentials` | Wrong or expired token | Re-copy `node-token` from server |
| Node stays `NotReady` (time skew) | Clock skew > 5 min breaks TLS | `chronyc makestep` then `systemctl restart k3s-agent` |
| Node stays `NotReady` (flannel) | CNI pods not ready | Wait 60s; `kubectl get pods -n kube-system` |
| `certificate signed by unknown authority` | Using wrong server IP | Use the IP/hostname in the server's TLS SAN |
| Duplicate node name | Same hostname as existing node | `hostnamectl set-hostname worker-02` then reinstall |
| Agent starts but pods don't land | Node has a taint | Check `kubectl describe node worker-01` for taints |
| Slow image pulls | Node pulling from internet | Pre-pull images or configure `registries.yaml` mirror |

### Useful diagnostic commands on agent node

```bash
# Check if agent is connecting (look for "Starting k3s agent" and "Connected to proxy")
sudo journalctl -u k3s-agent -n 100 --no-pager | grep -E "agent|connect|error|fatal"

# Check containerd is running
sudo /usr/local/bin/k3s crictl info

# Check kubelet is registered
sudo /usr/local/bin/k3s kubectl get nodes  # only works if kubeconfig is on this node too

# Check flannel is up
sudo /usr/local/bin/k3s crictl pods | grep flannel
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Removing an Agent Node

To cleanly remove a worker node from the cluster, first run this **on the SERVER**:

```bash
WORKER="REPLACE_ME"   # the worker's node name from: kubectl get nodes
if [ "$WORKER" = REPLACE_ME ]; then
  echo "Set WORKER first"
else
  # Step 1: Drain the node (evict all pods gracefully)
  kubectl drain "$WORKER" --ignore-daemonsets --delete-emptydir-data --force
  # Step 2: Verify all pods moved to other nodes
  # (should only show DaemonSet pods: they're excluded from drain)
  kubectl get pods -A -o wide --field-selector "spec.nodeName=$WORKER"
  # Step 3: Delete the node from the API
  kubectl delete node "$WORKER"
fi
```

> **Warning: Step 4 runs ON THE WORKER VM ONLY.** On the server host, `k3s-agent-uninstall.sh` first runs `k3s-killall.sh`, which stops the k3s server and kills every container. The guard below stops the block on a server.

```bash
# Step 4: On the worker node itself — uninstall k3s
( systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on the worker VM"; exit 1; }
  sudo /usr/local/bin/k3s-agent-uninstall.sh )
```

> **Note:** `k3s-agent-uninstall.sh` also removes: the k3s binary, systemd service, `containerd` state, all cached images, and network interfaces created by k3s. It also runs `rm -rf /var/lib/rancher/k3s`, which **destroys any local-path PersistentVolume data** in `/var/lib/rancher/k3s/storage/` on that node. Copy that data off first if you need it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

See [`labs/join-agent.sh`](labs/join-agent.sh) for a complete scripted walkthrough that:

- Validates network reachability
- Retrieves the node token automatically (when run on the server)
- Joins worker nodes
- Verifies cluster membership

The script lives in this course's repository. Get a copy on **both** the server and each worker VM:

```bash
sudo dnf install -y git        # Ubuntu/Debian: sudo apt-get install -y git
[ -d ~/course_k3s ] || git clone https://github.com/UncleJS/course_k3s.git ~/course_k3s
cd ~/course_k3s/06_multi_node_cluster
```

**On the SERVER**, print the join command and the token:

```bash
sudo bash labs/join-agent.sh --generate
```

**On each WORKER VM**, join the cluster. The token comes from a hidden prompt, never from the command line: argv leaks into shell history and `ps`. The script refuses to run on a host where the k3s server is active. Add `--node-name NAME` if the hostname is not unique (for example cloned VMs).

```bash
SERVER_IP="REPLACE_ME"   # the server's IP (IPv6 works too: the script adds the [brackets])
if [ "$SERVER_IP" = REPLACE_ME ]; then
  echo "Set SERVER_IP first"
else
  # The script asks for the token with a hidden prompt: paste it there.
  sudo bash labs/join-agent.sh --join --server "$SERVER_IP"
fi
```

> **Exporting the token instead:** you can set `K3S_TOKEN` first with `read -rsp 'k3s token: ' K3S_TOKEN; echo; export K3S_TOKEN` and then run `sudo --preserve-env=K3S_TOKEN bash labs/join-agent.sh --join --server "$SERVER_IP"`. Type the `read` line **on its own** and paste the token at its prompt: if you paste it together with other lines, `read` takes the next line as the token.

### Manual lab steps

**On each WORKER VM** (not on the server). Paste the token from the server's `/var/lib/rancher/k3s/server/node-token` into `NODE_TOKEN`:

```bash
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
SERVER_IP="REPLACE_ME"
NODE_TOKEN="REPLACE_ME"
if [ "$SERVER_IP" = REPLACE_ME ] || [ "$NODE_TOKEN" = REPLACE_ME ]; then
  echo "Set SERVER_IP and NODE_TOKEN first"; exit 1
fi
# On an SELinux host, ask k3s to use the k3s-selinux policy
SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
curl -sfL https://get.k3s.io | \
  K3S_URL="https://${SERVER_IP}:6443" \
  K3S_TOKEN="$NODE_TOKEN" \
  sh -s - "${SELINUX[@]}"
)
```

**On the SERVER**, verify:

```bash
# Wait for the new agent to register (2+ nodes), then for every node to be Ready
timeout 180 sh -c 'until [ "$(kubectl get nodes --no-headers 2>/dev/null | wc -l)" -ge 2 ]; do sleep 2; done'
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl get nodes -o wide
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — Adding Agent Nodes](https://docs.k3s.io/quick-start#install-script)
- [k3s — Cluster Access (kubeconfig)](https://docs.k3s.io/cluster-access)
- [k3s — Agent Configuration Reference](https://docs.k3s.io/cli/agent)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Logs and Events
> Module 15 · Lesson 01 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Diagnostic Decision Tree](#diagnostic-decision-tree)
2. [Log Source Map](#log-source-map)
3. [k3s System Logs — journalctl](#k3s-system-logs--journalctl)
   - [Basic Usage](#basic-usage)
   - [Agent Node Logs](#agent-node-logs)
   - [Log Levels](#log-levels)
   - [What to Look For in k3s Logs](#what-to-look-for-in-k3s-logs)
   - [Common k3s Log Messages and Their Meaning](#common-k3s-log-messages-and-their-meaning)
4. [Pod Logs — kubectl logs](#pod-logs--kubectl-logs)
   - [Basic Usage](#basic-usage-1)
   - [Essential Flags](#essential-flags)
   - [Init Container Logs](#init-container-logs)
   - [Multi-Pod Log Streaming](#multi-pod-log-streaming)
   - [Getting Logs for Completed / Evicted Pods](#getting-logs-for-completed--evicted-pods)
5. [Pod Log Lifecycle](#pod-log-lifecycle)
   - [Log File Location on Node](#log-file-location-on-node)
   - [When Logs Are Lost](#when-logs-are-lost)
6. [Kubernetes Events](#kubernetes-events)
   - [Basic Commands](#basic-commands)
   - [Sorting Events by Most Recent First](#sorting-events-by-most-recent-first)
   - [Custom Columns for Events](#custom-columns-for-events)
   - [Important Event Reasons and Their Meaning](#important-event-reasons-and-their-meaning)
7. [Node Logs and dmesg](#node-logs-and-dmesg)
   - [dmesg — Kernel Ring Buffer](#dmesg--kernel-ring-buffer)
   - [journalctl for Node-Level Issues](#journalctl-for-node-level-issues)
   - [When to Check Node Logs](#when-to-check-node-logs)
   - [Checking Node Conditions](#checking-node-conditions)
8. [Audit Logging in k3s](#audit-logging-in-k3s)
   - [Enabling Audit Logging in k3s](#enabling-audit-logging-in-k3s)
   - [Reading Audit Logs](#reading-audit-logs)
   - [Example Audit Policy for Compliance](#example-audit-policy-for-compliance)
9. [Container Runtime Logs — containerd](#container-runtime-logs--containerd)
10. [Structured Log Querying with jq](#structured-log-querying-with-jq)
   - [Practical jq Examples](#practical-jq-examples)
   - [Parsing k3s Journal Logs as JSON](#parsing-k3s-journal-logs-as-json)
   - [Using kubectl with Custom Columns](#using-kubectl-with-custom-columns)
11. [Log Aggregation with Loki (Preview)](#log-aggregation-with-loki-preview)
   - [How Loki Works](#how-loki-works)
   - [Installing Loki + Alloy on k3s](#installing-loki--alloy-on-k3s)
   - [Querying Logs with LogQL](#querying-logs-with-logql)
   - [Alloy Configuration for k3s](#alloy-configuration-for-k3s)
12. [Cluster-Level Logging Options](#cluster-level-logging-options)
   - [Popular Stacks](#popular-stacks)
   - [Fluent Bit (Lightweight Alternative)](#fluent-bit-lightweight-alternative)
13. [Command Reference Table](#command-reference-table)
14. [Further Reading](#further-reading)

---

## Diagnostic Decision Tree

Before diving into specific log sources, use this decision tree to route yourself to the right
section. Jumping directly to the wrong log source is a time-sink during incidents.

```mermaid
flowchart TD
    START(["Something is broken"])
    Q1{"Is a pod failing<br/>or not starting?"}
    Q2{"Is it a networking<br/>issue?"}
    Q3{"Is it a storage<br/>issue?"}
    Q4{"Is the control plane<br/>unreachable?"}
    Q5{"Is it a node-level<br/>issue?"}

    P1["Pod Logs section<br/>kubectl logs + describe"]
    P2["Pod Debug section<br/>kubectl exec + debug"]
    P3["Kubernetes Events<br/>kubectl get events"]
    P4["Node Logs and dmesg<br/>journalctl + dmesg"]
    P5["k3s System Logs<br/>journalctl -u k3s"]
    P6["Node Logs<br/>disk / memory pressure"]
    P7["Audit Logging<br/>API server audit log"]

    START --> Q1
    Q1 -->|"Yes"| P1
    P1 -->|"still unclear"| P3
    P3 -->|"still unclear"| P2
    Q1 -->|"No"| Q2
    Q2 -->|"Yes — DNS / svc unreachable"| P2
    Q2 -->|"No"| Q3
    Q3 -->|"Yes — PVC not bound / disk full"| P6
    Q3 -->|"No"| Q4
    Q4 -->|"Yes — kubectl not responding"| P5
    Q4 -->|"No"| Q5
    Q5 -->|"Yes — OOM / disk / kernel"| P4
    Q5 -->|"No — suspicious API activity"| P7
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Log Source Map

Understanding where logs come from — and which command to use — prevents wasted time looking in the
wrong place.

```mermaid
graph LR
    subgraph "Log Sources"
        A["k3s process<br/>(systemd service)"]
        B["Pod stdout / stderr<br/>(containerd)"]
        C["Kubernetes Events<br/>(API objects in etcd)"]
        D["Node kernel<br/>(dmesg / journald)"]
        E["API server audit log<br/>(file on server node)"]
        F["containerd / CRI<br/>(runtime events)"]
    end

    subgraph "Commands"
        C1["journalctl -u k3s -f"]
        C2["kubectl logs pod-name"]
        C3["kubectl get events -A"]
        C4["dmesg -T or journalctl -k"]
        C5["cat /var/lib/rancher/k3s/server/logs/audit.log"]
        C6["k3s crictl logs container-id"]
    end

    A --> C1
    B --> C2
    C --> C3
    D --> C4
    E --> C5
    F --> C6
```

Use this map as a quick reference when you receive an alert and need to triage quickly.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## k3s System Logs — journalctl

k3s runs as a systemd service. All of its output — including logs from the embedded API server,
controller manager, scheduler, etcd, containerd, Flannel, and CoreDNS — is captured by journald.

### Basic Usage

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
# Follow k3s server logs in real time (runs until Ctrl-C, so run it on its own):
#   sudo journalctl -u k3s -f

# Last 200 lines (no pager)
sudo journalctl -u k3s -n 200 --no-pager

# Logs since a specific time
sudo journalctl -u k3s --since "2026-03-01 06:00:00"

# Logs between two times
sudo journalctl -u k3s \
  --since "2026-03-01 06:00:00" \
  --until "2026-03-01 06:30:00"

# Show logs from the current boot only
sudo journalctl -u k3s -b

# Output as JSON (useful for log shippers)
sudo journalctl -u k3s -o json | jq .
```

### Agent Node Logs

```bash
# On an agent node, the service is k3s-agent (not k3s)
sudo journalctl -u k3s-agent -n 200 --no-pager
# Follow live (runs until Ctrl-C):
#   sudo journalctl -u k3s-agent -f
```

### Log Levels

k3s uses logrus for structured logging. By default it logs at `info`. k3s does **not** accept a
`--log-level` flag — debug logging is a single boolean: the `--debug` flag (or `debug: true` in
`/etc/rancher/k3s/config.yaml`). Messages are tagged `level=info|warning|error|fatal`; `--debug`
adds `level=debug` lines.

| Level | How it appears | Notes |
|---|---|---|
| `debug` | enable with `--debug` / `debug: true` | Development and detailed tracing |
| `info` | default | Normal operations |
| `warning` | always emitted | Warning conditions |
| `error` | always emitted | Errors |
| `fatal` | always emitted | Fatal errors causing exit |

To temporarily enable debug logging, set it in the config file and restart:

```bash
# Enable debug logging via the k3s config file (added only once)
sudo grep -qx 'debug: true' /etc/rancher/k3s/config.yaml 2>/dev/null \
  || echo 'debug: true' | sudo tee -a /etc/rancher/k3s/config.yaml
sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
sudo journalctl -u k3s --since "2 min ago" --no-pager | grep -c 'level=debug'
```

Look at the debug output now. When you are done, remove the line and restart again:

```bash
sudo sed -i '/^debug: true$/d' /etc/rancher/k3s/config.yaml
sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
```

### What to Look For in k3s Logs

```bash
# Find errors and warnings (logrus format)
sudo journalctl -u k3s | grep -E "level=error|level=warning|level=warn"

# Find standard log format errors
sudo journalctl -u k3s | grep -iE "ERROR|WARN|FATAL"

# Filter for a specific component
sudo journalctl -u k3s | grep -i etcd
sudo journalctl -u k3s | grep -i flannel
sudo journalctl -u k3s | grep -i "kube-apiserver"
sudo journalctl -u k3s | grep -i "controller-manager"

# Certificate / TLS issues in the last hour (to watch live, run
# "sudo journalctl -u k3s -f | grep ..." on its own and stop it with Ctrl+C)
sudo journalctl -u k3s --since "1 hour ago" --no-pager | grep -i "certificate\|tls\|x509\|expired"

# OOM or resource pressure
sudo journalctl -u k3s --since "1 hour ago" --no-pager | grep -iE "oom|evict|pressure"

# etcd issues
sudo journalctl -u k3s --since "1 hour ago" --no-pager | grep -i "etcd\|raft\|election\|heartbeat"
```

### Common k3s Log Messages and Their Meaning

| Log message | Meaning | Action |
|---|---|---|
| `level=error msg="Failed to get lease"` | etcd election issue | Check etcd cluster health |
| `level=warn msg="Node is not ready"` | kubelet not reporting in | Check agent logs |
| `msg="certificate has expired"` | TLS cert expired | Rotate certificates |
| `msg="failed to connect to peer"` | etcd peer connectivity | Check network between nodes |
| `msg="no space left on device"` | Disk full | Free disk space immediately |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pod Logs — kubectl logs

`kubectl logs` reads from the container's stdout/stderr stream as captured by containerd.

### Basic Usage

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Logs from a pod (last container's stdout)
kubectl logs "${POD}"

# Logs from a specific container in a multi-container pod
kubectl logs "${POD}" -c "${CONTAINER}"

# Logs from all containers in a pod
kubectl logs "${POD}" --all-containers=true

# Stream logs in real time (follow; Ctrl+C to stop). Run it on its own:
#   kubectl logs "${POD}" -f
```

### Essential Flags

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Show only the last 100 lines
kubectl logs "${POD}" --tail=100

# Show logs from the last 30 minutes
kubectl logs "${POD}" --since=30m

# Show logs since a specific RFC3339 timestamp
kubectl logs "${POD}" --since-time="2026-03-01T06:00:00Z"

# Show logs from the PREVIOUS (crashed) container instance
kubectl logs "${POD}" --previous
# Alias: -p
kubectl logs "${POD}" -p

# Include timestamps from the container runtime
kubectl logs "${POD}" --timestamps=true

# Limit log stream to 5 MiB
kubectl logs "${POD}" --limit-bytes=5242880
```

### Init Container Logs

Init containers run before the main containers and can fail silently. Always check them when a pod
is stuck in `Init:CrashLoopBackOff` or `Init:0/1`.

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
INIT_CONTAINER="${INIT_CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$INIT_CONTAINER" != REPLACE_ME ] || echo "set POD INIT_CONTAINER first"

# List init containers in a pod
kubectl get pod "${POD}" -o jsonpath='{.spec.initContainers[*].name}'

# Get logs from a specific init container
kubectl logs "${POD}" -c "${INIT_CONTAINER}"

# Get previous init container logs after a crash
kubectl logs "${POD}" -c "${INIT_CONTAINER}" --previous
```

### Multi-Pod Log Streaming

`kubectl logs` targets a single pod. For streaming from multiple pods matching a label:

```bash
# Using kubectl directly (all matching pods; add -f to follow, Ctrl+C to stop)
kubectl logs -n my-app -l app=my-api --max-log-requests=10 --tail=20

# Using stern (third-party, multi-pod log viewer — install separately from
# https://github.com/stern/stern; it follows until Ctrl+C, so run it on its own):
#   stern -n my-app -l app=my-api
#   stern --namespace my-app "my-api.*" --since 1h
```

### Getting Logs for Completed / Evicted Pods

```bash
# Set these to your own values first (or export them once in your shell):
JOB_NAME="${JOB_NAME:-REPLACE_ME}"
POD="${POD:-REPLACE_ME}"
[ "$JOB_NAME" != REPLACE_ME ] && [ "$POD" != REPLACE_ME ] || echo "set JOB_NAME POD first"

# Get logs from a completed Job pod
kubectl logs job/"${JOB_NAME}"

# Get previous container logs after a CrashLoop
kubectl logs "${POD}" -p --tail=200

# List all pods including Completed
kubectl get pods -A --field-selector=status.phase!=Running
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pod Log Lifecycle

Understanding where logs live and when they are lost:

```mermaid
sequenceDiagram
    participant App as "Application Process"
    participant CRI as "containerd (CRI)"
    participant Node as "Node Filesystem"
    participant K8s as "kubectl logs"

    App->>CRI: writes to stdout / stderr
    CRI->>Node: rotates log files
    Note over Node: /var/log/pods/ns/pod/container/0.log
    K8s->>Node: reads log file via kubelet API
    Note over Node: Log retained while pod exists
    Note over Node: Rotation: kubelet default 5 files / 10 MiB per container
    Note over Node: Deleted when pod is GC'd
```

### Log File Location on Node

```bash
# Set these to your own values first (or export them once in your shell):
NS="${NS:-REPLACE_ME}"
POD="${POD:-REPLACE_ME}"
POD_UID="${POD_UID:-REPLACE_ME}"   # not UID: bash's UID is read-only
CONTAINER="${CONTAINER:-REPLACE_ME}"
CONTAINER_ID="${CONTAINER_ID:-REPLACE_ME}"
[ "$NS" != REPLACE_ME ] && [ "$POD" != REPLACE_ME ] && [ "$POD_UID" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] && [ "$CONTAINER_ID" != REPLACE_ME ] || echo "set NS POD POD_UID CONTAINER CONTAINER_ID first"

# Pod logs are stored at (on the node):
sudo ls /var/log/pods/"${NS}"_"${POD}"_"${POD_UID}"/"${CONTAINER}"/
# 0.log      <- current log file
# 0.log.gz   <- rotated / compressed

# Symlinked from:
ls /var/log/containers/
# $POD_$NS_$CONTAINER-$CONTAINER_ID.log -> /var/log/pods/...
```

### When Logs Are Lost

- Pod is deleted (GC removes log files after a configurable period)
- Node disk pressure triggers kubelet log rotation / cleanup
- Container restarted: previous logs accessible only via `--previous` for the **immediately prior**
  run; older runs are gone
- Node is replaced or reimaged

This is why log aggregation (Loki/EFK) is essential for any production cluster.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Kubernetes Events

Kubernetes Events are ephemeral API objects that record what happened to resources. They are stored
in etcd and expire after ~1 hour by default. Events are the first place to look when a pod is
stuck in `Pending`, `ContainerCreating`, or has unexpected restarts.

### Basic Commands

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# All events in current namespace
kubectl get events

# All events cluster-wide
kubectl get events -A

# Events for a specific resource (shown at bottom of describe output)
kubectl describe pod "${POD}"

# Events sorted by time (most recent last)
kubectl get events --sort-by='.metadata.creationTimestamp'

# Filter only Warning events
kubectl get events --field-selector type=Warning

# Filter events for a specific object
kubectl get events \
  --field-selector involvedObject.name="${POD}"

# Wide output — shows the object, reason, message, count
kubectl get events -A -o wide

# Watch events as they arrive (live stream)
kubectl get events -A -w
```

### Sorting Events by Most Recent First

The default sort puts most recent events last. To reverse:

```bash
kubectl get events \
  --sort-by='.metadata.creationTimestamp' \
  -o json | jq '.items | reverse[] | [.lastTimestamp, .reason, .message] | @tsv' -r
```

### Custom Columns for Events

```bash
kubectl get events -A -o custom-columns=\
'TIME:.lastTimestamp,NS:.metadata.namespace,TYPE:.type,REASON:.reason,OBJECT:.involvedObject.name,MESSAGE:.message'
```

### Important Event Reasons and Their Meaning

| Reason | Type | Meaning |
|---|---|---|
| `Scheduled` | Normal | Pod assigned to a node |
| `Pulling` | Normal | Image pull started |
| `Pulled` | Normal | Image pulled successfully |
| `Created` | Normal | Container created |
| `Started` | Normal | Container started |
| `BackOff` | Warning | Container restart backoff |
| `Failed` | Warning | Container or operation failed |
| `FailedScheduling` | Warning | Scheduler could not place the pod |
| `FailedMount` | Warning | Volume mount failed |
| `OOMKilling` | Warning | Container OOM killed (only if node-problem-detector is installed; otherwise check `dmesg` and the pod's `lastState`) |
| `EvictionThresholdMet` | Warning | Node under memory/disk pressure |
| `NodeNotReady` | Warning | Node reporting not ready |
| `Unhealthy` | Warning | Readiness/liveness probe failed |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node Logs and dmesg

When pod or container diagnostics do not reveal the root cause, the issue may be at the node level:
OOM killer invocations, disk full conditions, kernel panics, hardware errors, or network driver
issues all appear in node-level logs rather than Kubernetes logs.

### dmesg — Kernel Ring Buffer

```bash
# Show the kernel ring buffer (most recent messages)
dmesg -T

# Filter for OOM killer messages
dmesg -T | grep -i "oom\|out of memory\|killed process"

# Filter for disk errors
dmesg -T | grep -iE "I/O error|EXT4-fs error|SCSI error|blk_update_request"

# Filter for network issues
dmesg -T | grep -iE "link is down|carrier lost|eth0|ens"

# Follow new kernel messages (like tail -f)
dmesg -Tw
```

### journalctl for Node-Level Issues

```bash
# All kernel messages via journald, live (runs until Ctrl-C, so run it on its own):
#   sudo journalctl -k -f

# Kernel messages from this boot
sudo journalctl -k -b

# OOM events
sudo journalctl -k | grep -i "oom\|out of memory"

# Systemd unit failures
systemctl --failed
sudo journalctl -p err -b --no-pager | tail -50

# Disk / filesystem errors
sudo journalctl -b | grep -iE "ext4|xfs|btrfs|I/O error|disk full"
```

### When to Check Node Logs

Check node-level logs when you see:

| Symptom | What to check |
|---|---|
| Pod OOMKilled (exit code 137) | `dmesg -T | grep oom` |
| PVC mount fails with I/O error | `dmesg -T | grep -i "i/o error"` |
| Node shows `MemoryPressure` condition | `free -h` + `dmesg | grep oom` |
| Node shows `DiskPressure` condition | `df -h` + `du -sh /var/lib/rancher/k3s/` |
| Unexpected node reboots | `sudo journalctl -b -1` (previous boot) |
| Network connectivity issues | `dmesg | grep -i "link is down"` |

### Checking Node Conditions

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Node conditions include MemoryPressure, DiskPressure, PIDPressure, NetworkUnavailable
kubectl describe node "${NODE}" | grep -A20 "Conditions:"

# Check allocatable vs actual resource usage
kubectl describe node "${NODE}" | grep -A5 "Allocatable:"
kubectl top node "${NODE}"   # requires metrics-server
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Audit Logging in k3s

The Kubernetes API server audit log records every request made to the API server: who made it, what
resource was accessed, what action was taken, and whether it succeeded. Audit logs are essential for
security forensics, compliance, and debugging mysterious state changes.

### Enabling Audit Logging in k3s

k3s passes audit flags directly to the embedded kube-apiserver via the `--kube-apiserver-arg` flag.

**Step 1: Create an audit policy file.** The block writes `/etc/k3s/audit-policy.yaml`. kube-apiserver will not start if the file named in `audit-policy-file` is missing, so write it before Step 2.

```bash
sudo mkdir -p /etc/k3s
sudo tee /etc/k3s/audit-policy.yaml > /dev/null <<'EOF'
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  # Rules are checked in order and the FIRST match wins,
  # so the specific rules come before the catch-all.

  # Ignore noisy read-only requests from system components
  - level: None
    users: ["system:kube-proxy"]
    verbs: ["watch", "list", "get"]

  - level: None
    nonResourceURLs:
      - "/healthz*"
      - "/readyz*"
      - "/livez*"
      - "/metrics"

  # Secrets: Metadata only. RequestResponse would write secret values
  # into the audit log in plain text.
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets"]
    omitStages:
      - RequestReceived

  # ConfigMap changes: log the full request and response
  - level: RequestResponse
    resources:
      - group: ""
        resources: ["configmaps"]
    verbs: ["create", "update", "patch", "delete"]
    omitStages:
      - RequestReceived

  # Everything else at the Metadata level (who, what resource, response code)
  - level: Metadata
    omitStages:
      - RequestReceived
EOF
sudo test -s /etc/k3s/audit-policy.yaml && echo "policy written"
```

**Step 2: Configure k3s to use the audit policy.**

```bash
# Use a drop-in file: appending to config.yaml can create a duplicate
# kube-apiserver-arg key. "kube-apiserver-arg+:" APPENDS to the list from
# config.yaml and earlier drop-ins. Without the "+" this file would REPLACE
# it and silently drop Module 09's admission-control and hardening flags.
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/50-audit.yaml > /dev/null <<'EOF'
kube-apiserver-arg+:
  - "audit-log-path=/var/lib/rancher/k3s/server/logs/audit.log"
  - "audit-policy-file=/etc/k3s/audit-policy.yaml"
  - "audit-log-maxage=30"       # Keep audit logs for 30 days
  - "audit-log-maxbackup=10"    # Keep 10 rotated audit log files
  - "audit-log-maxsize=100"     # Rotate when file reaches 100 MiB
EOF

# Restart only if the policy file exists (otherwise the API server will not start)
sudo test -s /etc/k3s/audit-policy.yaml && sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
```

**Step 3: Verify audit logging is active.**

```bash
command -v jq >/dev/null || sudo dnf install -y jq
sudo ls -la /var/lib/rancher/k3s/server/logs/audit.log
sudo tail -5 /var/lib/rancher/k3s/server/logs/audit.log | jq .
```

When you have finished this lesson, turn audit logging off again: the log grows with every API request. The block restarts k3s, so it does nothing until you set `REMOVE_AUDIT=yes` in its first line.

```bash
( REMOVE_AUDIT=REPLACE_ME   # set to yes to remove the audit drop-in and restart k3s
[ "$REMOVE_AUDIT" = yes ] || { echo "Skipped: set REMOVE_AUDIT=yes"; exit 0; }
sudo rm -f /etc/rancher/k3s/config.yaml.d/50-audit.yaml
sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
# keep the policy if Module 09's API-server flags still point at it
sudo grep -rqs 'audit-policy-file' /etc/rancher/k3s/config.yaml /etc/rancher/k3s/config.yaml.d/ \
  || sudo rm -f /etc/k3s/audit-policy.yaml
sudo sh -c 'rm -f /var/lib/rancher/k3s/server/logs/audit*.log'
)
```

### Reading Audit Logs

Audit log entries are JSON objects, one per line. Key fields:

```bash
# Who deleted something in the last hour?
sudo jq 'select(.verb == "delete") | {time: .requestReceivedTimestamp, user: .user.username, resource: .objectRef.resource, name: .objectRef.name}' \
  /var/lib/rancher/k3s/server/logs/audit.log

# All failed requests (responseStatus.code >= 400)
sudo jq 'select(.responseStatus.code >= 400) | {time: .requestReceivedTimestamp, code: .responseStatus.code, user: .user.username, url: .requestURI}' \
  /var/lib/rancher/k3s/server/logs/audit.log

# Who created or modified Secrets?
sudo jq 'select(.objectRef.resource == "secrets" and (.verb == "create" or .verb == "update" or .verb == "patch"))' \
  /var/lib/rancher/k3s/server/logs/audit.log
```

### Example Audit Policy for Compliance

```yaml
# Audit policy suitable for CIS Kubernetes Benchmark compliance
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  # First match wins: put exclusions and the secrets rule first
  - level: None
    resources:
      - group: ""
        resources: ["events"]   # Events are noisy, skip them
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets"]  # Never log secret values
  - level: RequestResponse
    users: ["admin"]          # Full audit trail for admin users
  - level: Metadata
    verbs: ["create", "update", "patch", "delete"]  # All mutations
  - level: Metadata             # Everything else at metadata level
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Container Runtime Logs — containerd

k3s uses containerd as its container runtime. When a pod fails to start or images fail to pull, the
containerd logs may reveal the root cause.

```bash
# Set these to your own values first (or export them once in your shell):
CONTAINER_ID="${CONTAINER_ID:-REPLACE_ME}"
IMAGE="${IMAGE:-REPLACE_ME}"
[ "$CONTAINER_ID" != REPLACE_ME ] && [ "$IMAGE" != REPLACE_ME ] || echo "set CONTAINER_ID IMAGE first"

# containerd logs (k3s bundles containerd into the k3s process)
# These appear within the k3s systemd journal:
sudo journalctl -u k3s | grep -i containerd

# Inspect container state via crictl (CRI CLI, bundled with k3s)
sudo /usr/local/bin/k3s crictl ps                          # List running containers
sudo /usr/local/bin/k3s crictl ps -a                       # All containers including stopped
sudo /usr/local/bin/k3s crictl logs "${CONTAINER_ID}"         # Logs for a specific container
sudo /usr/local/bin/k3s crictl inspect "${CONTAINER_ID}"      # Full JSON container spec + state
sudo /usr/local/bin/k3s crictl images                      # List cached images
sudo /usr/local/bin/k3s crictl pull "${IMAGE}"                # Pull an image manually
sudo /usr/local/bin/k3s crictl rmi "${IMAGE}"                 # Remove a cached image

# List pods known to containerd (at the CRI level)
sudo /usr/local/bin/k3s crictl pods

# Get image pull events (useful for ImagePullBackOff debugging)
sudo /usr/local/bin/k3s crictl pull nginx:badtag 2>&1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Structured Log Querying with jq

Many Kubernetes commands support `-o json` output. Combining this with `jq` enables powerful,
ad-hoc log analysis without a dedicated log aggregation platform.

### Practical jq Examples

```bash
# Get all pods that are NOT in Running phase
kubectl get pods -A -o json | jq \
  '.items[] | select(.status.phase != "Running") | {ns: .metadata.namespace, name: .metadata.name, phase: .status.phase}'

# Find containers with non-zero restart counts
kubectl get pods -A -o json | jq \
  '.items[].status.containerStatuses[]? | select(.restartCount > 0) | {name: .name, restarts: .restartCount}'

# Get the last termination reason for every container
kubectl get pods -A -o json | jq \
  '.items[] | {pod: .metadata.name, ns: .metadata.namespace, containers: [.status.containerStatuses[]? | {name: .name, lastState: .lastState.terminated}]}'

# Find pods using more memory than their limit (if metrics-server installed)
kubectl top pods -A --no-headers | awk '$4 > 500 {print $0}'

# Find all Warning events sorted by time
kubectl get events -A -o json | jq \
  '[.items[] | select(.type == "Warning")] | sort_by(.lastTimestamp) | reverse[] | {time: .lastTimestamp, ns: .metadata.namespace, reason: .reason, msg: .message}'

# Extract resource requests and limits from all pods
kubectl get pods -A -o json | jq \
  '[.items[] | {pod: .metadata.name, ns: .metadata.namespace, containers: [.spec.containers[] | {name: .name, requests: .resources.requests, limits: .resources.limits}]}]'
```

### Parsing k3s Journal Logs as JSON

```bash
# k3s logs can be output as JSON by journald
sudo journalctl -u k3s -o json | jq \
  'select(.PRIORITY == "3" or .PRIORITY == "4") | {time: .__REALTIME_TIMESTAMP, msg: .MESSAGE}'
```

### Using kubectl with Custom Columns

When you don't need the full JSON pipeline, custom columns are faster:

```bash
# Show pod name, node, phase, and IP
kubectl get pods -A -o custom-columns=\
'NS:.metadata.namespace,NAME:.metadata.name,NODE:.spec.nodeName,PHASE:.status.phase,IP:.status.podIP'

# Show container restart counts
kubectl get pods -A -o custom-columns=\
'NS:.metadata.namespace,NAME:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Log Aggregation with Loki (Preview)

Node-level log rotation and the ephemeral nature of pod logs make it essential to ship logs to a
centralised store for any production cluster. Grafana Loki is the recommended lightweight solution
for k3s.

### How Loki Works

Loki stores logs as compressed chunks in object storage (local filesystem, S3, or an S3-compatible store such as SeaweedFS). Unlike
Elasticsearch, Loki does not index log content — it indexes only metadata labels. This makes it
dramatically cheaper to run while still enabling powerful log queries via LogQL.

**Components:**
- **Grafana Alloy** — DaemonSet agent that collects pod logs and ships them to Loki (it replaces Promtail, which is end-of-life)
- **Loki** — Log storage and query engine
- **Grafana** — Visualisation and search UI (or use `logcli` from the command line)

### Installing Loki + Alloy on k3s

> **RAM:** on the 4 GB course node, Loki and Alloy are tight next to the Module 10 monitoring stack, if you still run it (Module 13 asked you to uninstall it; `helm list -A` shows what is installed). The values below run Loki as one small pod: they turn off the chart's memcached caches (the chunks cache alone requests several GB by default), the gateway, the canary, the Helm test pod and the rules sidecar, and cap Loki at 1 GiB of RAM with a 5 GiB volume.

Loki chart 7.x defaults to the scalable (read/write/backend) mode and refuses to render without a `schemaConfig`, so plain `--set` flags are not enough. Write a values file first (checked with `helm template` against chart 7.7.0):

```bash
cat > loki-values.yaml <<'EOF'
deploymentMode: SingleBinary   # one pod runs every Loki target (chart default: SimpleScalable)
loki:
  auth_enabled: false
  commonConfig:
    replication_factor: 1
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: filesystem
        schema: v13
        index:
          prefix: loki_index_
          period: 24h
  storage:
    type: filesystem
singleBinary:
  replicas: 1
  resources:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      memory: 1Gi
  persistence:
    size: 5Gi              # the course VM has a 20 GB disk
# No scalable-mode components
backend:
  replicas: 0
read:
  replicas: 0
write:
  replicas: 0
# The memcached caches request far more RAM than a 4 GB node has
chunksCache:
  enabled: false
resultsCache:
  enabled: false
# Extras a one-node lab does not need. Alloy writes straight to the loki
# Service on port 3100, so no gateway is needed. The Helm test needs the canary.
gateway:
  enabled: false
lokiCanary:
  enabled: false
test:
  enabled: false
sidecar:
  rules:
    enabled: false
EOF
```

```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update

# Install Loki (single binary, filesystem storage — suitable for small clusters)
helm upgrade --install loki grafana/loki \
  --version 7.7.0 \
  --namespace monitoring \
  --create-namespace \
  -f loki-values.yaml
kubectl -n monitoring rollout status statefulset/loki --timeout=300s
```

Install Grafana Alloy after you have written `alloy-values.yaml` in [Alloy Configuration for k3s](#alloy-configuration-for-k3s) below.

> **Note:** Promtail reached end-of-life; Grafana Alloy is the supported collector. Alloy is configured with its own River-style syntax instead of Promtail's YAML. The Loki chart settings above vary between chart majors. They match chart 7.7.0; with another chart version, run `helm show values grafana/loki --version VERSION` if an option is rejected (see the [monolithic install guide](https://grafana.com/docs/loki/latest/setup/install/helm/install-monolithic/)).

### Querying Logs with LogQL

```bash
# Port-forward to Loki in the background (stopped at the end of this block)
kubectl port-forward svc/loki -n monitoring 3100:3100 >/dev/null &
PF_PID=$!
sleep 3

# Install logcli
LOKI_VERSION=v3.7.11   # newer: https://github.com/grafana/loki/releases
curl -fsSL -o /tmp/logcli.zip \
  "https://github.com/grafana/loki/releases/download/${LOKI_VERSION}/logcli-linux-amd64.zip"
command -v unzip >/dev/null || sudo dnf install -y unzip
unzip -o /tmp/logcli.zip -d /tmp && sudo install /tmp/logcli-linux-amd64 /usr/local/bin/logcli

export LOKI_ADDR=http://localhost:3100

# Query: all logs from the my-app namespace in the last 1 hour
logcli query '{namespace="my-app"}' --since=1h

# Query: error logs from a specific app
logcli query '{namespace="my-app", app="my-api"} |= "ERROR"' --since=2h

# Query: structured log filter (JSON log lines)
logcli query '{namespace="my-app"} | json | level="error"' --since=1h

# Query: metric — log rate per second by namespace
logcli query 'sum by(namespace) (rate({namespace=~".+"}[5m]))'

# Stop the port-forward
kill "$PF_PID"
```

### Alloy Configuration for k3s

Alloy discovers pods through the Kubernetes API and reads their logs, so it needs no host
file mounts. This block writes `alloy-values.yaml`:

```bash
cat > alloy-values.yaml <<'EOF'
# alloy-values.yaml (values for the grafana/alloy chart)
controller:
  type: daemonset          # one collector per node
alloy:
  configMap:
    content: |
      // Only pods on this node: the chart sets HOSTNAME to the node name.
      // Without this, on several nodes every collector reads every pod's
      // logs and Loki stores each line once per node.
      discovery.kubernetes "pods" {
        role = "pod"
        selectors {
          role  = "pod"
          field = "spec.nodeName=" + coalesce(sys.env("HOSTNAME"), constants.hostname)
        }
      }

      discovery.relabel "pods" {
        targets = discovery.kubernetes.pods.targets
        rule {
          source_labels = ["__meta_kubernetes_namespace"]
          target_label  = "namespace"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_name"]
          target_label  = "pod"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_label_app"]
          target_label  = "app"
        }
      }

      loki.source.kubernetes "pods" {
        targets    = discovery.relabel.pods.output
        forward_to = [loki.process.pods.receiver]
      }

      loki.process "pods" {
        stage.json {
          expressions = { level = "level" }   # parse JSON log lines
        }
        stage.labels {
          values = { level = "" }             # add 'level' as a Loki label
        }
        forward_to = [loki.write.default.receiver]
      }

      loki.write "default" {
        endpoint {
          url = "http://loki.monitoring.svc.cluster.local:3100/loki/api/v1/push"
        }
      }
EOF
```

Then install Alloy with it:

```bash
# Grafana Alloy (log agent DaemonSet, app v1.22.0)
helm upgrade --install alloy grafana/alloy \
  --version 1.16.0 \
  --namespace monitoring \
  -f alloy-values.yaml
kubectl -n monitoring rollout status daemonset/alloy --timeout=180s
```

When you have finished with Loki, remove it and Alloy to free the memory and the 5 GiB volume. This deletes the stored logs, so the block does nothing until you set `REMOVE_LOKI=yes` in its first line. It leaves the rest of the `monitoring` namespace alone.

```bash
( REMOVE_LOKI=REPLACE_ME   # set to yes to remove Loki, Alloy and the Loki volume
[ "$REMOVE_LOKI" = yes ] || { echo "Skipped: set REMOVE_LOKI=yes"; exit 0; }
helm uninstall alloy -n monitoring --ignore-not-found --wait
helm uninstall loki -n monitoring --ignore-not-found --wait
kubectl -n monitoring delete pvc storage-loki-0 --ignore-not-found   # the Loki volume
rm -f loki-values.yaml alloy-values.yaml
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Cluster-Level Logging Options

For production clusters, implement a centralised logging solution that aggregates logs before they
are lost on the node.

| Approach | Description | Complexity |
|---|---|---|
| **Node agent (DaemonSet)** | Agent on each node reads log files and ships them | Low |
| **Sidecar container** | Sidecar reads app log files and ships them | Medium |
| **Direct write** | App writes directly to a log backend (no agent) | Medium |

### Popular Stacks

| Stack | Components | Notes |
|---|---|---|
| **Grafana Loki** | Grafana Alloy (agent) + Loki (storage) + Grafana (UI) | Lightweight; recommended for k3s |
| **EFK** | Fluentd/Fluent Bit + Elasticsearch + Kibana | Heavier; powerful querying |
| **ELK** | Logstash + Elasticsearch + Kibana | Traditional; resource-intensive |

### Fluent Bit (Lightweight Alternative)

Fluent Bit is an alternative to Alloy, not an addition: with the chart defaults it sends to an Elasticsearch host that the course cluster does not have. The block does nothing until you set `INSTALL_FLUENT_BIT=yes` in its first line, and the block after it removes it.

```bash
( INSTALL_FLUENT_BIT=REPLACE_ME   # set to yes to install Fluent Bit
[ "$INSTALL_FLUENT_BIT" = yes ] || { echo "Skipped: set INSTALL_FLUENT_BIT=yes"; exit 0; }
helm repo add fluent https://fluent.github.io/helm-charts
helm repo update
# Chart repo: https://github.com/fluent/helm-charts (pin a version with --version)
helm upgrade --install fluent-bit fluent/fluent-bit \
  --namespace logging \
  --create-namespace
)
```

```bash
helm uninstall fluent-bit -n logging --ignore-not-found --wait
kubectl delete namespace logging --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Command Reference Table

| Task | Command |
|---|---|
| View pod logs | `kubectl logs <pod>` |
| Stream pod logs | `kubectl logs <pod> -f` |
| Last N lines | `kubectl logs <pod> --tail=<N>` |
| Logs since duration | `kubectl logs <pod> --since=<duration>` (e.g., `30m`, `2h`) |
| Previous container | `kubectl logs <pod> -p` |
| Specific container | `kubectl logs <pod> -c <container>` |
| Init container logs | `kubectl logs <pod> -c <init-container-name>` |
| All containers | `kubectl logs <pod> --all-containers=true` |
| With timestamps | `kubectl logs <pod> --timestamps=true` |
| All events (namespace) | `kubectl get events` |
| All events (cluster) | `kubectl get events -A` |
| Warning events only | `kubectl get events --field-selector type=Warning` |
| Events for resource | `kubectl get events --field-selector involvedObject.name=<name>` |
| Watch events live | `kubectl get events -A -w` |
| k3s server logs | `sudo journalctl -u k3s -f` |
| k3s agent logs | `sudo journalctl -u k3s-agent -f` |
| k3s error lines only | `sudo journalctl -u k3s --no-pager \| grep -E 'level=(error\|fatal)'` |
| Kernel OOM messages | `dmesg -T | grep -i oom` |
| Node conditions | `kubectl describe node <node> | grep -A20 Conditions` |
| List CRI containers | `sudo /usr/local/bin/k3s crictl ps -a` |
| CRI container logs | `sudo /usr/local/bin/k3s crictl logs <container-id>` |
| CRI image list | `sudo /usr/local/bin/k3s crictl images` |
| Pod restart counts | `kubectl get pods -A -o json | jq '...'` |
| Audit log (recent) | `sudo tail -f /var/lib/rancher/k3s/server/logs/audit.log | jq .` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [k3s — Troubleshooting](https://docs.k3s.io/known-issues)
- [Kubernetes — Troubleshooting Applications](https://kubernetes.io/docs/tasks/debug/debug-application/)
- [Troubleshooting Cheatsheet](../cheatsheets/troubleshooting-cheatsheet.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

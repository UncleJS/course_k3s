# Node Drain and Cordon
> Module 14 · Lesson 02 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [cordon vs drain — What's the Difference](#cordon-vs-drain--whats-the-difference)
   - [When to use cordon only](#when-to-use-cordon-only)
   - [When to use drain](#when-to-use-drain)
2. [Node Cordon — Stop Scheduling](#node-cordon--stop-scheduling)
3. [Node Drain — Evict Pods Safely](#node-drain--evict-pods-safely)
   - [Drain Flags Explained](#drain-flags-explained)
4. [PodDisruptionBudgets and Drain](#poddisruptionbudgets-and-drain)
   - [How PDBs interact with drain](#how-pdbs-interact-with-drain)
   - [PDB Fields](#pdb-fields)
   - [PDB Examples](#pdb-examples)
   - [Diagnosing a PDB-blocked drain](#diagnosing-a-pdb-blocked-drain)
   - [Common PDB trap: `minAvailable` equals replica count](#common-pdb-trap-minavailable-equals-replica-count)
5. [DaemonSet Pods During Drain](#daemonset-pods-during-drain)
   - [Why `--ignore-daemonsets` is almost always required](#why---ignore-daemonsets-is-almost-always-required)
   - [What happens to DaemonSet pods during maintenance](#what-happens-to-daemonset-pods-during-maintenance)
   - [When DaemonSet pods DO prevent maintenance](#when-daemonset-pods-do-prevent-maintenance)
6. [Pods with Local Storage During Drain](#pods-with-local-storage-during-drain)
   - [Why local storage pods are special](#why-local-storage-pods-are-special)
   - [Assessing the risk](#assessing-the-risk)
   - [emptyDir use cases and their data loss implications](#emptydir-use-cases-and-their-data-loss-implications)
7. [Drain Timeouts and Force](#drain-timeouts-and-force)
   - [Timeout behaviour](#timeout-behaviour)
   - [When to use `--force`](#when-to-use---force)
   - [Drain decision flowchart](#drain-decision-flowchart)
8. [Handling Pods That Won't Drain](#handling-pods-that-wont-drain)
   - [Case 1 — PDB is too restrictive](#case-1--pdb-is-too-restrictive)
   - [Case 2 — Pod ignores SIGTERM / long termination grace period](#case-2--pod-ignores-sigterm--long-termination-grace-period)
   - [Case 3 — Orphaned pods (not managed by a controller)](#case-3--orphaned-pods-not-managed-by-a-controller)
   - [Case 4 — Timeout exceeded](#case-4--timeout-exceeded)
9. [Bringing a Node Back — Uncordon](#bringing-a-node-back--uncordon)
10. [Maintenance Windows — Full Procedure](#maintenance-windows--full-procedure)
   - [Step-by-step commands](#step-by-step-commands)
   - [Maintenance scheduling tips](#maintenance-scheduling-tips)
11. [Node Replacement](#node-replacement)
   - [Procedure for permanent node removal](#procedure-for-permanent-node-removal)
   - [PersistentVolume cleanup](#persistentvolume-cleanup)
   - [RBAC and label cleanup](#rbac-and-label-cleanup)
   - [Replacing with a new node of the same name](#replacing-with-a-new-node-of-the-same-name)
12. [Draining Multiple Nodes in HA Clusters](#draining-multiple-nodes-in-ha-clusters)
   - [Rules for HA Safety](#rules-for-ha-safety)
   - [Rolling Maintenance Script](#rolling-maintenance-script)
   - [HA etcd Quorum Reference](#ha-etcd-quorum-reference)
13. [Further Reading](#further-reading)

---

## cordon vs drain — What's the Difference

These two operations are often confused because `drain` implicitly performs a `cordon` first. Understanding the distinction helps you choose the right tool.

```mermaid
flowchart TD
    subgraph "cordon only"
        C1(["kubectl cordon node-1"]) --> C2["Node marked SchedulingDisabled"]
        C2 --> C3["Existing pods KEEP RUNNING"]
        C3 --> C4["New pods CANNOT be scheduled here"]
    end

    subgraph "drain (cordon + evict)"
        D1(["kubectl drain node-1"]) --> D2["Node marked SchedulingDisabled"]
        D2 --> D3["Eviction API called for each pod"]
        D3 --> D4["Pods terminated and rescheduled elsewhere"]
        D4 --> D5["Node is empty (except DaemonSets)"]
    end
```

### When to use cordon only

- You suspect a node has a problem and want to stop new pods landing on it while you investigate, without evicting existing workloads
- You want to prepare for a drain but need a grace period (e.g., wait for a maintenance window)
- You are adding a node back after maintenance and want to test scheduling before committing

### When to use drain

- Before performing OS-level maintenance (kernel upgrades, hardware changes, reboots)
- Before a k3s binary upgrade (optional but recommended)
- Before permanently removing a node from the cluster
- When you need the node to be completely empty before working on it

| Operation | Marks unschedulable | Evicts pods | Safe for running workloads |
|---|---|---|---|
| `cordon` | Yes | No | Yes — pods keep running |
| `drain` | Yes | Yes — via Eviction API | Depends on PDBs and grace period |
| `uncordon` | No (removes mark) | No | Yes |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node Cordon — Stop Scheduling

Cordoning a node marks it as `SchedulingDisabled`. The scheduler will not place **new** pods on the node, but existing pods continue to run.

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Cordon a node
kubectl cordon "${NODE}"

# Verify
kubectl get nodes
# NAME       STATUS                     ROLES   AGE
# worker-1   Ready,SchedulingDisabled   <none>  5d

# Uncordon (re-enable scheduling)
kubectl uncordon "${NODE}"
```

**When to cordon without draining:**
- You want to prevent new workloads while investigating an issue
- You are preparing to drain but want a grace period first
- You are adding the node back after maintenance and want to test it first

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node Drain — Evict Pods Safely

Draining a node:
1. Cordons the node (marks it `SchedulingDisabled`)
2. Evicts all pods using the Eviction API (respects PodDisruptionBudgets)
3. Waits for pods to terminate gracefully

Preview first. A dry run changes nothing, so it is safe on any cluster:

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Dry-run first — preview what will be evicted
kubectl drain "${NODE}" \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --dry-run=client
```

> **Multi-node clusters only.** On the single-node course cluster a real drain evicts every
> workload, and the pods stay `Pending` until you run `kubectl uncordon`. The block below needs
> `NODE` set to a real node name and refuses to run on a one-node cluster.

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  # Drain with an explicit timeout (the default is to wait forever)
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --timeout=120s
fi
```

### Drain Flags Explained

| Flag | Description |
|---|---|
| `--ignore-daemonsets` | Skip DaemonSet-managed pods (they cannot be evicted) |
| `--delete-emptydir-data` | Allow deletion of pods with `emptyDir` volumes (data is lost) |
| `--force` | Delete pods not managed by a ReplicaSet/StatefulSet/DaemonSet/Job |
| `--timeout` | Max time to wait for pods to terminate (0 = wait forever) |
| `--pod-selector` | Only evict pods matching this label selector |
| `--grace-period` | Override pod termination grace period (seconds) |
| `--dry-run=client` | Preview what would be drained without making changes |
| `--disable-eviction` | Use DELETE instead of Eviction API (bypasses PDBs) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PodDisruptionBudgets and Drain

A PodDisruptionBudget (PDB) ensures that a minimum number of pod replicas remain available during voluntary disruptions (like drains). The drain command will **wait** (and block) if evicting a pod would violate a PDB.

### How PDBs interact with drain

```mermaid
sequenceDiagram
    actor Op as Operator
    participant K as "kubectl drain"
    participant EVICT as "Eviction API"
    participant PDB as "PDB Controller"
    participant POD as "Pod (target)"

    Op->>K: kubectl drain node-1
    K->>K: Cordon node-1
    K->>EVICT: POST eviction for pod-a
    EVICT->>PDB: Check: would evicting pod-a violate PDB?
    alt PDB allows disruption
        PDB-->>EVICT: OK
        EVICT->>POD: SIGTERM
        POD-->>EVICT: Pod terminated
        EVICT-->>K: 200 OK
        K->>K: Continue to next pod
    else PDB blocks disruption
        PDB-->>EVICT: 429 Too Many Requests
        EVICT-->>K: 429 (retry)
        K->>K: Wait and retry (respects --timeout)
        Note over K: Drain blocked until<br/>PDB allows disruption
    end
```

### PDB Fields

| Field | Description |
|---|---|
| `minAvailable` | Minimum number (or %) of pods that must remain available |
| `maxUnavailable` | Maximum number (or %) of pods that can be unavailable |

You must specify exactly one of `minAvailable` or `maxUnavailable`.

### PDB Examples

```yaml
# Ensure at least 2 replicas of my-api are always available
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-api-pdb
  namespace: my-app
spec:
  minAvailable: 2
  selector:
    matchLabels:
      app: my-api
```

```yaml
# Allow at most 1 replica of my-worker to be unavailable at a time
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-worker-pdb
  namespace: my-app
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app: my-worker
```

```yaml
# Percentage-based: allow up to 25% unavailable
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-app-pdb
  namespace: my-app
spec:
  maxUnavailable: "25%"
  selector:
    matchLabels:
      app: my-app
```

### Diagnosing a PDB-blocked drain

```bash
# View PDB status — ALLOWED DISRUPTIONS shows how many pods can be disrupted now
kubectl get pdb -A
# NAME          MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
# my-api-pdb    2               N/A               1                     3d

# Detailed view — shows which pods the PDB covers
kubectl describe pdb my-api-pdb -n my-app

# See the current pod count vs the PDB requirement
kubectl get pods -n my-app -l app=my-api

# If the drain is stuck, check what's blocking it
kubectl get events -n my-app --sort-by=.lastTimestamp | grep -i disrupt
```

### Common PDB trap: `minAvailable` equals replica count

A PDB with `minAvailable: 3` on a deployment with 3 replicas will **permanently block all drains**. You can never drain any node because evicting any pod would drop below `minAvailable`. Scale up before draining:

Multi-node clusters only (see the [drain warning](#node-drain--evict-pods-safely)):

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  # Scale up temporarily to create room for the PDB
  kubectl scale deployment my-api -n my-app --replicas=4

  # Now drain succeeds (4 running, PDB needs 3, 1 can be disrupted)
  kubectl drain "${NODE}" --ignore-daemonsets --delete-emptydir-data

  # Scale back down after maintenance
  kubectl scale deployment my-api -n my-app --replicas=3
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DaemonSet Pods During Drain

DaemonSet pods are specifically designed to run on every node. Because they are managed by a DaemonSet controller that will immediately recreate them on the same node, they cannot meaningfully be evicted — the pod would just come back.

### Why `--ignore-daemonsets` is almost always required

Without `--ignore-daemonsets`, `kubectl drain` will refuse to proceed if any DaemonSet pods are running on the node. This makes the flag practically mandatory for most real clusters (which always have DaemonSets for logging, monitoring, networking, etc.).

```bash
# Without the flag — drain fails if DaemonSet pods exist
kubectl drain node-1 --delete-emptydir-data
# error: cannot delete DaemonSet-managed Pods (use --ignore-daemonsets to ignore):
#   kube-system/svclb-traefik-abcde-x7k2p, monitoring/node-exporter-xyz12

# With the flag — DaemonSet pods are skipped, everything else is evicted
kubectl drain node-1 \
  --ignore-daemonsets \
  --delete-emptydir-data
```

### What happens to DaemonSet pods during maintenance

DaemonSet pods **keep running** on the cordoned/drained node because:
- The DaemonSet controller does not evict pods from cordoned nodes
- Networking pods (ServiceLB `svclb-*`, or Calico/Cilium if you replaced flannel) must keep running during maintenance. k3s's default flannel is not a pod at all: it runs inside the k3s process
- Log collectors must keep running to capture logs from the OS-level maintenance work

After maintenance and uncordoning, DaemonSet pods continue running normally. Nothing needs to be done.

### When DaemonSet pods DO prevent maintenance

If a DaemonSet pod itself is the reason for the maintenance (e.g., updating the node exporter DaemonSet), you need to either:
1. Delete the pod manually — the DaemonSet will recreate it with the updated spec
2. Do a rolling update on the DaemonSet (handles this automatically across all nodes)

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ]; then
  echo "set POD first"
else
  # Force restart a specific DaemonSet pod (for debugging)
  kubectl delete pod "${POD}" -n kube-system

  # Rolling update of a DaemonSet (the node exporter from Module 10's kube-prometheus-stack)
  kubectl rollout restart daemonset/kube-prometheus-stack-prometheus-node-exporter -n monitoring
  kubectl rollout status daemonset/kube-prometheus-stack-prometheus-node-exporter -n monitoring
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pods with Local Storage During Drain

Pods that use `emptyDir` volumes (local ephemeral storage) require special handling during drains. The `--delete-emptydir-data` flag is required to evict them, and it comes with a data loss risk.

### Why local storage pods are special

`emptyDir` volumes are stored on the node's local filesystem. When a pod is evicted and rescheduled to another node, the emptyDir data from the original node is **permanently lost**. The pod starts fresh on the new node with an empty volume.

```bash
# Without --delete-emptydir-data — drain refuses to evict emptyDir pods
kubectl drain node-1 --ignore-daemonsets
# error: cannot delete Pods with local storage (use --delete-emptydir-data
# to override): my-app/my-cache-pod-xyz, my-app/my-temp-storage-pod-abc

# With the flag — data in emptyDir is lost when pod moves
kubectl drain node-1 \
  --ignore-daemonsets \
  --delete-emptydir-data   # ⚠ emptyDir data will be lost
```

### Assessing the risk

Before adding `--delete-emptydir-data`, understand what data is in each emptyDir volume:

```bash
# Find all pods with emptyDir volumes on a node
kubectl get pods --field-selector spec.nodeName=node-1 -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}: {range .spec.volumes[?(@.emptyDir)]}{.name}{" "}{end}{"\n"}{end}'

# For each pod, check what's actually stored in the emptyDir
kubectl exec -n my-app my-cache-pod -- ls -lh /cache
```

### emptyDir use cases and their data loss implications

| Use Case | Data Loss Risk | Safe to Drain? |
|---|---|---|
| Temporary files (`/tmp`) | No meaningful data | Safe |
| In-memory caches (Redis cache sidecar) | Cache will be cold after restart | Safe (will warm up) |
| Shared volume between init and app container | Data recreated by init container | Safe |
| Build artifacts, intermediate files | Regenerated by the workload | Safe |
| Actual application data stored in emptyDir | **Data permanently lost** | Unsafe — use PVC instead |

> **If a pod stores important data in emptyDir, that is a design problem.** Use a PersistentVolumeClaim backed by durable storage instead. emptyDir is for ephemeral data only.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Drain Timeouts and Force

### Timeout behaviour

By default, `kubectl drain` waits **indefinitely** for pods to terminate. This can cause a drain to hang if a pod is stuck in `Terminating` state. Use `--timeout` to set a maximum wait time:

```bash
# Wait at most 5 minutes for all pods to drain
kubectl drain node-1 \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --timeout=300s
```

If the timeout is reached, drain exits with an error and the node is left cordoned but with some pods still running. You must decide whether to retry, force, or abort.

### When to use `--force`

`--force` deletes pods that are **not managed by any controller** (not owned by a ReplicaSet, StatefulSet, DaemonSet, or Job). Without `--force`, drain refuses to delete these "unmanaged" pods.

Unmanaged pods are dangerous to force-delete because:
- There is no controller to recreate them
- Once deleted, they are gone permanently
- They may represent important workloads that were created manually

```bash
# Identify unmanaged pods before using --force
kubectl get pods -A \
  -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,OWNER:.metadata.ownerReferences[0].kind' \
  | grep '<none>'

# If you accept the risk of losing unmanaged pods
kubectl drain node-1 \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --force
```

### Drain decision flowchart

```mermaid
flowchart TD
    START(["kubectl drain stuck or failing"]) --> Q1{"Error message?"}

    Q1 -->|"cannot delete DaemonSet-managed Pods"| FIX1["Add --ignore-daemonsets"]
    Q1 -->|"cannot delete Pods with local storage"| FIX2["Add --delete-emptydir-data<br/>(check for data loss first)"]
    Q1 -->|"PDB blocking eviction"| Q2{"PDB legitimate?"}

    Q2 -->|"Yes - respect the PDB"| FIX3["Scale up replicas first<br/>then drain"]
    Q2 -->|"No - PDB is misconfigured"| FIX4["Fix PDB or delete it temporarily<br/>drain → restore PDB"]

    Q1 -->|"Pods not managed by controller"| Q3{"OK to lose those pods?"}
    Q3 -->|"Yes"| FIX5["Add --force"]
    Q3 -->|"No"| FIX6["Migrate pods first<br/>(kubectl get pod -o yaml → apply elsewhere)"]

    Q1 -->|"Timeout exceeded"| Q4{"Pod stuck Terminating?"}
    Q4 -->|"Yes"| FIX7["kubectl delete pod --grace-period=0 --force"]
    Q4 -->|"No - just slow"| FIX8["Increase --timeout or wait"]

    FIX1 --> RETRY["Retry drain"]
    FIX2 --> RETRY
    FIX3 --> RETRY
    FIX4 --> RETRY
    FIX5 --> RETRY
    FIX6 --> RETRY
    FIX7 --> RETRY
    FIX8 --> RETRY
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Handling Pods That Won't Drain

Sometimes a drain gets stuck. Here is how to diagnose and resolve each case.

### Case 1 — PDB is too restrictive

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
if [ "$NAME" = REPLACE_ME ] || [ "$NS" = REPLACE_ME ]; then
  echo "set NAME NS first"
else
  # Drain is stuck? Check what is blocking it
  kubectl get pdb -A
  kubectl describe pdb "${NAME}" -n "${NS}"
fi
```

If the PDB is blocking and you accept the risk, choose ONE of the two options below. Both are
multi-node only (see the [drain warning](#node-drain--evict-pods-safely)).

Option A: temporarily delete the PDB, drain, then re-apply it. Save the PDB first so you can
restore it:

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
NAME="${NAME:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
if [ "$NODE" = REPLACE_ME ] || [ "$NAME" = REPLACE_ME ] || [ "$NS" = REPLACE_ME ]; then
  echo "set NODE NAME NS first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  kubectl get pdb "${NAME}" -n "${NS}" -o yaml > my-pdb.yaml &&
  kubectl delete pdb "${NAME}" -n "${NS}" &&
  kubectl drain "${NODE}" --ignore-daemonsets --delete-emptydir-data
  kubectl apply -f my-pdb.yaml
fi
```

Option B (k8s 1.26+): use `--disable-eviction` to bypass PDBs:

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --disable-eviction=true
fi
```

### Case 2 — Pod ignores SIGTERM / long termination grace period

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
if [ "$NODE" = REPLACE_ME ] || [ "$POD" = REPLACE_ME ]; then
  echo "set NODE POD first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  # Check the pod's terminationGracePeriodSeconds
  kubectl get pod "${POD}" -o jsonpath='{.spec.terminationGracePeriodSeconds}'; echo

  # Force-shorten the grace period for the drain
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --grace-period=30
fi
```

### Case 3 — Orphaned pods (not managed by a controller)

Identify unmanaged pods before forcing. `--force` deletes them for good; nothing recreates them:

```bash
kubectl get pods -A \
  -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,OWNER:.metadata.ownerReferences[0].kind' \
  | grep '<none>'
```

Drain refuses to delete unmanaged pods without `--force` (multi-node only):

```bash
NODE="REPLACE_ME"   # the node to drain, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: a drain would leave every pod Pending; skipped"
else
  kubectl drain "${NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --force
fi
```

### Case 4 — Timeout exceeded

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ] || [ "$NS" = REPLACE_ME ]; then
  echo "set POD NS first"
else
  # A pod is stuck in Terminating — force-delete it
  kubectl delete pod "${POD}" -n "${NS}" --grace-period=0 --force

  # Note: This bypasses the graceful shutdown hook. Use only as a last resort.
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bringing a Node Back — Uncordon

After maintenance is complete and you have verified the node is healthy:

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Uncordon the node — re-enable scheduling
kubectl uncordon "${NODE}"

# Verify
kubectl get nodes

# Pods will gradually be scheduled onto the uncordoned node
# (existing pods on other nodes are NOT automatically moved back)
kubectl get pods -A -o wide | grep "${NODE}"
```

> **Note:** Uncordoning does not force existing pods to migrate back to the returned node. Pods stay on whatever node they were rescheduled to during the drain. Only new pods (from new deployments, scaling events, pod restarts) will be eligible to land on the uncordoned node. If you need pods re-balanced, you can restart deployments manually or use a cluster re-balancer like Descheduler.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Maintenance Windows — Full Procedure

A complete end-to-end playbook for a node maintenance window. Follow these steps in order.

```mermaid
sequenceDiagram
    actor Op as Operator
    participant TICKET as "Change Ticket"
    participant K8S as "Kubernetes API"
    participant NODE as "Target Node"
    participant PODS as "Pod Workloads"

    Op->>TICKET: Open change ticket, notify team
    Op->>K8S: kubectl get nodes (verify healthy)
    Op->>K8S: k3s etcd-snapshot save (backup)
    Op->>K8S: kubectl drain --dry-run (preview)

    alt PDB conflict found
        Op->>K8S: Scale up replicas or fix PDB
    end

    Op->>K8S: kubectl cordon node-1
    Op->>K8S: kubectl drain node-1 (evict pods)
    K8S->>PODS: Evict via Eviction API (respect PDBs)
    PODS-->>K8S: Pods terminated and rescheduled

    Op->>NODE: Perform maintenance (OS patch / hardware)
    NODE-->>Op: Maintenance complete

    Op->>NODE: Verify node health (journalctl, dmesg)
    Op->>K8S: kubectl uncordon node-1
    K8S-->>PODS: New pods can schedule on node-1 again

    Op->>K8S: kubectl get pods -A (smoke test)
    Op->>TICKET: Close change ticket, notify team
```

### Step-by-step commands

```bash
( NODE="worker-1"   # the worker you are maintaining
# Refuse on a single-node cluster or an unknown node: draining the only node
# stops every workload, and step 3 stops k3s.
kubectl get node "${NODE}" >/dev/null 2>&1 || { echo "node ${NODE} not found: set NODE to a worker"; exit 0; }
[ "$(kubectl get nodes --no-headers | wc -l)" -gt 1 ] || { echo "single-node cluster: nothing to drain to"; exit 0; }

# --- PRE-MAINTENANCE ---

# 1. Open change ticket and notify team before starting

# 2. Verify cluster health
kubectl get nodes
kubectl get pods -A | grep -Ev 'Running|Completed|Succeeded'

# 3. Back up the datastore (on a server node)
# Single-server SQLite install (the course cluster): stop k3s, copy the db dir
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-maint-$(date +%Y%m%d-%H%M)"
sudo systemctl start k3s
# etcd (HA) only, instead: (sudo needs the full path, secure_path omits /usr/local/bin)
#   sudo /usr/local/bin/k3s etcd-snapshot save --name "pre-maint-$(date +%Y%m%d-%H%M)"

# 4. Dry-run drain to preview
kubectl drain ${NODE} \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --dry-run=client

# 5. Check PDB status
kubectl get pdb -A

# 6. If PDB conflicts, scale up first
# kubectl scale deployment my-api -n my-app --replicas=4

# --- DRAIN ---

# 7. Cordon (stops new pods scheduling, leaves existing pods running)
kubectl cordon ${NODE}

# 8. Drain (evicts all pods respecting PDBs)
kubectl drain ${NODE} \
  --ignore-daemonsets \
  --delete-emptydir-data \
  --timeout=300s

# 9. Verify node is empty (only DaemonSet pods should remain)
kubectl get pods -A -o wide | grep ${NODE}

# --- MAINTENANCE ---

# 10. Perform your maintenance work on the node
#     (OS patching, hardware replacement, k3s binary upgrade, etc.)

# 11. Verify node health after work
#     sudo journalctl -u k3s --since "5 minutes ago"
#     sudo dmesg | tail -20

# --- POST-MAINTENANCE ---

# 12. Uncordon the node
kubectl uncordon ${NODE}

# 13. Verify node is Ready
kubectl get node ${NODE}

# 14. Check pods rescheduled and stabilised
kubectl wait --for=condition=Ready pods --all -A --field-selector=status.phase=Running --timeout=300s
kubectl get pods -A -o wide

# 15. Run smoke tests specific to your application
# (e.g., curl the health endpoint of your service)

# 16. Close change ticket and notify team
)
```

### Maintenance scheduling tips

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Check when pods were last restarted (identify long-running pods at risk)
kubectl get pods -A \
  --sort-by='.status.startTime' \
  -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,STARTED:.status.startTime'

# Check node conditions before maintenance
kubectl describe node "${NODE}" | grep -A10 Conditions

# Verify no critical jobs are running
kubectl get jobs -A | grep -v Complete
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node Replacement

Sometimes a node must be permanently removed from the cluster — hardware failure, decommission, or infrastructure changes. This is different from maintenance (temporary removal) and requires additional cleanup.

### Procedure for permanent node removal

> **Multi-node clusters only.** Never remove the only node: on the single-node course cluster there is nothing to replace it with. `worker-1` is an example name; set `OLD_NODE` to the real node name from `kubectl get nodes`.

Steps 1-3 run from the server (or your workstation):

```bash
OLD_NODE="worker-1"

# Stop if the node does not exist, or if it is the only node
if kubectl get node "${OLD_NODE}" >/dev/null && \
   [ "$(kubectl get nodes --no-headers | wc -l)" -gt 1 ]; then
  # Step 1: Cordon the node to prevent new pods
  kubectl cordon "${OLD_NODE}"

  # Step 2: Drain the node (evict all workloads)
  kubectl drain "${OLD_NODE}" \
    --ignore-daemonsets \
    --delete-emptydir-data \
    --timeout=300s \
    --force    # needed if orphaned pods exist

  # Step 3: Verify the node is empty
  kubectl get pods -A -o wide | grep "${OLD_NODE}"
else
  echo "STOP: wrong node name or single-node cluster"
fi
```

Step 4 uninstalls k3s **on the node being removed** (if it is still accessible). Uninstall it first: while k3s still runs there, the kubelet re-registers a deleted node.

> **Warning — destroys k3s and all its data on the machine where you run it.** Run this block ON THE REMOVED NODE only, never on a server you keep. The guard stops it if the hostname does not match `OLD_NODE`.

```bash
# Step 4: ON THE REMOVED NODE ONLY
( OLD_NODE="worker-1"
  [ "$(hostname)" = "$OLD_NODE" ] || { echo "wrong host: this is $(hostname), not $OLD_NODE"; exit 1; }
  if [ -x /usr/local/bin/k3s-agent-uninstall.sh ]; then
    sudo /usr/local/bin/k3s-agent-uninstall.sh      # agent node
  else
    sudo /usr/local/bin/k3s-uninstall.sh            # server node
  fi )
```

Back on the server, remove the node object:

```bash
# Step 5: Delete the node from the cluster
( OLD_NODE="worker-1"
  kubectl get node "${OLD_NODE}" >/dev/null 2>&1 || { echo "node ${OLD_NODE} not found: nothing to delete"; exit 0; }
  [ "$(kubectl get nodes --no-headers | wc -l)" -gt 1 ] || { echo "single-node cluster: not deleting the only node"; exit 0; }
  kubectl delete node "${OLD_NODE}" )
```

### PersistentVolume cleanup

If the removed node had locally provisioned PersistentVolumes (from local-path-provisioner), those volumes are backed by local node storage. After node removal they become orphaned:

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
OLD_NODE="${OLD_NODE:-worker-1}"   # the removed node, as in the steps above

# Find PVs pinned to the removed node (the node name is only in
# spec.nodeAffinity, not in the `kubectl get pv` columns)
kubectl get pv -o json | jq -r --arg n "${OLD_NODE}" '
  .items[]
  | select(any(.spec.nodeAffinity.required.nodeSelectorTerms[]?.matchExpressions[]?; .values[]? == $n))
  | "\(.metadata.name)  \(.spec.persistentVolumeReclaimPolicy)  \(.spec.claimRef.namespace)/\(.spec.claimRef.name)"'
```

Then delete what the list showed. **This deletes the claim and its volume object for good.**

```bash
# Set these from the list above first (or export them once in your shell):
PVC="${PVC:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
PV="${PV:-REPLACE_ME}"
if [ "$PVC" = REPLACE_ME ] || [ "$NS" = REPLACE_ME ] || [ "$PV" = REPLACE_ME ]; then
  echo "set PVC NS PV first"
else
  # Delete the bound PVC. Pods that use it stay Pending until the PVC is gone
  # and recreated (local-path then provisions a new volume on a live node)
  kubectl delete pvc "${PVC}" -n "${NS}"

  # For PVs with Retain policy (won't auto-delete), manually reclaim:
  kubectl delete pv "${PV}"
  # Note: the actual data on the node's disk is already gone with the node
fi
```

### RBAC and label cleanup

```bash
# Check if the node had special labels or taints referenced in policies
kubectl get node ${OLD_NODE} -o yaml | grep -A20 labels
kubectl get node ${OLD_NODE} -o yaml | grep -A10 taints

# If node-specific labels were used in NodeAffinity rules, update those deployments
kubectl get deployments -A -o json | jq -r '.items[]
  | select(.spec.template.spec.affinity.nodeAffinity != null)
  | "\(.metadata.namespace)/\(.metadata.name)"'
```

### Replacing with a new node of the same name

If you are replacing a node with a new one using the same hostname:

```bash
# 1. Delete the old node entry first
( OLD_NODE="${OLD_NODE:-worker-1}"
  kubectl get node "${OLD_NODE}" >/dev/null 2>&1 || { echo "node ${OLD_NODE} not found: nothing to delete"; exit 0; }
  [ "$(kubectl get nodes --no-headers | wc -l)" -gt 1 ] || { echo "single-node cluster: not deleting the only node"; exit 0; }
  kubectl delete node "${OLD_NODE}" )

```

On the **new node** (not on a server), install k3s as an agent with the cluster's node token. It re-registers with the same name.

```bash
# 2. ON THE NEW NODE
( SERVER_IP="REPLACE_ME"     # IP of a server node
  NODE_TOKEN="REPLACE_ME"    # sudo cat /var/lib/rancher/k3s/server/node-token (on a server)
  [ "$SERVER_IP" != REPLACE_ME ] && [ "$NODE_TOKEN" != REPLACE_ME ] || { echo "set SERVER_IP and NODE_TOKEN first"; exit 1; }
  ! systemctl is-active --quiet k3s || { echo "wrong host: k3s server runs here"; exit 1; }
  curl -sfL https://get.k3s.io | \
    K3S_URL="https://${SERVER_IP}:6443" \
    K3S_TOKEN="${NODE_TOKEN}" \
    sh - )
```

Back on the server:

```bash
# 3. Verify the new node registered
kubectl get node ${OLD_NODE}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Draining Multiple Nodes in HA Clusters

When you need to drain more than one node (e.g., cluster-wide OS patching), work through nodes **one at a time** to maintain availability.

### Rules for HA Safety

| Cluster Type | Max Nodes Drained Simultaneously |
|---|---|
| 3-node HA (all server) | **1** — drain only moves pods, but the maintenance that follows (stopping k3s, rebooting) takes that etcd member down; 2 down loses quorum |
| 3 servers + N workers | **1 server at a time**; workers can be drained in batches |
| Single server + N workers | Server last; workers in batches (respect PDBs) |

### Rolling Maintenance Script

This block writes the script to `rolling-maintenance.sh`; it does not run it. The script waits for ENTER after each node, so run it on its own with `bash rolling-maintenance.sh`, not by pasting it into your shell. On the single-node course cluster it finds no worker nodes and does nothing.

```bash
cat > rolling-maintenance.sh <<'EOF'
#!/usr/bin/env bash
# Drain and maintain all worker nodes one at a time
set -euo pipefail   # stop at the first failed drain
NODES=$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o name)

for node in ${NODES}; do
    node_name="${node#node/}"
    echo "==> Draining ${node_name}"
    kubectl drain "${node_name}" \
        --ignore-daemonsets \
        --delete-emptydir-data \
        --timeout=120s

    echo "==> Perform maintenance on ${node_name} (press ENTER when done)"
    read -r _

    echo "==> Uncordoning ${node_name}"
    kubectl uncordon "${node_name}"

    echo "==> Waiting 30s for pods to reschedule..."
    sleep 30

    kubectl get pods -A -o wide | grep "${node_name}" || true
done

echo "==> All worker nodes maintained."
EOF
chmod +x rolling-maintenance.sh
# Run it on its own (it waits for ENTER after each node):
#   bash rolling-maintenance.sh
```

### HA etcd Quorum Reference

Draining a server only evicts pods. Embedded etcd runs inside the k3s process, so the etcd member stays up until you stop k3s or reboot the node. Quorum is about how many k3s server processes are running in a 3-node etcd cluster:

```mermaid
flowchart LR
    N["3 of 3 servers running<br/>quorum needs 2"] -->|"stop k3s or reboot 1 server"| ONE["2 of 3 members up<br/>quorum kept: SAFE"]
    ONE -->|"stop k3s or reboot a 2nd server"| TWO["1 of 3 members up<br/>quorum LOST"]
```

> Never take two server nodes down (stop k3s or reboot) at the same time in a 3-node HA cluster. Finish one server and wait for it to be Ready before you start the next.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Kubernetes — Safely Drain a Node](https://kubernetes.io/docs/tasks/administer-cluster/safely-drain-node/)
- [Kubernetes — Disruptions & PodDisruptionBudget](https://kubernetes.io/docs/concepts/workloads/pods/disruptions/)
- [kubectl drain reference](https://kubernetes.io/docs/reference/generated/kubectl/kubectl-commands#drain)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

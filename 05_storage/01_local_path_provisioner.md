# Local Path Provisioner

> Module 05 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [What is the Local Path Provisioner?](#what-is-the-local-path-provisioner)
- [How the Provisioner Controller Loop Works](#how-the-provisioner-controller-loop-works)
- [Default StorageClass](#default-storageclass)
- [Creating a PVC](#creating-a-pvc)
  - [Access modes](#access-modes)
- [Using PVCs in Pods](#using-pvcs-in-pods)
- [Data Location and Node Locality](#data-location-and-node-locality)
- [Data Lifecycle: Create, Delete, and What Happens In Between](#data-lifecycle-create-delete-and-what-happens-in-between)
  - [The cleanup helper pod](#the-cleanup-helper-pod)
  - [What "Delete" reclaim policy means in practice](#what-delete-reclaim-policy-means-in-practice)
- [Customizing the Provisioner](#customizing-the-provisioner)
  - [Change the default storage path](#change-the-default-storage-path)
- [Per-Node Path Configuration](#per-node-path-configuration)
- [Production Limitations](#production-limitations)
  - [The capacity enforcement gotcha](#the-capacity-enforcement-gotcha)
- [When to Graduate to Longhorn or NFS](#when-to-graduate-to-longhorn-or-nfs)
- [Common Pitfalls](#common-pitfalls)
- [Lab](#lab)
  - [Exercise 1 — Basic PVC provisioning](#exercise-1--basic-pvc-provisioning)
  - [Exercise 2 — Data persistence through pod restart](#exercise-2--data-persistence-through-pod-restart)
  - [Clean up](#clean-up)
- [Further Reading](#further-reading)

---

## What is the Local Path Provisioner?

The **local-path-provisioner** is a storage provisioner bundled with k3s that automatically creates `PersistentVolumes` backed by directories on the node's local filesystem.

**No configuration required** — it works out of the box immediately after k3s installation. This makes it excellent for development, CI/CD environments, and small single-node production deployments where you need persistence without the complexity of a distributed storage system.

```mermaid
flowchart TD
    APP["Application Pod"] -->|"requests storage"| PVC["PersistentVolumeClaim<br/>storageClass: local-path<br/>storage: 1Gi"]
    PVC -->|"unbound"| PROV["local-path-provisioner Pod<br/>(kube-system namespace)"]
    PROV -->|"creates directory"| DIR["/var/lib/rancher/k3s/storage/<br/>pvc-abc123.../ (on node filesystem)"]
    PROV -->|"creates"| PV["PersistentVolume<br/>hostPath: /var/lib/rancher/k3s/storage/..."]
    PV -->|"bound"| PVC
    PVC -->|"mounted into"| APP

    style APP fill:#6366f1,color:#fff
    style DIR fill:#f59e0b,color:#fff
    style PROV fill:#22c55e,color:#fff
```

The provisioner is implemented as a standard Kubernetes controller — a pod running in `kube-system` that watches for unbound PVCs using the `local-path` StorageClass and acts on them.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## How the Provisioner Controller Loop Works

Understanding the provisioner's reconciliation loop helps you reason about timing, failures, and what to do when things go wrong.

```mermaid
sequenceDiagram
    participant USER as "You (kubectl)"
    participant API as "k3s API Server"
    participant PROV as "local-path-provisioner"
    participant NODE as "Node filesystem"

    USER->>API: kubectl apply pvc.yaml
    API-->>USER: PVC created (status: Pending)

    Note over PROV: Controller watches for Pending PVCs<br/>with storageClass=local-path

    USER->>API: kubectl apply pod.yaml (uses PVC)
    API->>API: Scheduler assigns pod to node-1
    API-->>PROV: Watch event: PVC Pending + consumer pod on node-1

    PROV->>NODE: mkdir /var/lib/rancher/k3s/storage/pvc-abc123.../
    PROV->>API: Create PV (hostPath, node affinity: node-1)
    API->>API: Bind PVC → PV
    API-->>PROV: PVC Bound
    API->>NODE: kubelet mounts /var/lib/rancher/k3s/storage/pvc-abc123.../ into pod
    NODE-->>API: Volume mounted successfully
    API-->>USER: Pod Running
```

Key observations from this flow:

1. **WaitForFirstConsumer**: The PV is not created when the PVC is created — it's created when the first pod consuming the PVC is scheduled. This is why `kubectl get pvc` shows `Pending` until you deploy a pod.

2. **Node affinity**: The PV is created with a node affinity binding it to the node where the pod was scheduled. This means the pod will always be scheduled back to that same node — Kubernetes honours the PV's node affinity.

3. **Sequential watch**: If the provisioner pod is down or restarting, PVC provisioning is paused. The provisioner will catch up when it comes back online.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Default StorageClass

k3s marks `local-path` as the **default** StorageClass. Any PVC without an explicit `storageClassName` will use it automatically.

```bash
kubectl get storageclass
# NAME                   PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION
# local-path (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false
```

| Setting | Value | Meaning |
|---------|-------|---------|
| `Provisioner` | `rancher.io/local-path` | The provisioner controller responsible |
| `ReclaimPolicy` | `Delete` | Directory is deleted when PVC is deleted — **data is permanently gone** |
| `VolumeBindingMode` | `WaitForFirstConsumer` | PV is created when a pod actually needs it, not when PVC is created |
| `AllowVolumeExpansion` | `false` | Cannot resize a volume after creation — size the PVC correctly upfront |

> **Setting a different default StorageClass:** If you install a second StorageClass (e.g., Longhorn) and want it to be the default, annotate it with `storageclass.kubernetes.io/is-default-class: "true"` and remove the annotation from `local-path`. You can only have one default StorageClass.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Creating a PVC

```bash
cat > pvc-local-path.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: my-data
  namespace: default
spec:
  accessModes:
    - ReadWriteOnce           # RWO: only one node can mount it at a time
  storageClassName: local-path
  resources:
    requests:
      storage: 1Gi            # requested size (not enforced at OS level)
EOF
kubectl apply -f pvc-local-path.yaml

# PVC shows Pending until a pod uses it (WaitForFirstConsumer)
kubectl get pvc
# NAME      STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
# my-data   Pending                                      local-path     5s
```

The PVC turns `Bound` once a pod uses it: the Deployment in the next section does that.

### Access modes

| Mode | Abbreviation | Meaning |
|------|-------------|---------|
| `ReadWriteOnce` | RWO | One node can read/write |
| `ReadOnlyMany` | ROX | Multiple nodes can read |
| `ReadWriteMany` | RWX | Multiple nodes can read/write |
| `ReadWriteOncePod` | RWOP | One pod can read/write (k8s 1.22+) |

> `local-path` only supports `ReadWriteOnce`. For `ReadWriteMany` (shared volumes across multiple pods on different nodes), use NFS or Longhorn with RWX support.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Using PVCs in Pods

```bash
cat > app-with-storage.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: app-with-storage
spec:
  replicas: 1          # RWO: extra replicas only work on the same node as the volume
  selector:
    matchLabels:
      app: app-with-storage
  template:
    metadata:
      labels:
        app: app-with-storage
    spec:
      containers:
        - name: app
          image: nginx:1.30-alpine
          volumeMounts:
            - name: data
              mountPath: /data    # where the volume appears inside the container
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: my-data   # must match PVC name
EOF
kubectl apply -f app-with-storage.yaml

# Now the PVC is Bound
kubectl wait --for=jsonpath='{.status.phase}'=Bound pvc/my-data --timeout=120s
kubectl get pvc
# NAME      STATUS   VOLUME            CAPACITY   ACCESS MODES   STORAGECLASS   AGE
# my-data   Bound    pvc-abc123...     1Gi        RWO            local-path     30s

# See the PV that was automatically created
kubectl get pv
```

```bash
# Find the pod by its label
kubectl wait --for=condition=Ready pod -l app=app-with-storage --timeout=120s
POD=$(kubectl get pod -l app=app-with-storage -o jsonpath='{.items[0].metadata.name}')

# Verify volume is mounted
kubectl exec "$POD" -- df -h /data
# Filesystem      Size  Used Avail Use% Mounted on
# /dev/sda1        50G  2.1G   48G   5% /data

# Write data
kubectl exec "$POD" -- sh -c "echo hello > /data/test.txt"
kubectl exec "$POD" -- cat /data/test.txt
# hello

# Delete pod — data persists on the node's filesystem
kubectl delete pod "$POD"
# Wait for the Deployment's replacement pod to start
kubectl wait --for=delete "pod/$POD" --timeout=60s
kubectl wait --for=condition=Ready pod -l app=app-with-storage --timeout=120s
NEW_POD=$(kubectl get pod -l app=app-with-storage -o jsonpath='{.items[0].metadata.name}')

# Verify data survived pod restart
kubectl exec "$NEW_POD" -- cat /data/test.txt
# hello ← data survived!
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Data Location and Node Locality

This is the most important characteristic of `local-path` to understand:

```mermaid
flowchart TD
    PV["PersistentVolume<br/>hostPath: /var/lib/rancher/k3s/storage/pvc-abc123/<br/>nodeAffinity: node-1"]
    PVC["PersistentVolumeClaim<br/>my-data"]
    POD1["Pod (scheduled on node-1)<br/>Mounts /var/lib/rancher/k3s/storage/pvc-abc123.../"]
    POD2["Pod (scheduled on node-2)<br/>Cannot mount — wrong node!"]
    PVC --> PV
    PV -->|"node affinity enforced"| POD1
    PV -.->|"BLOCKED by node affinity"| POD2
```

When `local-path` creates a PV, it embeds a `nodeAffinity` rule that binds the PV permanently to the node where it was first provisioned. The Kubernetes scheduler respects this affinity — it will only ever schedule pods that mount this PVC on that specific node.

```bash
# Pick the PV bound to the my-data claim
PV_NAME=$(kubectl get pvc my-data -o jsonpath='{.spec.volumeName}')

# Find where the PV data is stored
kubectl get pv "$PV_NAME" -o jsonpath='{.spec.hostPath.path}'
# /var/lib/rancher/k3s/storage/pvc-abc123-def456.../

# See the node affinity binding
kubectl get pv "$PV_NAME" -o jsonpath='{.spec.nodeAffinity}'
# {"required":{"nodeSelectorTerms":[{"matchExpressions":[{"key":"kubernetes.io/hostname","operator":"In","values":["node-1"]}]}]}}

# On the node itself
sudo ls /var/lib/rancher/k3s/storage/
sudo ls /var/lib/rancher/k3s/storage/pvc-abc123.../
# your-files-are-here
```

> **Critical implication:** If `node-1` fails permanently and you delete the pod, the pod cannot be rescheduled on `node-2` because the PVC is bound to a PV with node affinity for `node-1`. Your application is stuck until `node-1` comes back online — or you accept data loss and recreate the PVC.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Data Lifecycle: Create, Delete, and What Happens In Between

Understanding the complete lifecycle prevents data loss surprises.

```mermaid
flowchart LR
    CREATE["kubectl apply pvc.yaml"] -->|"Pending"| WAIT["WaitForFirstConsumer<br/>(PV not yet created)"]
    WAIT -->|"Pod scheduled on node-1"| PROVISION["Provisioner creates:<br/>- directory on node-1<br/>- PV with node affinity<br/>- binds PVC to PV"]
    PROVISION -->|"PVC: Bound"| USE["Pod uses volume<br/>read/write data"]
    USE -->|"kubectl delete pod"| RETAIN["Data stays on node-1<br/>PVC still Bound<br/>PV still exists"]
    RETAIN -->|"New pod starts"| USE
    USE -->|"kubectl delete pvc"| DELETE["Provisioner runs cleanup helper pod:<br/>rm -rf /var/lib/rancher/k3s/storage/pvc-abc123/<br/>PV deleted"]
    DELETE -->|"Data permanently gone"| GONE["Storage freed"]
```

### The cleanup helper pod

When a PVC is deleted, the provisioner does NOT simply `rm -rf` on the host — it launches a short-lived **helper pod** (a plain Pod, not a Job):

```bash
# Look for the helper pod right after you delete a PVC (it lives only a few seconds;
# to watch live, run "kubectl get pods -n kube-system -w" on its own and press Ctrl-C)
kubectl get pods -n kube-system | grep helper-pod || echo "No helper pod right now"
# NAME                                      READY   STATUS      RESTARTS   AGE
# helper-pod-delete-pvc-abc123-def456-...   0/1     Completed   0          3s
```

This design avoids needing elevated host permissions directly in the provisioner — the helper pod runs with specific privileges only during cleanup.

### What "Delete" reclaim policy means in practice

With `ReclaimPolicy: Delete` (the default):
- Delete the PVC → provisioner deletes the directory → data is **permanently gone**
- There is no recycle bin or soft delete

If you want to keep data even after PVC deletion, you have two options:
1. **Before deleting**: copy data off the cluster first (`kubectl cp pod:/data /local/backup`)
2. **Change reclaim policy**: `kubectl patch pv <pv-name> -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'` — the PV and data will survive PVC deletion (you must manually delete the PV later)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Customizing the Provisioner

### Change the default storage path

> **k3s re-applies its packaged manifests on every start.** The `local-path-config` ConfigMap comes from `/var/lib/rancher/k3s/server/manifests/local-storage.yaml`, so a `kubectl edit` is reverted the next time k3s restarts. To change only the default path, use the k3s flag instead. **Explanation only:** this moves every new volume of the cluster, so don't run it on the course node. On an SELinux host, give the new folder the same label as the default path first:
>
> ```text
> # On each server node
> sudo mkdir -p /var/k3s-storage
> sudo semanage fcontext -a -e /var/lib/rancher/k3s/storage /var/k3s-storage
> sudo restorecon -R /var/k3s-storage
> sudo mkdir -p /etc/rancher/k3s/config.yaml.d
> echo 'default-local-storage-path: "/var/k3s-storage"' | \
>   sudo tee /etc/rancher/k3s/config.yaml.d/50-storage.yaml
> sudo systemctl restart k3s
> # Undo: sudo rm /etc/rancher/k3s/config.yaml.d/50-storage.yaml; sudo systemctl restart k3s
> ```
>
> For other changes (such as per-node paths), disable the packaged copy (`disable: local-storage`, or create an empty `local-storage.yaml.skip` file next to it) and deploy your own edited copy of the manifest. The command below shows the current config; an edit made with `kubectl edit` does not survive a restart on its own.

```bash
# Show the current config. To change it, use the restart-safe methods in "Change the default storage path" above (a kubectl edit is reverted on restart)
kubectl get configmap local-path-config -n kube-system -o jsonpath='{.data.config\.json}'; echo
```

```json
{
  "nodePathMap": [
    {
      "node": "DEFAULT_PATH_FOR_NON_LISTED_NODES",
      "paths": ["/var/lib/rancher/k3s/storage"]
    }
  ]
}
```

Change the default path for all nodes:

```json
{
  "nodePathMap": [
    {
      "node": "DEFAULT_PATH_FOR_NON_LISTED_NODES",
      "paths": ["/var/k3s-storage"]
    }
  ]
}
```

After editing, restart the provisioner for the change to take effect on new PVs (existing PVs are not affected):

```bash
kubectl rollout restart deployment/local-path-provisioner -n kube-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Per-Node Path Configuration

Different nodes can use different storage paths — useful when some nodes have fast NVMe storage mounted at a specific path and others use a slower default disk:

```json
{
  "nodePathMap": [
    {
      "node": "DEFAULT_PATH_FOR_NON_LISTED_NODES",
      "paths": ["/var/lib/rancher/k3s/storage"]
    },
    {
      "node": "storage-node-01",
      "paths": ["/mnt/nvme0n1/k3s-storage"]
    },
    {
      "node": "storage-node-02",
      "paths": ["/mnt/nvme0n1/k3s-storage", "/mnt/nvme0n2/k3s-storage"]
    }
  ]
}
```

When multiple paths are specified for a node, the provisioner picks one of them at random for each new volume. This is not striping or RAID, but it spreads volumes across multiple disks.

> **Best practice:** Pin storage-heavy StatefulSets (databases, message queues) to the nodes with fast dedicated disks using node affinity or `nodeSelector`. Combine this with per-node path config to ensure the data lands on the fast disk.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Production Limitations

Before committing `local-path` to production, understand its hard limits:

```mermaid
graph TD
    LP["local-path-provisioner"] --> L1["Node-local only<br/>Data stays on one node"]
    LP --> L2["No replication<br/>Node failure = data loss"]
    LP --> L3["No expansion<br/>Cannot resize PVCs"]
    LP --> L4["No snapshots<br/>No CSI snapshot support"]
    LP --> L5["RWO only<br/>Cannot share across nodes"]
    LP --> L6["No capacity enforcement<br/>1Gi request ≠ 1Gi disk limit"]

    style L2 fill:#fee2e2
    style L3 fill:#fef3c7
    style L4 fill:#fef3c7
```

### The capacity enforcement gotcha

A `storage: 1Gi` request in a PVC does NOT create a 1 GiB disk quota. The provisioner simply creates a directory — there is no underlying disk partition. A pod can write 10 GiB to a "1Gi PVC" if the underlying disk has space. This means:

- PVC capacity is advisory, not enforced
- Disk monitoring on the node is critical
- One misbehaving pod can fill the entire node's disk and crash other pods

```bash
# Monitor disk usage on nodes
kubectl top nodes   # doesn't show disk, only CPU/memory

# For disk monitoring, you need a DaemonSet (node-exporter) or
# check the node directly:
sudo df -h /var/lib/rancher/k3s/storage/
sudo sh -c 'du -sh /var/lib/rancher/k3s/storage/*/'   # the folder is root-only
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## When to Graduate to Longhorn or NFS

Use the following decision criteria:

| Requirement | local-path | Longhorn | NFS |
|------------|-----------|---------|-----|
| Node failure tolerance | ❌ | ✅ (replicated) | ✅ |
| Multiple pods mounting same volume (RWX) | ❌ | ✅ (with extra config) | ✅ |
| Volume snapshots / backups | ❌ | ✅ | ❌ |
| Volume expansion | ❌ | ✅ | ✅ |
| Setup complexity | ✅ Zero | Medium | Low |
| Resource overhead | ✅ Minimal | Medium (CSI pods) | Low |
| Works on single node | ✅ | ✅ | ✅ |
| Works on multiple nodes | ⚠️ (node-locked) | ✅ | ✅ |

**Graduate to Longhorn when:**
- You have a multi-node cluster with stateful workloads (databases, queues)
- You need node failure tolerance
- You want snapshot-based backups integrated with Velero

**Graduate to NFS when:**
- You already have an NFS server in your environment
- Multiple pods on different nodes need to share data (`ReadWriteMany`)
- You need cross-cluster or cross-platform shared storage

**Stay on local-path when:**
- Single-node k3s (dev, CI, edge devices)
- Stateless workloads with cache volumes (data loss on pod restart is acceptable)
- Databases with their own replication (PostgreSQL streaming replication, MySQL Galera)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| PVC stuck `Pending` | No pod using it (WaitForFirstConsumer) | Normal — deploy a pod that mounts it |
| Pod stuck `Pending` after node change | `0/N nodes are available: N node(s) had volume node affinity conflict` | local-path PVCs are node-locked; pod must run on same node |
| Disk full — pods fail to start | `no space left on device` | Monitor disk on nodes; PVCs don't enforce capacity |
| Deleted PVC loses all data | Data gone permanently | ReclaimPolicy=Delete; backup data before deleting PVC |
| Scaled Deployment to 3 replicas | All replicas land on the one node that holds the volume | RWO is per node and the PV is pinned to its node; use one replica per PVC (StatefulSet) or RWX storage to spread pods |
| Provisioner pod restarted — PVC stuck Pending | Provisioner missed the event | `kubectl rollout restart deployment/local-path-provisioner -n kube-system` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Exercise 1 — Basic PVC provisioning

```bash
# 1. Create a PVC
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: lab-data
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: local-path
  resources:
    requests:
      storage: 500Mi
EOF

# 2. Check status (should be Pending — no consumer yet)
kubectl get pvc lab-data

# 3. Create a pod that uses it
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: data-writer
spec:
  containers:
    - name: writer
      image: busybox:1.38
      command: ['sh', '-c', 'echo "data written at $(date -u "+%Y-%m-%d %H:%M:%S")" > /data/log.txt && sleep 3600']
      volumeMounts:
        - name: storage
          mountPath: /data
  volumes:
    - name: storage
      persistentVolumeClaim:
        claimName: lab-data
EOF

# 4. Watch PVC become Bound
kubectl wait --for=jsonpath='{.status.phase}'=Bound pvc/lab-data --timeout=120s

# 5. Find where the data lives on the node
PV_NAME=$(kubectl get pvc lab-data -o jsonpath='{.spec.volumeName}')
kubectl get pv $PV_NAME -o jsonpath='{.spec.hostPath.path}'
```

### Exercise 2 — Data persistence through pod restart

```bash
# 1. Read the data from the pod (once it is running)
kubectl wait --for=condition=Ready pod/data-writer --timeout=120s
kubectl exec data-writer -- cat /data/log.txt

# 2. Delete the pod
kubectl delete pod data-writer

# 3. Check that PVC is still Bound (data survives)
kubectl get pvc lab-data

# 4. Create a new pod with the same PVC
kubectl run data-reader --image=busybox:1.38 \
  --overrides='{"spec":{"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"lab-data"}}],"containers":[{"name":"data-reader","image":"busybox:1.38","command":["cat","/data/log.txt"],"volumeMounts":[{"name":"d","mountPath":"/data"}]}],"restartPolicy":"Never"}}' \
  -- cat /data/log.txt

# Data is still there!
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/data-reader --timeout=60s
kubectl logs data-reader
```

### Clean up

```bash
kubectl delete pod data-writer data-reader --ignore-not-found
kubectl delete pvc lab-data --ignore-not-found
# The Deployment and PVC from the lesson sections above
kubectl delete deployment app-with-storage --ignore-not-found
kubectl delete pvc my-data --ignore-not-found
rm -f pvc-local-path.yaml app-with-storage.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [local-path-provisioner GitHub](https://github.com/rancher/local-path-provisioner)
- [Kubernetes Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)
- [Storage Classes](https://kubernetes.io/docs/concepts/storage/storage-classes/)
- [Module 05 Lesson 03: Longhorn Setup](03_longhorn_setup.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

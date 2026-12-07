# Persistent Volumes & PVCs

> Module 05 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Storage Concepts](#storage-concepts)
- [PersistentVolume (PV)](#persistentvolume-pv)
- [PersistentVolumeClaim (PVC)](#persistentvolumeclaim-pvc)
- [StorageClass](#storageclass)
- [Access Modes](#access-modes)
- [Access Mode Backend Support](#access-mode-backend-support)
- [Reclaim Policies](#reclaim-policies)
- [PV/PVC Lifecycle](#pvpvc-lifecycle)
- [PVC Lifecycle Flow](#pvc-lifecycle-flow)
- [Dynamic Provisioning Sequence](#dynamic-provisioning-sequence)
- [Volume Binding Modes](#volume-binding-modes)
- [Static vs Dynamic Provisioning](#static-vs-dynamic-provisioning)
- [Volume Snapshots](#volume-snapshots)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## Storage Concepts

```mermaid
graph TB
    subgraph "Developer"
        PVC["PersistentVolumeClaim<br/>I need 10Gi ReadWriteOnce"]
    end
    subgraph "Cluster Admin / Provisioner"
        SC["StorageClass<br/>local-path, longhorn, nfs"]
        PV["PersistentVolume<br/>10Gi on node-1 at /mnt/data"]
    end
    subgraph "Underlying Storage"
        DISK["Local disk / NFS / Block device"]
    end

    PVC -->|"binds via StorageClass"| PV
    PV --> DISK
    SC -->|"dynamically provisions"| PV

    style PVC fill:#6366f1,color:#fff
    style SC fill:#22c55e,color:#fff
    style PV fill:#f59e0b,color:#fff
```

The separation of concerns:
- **PV** — cluster-level resource representing actual storage
- **PVC** — namespace-level resource representing a storage request
- **StorageClass** — defines how PVs are provisioned dynamically

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PersistentVolume (PV)

A PV is a piece of storage provisioned by an admin or dynamically by a StorageClass:

```bash
# manual-pv.yaml — manual (static) PV, hostPath example
cat > manual-pv.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolume
metadata:
  name: manual-pv-01
  labels:
    type: local
spec:
  capacity:
    storage: 5Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  hostPath:
    path: /mnt/data/pv01
    type: DirectoryOrCreate
EOF
kubectl apply -f manual-pv.yaml
kubectl get pv
# NAME           CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS      STORAGECLASS   AGE
# manual-pv-01   5Gi        RWO            Retain           Available   manual         5s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PersistentVolumeClaim (PVC)

A PVC requests storage from the cluster:

```bash
cat > pvc.yaml <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: app-data
  namespace: production
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 2Gi
  storageClassName: local-path    # must match a StorageClass or PV's storageClassName
  # Optional: bind to specific PV
  # volumeName: manual-pv-01
  # Optional: label selector to match specific PVs
  # selector:
  #   matchLabels:
  #     type: local
EOF
kubectl create namespace production --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f pvc.yaml
kubectl get pvc -n production
# NAME       STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
# app-data   Pending                                      local-path     10s
# local-path uses WaitForFirstConsumer: the PVC binds once a pod uses it
```

Clean up these two examples (the PV keeps its `Retain` policy, so delete it by hand):

```bash
kubectl delete namespace production --ignore-not-found
kubectl delete pv manual-pv-01 --ignore-not-found
rm -f manual-pv.yaml pvc.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## StorageClass

StorageClasses define the type of storage and how it's provisioned:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fast-local
  annotations:
    storageclass.kubernetes.io/is-default-class: "false"
provisioner: rancher.io/local-path
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
allowVolumeExpansion: false
parameters:
  # provisioner-specific parameters
```

```bash
# List StorageClasses
kubectl get storageclass
kubectl get sc   # shorthand

# Set a StorageClass as default
kubectl patch storageclass local-path \
  -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

# Remove default from a StorageClass (old-default is a placeholder name)
# kubectl patch storageclass old-default \
#   -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Access Modes

| Mode | Short | Meaning |
|------|-------|---------|
| `ReadWriteOnce` | RWO | One node can read and write |
| `ReadOnlyMany` | ROX | Many nodes can read, none can write |
| `ReadWriteMany` | RWX | Many nodes can read and write |
| `ReadWriteOncePod` | RWOP | Only one **pod** can read and write (k8s 1.22+) |

```mermaid
graph LR
    subgraph "ReadWriteOnce (RWO)"
        N1["Node 1 - READ/WRITE"] --> V1[(Volume)]
        N2[Node 2 - BLOCKED] -. "x" .-> V1
    end
    subgraph "ReadWriteMany (RWX)"
        N3["Node 1 - READ/WRITE"] --> V2[(Volume)]
        N4["Node 2 - READ/WRITE"] --> V2
        N5["Node 3 - READ/WRITE"] --> V2
    end
```

> **k3s local-path** only supports `ReadWriteOnce`. For RWX, use NFS or Longhorn with the appropriate driver.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Access Mode Backend Support

Not every storage backend supports every access mode. Understanding which backend to reach for depends on what your workload needs:

```mermaid
graph LR
    subgraph "ReadWriteOnce"
        RWO1["local-path"]
        RWO2["Longhorn"]
        RWO3["AWS EBS"]
        RWO4["GCE PD"]
    end

    subgraph "ReadOnlyMany"
        ROX1["NFS"]
        ROX2["CephFS"]
        ROX3["Longhorn (read-only)"]
    end

    subgraph "ReadWriteMany"
        RWX1["NFS"]
        RWX2["CephFS"]
        RWX3["Azure File Share"]
        RWX4["Longhorn (RWX via NFS share-manager)"]
    end
```

Choosing the wrong access mode is a common source of `Pending` PVCs. For stateless workloads that need shared storage (e.g., multiple web server replicas reading the same assets), you must use an RWX-capable backend like NFS or CephFS. For databases and stateful apps that write to a single volume, RWO from local-path or Longhorn is the right choice.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Reclaim Policies

What happens to a PV when its PVC is deleted:

| Policy | Behavior | Use case |
|--------|---------|---------|
| `Delete` | PV and underlying storage deleted | Dynamic provisioning (default) |
| `Retain` | PV preserved, must be manually cleaned | Production data, audit trails |
| `Recycle` | Deprecated — do not use | — |

```bash
# Check PV's reclaim policy
PV_NAME=$(kubectl get pv -o jsonpath='{.items[*].metadata.name}' | awk '{print $1}')   # or pick one from: kubectl get pv
if [ -n "$PV_NAME" ]; then
  kubectl get pv "$PV_NAME" -o jsonpath='{.spec.persistentVolumeReclaimPolicy}'; echo
else
  echo "No PVs in the cluster yet"
fi

# Change reclaim policy (e.g., protect critical data). Not run here: a Retain PV
# stays behind after its PVC is deleted, and you must delete it by hand.
# kubectl patch pv "$PV_NAME" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PV/PVC Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Available : PV created (static or dynamic)
    Available --> Bound : PVC binds to PV
    Bound --> Released : PVC deleted
    Released --> Available : Reclaim policy = Recycle (deprecated)
    Released --> Deleted : Reclaim policy = Delete
    Released --> Failed : Automatic reclaim failed
    Deleted --> [*]

    note right of Bound
        PVC and PV are tied
        PV cannot be claimed by other PVCs
    end note

    note right of Released
        PV still exists but contains old data
        Must be manually reclaimed if Retain
    end note
```

```bash
# Full PVC lifecycle demo (labs/pvc-local-path.yaml holds a PVC and a pod that mounts it at /data)
cd ~/course_k3s/05_storage
kubectl apply -f labs/pvc-local-path.yaml

# Check PVC status (Bound once the pod is scheduled)
kubectl get pvc local-path-pvc

# Write to the volume from the pod
kubectl wait --for=condition=Ready pod/test-local-path --timeout=120s
kubectl exec test-local-path -- sh -c "echo data > /data/test.txt"

# Delete the pod (data stays)
kubectl delete pod test-local-path

# Delete the PVC (triggers PV deletion if policy=Delete)
kubectl delete pvc local-path-pvc

# Check PV is gone (or retained)
kubectl get pv
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PVC Lifecycle Flow

The following diagram traces the full path of a PVC from creation through use and deletion. Each state transition has concrete causes, and understanding them helps diagnose why a PVC is stuck at any given stage.

```mermaid
flowchart TD
    A(["PVC Created"]) --> B{"StorageClass<br/>exists?"}
    B -->|"No"| PEND["PVC: Pending<br/>(no provisioner)"]
    B -->|"Yes"| C{"Binding<br/>Mode?"}
    C -->|"Immediate"| D["Provisioner creates PV"]
    C -->|"WaitForFirstConsumer"| E["Wait for Pod<br/>to reference PVC"]
    E --> F["Pod scheduled<br/>to a node"]
    F --> D
    D --> G["PVC: Bound<br/>PV assigned"]
    G --> H["Pod mounts volume<br/>at specified path"]
    H --> I["App reads / writes data"]
    I --> J{"Pod deleted?"}
    J -->|"No"| I
    J -->|"Yes"| K["Volume unmounted<br/>PVC still Bound"]
    K --> L{"PVC deleted?"}
    L -->|"No"| K
    L -->|"Yes"| M["PV: Released"]
    M --> N{"Reclaim Policy?"}
    N -->|"Delete"| O(["PV and data deleted"])
    N -->|"Retain"| P(["PV remains — manual<br/>cleanup required"])

    style A fill:#6366f1,color:#fff
    style G fill:#22c55e,color:#fff
    style O fill:#ef4444,color:#fff
    style P fill:#f59e0b,color:#fff
```

Key insight: when `volumeBindingMode: WaitForFirstConsumer` is set (the default for `local-path`), the PVC stays `Pending` until a pod actually references it and gets scheduled. This is intentional — it ensures the PV is created on the same node where the pod will run, avoiding cross-node volume access issues.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Dynamic Provisioning Sequence

Dynamic provisioning removes the need for admins to pre-create PVs. The provisioner creates the PV on-demand in response to a PVC. Here is the exact sequence of interactions between the components:

```mermaid
sequenceDiagram
    participant Dev as Developer
    participant K8S as "Kubernetes API"
    participant SC as "StorageClass<br/>Provisioner"
    participant PV as "PersistentVolume"
    participant Pod as "Pod"

    Dev->>K8S: kubectl apply PVC (storageClass: local-path)
    Note over K8S: PVC status → Pending<br/>(WaitForFirstConsumer)
    Dev->>K8S: kubectl apply Pod (references PVC)
    K8S->>K8S: Scheduler picks a node for the Pod
    K8S->>SC: PVC annotated with selected node — notify provisioner
    SC->>K8S: Create PV on that node
    K8S->>PV: PV object created
    K8S->>K8S: Bind PVC to PV
    Note over K8S: PVC status → Bound
    K8S->>Pod: Pod starts on the selected node
    Pod->>PV: Mount volume at spec.volumes path
    Note over Pod,PV: Container reads/writes<br/>via mounted path
```

The provisioner is a controller (often a DaemonSet or Deployment) that watches for unbound PVCs matching its StorageClass. When it sees one, it allocates the underlying storage resource (a directory, a disk, a cloud volume) and creates a PV object. The Kubernetes control plane then performs the binding step automatically.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Volume Binding Modes

| Mode | Behavior | Best for |
|------|---------|---------|
| `Immediate` | PV created as soon as PVC is created | Network storage (NFS, cloud) |
| `WaitForFirstConsumer` | PV created when a pod needs it | Local storage (ensures same node) |

`WaitForFirstConsumer` is critical for `local-path` — it ensures the PV is created on the node where the pod will run.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Static vs Dynamic Provisioning

```mermaid
flowchart LR
    subgraph "Static Provisioning"
        ADMIN[Admin creates PV manually]
        ADMIN --> PV_S["PV: Available"]
        DEV_S[Dev creates PVC] --> PV_S
        PV_S -->|"Binds"| BOUND_S["PVC: Bound"]
    end
    subgraph "Dynamic Provisioning"
        DEV_D[Dev creates PVC with StorageClass]
        DEV_D --> SC_D[StorageClass]
        SC_D -->|"Calls provisioner"| PV_D[PV auto-created]
        PV_D -->|"Binds"| BOUND_D["PVC: Bound"]
    end
```

**Static:** Admin creates PVs ahead of time. PVCs are matched by size, access mode, and label selectors.

**Dynamic:** (preferred) StorageClass triggers automatic PV creation when a PVC is submitted.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Volume Snapshots

Supported by CSI drivers (Longhorn, etc.) — not available with local-path:

```yaml
# VolumeSnapshot (requires CSI snapshot controller)
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: my-snapshot
spec:
  volumeSnapshotClassName: longhorn
  source:
    persistentVolumeClaimName: my-data
```

```bash
# Snapshots need two parts: the snapshot CRDs and the snapshot-controller.
# 1. Install the snapshot CRDs
kubectl apply -f https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/v8.7.1/client/config/crd/snapshot.storage.k8s.io_volumesnapshotclasses.yaml
kubectl apply -f https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/v8.7.1/client/config/crd/snapshot.storage.k8s.io_volumesnapshotcontents.yaml
kubectl apply -f https://raw.githubusercontent.com/kubernetes-csi/external-snapshotter/v8.7.1/client/config/crd/snapshot.storage.k8s.io_volumesnapshots.yaml

# 2. Install the snapshot-controller (RBAC + Deployment in kube-system).
#    Without it, VolumeSnapshots never become ready.
kubectl apply -k 'https://github.com/kubernetes-csi/external-snapshotter/deploy/kubernetes/snapshot-controller?ref=v8.7.1'
kubectl -n kube-system rollout status deployment/snapshot-controller
```

Nothing else in this course needs them. To remove the controller and the CRDs again (this also deletes any VolumeSnapshots):

```bash
kubectl delete -k 'https://github.com/kubernetes-csi/external-snapshotter/deploy/kubernetes/snapshot-controller?ref=v8.7.1' --ignore-not-found
kubectl delete crd volumesnapshotclasses.snapshot.storage.k8s.io \
  volumesnapshotcontents.snapshot.storage.k8s.io \
  volumesnapshots.snapshot.storage.k8s.io --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| PVC stuck `Pending` | No matching PV or StorageClass | Check `kubectl describe pvc` for "no matching PV" or "no StorageClass" |
| Wrong `storageClassName` | PVC not binding | Ensure PVC and PV storageClassNames match exactly |
| Size mismatch | PVC doesn't bind to PV | PVC size must be ≤ PV size for static binding |
| Access mode mismatch | PVC doesn't bind | PVC access modes must be subset of PV's modes |
| `Delete` reclaim policy | Data lost on PVC delete | Change to `Retain` for important data |
| Pod won't start after node move | Pod `Pending`: `volume node affinity conflict` | local-path PVCs are node-local — don't reschedule to different nodes |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes PV Docs](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)
- [StorageClass Docs](https://kubernetes.io/docs/concepts/storage/storage-classes/)
- [CSI Volume Snapshots](https://kubernetes.io/docs/concepts/storage/volume-snapshots/)
- [Storage Cheatsheet](../cheatsheets/storage-cheatsheet.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

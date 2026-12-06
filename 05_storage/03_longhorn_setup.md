# Longhorn Setup

> Module 05 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [What is Longhorn?](#what-is-longhorn)
- [Longhorn Architecture](#longhorn-architecture)
- [Longhorn Component Flow](#longhorn-component-flow)
- [Volume Creation Sequence](#volume-creation-sequence)
- [Replica Placement Across Nodes](#replica-placement-across-nodes)
- [Prerequisites](#prerequisites)
- [Installing Longhorn](#installing-longhorn)
  - [Method 1: Helm (recommended)](#method-1-helm-recommended)
  - [Method 2: kubectl apply](#method-2-kubectl-apply)
  - [Method 3: k3s HelmChart CRD (auto-deploy)](#method-3-k3s-helmchart-crd-auto-deploy)
- [Accessing the Longhorn UI](#accessing-the-longhorn-ui)
- [Creating Volumes with Longhorn](#creating-volumes-with-longhorn)
- [Volume Replication](#volume-replication)
- [Longhorn Snapshots & Backups](#longhorn-snapshots--backups)
  - [Snapshots](#snapshots)
  - [Backups to S3](#backups-to-s3)
- [Monitoring Longhorn](#monitoring-longhorn)
- [Upgrading Longhorn](#upgrading-longhorn)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## What is Longhorn?

**Longhorn** is a cloud-native, distributed block storage system for Kubernetes, originally developed by Rancher Labs (now SUSE). It provides:

- **Replicated block storage** across multiple nodes
- **Volume snapshots** and backups to S3/NFS
- **Cross-node volume recovery** when a node fails
- **Built-in CSI driver** for Kubernetes integration
- **Web UI** for easy management

```mermaid
graph TB
    K8S["Kubernetes / k3s Workload"]
    CSI[Longhorn CSI Driver]
    LM[Longhorn Manager DaemonSet]
    LE[Longhorn Engine per-volume]

    subgraph "Node 1"
        R1[(Replica 1)]
    end
    subgraph "Node 2"
        R2[(Replica 2)]
    end
    subgraph "Node 3"
        R3[(Replica 3)]
    end

    K8S -->|"PVC"| CSI
    CSI --> LM
    LM --> LE
    LE --> R1 & R2 & R3

    style K8S fill:#6366f1,color:#fff
    style LE fill:#22c55e,color:#fff
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Longhorn Architecture

```mermaid
flowchart TD
    subgraph "Control Plane"
        LMG["Longhorn Manager DaemonSet — all nodes"]
        LUI[Longhorn UI Deployment]
        LUI --> LMG
    end

    subgraph "Data Plane (per volume)"
        ENG[Longhorn Engine one per volume]
        ENG -->|"sync writes"| R1[(Replica on Node 1)]
        ENG -->|"sync writes"| R2[(Replica on Node 2)]
        ENG -->|"sync writes"| R3[(Replica on Node 3)]
    end

    subgraph "CSI Layer"
        CSI[CSI Driver DaemonSet]
    end

    POD[Application Pod] --> CSI
    CSI --> ENG
    LMG --> ENG
```

| Component | Role |
|-----------|------|
| Longhorn Manager | Orchestrates volume creation, scheduling, recovery |
| Longhorn Engine | One per volume; handles replication to replicas |
| Replicas | Actual data storage on each node |
| CSI Driver | Standard Kubernetes storage interface |
| Instance Manager | Manages engine and replica processes |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Longhorn Component Flow

The following diagram shows how the Longhorn components relate at the infrastructure level, including the S3 backup target that enables off-cluster disaster recovery:

```mermaid
flowchart LR
    subgraph "Kubernetes Control Plane"
        CSI["CSI Driver<br/>(DaemonSet)"]
        LM["Longhorn Manager<br/>(DaemonSet — all nodes)"]
        LUI["Longhorn UI"]
        LUI --> LM
    end

    subgraph "Node 1"
        ENG1["Longhorn Engine<br/>(per volume)"]
        R1[("Replica 1")]
        ENG1 -->|"sync writes"| R1
    end

    subgraph "Node 2"
        ENG2["Longhorn Engine<br/>(same volume, active)"]
        R2[("Replica 2")]
        ENG2 -->|"sync writes"| R2
    end

    subgraph "Node 3"
        R3[("Replica 3")]
    end

    S3[("S3 Backup Target<br/>s3://bucket@region")]

    CSI --> LM
    LM --> ENG1
    ENG1 -->|"sync writes"| R3
    LM -->|"scheduled backup"| S3
```

The Longhorn Manager DaemonSet runs on every node and is the central brain — it receives provisioning requests from the CSI driver and decides where to place replicas based on available disk space, node availability, and replica count settings. Each volume gets its own dedicated Engine process, which means a slow or crashing volume is isolated from other volumes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Volume Creation Sequence

When a PVC is created with `storageClassName: longhorn`, the following sequence runs automatically:

```mermaid
sequenceDiagram
    participant Dev as "Developer"
    participant K8S as "Kubernetes API"
    participant CSI as "Longhorn CSI Driver"
    participant LM as "Longhorn Manager"
    participant ENG as "Longhorn Engine"
    participant N1 as "Node 1 Replica"
    participant N2 as "Node 2 Replica"
    participant N3 as "Node 3 Replica"

    Dev->>K8S: kubectl apply PVC (storageClass: longhorn)
    K8S->>CSI: CreateVolume RPC
    CSI->>LM: Request volume creation
    LM->>LM: Select nodes for replicas
    LM->>N1: Create replica process
    LM->>N2: Create replica process
    LM->>N3: Create replica process
    LM->>ENG: Start engine, connect to 3 replicas
    ENG-->>LM: Engine healthy
    LM-->>CSI: Volume created OK
    CSI-->>K8S: PV created and bound
    Note over K8S: PVC status → Bound
    Dev->>K8S: kubectl apply Pod (references PVC)
    K8S->>CSI: NodeStageVolume + NodePublishVolume RPC
    CSI->>ENG: Mount volume on node
    Note over ENG,N1: All writes replicated<br/>synchronously to all replicas
```

The three replica creation steps happen in parallel — Longhorn selects the best nodes based on available disk space and anti-affinity (it tries not to place two replicas on the same node). The PVC is `Bound` once the Longhorn volume and its PV exist. The engine itself starts only when a pod attaches the volume on a node.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Replica Placement Across Nodes

Longhorn's replica placement strategy is central to its HA guarantees. With 3 replicas across 3 nodes, the cluster can survive a complete node failure with zero data loss:

```mermaid
graph TD
    subgraph "3-Node k3s Cluster"
        subgraph "Node 1 (worker-01)"
            R1A[("Volume A<br/>Replica 1")]
            R2B[("Volume B<br/>Replica 2")]
        end

        subgraph "Node 2 (worker-02)"
            R1B[("Volume A<br/>Replica 2")]
            R2C[("Volume B<br/>Replica 3")]
        end

        subgraph "Node 3 (worker-03)"
            R1C[("Volume A<br/>Replica 3")]
            R2A[("Volume B<br/>Replica 1")]
        end
    end

    ENG_A["Engine A"] --> R1A & R1B & R1C
    ENG_B["Engine B"] --> R2A & R2B & R2C

    FAIL["Node 1 fails"] -.->|"💥"| R1A
    FAIL -.->|"💥"| R2B
    NOTE["Engines rebuild<br/>replicas on spare capacity"] --> ENG_A & ENG_B

    style FAIL fill:#fee2e2,color:#ef4444
    style NOTE fill:#fef9c3,color:#854d0e
```

Longhorn spreads replicas across nodes by default. If a node fails, the affected engine immediately detects the missing replica and triggers a rebuild on another healthy node. While a replica is missing, the volume is marked `Degraded` but stays readable and writable, because the engine writes to every healthy replica (there is no quorum). Only if all replicas are lost does the volume become `Faulted`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Prerequisites

> **Version note:** This lesson uses Longhorn 1.13.0, which requires Kubernetes 1.34 or newer (k3s v1.34+). The V2 data engine is generally available since 1.12 but has extra node requirements (hugepages, NVMe kernel modules); this course uses the default V1 engine.

```bash
# Required packages on each node (RHEL/Rocky; Ubuntu/Debian: open-iscsi nfs-common)
sudo dnf install -y iscsi-initiator-utils nfs-utils

# Enable and start iscsid
sudo systemctl enable --now iscsid

# Verify open-iscsi
sudo iscsiadm -m session

# Check kernel modules
lsmod | grep dm_multipath
# If not loaded (and needed):
# sudo modprobe dm_multipath

# Longhorn's old environment_check.sh is no longer published for 1.13. Use the
# longhornctl preflight check instead (see "Further Reading" / the Longhorn docs:
# https://longhorn.io/docs/1.13.0/deploy/install/)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Longhorn

> **Single small node?** Longhorn runs a manager, engine and CSI pods on every node and keeps 3 replicas of each volume by default. On the course's one node with 4 GB RAM, volumes stay **Degraded** (only one replica can be placed) and memory gets tight. Read this lesson, or try it on a 3-node cluster from Module 06. The three install methods below are **alternatives: choose ONE**.

### Method 1: Helm (recommended)

```bash
# Needs helm: install it first if "helm version" fails
# (https://helm.sh/docs/intro/install/, or see Module 08)
# Add Longhorn Helm repo
helm repo add longhorn https://charts.longhorn.io
helm repo update

# Install Longhorn
# persistence.defaultClass=false keeps local-path as the only default StorageClass
helm install longhorn longhorn/longhorn \
  --namespace longhorn-system \
  --create-namespace \
  --version 1.13.0 \
  --set persistence.defaultClass=false

# Wait for the pods to come up
kubectl wait --for=condition=Available deploy --all -n longhorn-system --timeout=600s
kubectl get pods -n longhorn-system
# All pods should reach Running state (takes 2-3 minutes)
```

### Method 2: kubectl apply

```bash
kubectl apply -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/deploy/longhorn.yaml

# Wait for the manager (a DaemonSet: one pod per node)
kubectl rollout status daemonset/longhorn-manager -n longhorn-system
```

> **Two defaults:** this manifest marks the `longhorn` StorageClass as default, and k3s already marks `local-path` as default. With two defaults, a PVC with no `storageClassName` lands on either one. Set `storageclass.kubernetes.io/is-default-class: "false"` in the `longhorn-storageclass` ConfigMap (Longhorn builds the StorageClass from it), or make `local-path` non-default if you want Longhorn to be the default.

### Method 3: k3s HelmChart CRD (auto-deploy)

```yaml
# /var/lib/rancher/k3s/server/manifests/longhorn.yaml
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: longhorn
  namespace: kube-system
spec:
  repo: https://charts.longhorn.io
  chart: longhorn
  targetNamespace: longhorn-system
  createNamespace: true
  version: "1.13.0"
  valuesContent: |-
    persistence:
      defaultClass: false   # keep local-path as the only default StorageClass
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Accessing the Longhorn UI

```bash
# Port-forward the Longhorn UI
kubectl port-forward svc/longhorn-frontend -n longhorn-system 8080:80

# Open in browser: http://localhost:8080
```

For persistent access, create an Ingress:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: longhorn-ui
  namespace: longhorn-system
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web
spec:
  rules:
    - host: longhorn.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: longhorn-frontend
                port:
                  number: 80
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Creating Volumes with Longhorn

After installing Longhorn, a new `longhorn` StorageClass is available:

```bash
kubectl get storageclass
# NAME                   PROVISIONER          RECLAIMPOLICY   VOLUMEBINDINGMODE
# local-path (default)   rancher.io/local-path  Delete       WaitForFirstConsumer
# longhorn               driver.longhorn.io     Delete       Immediate
```

```yaml
# pvc-longhorn.yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: longhorn-data
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: longhorn
  resources:
    requests:
      storage: 5Gi
```

```bash
kubectl apply -f pvc-longhorn.yaml
kubectl get pvc longhorn-data
# STATUS: Bound immediately (Immediate binding mode)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Volume Replication

Longhorn replicates volumes across nodes for high availability:

```mermaid
flowchart TD
    WRITE[App writes data] --> ENG[Longhorn Engine]
    ENG -->|"synchronous replica"| R1[("Replica: Node 1")]
    ENG -->|"synchronous replica"| R2[("Replica: Node 2")]
    ENG -->|"synchronous replica"| R3[("Replica: Node 3")]

    R1 -->|"Node 1 fails!"| FAIL(("💥"))
    FAIL --> REBUILD[Engine rebuilds replica on Node 4]
    REBUILD --> R4[("Replica: Node 4")]

    style FAIL fill:#fee2e2
    style R4 fill:#22c55e,color:#fff
```

Configure replication per StorageClass or per volume. The same StorageClass is in [labs/longhorn-storageclass.yaml](labs/longhorn-storageclass.yaml) (`kubectl apply -f labs/longhorn-storageclass.yaml`). It uses its own name, because the Helm chart already owns the `longhorn` StorageClass and StorageClass parameters cannot be changed after creation.

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: longhorn-3-replicas
provisioner: driver.longhorn.io
parameters:
  numberOfReplicas: "3"          # default is 3
  staleReplicaTimeout: "2880"    # minutes before considering replica stale
  fromBackup: ""
  fsType: ext4
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: true       # ← Longhorn supports volume expansion!
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Longhorn Snapshots & Backups

### Snapshots

```bash
# Via UI: Volume → Create Snapshot
# Via kubectl:
kubectl apply -f - <<'EOF'
apiVersion: longhorn.io/v1beta2
kind: Snapshot
metadata:
  name: my-snapshot
  namespace: longhorn-system
spec:
  volume: pvc-abc123      # Longhorn volume name
  createSnapshot: true    # without this, Longhorn does not take the snapshot
EOF
```

### Backups to S3

```bash
# Configure S3 backup target in Longhorn UI:
# Settings → Backup Target: s3://my-bucket@us-east-1/longhorn

# Needs a real S3 bucket and keys. Fill these in first: the block does
# nothing until all three are set.
S3_BUCKET_URL="REPLACE_ME"   # e.g. s3://my-bucket@us-east-1/longhorn
AWS_KEY_ID="REPLACE_ME"
read -rsp 'AWS secret access key: ' AWS_SECRET; echo
```

Type the `read` line on its own and paste the secret at its prompt, then run:

```bash
if [ "$S3_BUCKET_URL" = REPLACE_ME ] || [ "$AWS_KEY_ID" = REPLACE_ME ] || [ -z "${AWS_SECRET:-}" ]; then
  echo "Set S3_BUCKET_URL, AWS_KEY_ID and AWS_SECRET first"
else
  # Create AWS credentials secret
  kubectl create secret generic aws-secret \
    -n longhorn-system \
    --from-literal=AWS_ACCESS_KEY_ID="$AWS_KEY_ID" \
    --from-literal=AWS_SECRET_ACCESS_KEY="$AWS_SECRET"
  # Or via kubectl: since Longhorn 1.8 the backup target is a BackupTarget
  # resource named "default" (not the backup-target setting)
  kubectl patch backuptargets.longhorn.io default -n longhorn-system --type merge \
    -p "{\"spec\":{\"backupTargetURL\":\"${S3_BUCKET_URL}\",\"credentialSecret\":\"aws-secret\"}}"
  kubectl get backuptargets.longhorn.io -n longhorn-system
fi
```

> With Helm, you can set the same values at install time with `defaultBackupStore.backupTarget` and `defaultBackupStore.backupTargetCredentialSecret`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Monitoring Longhorn

```bash
# Node storage overview
kubectl get nodes.longhorn.io -n longhorn-system

# Volume status
kubectl get volumes.longhorn.io -n longhorn-system

# Replica status
kubectl get replicas.longhorn.io -n longhorn-system

# Longhorn manager logs
kubectl logs -n longhorn-system -l app=longhorn-manager --tail=50
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrading Longhorn

```mermaid
flowchart TD
    A[Check Longhorn release notes] --> B[Upgrade Longhorn Manager]
    B --> C[Wait for all volumes to become healthy]
    C --> D[Upgrade Longhorn Engine for each volume]
    D --> E[Verify application pods still functioning]
    E --> DONE([Upgrade complete])

    style DONE fill:#22c55e,color:#fff
```

```bash
# Upgrade via Helm (example: 1.12.2 -> 1.13.0; upgrade one minor version at a time)
helm upgrade longhorn longhorn/longhorn \
  --namespace longhorn-system \
  --version 1.13.0

# Check upgrade status (longhorn-manager is a DaemonSet)
kubectl rollout status daemonset/longhorn-manager -n longhorn-system

# After manager upgrade, upgrade engines (via UI or CLI)
# Longhorn UI: Volume → Upgrade Engine
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| open-iscsi not installed | Longhorn pods CrashLoopBackOff | Install `open-iscsi` on every node |
| Not enough nodes for replicas | Volumes stuck Degraded | Use `numberOfReplicas: 1` for single-node clusters |
| Disk space exhaustion | Volumes stuck Degraded or read-only | Add disk space or evict data |
| Node drain without Longhorn-aware drain | Volumes lose replicas | Use `kubectl cordon` + wait for replica rebuilds before drain |
| Large volume rebuild after node failure | High network I/O | Expected — Longhorn rebuilds replicas; wait for completion |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Longhorn Documentation](https://longhorn.io/docs/)
- [Longhorn GitHub](https://github.com/longhorn/longhorn)
- [k3s + Longhorn Tutorial](https://docs.k3s.io/storage)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

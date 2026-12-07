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
  - [Method 2: kubectl apply (multi-node clusters only)](#method-2-kubectl-apply-multi-node-clusters-only)
  - [Method 3: k3s HelmChart CRD (auto-deploy)](#method-3-k3s-helmchart-crd-auto-deploy)
- [Accessing the Longhorn UI](#accessing-the-longhorn-ui)
- [Creating Volumes with Longhorn](#creating-volumes-with-longhorn)
- [Volume Replication](#volume-replication)
- [Longhorn Snapshots & Backups](#longhorn-snapshots--backups)
  - [Snapshots](#snapshots)
  - [Backups to S3](#backups-to-s3)
- [Monitoring Longhorn](#monitoring-longhorn)
- [Upgrading Longhorn](#upgrading-longhorn)
- [Uninstalling Longhorn](#uninstalling-longhorn)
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

> **Resource warning: read before you install.** Longhorn's own minimum is **3 nodes with 4 vCPU and 4 GiB RAM each**. On the course's single VM (2 vCPU, 4 GB RAM, 20 GB disk) it runs, but only with the single-node settings below: **one replica per volume** and small volumes. Longhorn adds about 10 to 15 pods (manager, CSI, instance manager, UI) and reserves 12% of the node's CPU for its instance manager. Expect the node to be busy for a few minutes during the install. If `kubectl top node` (or `free -m`) shows less than about 1 GB of free memory before you start, read this lesson instead of running it, or uninstall other lab workloads first. On a 20 GB disk, keep Longhorn volumes at 1 to 2 GiB: Longhorn stops scheduling on a disk once less than 25% of it is free.

Install the node packages on **every** node (here: your one VM). `iscsi-initiator-utils` provides `iscsid`, which Longhorn uses to attach volumes; `nfs-utils` is needed for RWX volumes and NFS backups.

```bash
# RHEL/Rocky/Alma (Ubuntu/Debian: sudo apt-get install -y open-iscsi nfs-common cryptsetup)
sudo dnf install -y iscsi-initiator-utils nfs-utils cryptsetup device-mapper

# Load iscsi_tcp now and at every boot, before iscsid starts
sudo modprobe iscsi_tcp
echo iscsi_tcp | sudo tee /etc/modules-load.d/longhorn.conf >/dev/null

# Enable and start iscsid
sudo systemctl enable --now iscsid
systemctl is-active iscsid   # expect: active

# multipathd can grab Longhorn's block devices; if it runs, see
# https://longhorn.io/kb/troubleshooting-volume-with-multipath/
systemctl is-active multipathd || true   # "inactive" is what you want
```

Then run Longhorn's **preflight check**. `longhornctl` runs a short-lived check DaemonSet in the cluster and reports missing packages, modules or services on each node. Download it and verify its checksum first:

```bash
(
set -euo pipefail
cd ~
V=v1.13.0
curl -fsSL -o longhornctl "https://github.com/longhorn/cli/releases/download/${V}/longhornctl-linux-amd64"
curl -fsSL -o longhornctl.sha256 "https://github.com/longhorn/cli/releases/download/${V}/longhornctl-linux-amd64.sha256"
# the .sha256 file names 'longhornctl-linux-amd64'; we saved it as 'longhornctl'
sed 's/ \*longhornctl-linux-amd64$/ *longhornctl/' longhornctl.sha256 | sha256sum -c -
chmod +x longhornctl
)
~/longhornctl --kubeconfig ~/.kube/config check preflight
```

Every node should report no errors. Fix anything listed under `error` (for example a stopped `iscsid`) and run the check again. Warnings about multipathd or the V2 engine do not block the V1 install.

> The old `environment_check.sh` script is no longer published for Longhorn 1.13 (its URL returns 404); `longhornctl check preflight` replaces it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Longhorn

The install methods below are **alternatives: choose ONE**. Method 1 is the one to use on the course VM. All methods leave `local-path` as the only **default** StorageClass, so the PVCs from earlier lessons keep working.

### Method 1: Helm (recommended)

This is the single-node install: one replica per volume, `longhorn` not the default StorageClass. It needs `helm` (installed below if missing; Module 08 covers Helm in detail).

```bash
# Install helm if "helm version" fails
command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/v4.3.2/scripts/get-helm-4 | DESIRED_VERSION=v4.3.2 bash

# Single-node values: 1 replica for the 'longhorn' StorageClass and for volumes
# created in the UI. On a 3+ node cluster, use 3 instead of 1 in both places.
cat > ~/longhorn-values.yaml <<'EOF'
persistence:
  defaultClass: false            # keep local-path as the only default StorageClass
  defaultClassReplicaCount: 1    # replicas for the 'longhorn' StorageClass
defaultSettings:
  # Replicas for volumes created in the Longhorn UI. Since Longhorn 1.10 this is
  # a JSON string with one value per data engine (chart default: v1 and v2 = 3).
  defaultReplicaCount: '{"v1":"1","v2":"1"}'
EOF

helm repo add longhorn https://charts.longhorn.io --force-update
helm repo update
helm upgrade --install longhorn longhorn/longhorn \
  --namespace longhorn-system \
  --create-namespace \
  --version 1.13.0 \
  -f ~/longhorn-values.yaml

# Wait for the pods to come up (takes 3-5 minutes on a small VM)
kubectl rollout status daemonset/longhorn-manager -n longhorn-system --timeout=600s
kubectl wait --for=condition=Available deploy --all -n longhorn-system --timeout=600s
kubectl get pods -n longhorn-system
kubectl get storageclass   # local-path (default) and longhorn
```

### Method 2: kubectl apply (multi-node clusters only)

> **Multi-node only.** The plain manifest has no single-node settings: its `longhorn` StorageClass keeps **3 replicas** (volumes stay `Degraded` on one node), and it is marked as a **second default** StorageClass next to `local-path`. Use Method 1 on the course VM.

```bash
(
METHOD=REPLACE_ME   # set to 2 to install with the plain manifest (3+ node clusters only)
[ "$METHOD" = 2 ] || { echo "Skipped: set METHOD=2"; exit 0; }
[ "$(kubectl get nodes --no-headers | wc -l)" -ge 3 ] || { echo "Fewer than 3 nodes: use Method 1"; exit 1; }
! kubectl get secret -n longhorn-system -l owner=helm,name=longhorn -o name 2>/dev/null | grep -q . \
  || { echo "Longhorn is already installed with Helm (Method 1 or 3): not applying the manifest over it"; exit 1; }
kubectl apply -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/deploy/longhorn.yaml

# Wait for the manager (a DaemonSet: one pod per node)
kubectl rollout status daemonset/longhorn-manager -n longhorn-system --timeout=600s

# Keep local-path as the only default: Longhorn rebuilds the StorageClass
# from this ConfigMap, so change it there
kubectl -n longhorn-system get configmap longhorn-storageclass -o yaml \
  | sed 's/storageclass.kubernetes.io\/is-default-class: "true"/storageclass.kubernetes.io\/is-default-class: "false"/' \
  | kubectl apply -f -
kubectl patch storageclass longhorn \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
kubectl get storageclass
)
```

### Method 3: k3s HelmChart CRD (auto-deploy)

k3s's built-in Helm controller installs the chart for you, so you do not need the `helm` CLI. This uses the same single-node values as Method 1. Apply it with `kubectl` (instead of dropping it into `/var/lib/rancher/k3s/server/manifests/`), so that removing it later is a normal `kubectl delete`:

```bash
(
METHOD=REPLACE_ME   # set to 3 to install with the k3s HelmChart CRD instead of Method 1
[ "$METHOD" = 3 ] || { echo "Skipped: set METHOD=3"; exit 0; }
kubectl get helmchart longhorn -n kube-system >/dev/null 2>&1 \
  || ! kubectl get ns longhorn-system >/dev/null 2>&1 \
  || { echo "Longhorn is already installed another way (Method 1 or 2): not installing it twice"; exit 1; }
kubectl apply -f - <<'EOF'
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
      defaultClass: false          # keep local-path as the only default StorageClass
      defaultClassReplicaCount: 1  # single node; use 3 on a 3+ node cluster
    defaultSettings:
      defaultReplicaCount: '{"v1":"1","v2":"1"}'   # JSON string, one value per data engine
EOF

# The helm-install job runs first, then the Longhorn pods start
kubectl wait --for=condition=complete job/helm-install-longhorn -n kube-system --timeout=600s
kubectl rollout status daemonset/longhorn-manager -n longhorn-system --timeout=600s
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Accessing the Longhorn UI

```bash
# Port-forward the Longhorn UI in the background, check it answers, then stop it
kubectl port-forward svc/longhorn-frontend -n longhorn-system 8080:80 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
curl -s -o /dev/null -w 'Longhorn UI: HTTP %{http_code}\n' http://localhost:8080/
kill "$PF_PID"

# To use it in a browser, run the port-forward on its own (Ctrl-C to stop) and
# open http://localhost:8080 (from your workstation: ssh -L 8080:localhost:8080 to the VM)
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

With the Method 1 or Method 3 values, the `longhorn` StorageClass keeps **one replica** per volume, which is right for a single node. Keep lab volumes small (2 GiB here) on a 20 GB disk.

```bash
cat > pvc-longhorn.yaml <<'EOF'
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
      storage: 2Gi
EOF
kubectl apply -f pvc-longhorn.yaml
kubectl get pvc longhorn-data
# STATUS: Bound immediately (Immediate binding mode)
kubectl get volumes.longhorn.io -n longhorn-system
# ROBUSTNESS shows "unknown" until a pod attaches the volume, then "healthy"
# (with 3 replicas on one node it would show "degraded")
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

> **Multi-node only.** The 3-replica StorageClass below needs **at least 3 nodes** with Longhorn (Module 06). On the single course VM, its volumes are created but stay `Degraded` forever, because Longhorn never places two replicas of a volume on the same node by default. Read it, but do not apply it on one node; use the single-replica `longhorn` class from the install instead.

Configure replication per StorageClass or per volume. The same StorageClass is in [labs/longhorn-storageclass.yaml](labs/longhorn-storageclass.yaml) (on a 3+ node cluster, from the `05_storage` folder of the course: `kubectl apply -f labs/longhorn-storageclass.yaml`). It uses its own name, because the Helm chart already owns the `longhorn` StorageClass and StorageClass parameters cannot be changed after creation.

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
# Via kubectl, for the longhorn-data PVC above. The Longhorn volume is named
# after the PV, and Longhorn only snapshots an attached volume, so a small pod
# mounts it first (deleted in Step 1 of "Uninstalling Longhorn").
(
VOL="$(kubectl get pvc longhorn-data -o jsonpath='{.spec.volumeName}')"
[ -n "$VOL" ] || { echo "PVC longhorn-data not found or not bound: create it first"; exit 1; }
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: longhorn-data-user
spec:
  containers:
  - name: sh
    image: docker.io/library/busybox:1.38
    command: ["sh", "-c", "date -u > /data/hello.txt && sleep 3600"]
    volumeMounts:
    - name: data
      mountPath: /data
  volumes:
  - name: data
    persistentVolumeClaim:
      claimName: longhorn-data
EOF
kubectl wait --for=condition=Ready pod/longhorn-data-user --timeout=180s || exit 1
kubectl apply -f - <<EOF
apiVersion: longhorn.io/v1beta2
kind: Snapshot
metadata:
  name: my-snapshot
  namespace: longhorn-system
spec:
  volume: ${VOL}          # Longhorn volume name (= PV name)
  createSnapshot: true    # without this, Longhorn does not take the snapshot
EOF
kubectl get snapshots.longhorn.io -n longhorn-system my-snapshot
)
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
# Pass the install values again: without -f, Helm resets them to the chart defaults
# (3 replicas, longhorn as a second default StorageClass)
helm upgrade longhorn longhorn/longhorn \
  --namespace longhorn-system \
  --version 1.13.0 \
  -f ~/longhorn-values.yaml

# Check upgrade status (longhorn-manager is a DaemonSet)
kubectl rollout status daemonset/longhorn-manager -n longhorn-system

# After manager upgrade, upgrade engines (via UI or CLI)
# Longhorn UI: Volume → Upgrade Engine
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstalling Longhorn

> **Warning: this deletes every Longhorn volume and its data.** Run it only when you are done with Longhorn, on the cluster where you installed it. First delete the workloads and PVCs that use Longhorn (Longhorn recommends this; volumes that are still attached can make the uninstall hang). Longhorn also refuses to uninstall until you set its `deleting-confirmation-flag` setting, which protects against an accidental uninstall.

Step 1: delete what uses Longhorn and set the confirmation flag (same for every install method):

```bash
sudo dnf install -y jq   # if jq is missing
# PVCs on a Longhorn StorageClass, in every namespace (review the list first)
kubectl get pvc -A -o json \
  | jq -r '.items[] | select((.spec.storageClassName // "") | startswith("longhorn")) | "\(.metadata.namespace) \(.metadata.name)"'
```

Delete the pods/Deployments that mount those PVCs, then the PVCs themselves. The block below does this for the objects of this lesson (delete your own first if the list showed more), waits until no Longhorn volumes are left, and only then sets the flag:

```bash
(
kubectl delete snapshots.longhorn.io my-snapshot -n longhorn-system --ignore-not-found
kubectl delete pod longhorn-data-user --ignore-not-found
kubectl delete pvc longhorn-data --ignore-not-found
rm -f pvc-longhorn.yaml
# Longhorn detaches and deletes the volumes in the background
timeout 300 sh -c 'while kubectl get volumes.longhorn.io -n longhorn-system --no-headers 2>/dev/null | grep -q .; do sleep 5; done' \
  || { echo "Longhorn volumes are left: delete what still uses them, then run this block again"; kubectl get volumes.longhorn.io -n longhorn-system; exit 1; }
echo "No Longhorn volumes left"
kubectl -n longhorn-system patch settings.longhorn.io deleting-confirmation-flag \
  --type merge -p '{"value":"true"}'
)
```

Step 2: remove Longhorn. **Choose ONE**, matching how you installed it.

If you used **Method 1 (Helm)**:

```bash
(
! kubectl get helmchart longhorn -n kube-system >/dev/null 2>&1 || { echo "Installed with Method 3: use the HelmChart block below"; exit 0; }
kubectl get secret -n longhorn-system -l owner=helm,name=longhorn -o name 2>/dev/null | grep -q . || { echo "No Helm release 'longhorn': skipped"; exit 0; }
[ "$(kubectl -n longhorn-system get settings.longhorn.io deleting-confirmation-flag -o jsonpath='{.value}' 2>/dev/null)" = true ] || { echo "Run Step 1 first: the deleting-confirmation-flag is not set"; exit 1; }
# runs Longhorn's uninstall job as a hook, then removes the release
helm uninstall longhorn -n longhorn-system || { echo "helm uninstall failed: namespace kept"; exit 1; }
kubectl delete namespace longhorn-system --ignore-not-found
kubectl delete storageclass longhorn-3-replicas --ignore-not-found
rm -f ~/longhorn-values.yaml
)
```

If you used **Method 3 (HelmChart CRD)**: deleting the HelmChart makes k3s run `helm uninstall` for you.

```bash
(
kubectl get helmchart longhorn -n kube-system >/dev/null 2>&1 || { echo "No HelmChart 'longhorn' (not Method 3): skipped"; exit 0; }
[ "$(kubectl -n longhorn-system get settings.longhorn.io deleting-confirmation-flag -o jsonpath='{.value}' 2>/dev/null)" = true ] || { echo "Run Step 1 first: the deleting-confirmation-flag is not set"; exit 1; }
# kubectl waits until k3s's helm-delete job has finished
kubectl delete helmchart longhorn -n kube-system --timeout=10m || { echo "HelmChart delete did not finish: namespace kept"; exit 1; }
kubectl delete namespace longhorn-system --ignore-not-found
kubectl delete storageclass longhorn-3-replicas --ignore-not-found
)
```

If you used **Method 2 (kubectl apply)**: run the uninstall job, wait for it, then delete the manifests.

```bash
(
kubectl get ns longhorn-system >/dev/null 2>&1 || { echo "Namespace longhorn-system is gone: skipped"; exit 0; }
! kubectl get secret -n longhorn-system -l owner=helm,name=longhorn -o name 2>/dev/null | grep -q . || { echo "Installed with Helm (Method 1 or 3): use that block instead"; exit 0; }
[ "$(kubectl -n longhorn-system get settings.longhorn.io deleting-confirmation-flag -o jsonpath='{.value}' 2>/dev/null)" = true ] || { echo "Run Step 1 first: the deleting-confirmation-flag is not set"; exit 1; }
kubectl create -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/uninstall/uninstall.yaml
kubectl wait --for=condition=complete job/longhorn-uninstall -n longhorn-system --timeout=600s \
  || { echo "The uninstall job did not complete: manifests kept"; exit 1; }
kubectl delete -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/deploy/longhorn.yaml
kubectl delete -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/uninstall/uninstall.yaml
)
```

Finally, check that nothing is left. Longhorn's data stays on disk in `/var/lib/longhorn/` until you delete it:

```bash
kubectl get ns longhorn-system 2>&1 | grep -q NotFound && echo "namespace gone"
kubectl get crd | grep longhorn.io || echo "no Longhorn CRDs left"
sudo du -sh /var/lib/longhorn 2>/dev/null   # leftover replica data, if any
rm -f ~/longhornctl ~/longhornctl.sha256    # the preflight CLI from the Prerequisites
# Only after the checks above, to free the disk space:
# sudo rm -rf /var/lib/longhorn
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| iSCSI tools not installed or `iscsid` stopped | Longhorn pods CrashLoopBackOff, volumes fail to attach | Install `iscsi-initiator-utils` (Ubuntu: `open-iscsi`) on every node, `sudo systemctl enable --now iscsid`, then `longhornctl check preflight` |
| Not enough nodes for replicas | Volumes stuck Degraded | Use 1 replica on a single node (`persistence.defaultClassReplicaCount: 1`, or `numberOfReplicas: "1"` in the StorageClass) |
| Two default StorageClasses | New PVCs land on the wrong class | Keep `persistence.defaultClass: false`, or set `storageclass.kubernetes.io/is-default-class: "false"` on one of them |
| Uninstall job fails | `longhorn-uninstall` pod logs mention the confirmation flag | Set `deleting-confirmation-flag` to `true` first ([Uninstalling Longhorn](#uninstalling-longhorn)) |
| Node runs out of memory | Pods evicted, node NotReady during the install | Longhorn needs about 4 GiB per node; free memory first or use a bigger node |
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

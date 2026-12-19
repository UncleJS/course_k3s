# Velero Backup
> Module 13 · Lesson 02 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Velero Overview](#velero-overview)
   - [What Velero Backs Up](#what-velero-backs-up)
2. [Velero vs etcd Snapshots — When to Use Which](#velero-vs-etcd-snapshots--when-to-use-which)
   - [The Core Difference](#the-core-difference)
   - [Comparison Table](#comparison-table)
   - [The Golden Rule](#the-golden-rule)
3. [Velero Architecture](#velero-architecture)
   - [Key Components](#key-components)
   - [Backup Operation Sequence](#backup-operation-sequence)
   - [Restore Operation Sequence](#restore-operation-sequence)
   - [Velero Plugins](#velero-plugins)
4. [What Does Velero Back Up?](#what-does-velero-back-up)
   - [Resource Inclusion and Exclusion Rules](#resource-inclusion-and-exclusion-rules)
5. [Installing Velero on k3s](#installing-velero-on-k3s)
   - [Prerequisites](#prerequisites)
   - [Install the Velero CLI](#install-the-velero-cli)
   - [Deploy SeaweedFS First (On-Premises Object Storage)](#deploy-seaweedfs-first-on-premises-object-storage)
   - [Install Velero via CLI (Recommended for k3s)](#install-velero-via-cli-recommended-for-k3s)
   - [Install via Helm (Infrastructure-as-Code)](#install-via-helm-infrastructure-as-code)
   - [Verify Installation](#verify-installation)
6. [Configuring Object Storage — SeaweedFS](#configuring-object-storage--seaweedfs)
   - [SeaweedFS — Local S3-Compatible Storage](#seaweedfs--local-s3-compatible-storage)
   - [AWS S3 Bucket (Production / Cloud)](#aws-s3-bucket-production--cloud)
7. [Configuring a BackupStorageLocation](#configuring-a-backupstoragelocation)
   - [Multi-Location Setup (Primary + Offsite)](#multi-location-setup-primary--offsite)
8. [Configuring a VolumeSnapshotLocation](#configuring-a-volumesnapshotlocation)
9. [Restic vs Kopia for PVC Backup](#restic-vs-kopia-for-pvc-backup)
   - [How File-Level Backup Works](#how-file-level-backup-works)
   - [Restic vs Kopia Comparison](#restic-vs-kopia-comparison)
   - [Enabling Kopia (Default in Velero 1.12+)](#enabling-kopia-default-in-velero-112)
   - [Opting In Per Volume](#opting-in-per-volume)
10. [Creating Backups](#creating-backups)
   - [Create a Demo Workload](#create-a-demo-workload)
   - [Ad-Hoc Backup via CLI](#ad-hoc-backup-via-cli)
   - [Backup Resource via YAML](#backup-resource-via-yaml)
   - [Backup Hooks](#backup-hooks)
11. [Scheduling Backups](#scheduling-backups)
   - [Recommended Schedule Strategy](#recommended-schedule-strategy)
12. [Backup Verification](#backup-verification)
   - [Checking Backup Status](#checking-backup-status)
   - [Reading Backup Logs](#reading-backup-logs)
   - [Verifying Backup Contents in Object Storage](#verifying-backup-contents-in-object-storage)
   - [Automated Backup Health Check](#automated-backup-health-check)
13. [Restoring from a Velero Backup](#restoring-from-a-velero-backup)
   - [Full Restore via CLI](#full-restore-via-cli)
   - [Selective Restore](#selective-restore)
   - [Namespace Mapping (Restore to a Different Namespace)](#namespace-mapping-restore-to-a-different-namespace)
   - [Restore Resource via YAML](#restore-resource-via-yaml)
   - [Restore to a Fresh Cluster (Total Loss Scenario)](#restore-to-a-fresh-cluster-total-loss-scenario)
14. [Disaster Recovery Drill Procedure](#disaster-recovery-drill-procedure)
   - [Drill Process](#drill-process)
   - [Expose SeaweedFS for the Drill](#expose-seaweedfs-for-the-drill)
   - [Step-by-Step DR Drill](#step-by-step-dr-drill)
   - [Drill Documentation Template](#drill-documentation-template)
15. [Retention and Storage Costs](#retention-and-storage-costs)
   - [TTL — Backup Retention](#ttl--backup-retention)
   - [Estimating Storage Requirements](#estimating-storage-requirements)
   - [Storage Cost Optimisation](#storage-cost-optimisation)
   - [Best Practices Summary](#best-practices-summary)
16. [Further Reading](#further-reading)

---

## Velero Overview

Velero (formerly Ark, by VMware/Broadcom) is the de-facto open-source tool for Kubernetes backup and
migration. Unlike etcd snapshots — which capture raw cluster state at the datastore level — Velero
operates at the Kubernetes API level and can optionally back up PVC data.

Velero is declarative: backup and restore operations are expressed as Kubernetes Custom Resources
(`Backup`, `Restore`, `Schedule`). This means they are auditable, GitOps-friendly, and can be
automated with standard Kubernetes tooling.

### What Velero Backs Up

| Category | Backed up by Velero | Notes |
|---|---|---|
| Kubernetes API objects | Yes | All namespaced and cluster-scoped resources |
| PVC metadata (PersistentVolumeClaim) | Yes | The claim object, not the data |
| PVC data (volume contents) | Optional | Requires Kopia file-system backup |
| Container images | No | Images come from registries |
| Node-level configuration | No | Use etcd snapshot or Ansible/Terraform |
| etcd itself | No | Use `k3s etcd-snapshot` for that |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Velero vs etcd Snapshots — When to Use Which

This is one of the most common points of confusion for operators new to Kubernetes disaster recovery.
The short answer: **you need both**. They solve different problems.

### The Core Difference

An **etcd snapshot** is a binary dump of the entire Kubernetes datastore. Restoring it replaces
cluster state wholesale — it is like restoring a database backup. It is fast and complete, but it
is all-or-nothing. You cannot use it to restore a single namespace or a deleted ConfigMap without
losing all changes made after the snapshot was taken.

**Velero** works at the Kubernetes API layer. It serialises every resource to JSON, stores it in
object storage, and can restore individual namespaces, resource types, or even single objects. It
can also back up the actual data inside PersistentVolumes using Kopia.

### Comparison Table

| Use case | Preferred tool | Why |
|---|---|---|
| Full cluster disaster recovery | etcd snapshot | Fastest, most complete cluster-state restore |
| Single namespace or application restore | Velero | Surgical — no cluster downtime required |
| Cross-cluster migration | Velero | etcd snapshots are not portable across clusters |
| PVC data backup | Velero + Kopia | etcd only stores PVC metadata, not data |
| Pre-upgrade safety net | etcd snapshot (faster) | Milliseconds to snapshot; Velero takes longer |
| Scheduled long-term retention | Velero | Rich TTL, labelling, and multi-destination support |
| Accidental resource deletion | Velero | Restore individual objects without full rollback |
| Botched Helm release | etcd snapshot or Velero | Depends on whether you want a full or partial rollback |

### The Golden Rule

> Run **both**. etcd snapshots protect the cluster control plane. Velero protects application state
> and data. A mature DR strategy uses etcd snapshots hourly and Velero backups daily (or more
> frequently for stateful workloads).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Velero Architecture

The following diagram shows how Velero's components interact during both backup and restore
operations.

```mermaid
flowchart LR
    CLI["Velero CLI<br/>(operator workstation)"]
    VS["Velero Server Pod<br/>(Deployment in velero ns)"]
    KA["Kubernetes API Server"]
    NA["Node Agent DaemonSet<br/>(Kopia)"]
    PV["PersistentVolumes<br/>(host filesystem)"]
    S3["Object Storage<br/>(S3 / SeaweedFS)"]
    CRD["Custom Resources<br/>Backup · Restore · Schedule<br/>BSL · VSL"]

    CLI -->|"kubectl apply / velero CLI"| CRD
    CRD -->|"reconcile loop"| VS
    VS -->|"list / get resources"| KA
    VS -->|"serialize resources to JSON"| S3
    VS -->|"triggers volume backup"| NA
    NA -->|"read volume data"| PV
    NA -->|"deduplicated chunks"| S3
```

### Key Components

| Component | Type | Description |
|---|---|---|
| `velero` server | Deployment | Main controller — watches CRs, drives backups/restores |
| `node-agent` | DaemonSet | Runs on each node to access PVC data via Kopia |
| BackupStorageLocation (BSL) | CRD | Points to an S3-compatible bucket |
| VolumeSnapshotLocation (VSL) | CRD | Points to a CSI or cloud-provider snapshot target |
| Backup | CRD | Defines what to back up and when |
| Restore | CRD | Defines a restore operation from a named backup |
| Schedule | CRD | Cron-driven Backup template |

### Backup Operation Sequence

```mermaid
sequenceDiagram
    participant Op as Operator
    participant CLI as Velero CLI
    participant VS as Velero Server
    participant KA as Kubernetes API
    participant NA as Node Agent
    participant S3 as Object Storage

    Op->>CLI: velero backup create my-backup
    CLI->>VS: create Backup CR
    VS->>KA: list namespaced resources
    KA-->>VS: resource manifests
    VS->>S3: upload JSON manifests + metadata
    VS->>NA: trigger PodVolumeBackup CRs
    NA->>KA: find pods using PVCs
    KA-->>NA: pod + volume info
    NA->>NA: snapshot PVC data (Kopia)
    NA->>S3: upload deduplicated chunks
    NA-->>VS: PodVolumeBackup completed
    VS-->>CLI: Backup phase = Completed
    CLI-->>Op: backup complete
```

### Restore Operation Sequence

```mermaid
sequenceDiagram
    participant Op as Operator
    participant CLI as Velero CLI
    participant VS as Velero Server
    participant S3 as Object Storage
    participant KA as Kubernetes API
    participant NA as Node Agent

    Op->>CLI: velero restore create --from-backup my-backup
    CLI->>VS: create Restore CR
    VS->>S3: download backup metadata + manifests
    S3-->>VS: JSON resource files
    VS->>KA: apply resources (namespaces first)
    KA-->>VS: resources created
    VS->>NA: trigger PodVolumeRestore CRs
    NA->>S3: download volume data chunks
    S3-->>NA: deduplicated chunks
    NA->>NA: reconstruct PVC data on node
    NA-->>VS: PodVolumeRestore completed
    VS-->>CLI: Restore phase = Completed
    CLI-->>Op: restore complete
    Op->>KA: kubectl get pods -A (verify)
```

### Velero Plugins

Velero uses a plugin architecture. Key plugin types:

- **Object store plugin** — handles upload/download to S3, GCS, Azure Blob
- **Volume snapshot plugin** — integrates with CSI, AWS EBS, GCE PD, etc.
- **Backup item action** — transforms resources at backup time (e.g., strip node-specific fields)
- **Restore item action** — transforms resources at restore time

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What Does Velero Back Up?

Understanding exactly what enters a Velero backup prevents surprises during restore.

```mermaid
flowchart TD
    B["Velero Backup"]
    NS["Namespaced Resources<br/>Pods · Deployments · Services<br/>ConfigMaps · Secrets · PVCs<br/>Ingresses · ServiceAccounts"]
    CS["Cluster-Scoped Resources<br/>PersistentVolumes · CRDs<br/>ClusterRoles · Namespaces<br/>StorageClasses"]
    PD["PVC Data<br/>(volume contents)"]
    IM["Container Images"]
    ND["Node Configuration<br/>iptables · kubelet config<br/>host files"]

    B --> NS
    B --> CS
    B -->|"only with Kopia<br/>defaultVolumesToFsBackup: true"| PD
    B -->|"NOT backed up"| IM
    B -->|"NOT backed up"| ND

    NS --> NS1["Backed up by default"]
    CS --> CS1["Backed up by default<br/>(can exclude with --exclude-cluster-scoped-resources)"]
    PD --> PD1["Opt-in per PVC annotation<br/>or cluster-wide flag"]
    IM --> IM1["Must be available in registry at restore time"]
    ND --> ND1["Use etcd snapshots or IaC"]
```

### Resource Inclusion and Exclusion Rules

Velero evaluates resources in this priority order:

1. `--include-namespaces` / `--exclude-namespaces` — namespace-level filter
2. `--include-resources` / `--exclude-resources` — resource type filter
3. `--label-selector` — label-based filter
4. Individual resource annotation `backup.velero.io/exclude-from-backup: "true"` — opt-out

A common mistake is forgetting to exclude `events` and `events.events.k8s.io`. These clutter
backups with noise and do not need to be restored.

```yaml
excludedResources:
  - events
  - events.events.k8s.io
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing Velero on k3s

### Prerequisites

- `velero` CLI installed on your workstation
- An object storage bucket (S3 / SeaweedFS) accessible from the cluster
- `kubectl` configured to talk to the target cluster
- Helm (for the Helm-based install)

> **4 GB node:** SeaweedFS, Velero and its node-agent need about 0.3-0.6 GB together, plus the 5Gi SeaweedFS volume. Uninstall Argo CD, Gitea and kube-prometheus-stack from earlier modules first if they are still running. See the sizing table in [Module 10, Fitting Modules 10-13 on one 4 GB node](../10_monitoring/01_prometheus_stack.md#fitting-modules-10-13-on-one-4-gb-node), and check `free -m` first (at least 1.5 GB available).

### Install the Velero CLI

```bash
# Linux (amd64)
# Pinned; find newer releases at https://github.com/vmware-tanzu/velero/releases
VELERO_VERSION=v1.19.0
curl -fsSL \
  "https://github.com/vmware-tanzu/velero/releases/download/${VELERO_VERSION}/velero-${VELERO_VERSION}-linux-amd64.tar.gz" \
  | tar xz --strip-components=1 velero-${VELERO_VERSION}-linux-amd64/velero
sudo install -m 755 velero /usr/local/bin/velero

velero version --client-only
```

### Deploy SeaweedFS First (On-Premises Object Storage)

For on-premises k3s clusters without cloud storage, SeaweedFS (Apache-2.0) is a good self-hosted S3-compatible backend. Its S3 gateway listens on port 8333.

> **MinIO note:** earlier versions of this course used MinIO. The MinIO community repository is archived and no longer maintained, and the `minio/minio` and `minio/mc` images are gone from Docker Hub, so the examples now use SeaweedFS and the AWS CLI instead.

The manifest below is a single-pod lab deployment. For production use the official chart (`helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm`, chart `seaweedfs` version 4.56.0) and its distributed topology.

```bash
kubectl create namespace seaweedfs --dry-run=client -o yaml | kubectl apply -f -

# S3 identity (access key pair) for Velero. A re-run reuses the key already stored in
# the seaweedfs-s3-config Secret, so SeaweedFS and Velero keep the same one; a new key
# is generated only the first time.
export S3_ACCESS_KEY=velero-access
export S3_SECRET_KEY="$(kubectl -n seaweedfs get secret seaweedfs-s3-config \
  -o jsonpath='{.data.s3\.json}' 2>/dev/null | base64 -d \
  | sed -n 's/.*"secretKey":"\([^"]*\)".*/\1/p')"
[ -n "$S3_SECRET_KEY" ] || export S3_SECRET_KEY="$(head -c 24 /dev/urandom | base64 | tr -d '/+=')"

kubectl -n seaweedfs create secret generic seaweedfs-s3-config \
  --from-literal=s3.json="{\"identities\":[{\"name\":\"velero\",\"credentials\":[{\"accessKey\":\"${S3_ACCESS_KEY}\",\"secretKey\":\"${S3_SECRET_KEY}\"}],\"actions\":[\"Admin\",\"Read\",\"Write\",\"List\",\"Tagging\"]}]}" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: seaweedfs-data
  namespace: seaweedfs
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi    # enough for the course; local-path doesn't enforce it, the 20 GB disk does
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: seaweedfs
  namespace: seaweedfs
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: seaweedfs
  template:
    metadata:
      labels:
        app: seaweedfs
    spec:
      containers:
        - name: seaweedfs
          image: chrislusf/seaweedfs:4.56
          args: ["server", "-dir=/data", "-s3", "-s3.port=8333", "-s3.config=/etc/seaweedfs/s3.json"]
          ports:
            - containerPort: 8333
              name: s3
          resources:
            requests:
              cpu: 50m
              memory: 128Mi
            limits:
              memory: 512Mi
          volumeMounts:
            - name: data
              mountPath: /data
            - name: s3-config
              mountPath: /etc/seaweedfs
              readOnly: true
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: seaweedfs-data
        - name: s3-config
          secret:
            secretName: seaweedfs-s3-config
---
apiVersion: v1
kind: Service
metadata:
  name: seaweedfs-s3
  namespace: seaweedfs
spec:
  selector:
    app: seaweedfs
  ports:
    - name: s3
      port: 8333
      targetPort: 8333
EOF

# Wait for SeaweedFS to be ready
kubectl rollout status deployment/seaweedfs -n seaweedfs

# Client credentials for one-off AWS CLI pods, kept in a Secret so the keys
# never appear in argv or in a Pod spec
kubectl -n seaweedfs create secret generic s3-client \
  --from-literal=AWS_ACCESS_KEY_ID="${S3_ACCESS_KEY}" \
  --from-literal=AWS_SECRET_ACCESS_KEY="${S3_SECRET_KEY}" \
  --from-literal=AWS_DEFAULT_REGION=us-east-1 \
  --dry-run=client -o yaml | kubectl apply -f -

# Create the velero bucket with a one-off AWS CLI pod (skipped if it already exists)
kubectl run s3-setup --rm --attach --restart=Never -n seaweedfs \
  --image=amazon/aws-cli:2.43.3 \
  --overrides='{"spec":{"containers":[{"name":"s3-setup","image":"amazon/aws-cli:2.43.3","envFrom":[{"secretRef":{"name":"s3-client"}}]}]}}' \
  --command -- sh -c 'aws --endpoint-url http://seaweedfs-s3.seaweedfs.svc:8333 s3api head-bucket --bucket velero-backups 2>/dev/null \
    && echo "bucket velero-backups exists" \
    || aws --endpoint-url http://seaweedfs-s3.seaweedfs.svc:8333 s3 mb s3://velero-backups'
```

### Install Velero via CLI (Recommended for k3s)

Choose ONE install path: this CLI install, or the [Helm install](#install-via-helm-infrastructure-as-code) below. Running both makes the second one collide with the first.

```bash
# Read the S3 keys back from the s3-client Secret (works in a new shell too)
S3_ACCESS_KEY=$(kubectl -n seaweedfs get secret s3-client -o jsonpath='{.data.AWS_ACCESS_KEY_ID}' | base64 -d)
S3_SECRET_KEY=$(kubectl -n seaweedfs get secret s3-client -o jsonpath='{.data.AWS_SECRET_ACCESS_KEY}' | base64 -d)

# Write credentials to a temp file (delete immediately after install)
(umask 077; cat > /tmp/velero-credentials) <<EOF
[default]
aws_access_key_id=${S3_ACCESS_KEY}
aws_secret_access_key=${S3_SECRET_KEY}
EOF

velero install \
  --provider aws \
  --image velero/velero:v1.19.0 \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --bucket velero-backups \
  --prefix prod-cluster \
  --secret-file /tmp/velero-credentials \
  --backup-location-config \
    region=us-east-1,s3ForcePathStyle=true,s3Url=http://seaweedfs-s3.seaweedfs.svc:8333 \
  --use-node-agent \
  --default-volumes-to-fs-backup

# velero install stores the credentials in the Secret velero/cloud-credentials (key: cloud).
# Remove the credentials file immediately
rm /tmp/velero-credentials
# Later steps that need the file again rebuild it from that Secret:
#   (umask 077; kubectl get secret cloud-credentials -n velero \
#     -o jsonpath='{.data.cloud}' | base64 -d > /tmp/velero-credentials)
```

The `--use-node-agent` flag deploys the Kopia DaemonSet. The
`--default-volumes-to-fs-backup` flag enables file-level PVC data backup for all volumes by default.

> **local-path limitation:** file-level backup does **not** back up `hostPath` volumes (`local` PVs are supported). The k3s default `local-path` StorageClass provisions `hostPath` PVs by default, so `defaultVolumesToFsBackup` skips them. To protect PVC data on k3s, use a CSI driver with snapshot support (for example Longhorn, see Module 05) together with Velero's CSI snapshot integration, or take application-level dumps with a `pg_dump` pre-hook (see Backup Hooks).

### Install via Helm (Infrastructure-as-Code)

Choose ONE: use this path only if you did **not** run the CLI install above.

```bash
helm repo add vmware-tanzu https://vmware-tanzu.github.io/helm-charts
helm repo update

# Read the S3 keys back from the s3-client Secret (works in a new shell too)
S3_ACCESS_KEY=$(kubectl -n seaweedfs get secret s3-client -o jsonpath='{.data.AWS_ACCESS_KEY_ID}' | base64 -d)
S3_SECRET_KEY=$(kubectl -n seaweedfs get secret s3-client -o jsonpath='{.data.AWS_SECRET_ACCESS_KEY}' | base64 -d)

# Create namespace and credentials secret first
kubectl create namespace velero
# Same name and key that `velero install` uses, so the lab manifests work with either path
kubectl create secret generic cloud-credentials \
  -n velero \
  --from-literal=cloud="[default]
aws_access_key_id=${S3_ACCESS_KEY}
aws_secret_access_key=${S3_SECRET_KEY}"

# Chart 12.2.5 defaults to Velero 1.18.2, so set image.tag explicitly to v1.19.0
helm install velero vmware-tanzu/velero \
  --namespace velero \
  --version 12.2.5 \
  --values - <<'EOF'
image:
  tag: v1.19.0
configuration:
  backupStorageLocation:
    - name: default
      provider: aws
      bucket: velero-backups
      prefix: prod-cluster
      config:
        region: us-east-1
        s3ForcePathStyle: "true"
        s3Url: http://seaweedfs-s3.seaweedfs.svc:8333
  volumeSnapshotLocation: []   # no cloud snapshots on-prem; use CSI snapshots or app-level dumps
  defaultVolumesToFsBackup: true   # same as --default-volumes-to-fs-backup in the CLI install

credentials:
  useSecret: true
  existingSecret: cloud-credentials

deployNodeAgent: true

initContainers:
  - name: velero-plugin-for-aws
    image: velero/velero-plugin-for-aws:v1.15.0
    volumeMounts:
      - mountPath: /target
        name: plugins
EOF
```

### Verify Installation

```bash
kubectl get pods -n velero
# Expected output:
# NAME                      READY   STATUS    RESTARTS   AGE
# velero-xxxx-yyyy          1/1     Running   0          2m
# node-agent-aaaaa          1/1     Running   0          2m  (one per node)

velero backup-location get
# NAME      PROVIDER  BUCKET/PREFIX    PHASE
# default   aws       velero-backups/prod-cluster   Available

# If phase shows "Unavailable", check SeaweedFS connectivity:
kubectl logs deploy/velero -n velero | grep -i "backup storage"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuring Object Storage — SeaweedFS

### SeaweedFS — Local S3-Compatible Storage

SeaweedFS provides an S3-compatible API (gateway port 8333) for on-premises deployments. The lab
deployment above is a single pod; for multi-node production clusters use the official chart, which
runs master, volume, filer and S3 components separately and can replicate data across volume servers.

The chart install below is for a production cluster **instead of** the lab deployment, not on top of it: both use the `seaweedfs` namespace and names. The block does nothing until you set `USE_SEAWEEDFS_CHART=yes` in its first line.

```bash
( USE_SEAWEEDFS_CHART=REPLACE_ME   # set to yes on a cluster without the lab SeaweedFS
[ "$USE_SEAWEEDFS_CHART" = yes ] || { echo "Skipped: set USE_SEAWEEDFS_CHART=yes"; exit 0; }
helm repo add seaweedfs https://seaweedfs.github.io/seaweedfs/helm
helm repo update

# Review `helm show values seaweedfs/seaweedfs --version 4.56.0` for the S3
# authentication and replication settings before production use.
helm upgrade --install seaweedfs seaweedfs/seaweedfs \
  --namespace seaweedfs --create-namespace \
  --version 4.56.0 \
  --set s3.enabled=true
)
```

> MinIO's community repository is archived, so it is no longer a recommended choice for new clusters.

### AWS S3 Bucket (Production / Cloud)

Needs the AWS CLI v2 and AWS credentials on the machine you run it from (see the [AWS CLI install guide](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)), or run it in a one-off `amazon/aws-cli` pod as in the SeaweedFS section.

```bash
# Create bucket (IAM permissions required separately)
if command -v aws >/dev/null; then
  aws s3 mb s3://my-cluster-velero-backups --region us-east-1
else
  echo "AWS CLI not installed: skipped the bucket"
fi

# Recommended IAM policy (attach to an IAM user or role):
cat <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "s3:GetObject", "s3:PutObject", "s3:DeleteObject",
        "s3:ListBucket", "s3:GetBucketLocation"
      ],
      "Resource": [
        "arn:aws:s3:::my-cluster-velero-backups",
        "arn:aws:s3:::my-cluster-velero-backups/*"
      ]
    },
    {
      "Effect": "Allow",
      "Action": ["ec2:CreateSnapshot","ec2:DeleteSnapshot",
                 "ec2:DescribeSnapshots","ec2:CreateTags"],
      "Resource": "*"
    }
  ]
}
EOF
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuring a BackupStorageLocation

A `BackupStorageLocation` (BSL) tells Velero where to store backup files — the serialised Kubernetes
manifests and metadata. You can define multiple BSLs for redundancy (primary + offsite).

```bash
cat > backupstoragelocation-seaweedfs.yaml <<'EOF'
apiVersion: velero.io/v1
kind: BackupStorageLocation
metadata:
  name: default          # "default" BSL is used when no --storage-location is specified
  namespace: velero
spec:
  provider: aws           # Plugin name — "aws" covers S3 and all S3-compatible APIs
  objectStorage:
    bucket: velero-backups      # Bucket name (must already exist)
    prefix: prod-cluster/       # Optional path prefix — useful when sharing a bucket
  config:
    region: us-east-1           # SeaweedFS accepts any region; use the actual region for AWS S3
    s3ForcePathStyle: "true"    # Required for SeaweedFS (path-style URLs like http://host/bucket)
    s3Url: http://seaweedfs-s3.seaweedfs.svc:8333   # Override S3 endpoint (omit for AWS)
  accessMode: ReadWrite         # ReadWrite = backup+restore; ReadOnly = restore-only
  # credential:                 # Optional: reference a specific Secret for credentials
  #   name: my-backup-credentials
  #   key: cloud
EOF
```

```bash
# Apply and verify
kubectl apply -f backupstoragelocation-seaweedfs.yaml

velero backup-location get
# NAME      PROVIDER  BUCKET/PREFIX                PHASE
# default   aws       velero-backups/prod-cluster  Available

# If phase is Unavailable, describe the BSL for error details:
kubectl describe backupstoragelocation default -n velero
```

### Multi-Location Setup (Primary + Offsite)

```yaml
# Secondary BSL pointing to a different region or provider
apiVersion: velero.io/v1
kind: BackupStorageLocation
metadata:
  name: offsite
  namespace: velero
spec:
  provider: aws
  objectStorage:
    bucket: my-cluster-velero-dr
    prefix: prod-cluster/
  config:
    region: eu-west-1
  accessMode: ReadWrite
```

```bash
# Use the offsite location for critical backups
velero backup create critical-app-offsite \
  --include-namespaces critical-app \
  --storage-location offsite
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuring a VolumeSnapshotLocation

A `VolumeSnapshotLocation` (VSL) is used when taking CSI or cloud-provider volume snapshots. This is
**separate** from Kopia file-level backups: VSL is for snapshot-based volume backups, which
are faster and crash-consistent but require CSI snapshot support.

```yaml
# volumesnapshotlocation-aws.yaml
apiVersion: velero.io/v1
kind: VolumeSnapshotLocation
metadata:
  name: default
  namespace: velero
spec:
  provider: aws
  config:
    region: us-east-1
```

For on-premises k3s with local-path-provisioner, CSI snapshots are not available, and file-level
(Kopia) backup cannot read `hostPath` volumes either (the default local-path type), so local-path PVC data is not
covered by Velero volume backup. Use Longhorn or another CSI-capable storage driver and follow its
CSI snapshot documentation, or take application-level dumps with backup hooks.

```bash
# Check if CSI snapshot CRDs are installed
kubectl get crd | grep volumesnapshot
# volumesnapshotclasses.snapshot.storage.k8s.io
# volumesnapshotcontents.snapshot.storage.k8s.io
# volumesnapshots.snapshot.storage.k8s.io
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Restic vs Kopia for PVC Backup

By default, Velero does not back up the actual data inside PersistentVolumes. To back up PVC
contents, Velero uses **Kopia** (the default since Velero 1.12, and the only option in 1.19).
Older releases could also use **Restic**. Both are open-source, deduplicating file-system backup tools.

### How File-Level Backup Works

The `node-agent` DaemonSet runs on each worker node. When a backup includes
`defaultVolumesToFsBackup: true`, the node agent:

1. Identifies pods using PVCs in the target namespaces
2. Mounts the volume and performs a file-system-level read
3. Deduplicates blocks and uploads chunks to the object store bucket

```mermaid
flowchart LR
    subgraph "Worker Node"
        NA["node-agent Pod"]
        PV["PVC Data<br/>(host filesystem path)"]
    end
    NA -->|"read files"| PV
    NA -->|"deduplicated<br/>encrypted chunks"| S3["Object Storage<br/>(S3 / SeaweedFS)"]
```

### Restic vs Kopia Comparison

| Feature | Restic (legacy) | Kopia (current) |
|---|---|---|
| Status | No new backups since Velero 1.17; fully removed in 1.19 (restores of Restic backups fail validation) | Default, and the only uploader in 1.19 |
| Performance | Slower (single-threaded) | Faster (parallel uploads) |
| Deduplication | Block-level | Block-level |
| Encryption | Yes (AES-256) | Yes (AES-256) |
| Repository format | Restic repo in bucket | Kopia repo in bucket |
| Memory usage | Lower | Slightly higher |
| Recommendation | Restore any old Restic backups with Velero 1.17 or 1.18 before you upgrade to 1.19 | Use this |

### Enabling Kopia (Default in Velero 1.12+)

Kopia is enabled automatically when you install Velero with `--use-node-agent`. The uploader type
is an argument of the `velero` server Deployment, not of the node-agent DaemonSet. To verify:

```bash
# Check the uploader type on the velero Deployment
kubectl get deploy velero -n velero -o jsonpath='{.spec.template.spec.containers[0].args}' \
  | tr ',' '\n' | grep uploader
# Shows --uploader-type=kopia (no output also means kopia: it is the default)
```

An install upgraded from an old Velero that still has `--uploader-type=restic` must be switched,
because Velero 1.17+ rejects that value. Edit the argument on the Deployment:

```bash
# Only on an install that shows --uploader-type=restic. kubectl edit opens an
# editor, so run it on its own:
#   kubectl edit deploy velero -n velero
# change  - --uploader-type=restic  to  - --uploader-type=kopia
```

### Opting In Per Volume

```yaml
# Annotate a pod to back up specific volumes
apiVersion: v1
kind: Pod
metadata:
  name: my-app-pod
  namespace: my-app
  annotations:
    backup.velero.io/backup-volumes: my-data,config-vol
spec:
  containers:
    - name: app
      volumeMounts:
        - name: my-data
          mountPath: /data
        - name: config-vol
          mountPath: /config
  volumes:
    - name: my-data
      persistentVolumeClaim:
        claimName: my-data
    - name: config-vol
      configMap:
        name: my-config
```

Or opt out specific volumes from a cluster-wide backup (annotate the **Pod**, in its pod template for Deployments):

```yaml
metadata:
  annotations:
    backup.velero.io/backup-volumes-excludes: cache-vol,tmp-vol
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Creating Backups

### Create a Demo Workload

A backup of an empty namespace has 0 items and proves nothing. The examples in this lesson and in [Lesson 03](03_cluster_restore.md) back up and restore the `my-app` namespace, so create it first: a small podinfo Deployment called `my-api`, its Service and a ConfigMap. Everything carries the labels `app: my-api` and `backup: "true"`, which the label-selector examples below use. It requests 16Mi of memory, so it fits next to everything else on a 4 GB node.

```bash
kubectl create namespace my-app --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-config
  namespace: my-app
  labels:
    app: my-api
    backup: "true"
data:
  greeting: "hello from before the backup"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-api
  namespace: my-app
  labels:
    app: my-api
    backup: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: my-api
  template:
    metadata:
      labels:
        app: my-api
        backup: "true"
    spec:
      containers:
        - name: podinfo
          image: ghcr.io/stefanprodan/podinfo:6.17.0
          ports:
            - containerPort: 9898
          env:
            - name: PODINFO_UI_MESSAGE
              valueFrom:
                configMapKeyRef:
                  name: my-config
                  key: greeting
          resources:
            requests:
              cpu: 10m
              memory: 16Mi
            limits:
              memory: 64Mi
---
apiVersion: v1
kind: Service
metadata:
  name: my-api
  namespace: my-app
  labels:
    app: my-api
    backup: "true"
spec:
  selector:
    app: my-api
  ports:
    - port: 9898
      targetPort: 9898
EOF

kubectl rollout status deployment/my-api -n my-app --timeout=180s
kubectl get all,configmap -n my-app
```

### Ad-Hoc Backup via CLI

The first two commands are the ones the restore examples use: `my-app-backup` (only the `my-app` namespace) and `full-cluster` (all application namespaces). `--wait` returns when the backup has finished. The other forms are variations; run them if you like, they don't affect later steps.

```bash
# Backup a single namespace
velero backup create my-app-backup --include-namespaces my-app --wait

# Backup all namespaces except system ones
velero backup create full-cluster \
  --exclude-namespaces kube-system,kube-public,velero --wait

# Check: both should be Completed, and my-app-backup should list the
# Deployment, ReplicaSet, Pod, Service and ConfigMap of my-app
velero backup get
velero backup describe my-app-backup --details | sed -n '/Resource List/,/^$/p'
```

Variations (optional):

```bash
# Backup with label selector
velero backup create tagged-backup \
  --selector app=my-api

# Include PVC data (Kopia file backup)
velero backup create my-app-with-data \
  --include-namespaces my-app \
  --default-volumes-to-fs-backup
```

Backing up to a second location needs the `offsite` BSL from [Multi-Location Setup](#multi-location-setup-primary--offsite), which the single-node lab doesn't create:

```bash
# Backup to a specific storage location (needs the "offsite" BSL)
velero backup create my-app-offsite \
  --include-namespaces my-app \
  --storage-location offsite
```

### Backup Resource via YAML

Declarative backups are preferred for production — they are auditable and can be stored in Git.

```yaml
# my-app-backup-yaml.yaml (a different name from the CLI backup above:
# a Backup's spec can't be changed once it has run)
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: my-app-backup-yaml
  namespace: velero
spec:
  # Scope
  includedNamespaces:
    - my-app
  excludedResources:
    - events
    - events.events.k8s.io
  # Label selector (optional — backs up matching resources only)
  labelSelector:
    matchLabels:
      backup: "true"
  # Storage
  storageLocation: default
  # Retention
  ttl: 720h   # 30 days
  # Volume backup method
  defaultVolumesToFsBackup: true
  # Hooks — run commands in pods before/after backup
  hooks:
    resources:
      - name: postgres-dump
        includedNamespaces:
          - my-app
        labelSelector:
          matchLabels:
            app: postgres
        pre:
          - exec:
              container: postgres
              command:
                - /bin/bash
                - -c
                # Logical dump onto a backed-up (CSI) volume mounted at /backup
                - pg_dump -U postgres -Fc -f /backup/app.dump "${POSTGRES_DB:-postgres}"
              onError: Fail
              timeout: 30s
        post:
          - exec:
              container: postgres
              command:
                - /bin/bash
                - -c
                - echo "backup hook complete"
              onError: Continue
              timeout: 10s
```

Save the YAML above as `my-app-backup-yaml.yaml`, then apply it. The demo app has no `postgres` pod, so the hook simply doesn't run.

```bash
kubectl apply -f my-app-backup-yaml.yaml
velero backup get
velero backup describe my-app-backup-yaml --details
velero backup logs my-app-backup-yaml
```

### Backup Hooks

Backup hooks let you quiesce databases or flush caches before the backup runs. This is critical for
data consistency. The `pre` hook runs before the volume snapshot; `post` runs after.

Common use cases:
- **PostgreSQL**: run `pg_dump` into a backed-up volume (a `CHECKPOINT` alone does not make a file-level copy consistent)
- **MySQL/MariaDB**: run `mysqldump --single-transaction` into a backed-up volume (a `FLUSH TABLES WITH READ LOCK` run from an exec hook is released as soon as the client exits, so it protects nothing)
- **Redis**: run `SAVE`, which returns only when the RDB file is written (`BGSAVE` returns at once, before the file is complete)

```yaml
# Hook to flush Redis before backup
hooks:
  resources:
    - name: redis-flush
      includedNamespaces:
        - my-app
      labelSelector:
        matchLabels:
          app: redis
      pre:
        - exec:
            container: redis
            command: ["/bin/sh", "-c", "redis-cli SAVE"]   # blocks until the RDB file is written
            onError: Fail
            timeout: 30s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Scheduling Backups

Use `Schedule` resources to run backups automatically on a cron schedule.

```bash
cat > daily-full-backup.yaml <<'EOF'
apiVersion: velero.io/v1
kind: Schedule
metadata:
  name: daily-full-backup
  namespace: velero
spec:
  schedule: "0 2 * * *"   # 02:00 UTC daily
  paused: false            # Set to true to temporarily disable
  useOwnerReferencesInBackup: false
  template:
    includedNamespaces:
      - "*"
    excludedNamespaces:
      - kube-system
      - kube-public
      - velero
    excludedResources:
      - events
      - events.events.k8s.io
    storageLocation: default
    ttl: 168h              # 7-day retention
    defaultVolumesToFsBackup: true
    # Optional: also send to offsite
    # storageLocation: offsite
EOF
```

```bash
kubectl apply -f daily-full-backup.yaml

# Monitor scheduled backups
velero schedule get

# See backups created by a schedule (name prefix matches schedule name)
velero backup get | grep daily-full-backup

# Manually trigger a schedule immediately
velero backup create --from-schedule daily-full-backup

# Pause a schedule without deleting it
kubectl patch schedule daily-full-backup -n velero \
  --type=merge --patch '{"spec":{"paused":true}}'
```

### Recommended Schedule Strategy

| Schedule | Scope | Retention | Notes |
|---|---|---|---|
| Hourly | Stateful namespaces only | 24 hours | Minimize RPO for databases |
| Daily | All application namespaces | 7 days | Standard full backup |
| Weekly | All namespaces (including cluster-scoped) | 90 days | Long-term retention |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Backup Verification

A backup that has never been verified is a backup of unknown quality. Always verify backups after
creation, and run periodic restore drills.

### Checking Backup Status

```bash
# List all backups with their phase
velero backup get
# NAME              STATUS      ERRORS   WARNINGS   CREATED                         EXPIRES   ...
# my-app-backup     Completed   0        0          2026-03-25 02:00:03 +0000 UTC   29d       ...

# Detailed view of a specific backup
velero backup describe my-app-backup --details

# Sample output to check:
# Phase:         Completed
# Errors:        0
# Warnings:      0
# Namespaces:
#   Included:    my-app
# ...
# Volume Backups:
#   my-app/my-app-pod/my-data:
#     Phase:            Completed
#     Storage Location: default
```

### Reading Backup Logs

```bash
# Full backup log (useful for diagnosing partial failures)
velero backup logs my-app-backup

# Filter for errors and warnings only
velero backup logs my-app-backup | grep -E "level=error|level=warning"

```

To watch a backup in progress (`velero backup describe` has no `--watch` flag), run this on its own and stop it with Ctrl+C once the phase is `Completed`:

```bash
kubectl get backup my-app-backup -n velero -w
```

### Verifying Backup Contents in Object Storage

```bash
# List what Velero wrote to the bucket (using the AWS CLI against SeaweedFS)
# (uses the s3-client Secret created in the SeaweedFS section)
kubectl run s3-ls --rm --attach --restart=Never -n seaweedfs \
  --image=amazon/aws-cli:2.43.3 \
  --overrides='{"spec":{"containers":[{"name":"s3-ls","image":"amazon/aws-cli:2.43.3","envFrom":[{"secretRef":{"name":"s3-client"}}]}]}}' \
  --command -- aws --endpoint-url http://seaweedfs-s3.seaweedfs.svc:8333 \
    s3 ls s3://velero-backups/prod-cluster/backups/my-app-backup/

# Expected files:
# my-app-backup-csi-volumesnapshots.json.gz
# my-app-backup-logs.gz
# my-app-backup-podvolumebackups.json.gz
# my-app-backup-resource-list.json.gz
# my-app-backup-volumeinfo.json.gz
# my-app-backup.tar.gz       <- serialised Kubernetes manifests
```

### Automated Backup Health Check

The script needs `jq` (`sudo dnf install -y jq`). Save it as `check-velero-backups.sh` and run it with `bash check-velero-backups.sh`; don't paste it into your shell, because `set -euo pipefail` would close the shell on the first error.

```bash
#!/bin/bash
# check-velero-backups.sh — run in CI or as a CronJob

set -euo pipefail

# kubectl always returns a List, so .items works even with a single backup
BACKUP=$(kubectl get backups.velero.io -n velero -o json | \
  jq -r '.items | sort_by(.metadata.creationTimestamp) | last | .metadata.name // empty')

if [ -z "$BACKUP" ]; then
  echo "ALERT: no Velero backups found"
  exit 2
fi

STATUS=$(kubectl get backups.velero.io "$BACKUP" -n velero -o json)
PHASE=$(echo "$STATUS" | jq -r '.status.phase')
# .status.errors is omitted when there are no errors, so default it to 0
ERRORS=$(echo "$STATUS" | jq -r '.status.errors // 0')

if [ "$PHASE" != "Completed" ] || [ "$ERRORS" != "0" ]; then
  echo "ALERT: Latest backup $BACKUP is in phase $PHASE with $ERRORS errors"
  exit 1
fi

echo "OK: Latest backup $BACKUP completed successfully"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Restoring from a Velero Backup

### Full Restore via CLI

Velero never overwrites objects that still exist: by default it **skips** them and reports a warning. Restoring `my-app-backup` while `my-app` is intact therefore changes nothing. To see a real restore, first simulate the disaster by deleting the demo namespace (it holds only the demo app from [Create a Demo Workload](#create-a-demo-workload)):

```bash
# Simulate the disaster: delete the demo namespace and wait until it is gone,
# but only when there is a completed backup to restore it from
(
[ "$(kubectl get backups.velero.io my-app-backup -n velero -o jsonpath='{.status.phase}' 2>/dev/null)" = Completed ] \
  || { echo "No completed my-app-backup: my-app not deleted"; exit 0; }
kubectl delete namespace my-app --wait=true
kubectl get namespace my-app    # Error from server (NotFound)
)
```

```bash
# List available backups
velero backup get

# Restore the backup (all namespaces it includes). Set the name once so
# every later command uses the same one; --wait returns when it is done.
RESTORE="my-app-restore-$(date +%Y%m%d-%H%M)"
velero restore create "${RESTORE}" \
  --from-backup my-app-backup --wait

# Details and final status (should be "Completed")
velero restore describe "${RESTORE}" --details
velero restore get

# View restore logs
velero restore logs "${RESTORE}"

# The demo app is back
kubectl rollout status deployment/my-api -n my-app --timeout=180s
kubectl get all,configmap -n my-app
```

### Selective Restore

Selective restores filter what comes out of a backup. Like a full restore, they skip objects that still exist, so the second example deletes the ConfigMap first to show an effect.

```bash
# Restore only specific namespaces from a backup
velero restore create "partial-restore-$(date +%Y%m%d-%H%M)" \
  --from-backup full-cluster \
  --include-namespaces my-app --wait

# Restore a single ConfigMap by label: delete it, then restore just that type
# (only when the full-cluster backup completed, so there is something to restore)
(
[ "$(kubectl get backups.velero.io full-cluster -n velero -o jsonpath='{.status.phase}' 2>/dev/null)" = Completed ] \
  || { echo "No completed full-cluster backup: my-config not deleted"; exit 0; }
kubectl delete configmap my-config -n my-app
velero restore create "single-cm-$(date +%Y%m%d-%H%M)" \
  --from-backup full-cluster \
  --include-resources configmaps \
  --include-namespaces my-app \
  --selector "app=my-api" --wait
kubectl get configmap my-config -n my-app
)

# Restore a single resource type across all namespaces in a backup
velero restore create "secrets-only-$(date +%Y%m%d-%H%M)" \
  --from-backup my-app-backup \
  --include-resources secrets --wait
```

### Namespace Mapping (Restore to a Different Namespace)

Namespace mapping is invaluable for migrations, testing restores, or recovering from accidental
deletion without overwriting a running namespace.

```bash
# Restore my-app into my-app-restored (new namespace, must not exist yet)
kubectl delete namespace my-app-restored --ignore-not-found --wait=true
velero restore create "ns-migration-$(date +%Y%m%d-%H%M%S)" \
  --from-backup my-app-backup \
  --namespace-mappings my-app:my-app-restored --wait

# The new namespace is created automatically
kubectl get all -n my-app-restored

# Clean up the copy when you are done looking at it
kubectl delete namespace my-app-restored
```

### Restore Resource via YAML

```yaml
# my-app-restore.yaml
apiVersion: velero.io/v1
kind: Restore
metadata:
  name: my-app-restore
  namespace: velero
spec:
  backupName: my-app-backup
  includedNamespaces:
    - my-app
  excludedResources:
    - nodes
    - events
    - persistentvolumes     # Re-provision volumes dynamically
  restorePVs: true
  # Namespace mapping (optional)
  namespaceMapping:
    my-app: my-app-restored
  # Existing resource policy: none (skip), update (overwrite)
  existingResourcePolicy: none
```

### Restore to a Fresh Cluster (Total Loss Scenario)

`velero install` needs the S3 credentials file again. Rebuild it from the `cloud-credentials` Secret while kubectl still points at a cluster that has Velero (the old one, if it survives). After a total loss, write the file by hand from the S3 keys you stored outside the cluster (password manager or vault), in the same `[default]` format as in [Install Velero via CLI](#install-velero-via-cli-recommended-for-k3s).

```bash
# 0. Rebuild the credentials file (run against a cluster that still has Velero)
(umask 077; kubectl get secret cloud-credentials -n velero \
  -o jsonpath='{.data.cloud}' | base64 -d > /tmp/velero-credentials)
[ -s /tmp/velero-credentials ] && echo "credentials file ready" \
  || echo "empty: write /tmp/velero-credentials from your saved S3 keys"
```

The new cluster must reach the object store over the network. The in-cluster name `seaweedfs-s3.seaweedfs.svc` only resolves inside the cluster that runs SeaweedFS, and in a real total loss that SeaweedFS is gone too, which is why production backups go to storage **outside** the cluster (a separate S3 service, or the `offsite` BSL). Set `S3_URL` to that endpoint. For a practice run against your course node's SeaweedFS, see [Expose SeaweedFS for the drill](#expose-seaweedfs-for-the-drill) below.

Then, with kubectl pointing at the **new** cluster:

```bash
( # Steps 1-3 run only once S3_URL is set: they are meant for the NEW cluster
# 1. Install Velero on the new cluster, pointing to the same object store
#    (same bucket AND prefix the backups were written under)
S3_URL="REPLACE_ME"    # e.g. http://192.168.1.50:30833 or https://s3.example.net
[ "$S3_URL" != REPLACE_ME ] || { echo "Skipped: set S3_URL to an S3 endpoint the new cluster can reach"; exit 0; }
[ -s /tmp/velero-credentials ] || { echo "create /tmp/velero-credentials first (step 0)"; exit 0; }
velero install \
  --provider aws \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --bucket velero-backups \
  --prefix prod-cluster \
  --secret-file /tmp/velero-credentials \
  --backup-location-config "region=us-east-1,s3ForcePathStyle=true,s3Url=${S3_URL}" \
  --use-node-agent
rm -f /tmp/velero-credentials

# 2. Wait for Velero to sync the backup inventory from the bucket
# Velero discovers existing backups automatically from the BSL
sleep 60
velero backup get

# 3. Restore the most recent completed backup (picked by name, not typed by hand)
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' | tail -1)
if [ -z "$BACKUP" ]; then
  echo "no Completed backup synced yet: wait and re-run 'velero backup get'"
else
  echo "Restoring from: $BACKUP"
  velero restore create "from-old-cluster-$(date +%Y%m%d-%H%M)" \
    --from-backup "$BACKUP" --wait
fi
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Disaster Recovery Drill Procedure

> **A backup that has never been tested is a backup of unknown quality.**
>
> Run DR drills at least quarterly to validate your restore procedures and measure actual RTO.

### Drill Process

```mermaid
flowchart LR
    P(["Plan drill<br/>(scope + date)"])
    C["Spin up test cluster<br/>(same k3s version)"]
    R["Install Velero<br/>+ restore from backup"]
    V["Run smoke tests<br/>+ app health checks"]
    M["Measure actual RTO<br/>vs target"]
    D["Document gaps<br/>+ findings"]
    U["Update runbook<br/>+ schedule next drill"]

    P --> C --> R --> V --> M --> D --> U
```

### Expose SeaweedFS for the Drill

The drill VM has to read the backups from your course node's SeaweedFS, whose Service is cluster-internal. For the drill, expose it on a fixed NodePort and open that port in firewalld **at runtime only** (it closes again at the next `firewall-cmd --reload` or reboot). Run this **on the course node**. Anyone on your LAN can then reach the S3 endpoint; the access keys still protect the bucket, but undo it after the drill.

```bash
kubectl -n seaweedfs patch svc seaweedfs-s3 --type=merge \
  -p '{"spec":{"type":"NodePort","ports":[{"name":"s3","port":8333,"targetPort":8333,"nodePort":30833}]}}'
sudo firewall-cmd --add-port=30833/tcp     # runtime only, no --permanent
NODE_IP=$(hostname -I | awk '{print $1}')
echo "S3_URL for the drill: http://${NODE_IP}:30833"
```

After the drill, undo it:

```bash
kubectl -n seaweedfs patch svc seaweedfs-s3 --type=json \
  -p '[{"op":"replace","path":"/spec/type","value":"ClusterIP"},{"op":"remove","path":"/spec/ports/0/nodePort"}]'
sudo firewall-cmd --remove-port=30833/tcp
```

### Step-by-Step DR Drill

> **Run this drill on a separate, throwaway VM only, never on your course node.** Step 1 installs k3s on the machine you run it on, and Step 9 uninstalls k3s there, deleting every workload and all local-path volume data. Step 1 refuses to run where k3s is already installed, and it leaves a marker file (`~/.dr-drill-vm`) that the later blocks check for.

**Before you start, on your main cluster:** export the Velero credentials and copy them to the drill VM (set `DRILL_VM` to its SSH address):

```bash
DRILL_VM="REPLACE_ME"    # e.g. student@192.168.1.60
if [ "$DRILL_VM" = REPLACE_ME ]; then
  echo "set DRILL_VM first"
else
  (umask 077; kubectl get secret cloud-credentials -n velero \
    -o jsonpath='{.data.cloud}' | base64 -d > velero-credentials)
  scp velero-credentials "$DRILL_VM":/tmp/velero-credentials && rm -f velero-credentials
fi
```

**Step 1, on the drill VM:** provision the test cluster.

```bash
# Use the same k3s version as production to ensure compatibility
if [ -e /usr/local/bin/k3s ]; then
  echo "k3s is already installed on this host: this is not a fresh drill VM. Stop here."
else
  K3S_VERSION=v1.37.3+k3s1
  # On an SELinux host, ask k3s to use the k3s-selinux policy
  SELINUX=(); if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX=(--selinux); fi
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="${K3S_VERSION}" sh -s - "${SELINUX[@]}" \
    && touch ~/.dr-drill-vm
fi
```

**Steps 2-8, on the drill VM** (install the Velero CLI there first, as in [Install the Velero CLI](#install-the-velero-cli)): install Velero read-only, restore and time it. Velero and kubectl point at the drill cluster, never at your workstation's current (possibly production) context.

```bash
S3_URL="REPLACE_ME"    # printed by "Expose SeaweedFS for the Drill", e.g. http://192.168.1.50:30833
if [ "$S3_URL" = REPLACE_ME ]; then
  echo "set S3_URL first"
elif [ ! -f ~/.dr-drill-vm ]; then
  echo "~/.dr-drill-vm not found: run Step 1 on the drill VM first"
elif [ ! -s /tmp/velero-credentials ]; then
  echo "/tmp/velero-credentials is missing: copy it from your main cluster first"
else
mkdir -p ~/.kube
(umask 077; sudo cat /etc/rancher/k3s/k3s.yaml > ~/.kube/drill.yaml)
chmod 600 ~/.kube/drill.yaml
export KUBECONFIG=~/.kube/drill.yaml
kubectl config current-context   # must be the drill cluster

# Step 2: Install Velero WITHOUT a default backup location, then add the
# production bucket as a ReadOnly location. A normal install creates a
# ReadWrite location, and the drill cluster could then delete production backups.
velero install \
  --provider aws \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --no-default-backup-location \
  --secret-file /tmp/velero-credentials \
  --use-node-agent
rm -f /tmp/velero-credentials   # now stored in the cloud-credentials Secret
kubectl wait --for=condition=Available deploy/velero -n velero --timeout=180s

velero backup-location create default \
  --provider aws \
  --bucket velero-backups \
  --prefix prod-cluster \
  --access-mode ReadOnly \
  --default \
  --config "region=us-east-1,s3ForcePathStyle=true,s3Url=${S3_URL}"

# Step 3: Wait for backup inventory to sync, then pick the newest
# Completed full-cluster backup by name
sleep 60
velero backup get
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' \
  | grep '^full-cluster' | tail -1)
echo "Drill restores from: ${BACKUP:-NONE FOUND}"

# Step 4: Start the clock — record restore start time
RESTORE_START=$(date +%s)

# Step 5: Perform the restore (set the name once and reuse it) and
# Step 6: wait for it to finish (--wait returns when the restore is done)
RESTORE="drill-$(date +%Y%m%d-%H%M)"
[ -n "$BACKUP" ] && velero restore create "${RESTORE}" \
  --from-backup "${BACKUP}" --wait
velero restore describe "${RESTORE}" --details

# Step 7: Run smoke tests
kubectl get pods -A
kubectl get pvc -A

# Step 8: Record end time and calculate RTO
RESTORE_END=$(date +%s)
echo "RTO: $(( (RESTORE_END - RESTORE_START) / 60 )) minutes"
fi
```

> **Step 9 deletes the drill cluster.** It uninstalls k3s and all its data. Run it **on the drill VM only**; it does nothing on a host without the `~/.dr-drill-vm` marker.

```bash
# Step 9: Tear down the test cluster
if [ -f ~/.dr-drill-vm ]; then
  sudo systemctl stop k3s
  sudo /usr/local/bin/k3s-uninstall.sh
  rm -f ~/.dr-drill-vm ~/.kube/drill.yaml
  unset KUBECONFIG
else
  echo "~/.dr-drill-vm not found: this is not the drill VM, nothing removed"
fi
```

### Drill Documentation Template

```markdown
## DR Drill Report — YYYY-MM-DD

**Operator:** <name>
**k3s version:** v1.37.x
**Backup used:** full-cluster (or the schedule backup name)
**Backup age at drill time:** X hours

### Results
| Step | Duration | Pass/Fail | Notes |
|------|----------|-----------|-------|
| Cluster provision | | | |
| Velero install | | | |
| Backup sync | | | |
| Restore execution | | | |
| Smoke tests | | | |
| **Total RTO** | | | |

### Gaps Found
- (list any issues or missing steps)

### Runbook Updates Required
- (list required changes)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Retention and Storage Costs

### TTL — Backup Retention

Every Velero `Backup` and `Schedule` has a `ttl` (time-to-live) field. When a backup expires,
Velero automatically deletes the backup object, associated metadata files in the bucket, and any
associated Kopia/Restic repository snapshots.

```yaml
spec:
  ttl: 168h   # 7 days (default: 720h = 30 days)
```

```bash
# Manually delete a backup (and its object storage data)
velero backup delete my-old-backup

# Delete multiple backups matching a label
velero backup delete --selector environment=staging

# Confirm deletion
velero backup get
```

> **Important:** Always delete backups with `velero backup delete`. It creates a
> `DeleteBackupRequest` that removes the backup's data from the object store. `kubectl delete backup`
> only removes the CR: the data stays in the bucket, and Velero's backup sync recreates the CR from it.

### Estimating Storage Requirements

Backup storage size depends on:

| Factor | Impact |
|---|---|
| Number of resource manifests | Low (compressed JSON, typically < 50 MB per backup) |
| PVC data size | High (proportional to total PVC usage) |
| Deduplication ratio | Reduces storage; typically 2–5× for databases |
| Retention window | Multiplied by number of backups kept |
| Change rate (incremental) | Kopia/Restic only upload new/changed blocks |

**Rough sizing formula:**

```
First backup size = PVC total data / dedup_ratio + manifest_overhead
Subsequent backups = daily_change_rate / dedup_ratio
Total storage = first_backup + (retention_days - 1) × incremental_size
```

**Example for a 100 GB cluster (50 GB PVC data, 5 GB/day change rate, 30-day retention):**

```
First backup:     50 GB / 3 (dedup)   = ~17 GB
Daily incremental: 5 GB / 3           = ~1.7 GB
30-day total:     17 + (29 × 1.7)    = ~66 GB
```

### Storage Cost Optimisation

```bash
# Use lifecycle policies in S3 to move old backups to cheaper storage tiers
# (Velero TTL + S3 lifecycle work together)

# Example AWS S3 lifecycle policy (set via AWS CLI or Terraform):
# - Move to S3-IA after 7 days
# - Move to Glacier after 30 days
# - Delete after 90 days

# For SeaweedFS (4.56+): Expiration rules are supported; Transition rules are
# rejected with 501 NotImplemented (there are no storage tiers to move to).
# Scope the rule to the backup manifests (prod-cluster/backups/) ONLY. Never
# expire or tier the Kopia repository (prod-cluster/kopia/): later backups still
# reference old pack files, and deleting them by age breaks every restore.
# Keep the expiry well above the longest Velero ttl (90 days for the weekly
# schedule): it is a safety net, not a replacement for Velero's own garbage
# collection. Needs an identity with Admin. Run it where the endpoint resolves
# (the *.svc name works only inside the cluster; see the s3-ls pod above).
# Needs the AWS CLI (https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html),
# which the course node does not have, so the commands are shown as comments:
#   echo '{"Rules":[{"ID":"expire-backups-120d","Status":"Enabled","Filter":{"Prefix":"prod-cluster/backups/"},"Expiration":{"Days":120}}]}' > lifecycle.json
#   aws --endpoint-url http://seaweedfs-s3.seaweedfs.svc:8333 s3api put-bucket-lifecycle-configuration \
#     --bucket velero-backups --lifecycle-configuration file://lifecycle.json
```

### Best Practices Summary

| Practice | Why |
|---|---|
| Set `ttl` on all backups and schedules | Prevent unbounded storage growth |
| Exclude `events` and ephemeral resources | Reduce backup size; they do not need restoration |
| Use backup hooks for databases | Ensure data consistency |
| Store credentials in Kubernetes Secrets, not files | Prevent credential leakage |
| Test restores quarterly (DR drills) | Validate backup integrity |
| Use multiple BSLs for critical clusters | Avoid single point of failure in storage |
| Monitor backup status in your alerting stack | Catch silent backup failures |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Velero Documentation](https://velero.io/docs/)
- [Velero — File System Backup](https://velero.io/docs/main/file-system-backup/)
- [Velero — Backup Reference](https://velero.io/docs/main/backup-reference/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

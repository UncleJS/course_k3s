# Cluster Restore
> Module 13 · Lesson 03 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Disaster Recovery Scenarios](#disaster-recovery-scenarios)
   - [Restore Decision Tree](#restore-decision-tree)
2. [Recovery Time Objectives](#recovery-time-objectives)
   - [RPO Targets by Workload Type](#rpo-targets-by-workload-type)
3. [Pre-Restore Checklist](#pre-restore-checklist)
4. [Restoring from an etcd Snapshot](#restoring-from-an-etcd-snapshot)
   - [Phase 1 — Assess and Prepare](#phase-1--assess-and-prepare)
   - [Phase 2 — Stop All Server Nodes](#phase-2--stop-all-server-nodes)
   - [Phase 3 — Restore on the First Server Node](#phase-3--restore-on-the-first-server-node)
   - [Phase 4 — Start the Restored Server](#phase-4--start-the-restored-server)
   - [Phase 5 — Re-join Remaining Server Nodes](#phase-5--re-join-remaining-server-nodes)
   - [Phase 6 — Re-join Agent Nodes](#phase-6--re-join-agent-nodes)
   - [Phase 7 — Verify](#phase-7--verify)
5. [Restoring with Velero](#restoring-with-velero)
   - [Full-Cluster Restore](#full-cluster-restore)
   - [Restore to a Fresh Cluster](#restore-to-a-fresh-cluster)
6. [Partial Restores](#partial-restores)
   - [Restore a Single Namespace](#restore-a-single-namespace)
   - [Restore a Single Resource Type](#restore-a-single-resource-type)
   - [Namespace Mapping (Restore to Different Namespace)](#namespace-mapping-restore-to-different-namespace)
7. [Recovery Scenarios — Runbooks](#recovery-scenarios--runbooks)
   - [Scenario 1 — Single Server Crash (SQLite / Single-Node)](#scenario-1--single-server-crash-sqlite--single-node)
   - [Scenario 2 — etcd Leader Failure in HA Cluster](#scenario-2--etcd-leader-failure-in-ha-cluster)
   - [Scenario 3 — Accidental Namespace Deletion](#scenario-3--accidental-namespace-deletion)
   - [Scenario 4 — Total Cluster Loss](#scenario-4--total-cluster-loss)
8. [Full Cluster Rebuild from Scratch](#full-cluster-rebuild-from-scratch)
9. [Verifying Restore Success](#verifying-restore-success)
10. [Post-Restore Verification Checklist](#post-restore-verification-checklist)
11. [Testing Your Backups — DR Drills](#testing-your-backups--dr-drills)
   - [GameDay / DR Drill Process](#gameday--dr-drill-process)
   - [Regular DR Drill Schedule](#regular-dr-drill-schedule)
   - [Drill Checklist](#drill-checklist)
   - [Automating Restore Validation](#automating-restore-validation)
   - [What to Test in Each Drill](#what-to-test-in-each-drill)
12. [Runbook Template](#runbook-template)
   - [Freeing the Node After Module 13](#freeing-the-node-after-module-13)
13. [Further Reading](#further-reading)

---

## Disaster Recovery Scenarios

Understanding the scenario determines which recovery tool to use and how long recovery will take.
Misidentifying the scenario is the most common DR mistake — it leads to using the wrong tool and
making the situation worse.

| Scenario | Description | Primary Tool | Secondary Tool |
|---|---|---|---|
| **Node failure** | One server node crashes/lost, HA cluster intact | k3s HA self-heals | etcd snapshot if quorum lost |
| **Data corruption** | etcd data corrupted on disk | etcd snapshot | Velero |
| **Accidental deletion** | Namespace/resource deleted by mistake | Velero | etcd snapshot |
| **Ransomware / full cluster loss** | All nodes unrecoverable | etcd snapshot + Velero | Infrastructure rebuild |
| **Botched upgrade** | Upgrade broke cluster state | etcd snapshot (pre-upgrade) | Velero |
| **Secret / ConfigMap wipe** | Sensitive resources deleted | Velero | etcd snapshot |
| **Total storage loss** | etcd corrupt AND no snapshots | Rebuild from IaC + Velero | Minimal if any |

### Restore Decision Tree

```mermaid
flowchart TD
    START(["Disaster detected"])
    Q1{"What failed?"}
    Q2{"etcd snapshot<br/>available?"}
    Q3{"Individual resources<br/>or namespace deleted?"}
    Q4{"Velero backup<br/>available?"}
    Q5{"Need PVC<br/>data too?"}
    Q6{"Node not Ready?"}
    Q7{"Other nodes<br/>healthy?"}

    R1["Restore from<br/>etcd snapshot"]
    R2["Full cluster rebuild<br/>with Velero"]
    R3["Rebuild from<br/>IaC / GitOps"]
    R4["Velero restore<br/>with Kopia"]
    R5["Velero partial restore<br/>(resources only)"]
    R6["Remove node,<br/>drain and replace"]
    R7["Restore SQLite backup<br/>(single node, no etcd)"]

    START --> Q1
    Q1 -->|"Entire cluster state lost"| Q2
    Q1 -->|"Individual resources missing"| Q3
    Q1 -->|"Node issue"| Q6

    Q2 -->|"Yes"| R1
    Q2 -->|"No"| Q4

    Q4 -->|"Yes"| R2
    Q4 -->|"No"| R3

    Q3 -->|"Yes"| Q5
    Q5 -->|"Yes"| R4
    Q5 -->|"No"| R5

    Q6 --> Q7
    Q7 -->|"Yes — HA cluster"| R6
    Q7 -->|"No — single node"| R7

    style R1 fill:#d4edda,stroke:#28a745
    style R2 fill:#d4edda,stroke:#28a745
    style R3 fill:#fff3cd,stroke:#ffc107
    style R4 fill:#d4edda,stroke:#28a745
    style R5 fill:#d4edda,stroke:#28a745
    style R6 fill:#cce5ff,stroke:#004085
    style R7 fill:#d4edda,stroke:#28a745
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Recovery Time Objectives

Before a disaster strikes, define your Recovery Time Objective (RTO) and Recovery Point Objective
(RPO) for each failure type. These inform your backup frequency and topology choices.

```mermaid
graph LR
    subgraph "Failure Type"
        F1["Single node failure<br/>(HA cluster)"]
        F2["etcd corruption<br/>(HA cluster)"]
        F3["Accidental namespace<br/>deletion"]
        F4["Total cluster loss"]
        F5["Botched upgrade"]
    end

    subgraph "Recovery Method"
        M1["k3s auto-heal<br/>(no action needed)"]
        M2["etcd snapshot restore<br/>(cluster-reset)"]
        M3["Velero partial restore"]
        M4["New cluster +<br/>etcd snapshot +<br/>Velero restore"]
        M5["etcd pre-upgrade<br/>snapshot restore"]
    end

    subgraph "Estimated RTO"
        T1["0 – 5 min"]
        T2["15 – 30 min"]
        T3["5 – 15 min"]
        T4["60 – 120 min"]
        T5["10 – 20 min"]
    end

    F1 --> M1 --> T1
    F2 --> M2 --> T2
    F3 --> M3 --> T3
    F4 --> M4 --> T4
    F5 --> M5 --> T5
```

### RPO Targets by Workload Type

| Workload | Recommended Backup Frequency | RPO Target |
|---|---|---|
| Stateless applications | Daily (Velero) | 24 hours |
| Stateful apps with databases | Hourly (Velero + etcd snapshots) | 1 hour |
| Critical financial / compliance data | Every 15 min (etcd) + hourly (Velero) | 15 minutes |
| Development clusters | Daily or manual | Best effort |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pre-Restore Checklist

**Stop and verify these items before issuing any restore command.** Skipping this step has caused
operators to restore to the wrong snapshot, overwrite a healthy cluster, or restore to an
incompatible k3s version.

```
PRE-RESTORE VERIFICATION
Date/Time: _______________   Operator: _______________

SNAPSHOT / BACKUP SELECTION
[ ] Correct snapshot name confirmed (not the broken-state snapshot)
[ ] Snapshot timestamp verified against the incident timeline
[ ] Snapshot age is within acceptable RPO window
[ ] k3s version matches between snapshot and current binaries

CREDENTIALS AND ACCESS
[ ] K3S_TOKEN available and confirmed (stored in secrets manager)
[ ] SSH access to all server nodes confirmed
[ ] Object storage (S3, e.g. SeaweedFS) credentials available (for S3 snapshots)
[ ] kubectl access to the cluster (or fallback to k3s kubectl on node)

COMMUNICATIONS
[ ] Incident declared — stakeholders notified
[ ] Maintenance window opened (if applicable)
[ ] No active deployments in progress

SAFETY SNAPSHOT
[ ] Fresh snapshot of current (broken) state taken — for forensics
    sudo /usr/local/bin/k3s etcd-snapshot save --name pre-restore-forensics-$(date +%Y%m%d%H%M%S)
[ ] All k3s server processes stopped
    sudo systemctl stop k3s  # on all server nodes
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Restoring from an etcd Snapshot

This procedure covers the complete end-to-end restore for an HA cluster (3 server nodes). For a
single-node SQLite cluster, refer to `01_etcd_snapshots.md` § SQLite Restore.

> **etcd (HA) only.** `k3s etcd-snapshot` and `--cluster-reset` don't work on the default single-node SQLite datastore. On a SQLite node use [Scenario 1](#scenario-1--single-server-crash-sqlite--single-node) below or [SQLite Restore](01_etcd_snapshots.md#sqlite-restore) (stop k3s, copy `state.db`, start k3s).

> **STOP.** Before proceeding:
> - Notify all team members. No one should be deploying while a restore is in progress.
> - Confirm you have the correct snapshot name/path.
> - Confirm you have the cluster token (`K3S_TOKEN`).
> - Take a fresh snapshot of the current (broken) state if possible — you may need it for forensics.

### Phase 1 — Assess and Prepare

```bash
# Identify the available snapshots
sudo /usr/local/bin/k3s etcd-snapshot list

# Or list from S3 (works as shown only if the S3 settings are already in config.yaml;
# otherwise also pass --etcd-s3-endpoint, --etcd-s3-access-key and --etcd-s3-secret-key)
sudo /usr/local/bin/k3s etcd-snapshot ls --etcd-s3 --etcd-s3-bucket my-k3s-backups

# Note the snapshot name you want to restore, e.g.:
# etcd-snapshot-server1-1772344800   (format: <name>-<node>-<unix-timestamp>)
```

### Phase 2 — Stop All Server Nodes

Perform this on **every** server node simultaneously (or in quick succession).

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
# Server node 1 (and 2, 3...)
sudo systemctl stop k3s

# Confirm the k3s server process is gone. containerd-shim processes for
# running pods may remain: that is expected and does not block the restore.
pgrep -a -x k3s-server || echo "k3s server stopped"
)
```

### Phase 3 — Restore on the First Server Node

Choose the node that currently holds the snapshot file, or any node if restoring from S3.

Choose ONE: a local snapshot or an S3 snapshot. Replace the example snapshot name with the one you noted in Phase 1.

**Local snapshot:**

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/etcd-snapshot-server1-1772344800
)
```

**S3 snapshot** (k3s downloads it):

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=etcd-snapshot-server1-1772344800 \
  --etcd-s3 \
  --etcd-s3-endpoint=seaweedfs-s3.example:8333 \
  --etcd-s3-insecure \
  --etcd-s3-bucket=my-k3s-backups \
  --etcd-s3-region=us-east-1 \
  --etcd-s3-access-key="${AWS_ACCESS_KEY_ID}" \
  --etcd-s3-secret-key="${AWS_SECRET_ACCESS_KEY}"
)
```

The command exits after logging a message like:
```
Managed etcd cluster membership has been reset, restart without --cluster-reset flag now. Backup and delete ${datadir}/server/db on each peer etcd server and rejoin the nodes
```

### Phase 4 — Start the Restored Server

```bash
# On the restore node only
sudo systemctl start k3s

# Wait for THIS node to be healthy (may take 60–90s). The other nodes are still
# stopped and stay NotReady until Phase 5, so do not wait on --all here.
# (k3s names the node after the hostname unless you set node-name.)
sleep 30
sudo /usr/local/bin/k3s kubectl wait --for=condition=Ready node/"$(hostname)" --timeout=300s
sudo /usr/local/bin/k3s kubectl get nodes

# Expected output (the other nodes rejoin in Phase 5):
# NAME       STATUS     ROLES                AGE
# server-1   Ready      control-plane,etcd   2m
# server-2   NotReady   control-plane,etcd   30d
# server-3   NotReady   control-plane,etcd   30d
```

### Phase 5 — Re-join Remaining Server Nodes

Perform the following **one node at a time**. Do not proceed to the next node until the current one
shows `Ready`.

> **Run this ON server-2 / server-3 only, never on the restored server.** It deletes the node's local etcd data so it can rejoin. The guard refuses to run on the host named in `RESTORE_NODE`.

```bash
# On server-2 (repeat for server-3):
RESTORE_NODE="REPLACE_ME"   # hostname of the server where you ran --cluster-reset
if [ "$RESTORE_NODE" = REPLACE_ME ]; then
  echo "set RESTORE_NODE first"
elif [ "$(hostname)" = "$RESTORE_NODE" ]; then
  echo "this is the restored server: do NOT delete its db here"
else (
  sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
  sudo rm -rf /var/lib/rancher/k3s/server/db/
  sudo systemctl start k3s
) fi
```

Then, from server-1, check that the node appears and becomes `Ready` before you do the next one:

```bash
sudo /usr/local/bin/k3s kubectl get nodes
```

### Phase 6 — Re-join Agent Nodes

```bash
# On each agent node:
if systemctl cat k3s-agent >/dev/null 2>&1; then sudo systemctl restart k3s-agent; else echo "no k3s-agent on this host: run this on agent nodes only"; fi
```

Agents do not hold etcd data, so no data directory removal is needed.

### Phase 7 — Verify

```bash
# All nodes Ready
sudo /usr/local/bin/k3s kubectl get nodes -o wide

# System pods running
sudo /usr/local/bin/k3s kubectl get pods -n kube-system

# Application pods restoring
sudo /usr/local/bin/k3s kubectl get pods -A

# Cluster-info
sudo /usr/local/bin/k3s kubectl cluster-info
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Restoring with Velero

The examples use the backups and the `my-app` demo workload from [Lesson 02, Create a Demo Workload](02_velero_backup.md#create-a-demo-workload). Never type a backup name from an example: pick a real one from `velero backup get`. This block sets `BACKUP` to the newest Completed `full-cluster` backup, and every block below reuses it (run it again in a new shell):

```bash
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' \
  | grep '^full-cluster' | tail -1)
echo "Using backup: ${BACKUP:-NONE FOUND, create one in Lesson 02}"
```

> **Velero skips objects that already exist.** Restoring into a cluster where the objects are still present changes nothing (they are listed as warnings). A restore only brings back what is missing, so each example below first removes what it restores.

### Full-Cluster Restore

This restores every namespace in the backup. On your course node most of them still exist, so only the missing objects come back; the demo namespace is deleted first to show the effect.

```bash
( [ -n "$BACKUP" ] || { echo "BACKUP is empty: run the BACKUP block above first (nothing deleted)"; exit 0; }
# List available backups
velero backup get

# Remove the demo namespace so there is something to restore
kubectl delete namespace my-app --wait=true

# Restore everything that is missing.
# Set the name once so every later command uses the same one.
RESTORE="full-restore-$(date +%Y%m%d-%H%M)"
velero restore create "${RESTORE}" \
  --from-backup "${BACKUP}" --wait

# Monitor progress
velero restore describe "${RESTORE}" --details
velero restore logs "${RESTORE}"

# Check final status (should be "Completed")
velero restore get
)
```

### Restore to a Fresh Cluster

If restoring to a brand-new cluster after total loss: `velero install` needs the S3 credentials file again. Create `/tmp/velero-credentials` first as shown in [Lesson 02, Restore to a Fresh Cluster](02_velero_backup.md#restore-to-a-fresh-cluster-total-loss-scenario) (from the `cloud-credentials` Secret of a cluster that still has Velero, or from the S3 keys you stored outside the cluster).

```bash
( # Steps 1-3 run only once S3_URL is set: they are meant for the NEW cluster
# 1. Install Velero on the new cluster, pointing to the same object store.
#    S3_URL must be reachable from the new cluster: the *.svc name of the old
#    cluster is not (see Lesson 02, "Expose SeaweedFS for the Drill").
S3_URL="REPLACE_ME"    # e.g. http://192.168.1.50:30833
[ "$S3_URL" != REPLACE_ME ] || { echo "Skipped: set S3_URL first"; exit 0; }
[ -s /tmp/velero-credentials ] || { echo "create /tmp/velero-credentials first (see above)"; exit 0; }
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
# (Velero discovers existing backups automatically from the BSL)
sleep 60
velero backup get

# 3. Restore the newest synced full-cluster backup
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' \
  | grep '^full-cluster' | tail -1)
[ -n "$BACKUP" ] || { echo "no Completed full-cluster backup synced yet"; exit 0; }
velero restore create "from-old-cluster-$(date +%Y%m%d-%H%M)" \
  --from-backup "$BACKUP" --wait
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Partial Restores

### Restore a Single Namespace

```bash
( [ -n "$BACKUP" ] || { echo "BACKUP is empty: run the BACKUP block above first (nothing deleted)"; exit 0; }
kubectl delete namespace my-app --wait=true     # simulate the loss (demo namespace)
velero restore create "ns-restore-$(date +%Y%m%d-%H%M)" \
  --from-backup "${BACKUP}" \
  --include-namespaces my-app --wait

kubectl get all -n my-app
)
```

### Restore a Single Resource Type

```bash
( [ -n "$BACKUP" ] || { echo "BACKUP is empty: run the BACKUP block above first (nothing deleted)"; exit 0; }
# Restore only Secrets across all namespaces (existing ones are skipped)
velero restore create "secrets-restore-$(date +%Y%m%d-%H%M)" \
  --from-backup "${BACKUP}" \
  --include-resources secrets \
  --include-namespaces "*" --wait

# Restore only a single named resource: delete it, then restore it by label
kubectl delete configmap my-config -n my-app
velero restore create "single-cm-$(date +%Y%m%d-%H%M)" \
  --from-backup "${BACKUP}" \
  --include-resources configmaps \
  --include-namespaces my-app \
  --selector "app=my-api" --wait
kubectl get configmap my-config -n my-app
)
```

### Namespace Mapping (Restore to Different Namespace)

```bash
# Restore my-app into my-app-restored (must not exist yet, or use --existing-resource-policy)
velero restore create "app-migration-$(date +%Y%m%d-%H%M)" \
  --from-backup "${BACKUP}" \
  --include-namespaces my-app \
  --namespace-mappings my-app:my-app-restored --wait
kubectl get all -n my-app-restored
kubectl delete namespace my-app-restored    # clean up the copy
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Recovery Scenarios — Runbooks

The following four runbooks cover the most common real-world DR scenarios. Each one is self-contained
and can be copied into your team's incident management system.

### Scenario 1 — Single Server Crash (SQLite / Single-Node)

**Symptoms:** Control plane unreachable; `kubectl` returns connection refused;
`sudo systemctl status k3s` shows the service stopped or failed.

```bash
# 1. SSH to the server node
#    (run the rest of this block on that node: ssh admin@k3s-server-1)

# 2. Check service status and recent logs
sudo systemctl status k3s
sudo journalctl -u k3s -n 50

# 3. Attempt a simple restart (if this is transient); skipped while k3s is running
systemctl is-active --quiet k3s && echo "k3s is running: no restart needed" || sudo systemctl restart k3s
sleep 30
sudo /usr/local/bin/k3s kubectl get nodes

# 4. If the service still fails, check for SQLite corruption
#    (needs the sqlite3 CLI, see Lesson 01):
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db "PRAGMA integrity_check;"
# If output is anything other than "ok", the database is corrupt — proceed to restore

# 5. Find your latest SQLite backup. `k3s etcd-snapshot` and `--cluster-reset`
#    do NOT work on SQLite; use the backups from Lesson 01
#    ("SQLite Backup for Single-Node Clusters").
sudo ls -l /var/lib/rancher/k3s/backups/
```

> **Step 6 replaces the cluster state** with the newest backup: everything changed since then is lost. It does nothing until you set `CONFIRM=yes` in its first line, and it runs only if a backup file is found, so the database is never moved away without something to put back.

```bash
# 6. Pick the newest backup, stop k3s, keep the corrupt copy, and restore the backup
( CONFIRM=REPLACE_ME   # set to yes to replace the cluster state with the newest backup
[ "$CONFIRM" = yes ] || { echo "Skipped: set CONFIRM=yes to restore"; exit 0; }
BACKUP=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/backups/*.db 2>/dev/null' | head -1)
if [ -z "$BACKUP" ]; then
  echo "no .db backup in /var/lib/rancher/k3s/backups: nothing changed (see Lesson 01 for tar archives)"
else
  echo "restoring $BACKUP"
  sudo systemctl stop k3s
  sudo mv /var/lib/rancher/k3s/server/db "/root/k3s-db-corrupt-$(date +%Y%m%d-%H%M%S)"
  sudo mkdir -p /var/lib/rancher/k3s/server/db
  sudo cp "$BACKUP" /var/lib/rancher/k3s/server/db/state.db
  sudo chmod 600 /var/lib/rancher/k3s/server/db/state.db
  # 7. Restart k3s
  sudo systemctl start k3s
fi
)
# No state.db-wal / state.db-shm may be left from the old database (moved away above).
# If you backed up the whole db/ directory with k3s stopped (tar), extract that
# instead: it already holds a consistent state.db, state.db-wal and state.db-shm.
# The server token (/var/lib/rancher/k3s/server/token) must match the one in use when
# the backup was taken; restore it from your backup if it changed or was lost.
# The secrets-encryption key (Module 09) in /var/lib/rancher/k3s/server/cred/
# must also match the backup: on a new node, or after a key rotation, extract the
# matching k3s-cred-*.tar.gz (Lesson 01) with k3s stopped, then start it.

# Check the node comes back
sleep 30
sudo /usr/local/bin/k3s kubectl get nodes
```

Multi-node only: then restart the agents, on each agent node:

```bash
# 8. Restart agents
if systemctl cat k3s-agent >/dev/null 2>&1; then sudo systemctl restart k3s-agent; else echo "no k3s-agent on this host: run this on agent nodes only"; fi
```

---

### Scenario 2 — etcd Leader Failure in HA Cluster

> **etcd (HA) only:** this scenario needs three server nodes.

**Symptoms:** One server node is down; `kubectl get nodes` shows one node `NotReady`; cluster is
still functional because the other two nodes have quorum.

```bash
# Step 1: Verify the cluster still has quorum (2 of 3 nodes up)
kubectl get nodes
# server-1   Ready    control-plane   <age>
# server-2   NotReady control-plane   <age>   <- failed node
# server-3   Ready    control-plane   <age>

# Step 2: Drain the failed node (if it is still visible)
kubectl drain server-2 --ignore-daemonsets --delete-emptydir-data --timeout=60s

# Step 3: Delete the node from the cluster
kubectl delete node server-2
```

> **Steps 4-5 run ON THE FAILED NODE only.** They delete that node's local etcd data so it can rejoin; on a healthy server this would throw away a quorum member. Set `FAILED_NODE` to the failed node's hostname; the guard refuses to run anywhere else.

```bash
FAILED_NODE="REPLACE_ME"    # e.g. server-2
if [ "$FAILED_NODE" = REPLACE_ME ]; then
  echo "set FAILED_NODE first"
elif [ "$(hostname)" != "$FAILED_NODE" ]; then
  echo "this is $(hostname), not $FAILED_NODE: nothing removed"
else (
  sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
  # Step 4: stop k3s and remove etcd data (resets the node so it can rejoin cleanly)
  sudo systemctl stop k3s
  sudo rm -rf /var/lib/rancher/k3s/server/db/
  # Step 5: restart k3s; it rejoins and syncs etcd data from the healthy nodes
  sudo systemctl start k3s
) fi
```

Step 6, from a healthy node: all three nodes should reach `Ready` within 2-5 minutes.

```bash
kubectl wait --for=condition=Ready node --all --timeout=600s
kubectl get nodes
```

If the node is physically lost (hardware failure), provision a new VM with the same hostname or
update the k3s server configuration, then follow steps 4–6 on the new node.

---

### Scenario 3 — Accidental Namespace Deletion

**Symptoms:** A namespace is missing; applications in that namespace are gone; the incident was
caused by a mistaken `kubectl delete namespace`.

To practise this runbook on your course node, delete the demo namespace from [Lesson 02](02_velero_backup.md#create-a-demo-workload) first, after a `my-app-backup` or `full-cluster` backup exists: `kubectl delete namespace my-app --wait=true`.

```bash
# Step 1: Confirm the namespace is gone
kubectl get namespace my-app
# Error from server (NotFound): namespaces "my-app" not found

# Step 2: List available Velero backups and pick the newest Completed
# backup that contains my-app (my-app-backup or full-cluster)
velero backup get
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' \
  | grep -E '^(my-app-backup|full-cluster)' | tail -1)
echo "Using backup: ${BACKUP:-NONE FOUND}"

# Step 3: Restore only the deleted namespace from the most recent backup.
# Set the name once; re-running $(date ...) later would give a different name.
RESTORE="recover-my-app-$(date +%Y%m%d%H%M)"
velero restore create "${RESTORE}" \
  --from-backup "${BACKUP}" \
  --include-namespaces my-app \
  --wait     # returns when the restore has finished

# Step 4: Check the restore phase (Completed, PartiallyFailed or Failed)
kubectl get restore "${RESTORE}" -n velero

# Step 5: Verify the namespace and its workloads
kubectl get all -n my-app
kubectl get pvc -n my-app

# Step 6: If PVC data was also backed up, verify volume restore completion
velero restore describe "${RESTORE}" --details | grep -A10 "Volume Restores"

# Step 7: Run application smoke tests (podinfo serves /healthz on 9898;
# adjust the port and path for your own app)
kubectl rollout status deployment/my-api -n my-app --timeout=180s
kubectl exec -n my-app deploy/my-api -- wget -qO- http://localhost:9898/healthz
```

---

### Scenario 4 — Total Cluster Loss

**Symptoms:** All nodes are unrecoverable (hardware failure, data centre loss, ransomware). No
running cluster exists. You must rebuild from scratch.

```mermaid
sequenceDiagram
    participant Op as Operator
    participant Infra as New Infra
    participant K3S as k3s Cluster
    participant Vel as Velero
    participant S3 as Object Storage

    Op->>Infra: provision new VMs (same specs)
    Op->>K3S: install k3s (cluster-reset + etcd snapshot)
    K3S-->>Op: control plane Ready
    Op->>K3S: verify all nodes Ready
    Op->>Vel: install Velero on new cluster
    Vel->>S3: sync backup inventory
    S3-->>Vel: backup list
    Op->>K3S: delete app namespaces that need volume data
    Op->>Vel: velero restore create --include-namespaces (those apps)
    Vel->>K3S: recreate app resources
    K3S-->>Op: namespaces restored
    Vel->>S3: download PVC data
    S3-->>Vel: volume chunks
    Vel->>K3S: restore PVC data
    Op->>K3S: run smoke tests
    K3S-->>Op: all workloads healthy
```

**Step-by-step procedure (explanation only):** this runbook is for new machines after a real total loss, so it is shown as text. Do not paste it on your course node: step 2 reinstalls k3s over the running server, step 3 resets the datastore, step 4 rewrites the service to join a `server-1` that does not exist, and step 9 deletes `my-app`. To practise a restore onto a fresh cluster, use the [Lesson 02 DR drill](02_velero_backup.md#step-by-step-dr-drill) on a throwaway VM.

```text
# 1. Provision new infrastructure (same VM specs, same hostnames if possible)
# Use Terraform/Ansible — this is why IaC matters

# 2. Install k3s on new server-1 but DO NOT start it yet.
#    Use the SAME token as the original cluster. Do NOT pass --cluster-init:
#    the restore (cluster-reset) re-initialises etcd from the snapshot.
K3S_VERSION=v1.37.3+k3s1
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="${K3S_VERSION}" \
  INSTALL_K3S_SKIP_START=true \
  K3S_TOKEN="${K3S_TOKEN}" \
  sh -s - server

# 3. Restore etcd snapshot (recover cluster-level resources).
#    The service is not running yet, so run the reset directly, then start it.
#    A manual run does not read k3s.service.env, so pass the ORIGINAL token
#    with --token: it decrypts the bootstrap data inside the snapshot.
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --token="${K3S_TOKEN}" \
  --cluster-reset-restore-path=etcd-snapshot-server1-1772344800 \
  --etcd-s3 \
  --etcd-s3-endpoint=seaweedfs-s3.example:8333 \
  --etcd-s3-insecure \
  --etcd-s3-bucket=my-k3s-backups \
  --etcd-s3-access-key="${AWS_ACCESS_KEY_ID}" \
  --etcd-s3-secret-key="${AWS_SECRET_ACCESS_KEY}"
# Only start k3s once the reset above reports success (it exits 0 and prints
# "Managed etcd cluster ... has been reset"). If it errors, fix the snapshot
# path/credentials before starting — do NOT start on a half-reset datastore.
sudo systemctl start k3s

# 4. Add remaining server nodes
# (On server-2 and server-3)
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="${K3S_VERSION}" \
  K3S_TOKEN="${K3S_TOKEN}" \
  K3S_URL="https://server-1:6443" \
  sh -s - server

# 5. Add agent nodes
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="${K3S_VERSION}" \
  K3S_TOKEN="${K3S_TOKEN}" \
  K3S_URL="https://server-1:6443" \
  sh -s - agent

# 6. Verify control plane
kubectl get nodes

# 7. Install Velero pointing at the existing backup bucket. The cluster that
#    held the cloud-credentials Secret is gone, so first write
#    /tmp/velero-credentials from the S3 keys you stored outside the cluster
#    (format: see Lesson 02, "Install Velero via CLI").
#    S3_URL is the object store outside the lost cluster (offsite S3).
S3_URL="REPLACE_ME"
if [ "$S3_URL" = REPLACE_ME ]; then
  echo "set S3_URL first"
elif [ ! -s /tmp/velero-credentials ]; then
  echo "create /tmp/velero-credentials first"
else
velero install \
  --provider aws \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --bucket velero-backups \
  --prefix prod-cluster \
  --secret-file /tmp/velero-credentials \
  --backup-location-config "region=us-east-1,s3ForcePathStyle=true,s3Url=${S3_URL}" \
  --use-node-agent
rm -f /tmp/velero-credentials
fi

# 8. Wait for backup sync, then pick the newest Completed full-cluster backup
sleep 60
velero backup get
BACKUP=$(kubectl get backups.velero.io -n velero \
  --sort-by=.metadata.creationTimestamp \
  -o jsonpath='{range .items[?(@.status.phase=="Completed")]}{.metadata.name}{"\n"}{end}' \
  | grep '^full-cluster' | tail -1)
echo "Using backup: ${BACKUP:-NONE FOUND}"

# 9. Restore PVC data. The etcd restore in step 3 already recreated every
#    object, including PVCs and PVs that point at local-path directories on
#    the lost nodes. Velero skips objects that already exist, and it restores
#    volume data only for pods it creates itself. So for each application
#    namespace that needs its data back: delete the namespace (and any PVs
#    left pointing at the old nodes), then restore it from Velero.
#    This only brings data back if the backup actually holds it: Longhorn/CSI
#    snapshots, or file-system backup of non-hostPath volumes. Velero FSB skips
#    local-path (hostPath) volumes, so their data comes only from app-level
#    dumps (pg_dump, mariadb-dump, ...). Check before you delete anything:
#    velero backup describe <backup> --details
kubectl delete namespace my-app
RESTORE="full-restore-$(date +%Y%m%d-%H%M)"
velero restore create "${RESTORE}" \
  --from-backup "${BACKUP}" \
  --include-namespaces my-app \
  --wait
#    (If you have no etcd snapshot at all, skip step 3 and do a full Velero
#    restore instead: see "Full Cluster Rebuild from Scratch" below.)

# 10. Verify
velero restore describe "${RESTORE}" --details
kubectl get pods -A
kubectl get pvc -A
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Full Cluster Rebuild from Scratch

When both the cluster **and** the etcd snapshots are lost, recovery depends entirely on Velero
backups and infrastructure-as-code. This is the worst-case scenario and takes the longest.

```mermaid
sequenceDiagram
    participant Op as Operator
    participant IaC as Terraform/Ansible
    participant K3S as New k3s Cluster
    participant Vel as Velero
    participant S3 as Offsite Object Storage

    Op->>IaC: apply infrastructure
    IaC-->>Op: VMs provisioned
    Op->>K3S: install k3s (fresh, no snapshot)
    K3S-->>Op: empty cluster Ready
    Op->>Vel: install Velero (point to offsite bucket)
    Vel->>S3: sync backup inventory
    S3-->>Vel: backup list available
    Op->>Vel: restore create (full cluster)
    Vel->>K3S: recreate all namespaces + resources
    Vel->>S3: download PVC data
    S3-->>Vel: deduplicated chunks
    Vel->>K3S: restore volumes
    Op->>K3S: verify all workloads healthy
    Op->>Op: update DNS / load balancer
    Op->>Op: notify stakeholders
```

This scenario highlights why **offsite backups** (bucket in a different region or provider) and
**IaC** are non-negotiable for production clusters.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Verifying Restore Success

After any restore operation, work through these verification steps systematically.

```bash
# 1. Node health
kubectl get nodes -o wide

# 2. System pods
kubectl get pods -n kube-system
kubectl get pods -n velero

# 3. All application pods
kubectl get pods -A | grep -v Running | grep -v Completed

# 4. Services and endpoints
kubectl get svc -A
kubectl get endpoints -A | grep "<none>"   # endpoints with no backing pods are a warning

# 5. PVCs
kubectl get pvc -A
# STATUS should be Bound, not Pending or Lost

# 6. Application-level smoke tests
# Run your app's own health checks / integration tests

# 7. Ingress / Traefik
kubectl get ingress -A

# 8. Certificate validity
kubectl get certificate -A   # (if cert-manager is installed)
kubectl get secret -A | grep tls
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Post-Restore Verification Checklist

Copy this checklist into your incident ticket and work through it sequentially.

```
CLUSTER RESTORE CHECKLIST
Date/Time: _______________   Operator: _______________
Backup used: _______________  Restore method: etcd / Velero
Incident ticket: _______________

PRE-RESTORE
[ ] 1. Incident declared and stakeholders notified
[ ] 2. Fresh snapshot taken of current (broken) state (if possible)
[ ] 3. Correct snapshot/backup name confirmed
[ ] 4. K3S_TOKEN / credentials confirmed
[ ] 5. All k3s server processes stopped

RESTORE EXECUTION
[ ] 6. Restore command executed on first server node
[ ] 7. First server node restarted and shows Ready
[ ] 8. All additional server nodes: data dir removed, restarted, Ready
[ ] 9. All agent nodes restarted

VERIFICATION (10-item checklist)
[ ] 1.  All nodes show Ready                               kubectl get nodes
[ ] 2.  kube-system pods all Running                       kubectl get pods -n kube-system
[ ] 3.  Application pods all Running or appropriate        kubectl get pods -A
[ ] 4.  No PVCs in Pending or Lost state                   kubectl get pvc -A
[ ] 5.  Services have endpoints                            kubectl get endpoints -A
[ ] 6.  Ingress / Traefik routes responding                kubectl get ingress -A
[ ] 7.  TLS certificates valid and not expired             kubectl get certificate -A
[ ] 8.  Application health endpoints return 200            curl https://my-app.example.com/healthz
[ ] 9.  CronJobs and Jobs status correct                   kubectl get cronjobs -A
[ ] 10. Velero backups resuming (if Velero was restored)   velero backup get

POST-RESTORE
[ ] Post-mortem ticket created
[ ] Root cause documented
[ ] Backup frequency / retention reviewed
[ ] DR runbook updated if gaps found
[ ] Stakeholders notified of resolution
[ ] Snapshot taken of restored (healthy) state
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Testing Your Backups — DR Drills

A backup that has never been tested is a backup of unknown quality. Schedule **DR drills** at least
quarterly to ensure your restore procedures are current and your team has muscle memory.

### GameDay / DR Drill Process

```mermaid
flowchart LR
    P(["Plan drill"]) --> E["Spin up test cluster<br/>(same k3s version)"]
    E --> R["Restore from<br/>production backup"]
    R --> V["Verify all applications<br/>smoke tests"]
    V --> M["Measure RTO actual<br/>vs target"]
    M --> D["Document gaps<br/>and improvements"]
    D --> U["Update runbook<br/>+ schedule next drill"]
    U --> P
```

### Regular DR Drill Schedule

| Frequency | Scope | Who runs it |
|---|---|---|
| Weekly (automated) | Single-namespace restore + smoke test | CI/CD pipeline |
| Monthly | Full cluster Velero restore to test environment | On-call engineer |
| Quarterly | Total cluster rebuild from scratch | Full team game day |
| After every major upgrade | Pre-upgrade etcd snapshot restore | Platform team |

### Drill Checklist

```bash
# Step 1: Create an isolated test cluster (k3s in a VM or container)
# Use the same k3s version as production

# Step 2: Install Velero on the test cluster, pointing to the same S3 bucket
# OR copy the etcd snapshot to the test cluster

# Step 3: Perform the restore
# For etcd: sudo /usr/local/bin/k3s server --cluster-reset --cluster-reset-restore-path=...
# For Velero: velero restore create test-restore --from-backup latest-backup

# Step 4: Run smoke tests — time how long they take
time kubectl get pods -A

# Step 5: Record actual RTO
# RTO = time from "restore command started" to "all smoke tests pass"
```

> **Step 6 destroys the test cluster.** Run it **on the separate, throwaway drill VM only**, never on your course node: it uninstalls k3s and deletes all its data. The guard only runs where the `~/.dr-drill-vm` marker from the [Lesson 02 drill](02_velero_backup.md#step-by-step-dr-drill) exists.

```bash
# Step 6: Destroy test cluster
if [ -f ~/.dr-drill-vm ]; then
  sudo systemctl stop k3s
  sudo /usr/local/bin/k3s-uninstall.sh
  rm -f ~/.dr-drill-vm
else
  echo "~/.dr-drill-vm not found: this is not the drill VM, nothing removed"
fi
```

### Automating Restore Validation

For critical clusters, automate a weekly restore-and-validate pipeline:

```yaml
# Example: GitHub Actions / CI pipeline step
- name: Test k3s backup restore
  run: |
    ./scripts/spin-up-test-cluster.sh
    velero install ...
    velero restore create ci-test-restore --from-backup latest-production
    ./scripts/wait-for-restore.sh ci-test-restore
    ./scripts/smoke-tests.sh
    ./scripts/teardown-test-cluster.sh
```

### What to Test in Each Drill

| Test | Checks |
|---|---|
| All pods reach Running state | Resource restore completeness |
| PVC data is accessible | Volume restore completeness |
| Application returns HTTP 200 on healthz | App-level functionality |
| Database queries return correct data | Data integrity |
| Ingress routes resolve | Network configuration |
| TLS certificates are valid | Secret restore completeness |
| CronJobs are scheduled | Workload restore completeness |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Runbook Template

Copy and maintain this runbook in your team's wiki or incident management system.

```markdown
# K3s Cluster Restore Runbook

**Last tested:** YYYY-MM-DD
**Maintained by:** <team name>
**Escalation:** <on-call channel>

## Prerequisites
- SSH access to all server nodes
- `sudo` / root on server nodes
- K3S_TOKEN: stored in <secrets manager path>
- Latest snapshot name: check <S3 bucket / local path>
- AWS credentials: stored in <secrets manager path>

## Step 1 — Declare Incident
- Post in #incidents: "@here k3s cluster restore started"
- Open incident ticket: <link to template>

## Step 2 — Assess
# Check snapshot availability (S3 settings must be in config.yaml, or pass the endpoint and keys)
sudo /usr/local/bin/k3s etcd-snapshot ls --etcd-s3 --etcd-s3-bucket my-k3s-backups

## Step 3 — Stop All Servers
# server-1, server-2, server-3:
sudo systemctl stop k3s

## Step 4 — Restore
# On server-1 only:
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=<SNAPSHOT_NAME> \
  --etcd-s3 \
  --etcd-s3-endpoint=seaweedfs-s3.example:8333 \
  --etcd-s3-insecure \
  --etcd-s3-bucket=my-k3s-backups \
  --etcd-s3-access-key="$(vault read -field=access_key secret/k3s/s3)" \
  --etcd-s3-secret-key="$(vault read -field=secret_key secret/k3s/s3)"

## Step 5 — Restart Servers
# server-1: sudo systemctl start k3s
# server-2: sudo rm -rf /var/lib/rancher/k3s/server/db/ && sudo systemctl start k3s
# server-3: sudo rm -rf /var/lib/rancher/k3s/server/db/ && sudo systemctl start k3s

## Step 6 — Restart Agents
# All agent nodes:
sudo systemctl restart k3s-agent

## Step 7 — Verify
kubectl get nodes
kubectl get pods -A | grep -v Running

## Step 8 — Communicate Resolution
- Post in #incidents: "k3s cluster restore completed. RTO: X minutes."
- Close incident ticket.

## Contacts
| Role | Name | Contact |
|---|---|---|
| Primary On-Call | | |
| Secondary On-Call | | |
| k3s Admin | | |
| Storage Admin | | |
```

### Freeing the Node After Module 13

Velero, its node-agent and SeaweedFS keep using memory and the 5Gi SeaweedFS volume after this module, and no later module needs them. When you have finished Module 13, remove them. Keep the small `my-app` demo namespace: the examples in Modules 14 and 15 use `my-app` and `my-api`. This also deletes every Velero backup stored in SeaweedFS, so the block does nothing until you set `REMOVE_VELERO=yes` in its first line. The k3s SQLite backups from Lesson 01 are not touched.

```bash
( REMOVE_VELERO=REPLACE_ME   # set to yes to remove Velero and SeaweedFS
[ "$REMOVE_VELERO" = yes ] || { echo "Skipped: set REMOVE_VELERO=yes"; exit 0; }
if helm status velero -n velero >/dev/null 2>&1; then
  helm uninstall velero -n velero --wait
fi
if command -v velero >/dev/null; then
  velero uninstall --force           # removes the velero namespace and the Velero CRDs
else
  kubectl delete namespace velero --ignore-not-found
fi
kubectl delete namespace seaweedfs my-app-restored --ignore-not-found
rm -f /tmp/velero-credentials
free -m
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [k3s — Restoring Snapshots (etcd-snapshot CLI)](https://docs.k3s.io/cli/etcd-snapshot#restoring-snapshots)
- [k3s — Cluster Reset](https://docs.k3s.io/cli/server#cluster-options)
- [Velero — Restore Reference](https://velero.io/docs/main/restore-reference/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

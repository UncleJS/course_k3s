# Backup & DR Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [etcd-snapshot Commands](#etcd-snapshot-commands)
  - [On-Demand Snapshots](#on-demand-snapshots)
  - [Restore from Snapshot](#restore-from-snapshot)
  - [S3-Compatible Snapshot Storage](#s3-compatible-snapshot-storage)
- [Scheduled Snapshots (config.yaml)](#scheduled-snapshots-configyaml)
- [SQLite Backup Commands](#sqlite-backup-commands)
- [Velero CLI](#velero-cli)
  - [Install](#install)
  - [Backup Operations](#backup-operations)
  - [Restore Operations](#restore-operations)
  - [Schedules](#schedules)
- [Velero YAML Snippets](#velero-yaml-snippets)
  - [Backup](#backup)
  - [Schedule](#schedule)
  - [Restore](#restore)
  - [BackupStorageLocation](#backupstoragelocation)
- [Pre-Upgrade Backup Checklist](#pre-upgrade-backup-checklist)
- [Post-Restore Verification Commands](#post-restore-verification-commands)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## etcd-snapshot Commands

> **etcd (HA) only.** Everything in this section and in [Scheduled Snapshots](#scheduled-snapshots-configyaml)
> needs embedded etcd (a server started with `--cluster-init`). The course's single node uses
> **SQLite**, where `k3s etcd-snapshot` and `--cluster-reset` do not work: use
> [SQLite Backup Commands](#sqlite-backup-commands) instead. Check with
> `sudo ls /var/lib/rancher/k3s/server/db/` (`state.db` = SQLite, `etcd/` = etcd).
>
> `sudo k3s ...` fails on RHEL with "command not found", because `/usr/local/bin` is not in sudo's
> `secure_path` (see [Module 02](../02_installation/01_single_node_quickstart.md#configure-kubectl-access)). The commands below use the full path.

### On-Demand Snapshots

```bash
# Create snapshot (default name: on-demand-NODE-UNIXTIME; --name X gives X-NODE-UNIXTIME)
sudo /usr/local/bin/k3s etcd-snapshot save

# Create with custom name
sudo /usr/local/bin/k3s etcd-snapshot save --name pre-upgrade-v1.36

# Create and save to specific directory
sudo mkdir -p /opt/k3s-snapshots
sudo /usr/local/bin/k3s etcd-snapshot save \
  --name pre-upgrade \
  --dir /opt/k3s-snapshots/

# List snapshots (aliases: list, l)
sudo /usr/local/bin/k3s etcd-snapshot ls

# List as JSON (pipe through jq to filter; sudo dnf install -y jq)
sudo /usr/local/bin/k3s etcd-snapshot ls -o json | jq .

# Prune old snapshots
sudo /usr/local/bin/k3s etcd-snapshot prune --snapshot-retention 5

# Delete specific snapshot(s): names are positional arguments (set SNAP first)
SNAP="REPLACE_ME"
if [ "$SNAP" = REPLACE_ME ]; then echo "set SNAP first"; else sudo /usr/local/bin/k3s etcd-snapshot delete "$SNAP"; fi

# Keep only the newest 5 snapshots whose name starts with a prefix
sudo /usr/local/bin/k3s etcd-snapshot prune --name on-demand --snapshot-retention 5
```

### Restore from Snapshot

> **Destructive, etcd (HA) only.** `--cluster-reset` replaces the whole cluster state with the
> snapshot; everything written after it is lost. Run it on ONE server only. On a single SQLite node
> it does not work: use the [SQLite restore](#sqlite-backup-commands). Back up the server token
> (`/var/lib/rancher/k3s/server/token`) too: snapshot data is encrypted with it, and a restore on a
> rebuilt node needs `--token`.

```bash
# Set these first: the snapshot file and the original server token
# (the snapshot dir is root-only, so the glob must be expanded by root)
SNAP_PATH=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/server/db/snapshots/* 2>/dev/null | head -1')   # newest local snapshot
TOKEN=$(sudo cat /var/lib/rancher/k3s/server/token)                              # or paste the saved token
if [ -z "$SNAP_PATH" ] || [ -z "$TOKEN" ]; then
  echo "no snapshot or token found: set SNAP_PATH and TOKEN first"
else
  echo "Restoring: $SNAP_PATH"
  # Step 1: stop k3s; Step 2: restore (resets etcd to the snapshot, then exits);
  # Step 3: start normally (the cluster-reset flags are only used on this command line)
  sudo systemctl stop k3s &&
  sudo /usr/local/bin/k3s server \
    --cluster-reset \
    --cluster-reset-restore-path="$SNAP_PATH" \
    --token="$TOKEN" &&
  sudo systemctl start k3s
fi

# Step 4: Verify cluster is healthy
kubectl get nodes
kubectl get pods -A
```

To restore a snapshot kept elsewhere (another node or path), set `SNAP_PATH=/opt/k3s-snapshots/NAME`
in the block above instead of the `ls -t` line.

### S3-Compatible Snapshot Storage

```bash
# Configure S3 in a k3s config drop-in
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/50-etcd-s3.yaml > /dev/null <<'EOF'
etcd-s3: true
etcd-s3-endpoint: s3.amazonaws.com
etcd-s3-access-key: AKIAXXXXXXXXXXXXXXXX
etcd-s3-secret-key: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
etcd-s3-bucket: my-k3s-backups
etcd-s3-region: us-east-1
etcd-s3-folder: cluster1/
EOF

# Save snapshot to S3 (etcd only)
sudo /usr/local/bin/k3s etcd-snapshot save --name pre-upgrade --etcd-s3
# S3-compatible store (SeaweedFS): endpoint is host[:port] WITHOUT a scheme
#   --etcd-s3-endpoint seaweedfs-s3.example:8333 --etcd-s3-insecure   (insecure = plain HTTP)

# List S3 snapshots
sudo /usr/local/bin/k3s etcd-snapshot ls --etcd-s3
```

**Destructive, etcd (HA) only:** restoring from S3 replaces the whole cluster state, the same as
[Restore from Snapshot](#restore-from-snapshot).

```bash
# Restore from S3 (bare snapshot name; the folder comes from etcd-s3-folder)
SNAP="REPLACE_ME"                                  # a name from "etcd-snapshot ls --etcd-s3"
TOKEN=$(sudo cat /var/lib/rancher/k3s/server/token)
if [ "$SNAP" = REPLACE_ME ]; then echo "set SNAP first"; else
  sudo systemctl stop k3s && \
  sudo /usr/local/bin/k3s server \
    --cluster-reset \
    --etcd-s3 \
    --etcd-s3-bucket=my-k3s-backups \
    --etcd-s3-folder=cluster1/ \
    --cluster-reset-restore-path="$SNAP" \
    --token="$TOKEN" && \
  sudo systemctl start k3s
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Scheduled Snapshots (config.yaml)

> **etcd (HA) only.** These keys do nothing on a SQLite node; see
> [SQLite Backup Commands](#sqlite-backup-commands) for a cron-based SQLite backup.

```yaml
# /etc/rancher/k3s/config.yaml
# Embedded etcd snapshot settings
etcd-snapshot-schedule-cron: "0 */6 * * *"   # Every 6 hours
etcd-snapshot-retention: 10                   # Keep 10 snapshots
etcd-snapshot-dir: /opt/k3s-snapshots         # Custom directory
etcd-snapshot-compress: true                  # Compress snapshots

# S3 scheduled snapshots
etcd-s3: true
etcd-s3-endpoint: s3.amazonaws.com
etcd-s3-access-key: AKIAXXXXXXXXXXXXXXXX
etcd-s3-secret-key: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
etcd-s3-bucket: my-k3s-backups
etcd-s3-region: us-east-1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## SQLite Backup Commands

The course's single node uses SQLite (`/var/lib/rancher/k3s/server/db/state.db`). Methods 2 and 3
need the `sqlite3` CLI: `sudo dnf install -y sqlite`. Back up the server token
(`/var/lib/rancher/k3s/server/token`) as well: a restore needs the same token. Also back up
`/var/lib/rancher/k3s/server/cred/` (node credentials, plus the encryption key once it is on): run the key and token block after any method.

Backups (choose ONE method):

```bash
# Method 1: Simple copy (no extra tools; stops k3s briefly for a consistent copy)
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo systemctl stop k3s
# k3s is stopped, so state.db alone is consistent; sh -c lets root expand the path
sudo sh -c 'cp /var/lib/rancher/k3s/server/db/state.db "/var/lib/rancher/k3s/backups/state-$(date +%Y%m%d-%H%M%S).db"'
sudo systemctl start k3s
```

```bash
# Method 2: SQLite online backup (no need to stop k3s; needs sqlite3)
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db \
  ".backup '/var/lib/rancher/k3s/backups/state-$(date +%Y%m%d-%H%M%S).db'"
```

```bash
# Method 3: Dump to SQL (portable; needs sqlite3)
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db .dump | \
  sudo tee "/var/lib/rancher/k3s/backups/dump-$(date +%Y%m%d-%H%M%S).sql" > /dev/null
```

```bash
# After any method: the token and cred/ (with the encryption key, if it is on); root-only files
sudo cp /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/backups/token
sudo sh -c 'umask 077; tar czf "/var/lib/rancher/k3s/backups/k3s-cred-$(date +%Y%m%d-%H%M%S).tar.gz" -C /var/lib/rancher/k3s/server cred' || echo "cred backup FAILED"
```

```bash
# Verify the newest backup (needs sqlite3; expect "ok")
BACKUP=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/backups/state-*.db 2>/dev/null' | head -1)
echo "Checking: $BACKUP"
sudo sqlite3 "$BACKUP" "PRAGMA integrity_check;"
```

**Restore. Destructive:** this replaces the cluster state with the backup; every change made after
the backup is lost. The current database directory is moved aside, not deleted, so you can go back.
The block does nothing until you set `CONFIRM=yes` in its first line.

```bash
# Restore the newest .db backup (set BACKUP=/var/lib/rancher/k3s/backups/state-....db to pick another)
( CONFIRM=REPLACE_ME   # set to yes to replace the cluster state with the backup
[ "$CONFIRM" = yes ] || { echo "Skipped: set CONFIRM=yes to restore"; exit 0; }
BACKUP=${BACKUP:-$(sudo sh -c 'ls -t /var/lib/rancher/k3s/backups/state-*.db 2>/dev/null' | head -1)}
echo "Restoring: $BACKUP"
[ -n "$BACKUP" ] && sudo test -s "$BACKUP" && \
sudo systemctl stop k3s && \
sudo mv /var/lib/rancher/k3s/server/db "/var/lib/rancher/k3s/db-before-restore-$(date +%Y%m%d-%H%M%S)" && \
sudo mkdir -p /var/lib/rancher/k3s/server/db && \
sudo cp "$BACKUP" /var/lib/rancher/k3s/server/db/state.db && \
sudo chmod 600 /var/lib/rancher/k3s/server/db/state.db && \
sudo systemctl start k3s || echo "RESTORE STOPPED: check BACKUP and the errors above (k3s may still be stopped)"
)
# The old state.db, state.db-wal and state.db-shm stay in db-before-restore-*;
# a stale WAL must never sit next to the restored state.db.
# New node, or key rotated since the backup: with k3s stopped, also put back the token and
# the matching k3s-cred-*.tar.gz (sudo tar xzf ARCHIVE -C /var/lib/rancher/k3s/server).
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Velero CLI

### Install

```bash
# Download Velero CLI (pinned; newer: https://github.com/vmware-tanzu/velero/releases)
curl -fsSLO https://github.com/vmware-tanzu/velero/releases/download/v1.19.0/velero-v1.19.0-linux-amd64.tar.gz
tar xzf velero-*.tar.gz
sudo mv velero-*/velero /usr/local/bin/
```

Install Velero into the cluster (choose ONE; skip if you did Module 13):

```bash
# Option A: AWS S3
velero install \
  --provider aws \
  --image velero/velero:v1.19.0 \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --bucket my-velero-backups \
  --backup-location-config region=us-east-1 \
  --snapshot-location-config region=us-east-1 \
  --secret-file ./credentials-velero
```

```bash
# Option B: SeaweedFS (S3-compatible; MinIO is archived)
velero install \
  --provider aws \
  --image velero/velero:v1.19.0 \
  --plugins velero/velero-plugin-for-aws:v1.15.0 \
  --bucket velero \
  --backup-location-config \
    region=us-east-1,s3ForcePathStyle=true,s3Url=http://seaweedfs-s3.seaweedfs.svc:8333 \
  --use-node-agent \
  --use-volume-snapshots=false \
  --secret-file ./credentials-velero
```

```bash
# Check installation
kubectl get pods -n velero
velero version
```

### Backup Operations

```bash
# Create full cluster backup
velero backup create full-backup-$(date +%Y%m%d)

# Backup specific namespace
velero backup create prod-backup \
  --include-namespaces production

# Backup multiple namespaces
velero backup create app-backup \
  --include-namespaces production,staging

# Backup with label selector
velero backup create myapp-backup \
  --selector app=myapp

# Backup excluding resources
velero backup create full-backup \
  --exclude-namespaces kube-system,velero

# Backup with TTL (default 720h = 30 days)
velero backup create full-backup --ttl 168h

# List backups
velero backup get

# Describe backup
velero backup describe NAME
velero backup describe NAME --details

# Get backup logs
velero backup logs NAME

# Delete backup
velero backup delete NAME
velero backup delete --all
```

### Restore Operations

```bash
# Restore full backup
velero restore create --from-backup BACKUP_NAME

# Restore to different namespace
velero restore create \
  --from-backup prod-backup \
  --namespace-mappings production:production-restore

# Restore specific resources
velero restore create \
  --from-backup full-backup \
  --include-resources deployments,services,configmaps \
  --include-namespaces production

# Restore excluding namespaces
velero restore create \
  --from-backup full-backup \
  --exclude-namespaces kube-system

# List restores
velero restore get

# Describe restore
velero restore describe NAME
velero restore describe NAME --details

# Get restore logs
velero restore logs NAME
```

### Schedules

```bash
# Create backup schedule
velero schedule create daily-backup \
  --schedule="0 2 * * *" \
  --include-namespaces production,staging \
  --ttl 168h

# Create schedule with Cron expression
velero schedule create hourly-critical \
  --schedule="@every 1h" \
  --include-namespaces production \
  --ttl 24h

# List schedules
velero schedule get

# Describe schedule
velero schedule describe NAME

# Trigger manual backup from schedule
velero backup create --from-schedule daily-backup

# Pause schedule
velero schedule pause NAME

# Unpause schedule
velero schedule unpause NAME

# Delete schedule
velero schedule delete NAME
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Velero YAML Snippets

### Backup

```yaml
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: pre-upgrade-backup
  namespace: velero
spec:
  includedNamespaces:
    - production
    - staging
  excludedResources:
    - events
    - events.events.k8s.io
  storageLocation: default
  volumeSnapshotLocations:
    - default
  ttl: 720h0m0s
  snapshotVolumes: true
  defaultVolumesToFsBackup: false  # set true for CSI volumes without snapshots
```

### Schedule

```yaml
apiVersion: velero.io/v1
kind: Schedule
metadata:
  name: daily-production-backup
  namespace: velero
spec:
  schedule: "0 2 * * *"
  useOwnerReferencesInBackup: false
  template:
    includedNamespaces:
      - production
    excludedResources:
      - events
      - events.events.k8s.io
    storageLocation: default
    ttl: 168h0m0s
    snapshotVolumes: true
```

### Restore

```yaml
apiVersion: velero.io/v1
kind: Restore
metadata:
  name: restore-from-backup
  namespace: velero
spec:
  backupName: pre-upgrade-backup
  includedNamespaces:
    - production
  excludedResources:
    - nodes
    - events
    - events.events.k8s.io
    - backups.velero.io
    - restores.velero.io
  restorePVs: true
  preserveNodePorts: true
  existingResourcePolicy: update   # or: none (skip existing)
```

### BackupStorageLocation

```yaml
apiVersion: velero.io/v1
kind: BackupStorageLocation
metadata:
  name: secondary
  namespace: velero
spec:
  provider: aws
  objectStorage:
    bucket: my-velero-secondary
    prefix: cluster1
  config:
    region: eu-west-1
  accessMode: ReadWrite
  credential:
    name: velero-credentials
    key: cloud
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Pre-Upgrade Backup Checklist

```bash
# 1. Record current versions
kubectl version
helm list -A
kubectl get nodes -o wide

# 2. Capture all workload manifests
kubectl get all -A -o yaml > pre-upgrade-all-resources-$(date +%Y%m%d).yaml

# 3. Capture CRDs
kubectl get crd -o yaml > pre-upgrade-crds-$(date +%Y%m%d).yaml

# 4. Capture ConfigMaps (Secrets: see the warning below)
kubectl get cm -A -o yaml > pre-upgrade-configmaps-$(date +%Y%m%d).yaml

# 5. Capture PV/PVC state
kubectl get pv,pvc -A -o yaml > pre-upgrade-storage-$(date +%Y%m%d).yaml
```

> **Warning:** a Secrets dump holds every password, token and private key in the cluster in
> plain base64. Only take it if you need it, keep it private and delete it after the upgrade:
>
> ```bash
> (umask 077; kubectl get secrets -A -o yaml > pre-upgrade-secrets-$(date +%Y%m%d).yaml)
> ```

Datastore backup (choose ONE, matching your datastore):

```bash
# 6a. SQLite (single node, the course default): copy the db directory with k3s stopped.
# Same paths as Module 14, Lesson 01, so its rollback (Option B1) finds this copy.
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo cp /var/lib/rancher/k3s/server/token /root/k3s-token-pre-upgrade
# cred/: node credentials, plus the secrets-encryption key once it is on
sudo cp -a /var/lib/rancher/k3s/server/cred "/root/k3s-cred-pre-upgrade-$(date +%Y%m%d-%H%M%S)"
sudo systemctl start k3s
sudo sh -c 'ls -ld /root/k3s-*-pre-upgrade*'   # root expands the glob: /root is root-only
```

```bash
# 6b. etcd (HA) only: snapshot, then list it
sudo /usr/local/bin/k3s etcd-snapshot save --name pre-upgrade-$(date +%Y%m%d)
sudo /usr/local/bin/k3s etcd-snapshot ls
```

```bash
# 7. Velero backup (if installed)
velero backup create pre-upgrade-$(date +%Y%m%d) --wait

# 8. Copy the backups off-node (BACKUP_HOST is a machine you control)
BACKUP_HOST="REPLACE_ME"
[ "$BACKUP_HOST" != REPLACE_ME ] || echo "set BACKUP_HOST first"
#   SQLite: sudo sh -c 'rsync -av /root/k3s-*-pre-upgrade* "$0":/backups/k3s/' "$BACKUP_HOST"
#   etcd:   sudo rsync -av /var/lib/rancher/k3s/server/db/snapshots/ "$BACKUP_HOST":/backups/k3s/
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Post-Restore Verification Commands

```bash
# 1. Check node status
kubectl get nodes
kubectl get nodes -o wide

# 2. Check system pods
kubectl get pods -n kube-system
kubectl get pods -A | grep -v Running | grep -v Completed

# 3. Check API server accessibility
kubectl cluster-info
kubectl version

# 4. Check etcd health (if using embedded etcd) (etcd only; skip on SQLite)
# etcdctl is not bundled with k3s: install it from https://github.com/etcd-io/etcd/releases
# into /usr/local/bin. The client key is root-only, so run it with sudo and the full path.
sudo env ETCDCTL_ENDPOINTS='https://127.0.0.1:2379' \
  ETCDCTL_CACERT='/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt' \
  ETCDCTL_CERT='/var/lib/rancher/k3s/server/tls/etcd/server-client.crt' \
  ETCDCTL_KEY='/var/lib/rancher/k3s/server/tls/etcd/server-client.key' \
  ETCDCTL_API=3 /usr/local/bin/etcdctl endpoint health

# 5. Check workloads in critical namespaces
kubectl get deployments -A
kubectl get statefulsets -A
kubectl rollout status deploy/NAME -n NAMESPACE

# 6. Check PV/PVC binding
kubectl get pv,pvc -A

# 7. Check services and endpoints
kubectl get svc -A
kubectl get endpoints -A | grep -v '<none>'

# 8. Check ingress
kubectl get ingress -A
kubectl get ingressroutes -A   # Traefik

# 9. Verify application health probes (needs jq: sudo dnf install -y jq)
kubectl get pods -A -o json | jq -r '.items[] | select(.status.phase != "Running") | "\(.metadata.namespace)/\(.metadata.name): \(.status.phase)"'

# 10. Check recent events for errors
kubectl get events -A --sort-by=.lastTimestamp | grep Warning | tail -20

# 11. Test application endpoints
curl -f https://app.example.com/healthz

# 12. Verify Velero backup locations (if installed)
velero backup-location get
velero backup get | head -5
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

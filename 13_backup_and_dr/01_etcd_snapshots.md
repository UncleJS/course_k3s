# etcd Snapshots
> Module 13 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [What k3s Stores — etcd vs SQLite](#what-k3s-stores--etcd-vs-sqlite)
2. [The `k3s etcd-snapshot` Command](#the-k3s-etcd-snapshot-command)
   - [On-Demand Snapshot](#on-demand-snapshot)
   - [Command Reference](#command-reference)
   - [Key Flags](#key-flags)
3. [Scheduled Snapshots](#scheduled-snapshots)
   - [Configuration via `/etc/rancher/k3s/config.yaml`](#configuration-via-etcrancherk3sconfigyaml)
   - [Configuration via a `config.yaml.d` Drop-In](#configuration-via-a-configyamld-drop-in)
   - [Verifying Scheduled Snapshots Are Active](#verifying-scheduled-snapshots-are-active)
4. [Snapshot Storage — Local and S3-Compatible](#snapshot-storage--local-and-s3-compatible)
   - [Local Storage](#local-storage)
   - [S3-Compatible Storage](#s3-compatible-storage)
5. [Listing Snapshots](#listing-snapshots)
6. [Restoring from a Snapshot](#restoring-from-a-snapshot)
   - [Snapshot → Restore Flow](#snapshot--restore-flow)
   - [Step-by-Step Restore Procedure](#step-by-step-restore-procedure)
7. [SQLite Backup for Single-Node Clusters](#sqlite-backup-for-single-node-clusters)
   - [Manual SQLite Backup](#manual-sqlite-backup)
   - [SQLite Restore](#sqlite-restore)
   - [Automating SQLite Backups with Cron](#automating-sqlite-backups-with-cron)
8. [Best Practices and RTO/RPO Considerations](#best-practices-and-rtorpo-considerations)
   - [RPO (Recovery Point Objective)](#rpo-recovery-point-objective)
   - [RTO (Recovery Time Objective)](#rto-recovery-time-objective)
   - [Checklist of Best Practices](#checklist-of-best-practices)
   - [Snapshot Monitoring Alert (Prometheus/Alertmanager example)](#snapshot-monitoring-alert-prometheusalertmanager-example)
9. [Further Reading](#further-reading)

---

## What k3s Stores — etcd vs SQLite

k3s persists all cluster state in a key-value datastore. The choice of datastore depends on how k3s was deployed:

| Topology | Default Datastore | Data Directory |
|---|---|---|
| Single server node | SQLite | `/var/lib/rancher/k3s/server/db/` |
| Embedded etcd (HA) | etcd | `/var/lib/rancher/k3s/server/db/etcd/` |
| External datastore | PostgreSQL / MySQL | External host |

**What is stored in the datastore:**
- All Kubernetes API objects (Pods, Deployments, Services, ConfigMaps, Secrets, …)
- RBAC rules, CRDs, and Custom Resources
- Lease objects and leader election state
- Node and Service Account tokens (as Secrets)

**What is NOT stored in the datastore:**
- Container image layers (stored by containerd)
- Persistent Volume data on host paths or network storage
- Application logs

> **Important:** A snapshot/backup of the datastore restores cluster *state* — it does not restore
> PVC data. You need a separate tool (e.g., Velero file-system backup with Kopia, see Lesson 02) to
> back up persistent volume contents.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The `k3s etcd-snapshot` Command

The `k3s etcd-snapshot` subcommand is built in and operates on the embedded etcd datastore. It is only
available when k3s is running in embedded-etcd mode (three or more server nodes, or a single server
started with `--cluster-init`).

### On-Demand Snapshot

> **etcd (HA) only.** On a single server with the default SQLite datastore, `k3s etcd-snapshot` fails and the snapshot settings are ignored. Use [SQLite Backup for Single-Node Clusters](#sqlite-backup-for-single-node-clusters) instead (stop k3s, copy `state.db*`, start k3s). Check your datastore with `sudo ls /var/lib/rancher/k3s/server/db/`: an `etcd/` directory means etcd, a `state.db` file means SQLite.

```bash
# Save a snapshot to the default location (/var/lib/rancher/k3s/server/db/snapshots/)
sudo /usr/local/bin/k3s etcd-snapshot save

# Save with a custom name prefix
sudo /usr/local/bin/k3s etcd-snapshot save --name pre-upgrade-$(date +%Y%m%d)
```

The resulting file is named `<name>-<node-name>-<unix-timestamp>` (for example `pre-upgrade-20261204-server1-1796378400`) and is stored locally; it is also uploaded to S3 when S3 is configured.

### Command Reference

```
k3s etcd-snapshot <subcommand> [flags]

Subcommands:
  save    Take an on-demand snapshot
  list    List available snapshots (alias: ls)
  delete  Remove snapshots by name: k3s etcd-snapshot delete <name> [<name>...]
  prune   Remove snapshots beyond a retention count: --snapshot-retention N

Restoring is not an etcd-snapshot subcommand: stop k3s and run
`k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>` (see below).
```

### Key Flags

| Flag | Default | Description |
|---|---|---|
| `--name` | `etcd-snapshot` | Prefix for the snapshot filename |
| `--dir` | `/var/lib/rancher/k3s/server/db/snapshots/` | Local storage directory |
| `--etcd-s3` | `false` | Enable S3 upload after taking snapshot |
| `--etcd-s3-bucket` | — | S3 bucket name |
| `--etcd-s3-region` | `us-east-1` | AWS region or compatible endpoint region |
| `--etcd-s3-endpoint` | `s3.amazonaws.com` | S3 endpoint as `host[:port]`, **no** `http://` or `https://` scheme (for SeaweedFS etc.) |
| `--etcd-s3-insecure` | `false` | Use plain HTTP instead of HTTPS (for lab endpoints without TLS) |
| `--etcd-s3-access-key` | — | S3 access key ID |
| `--etcd-s3-secret-key` | — | S3 secret access key |
| `--etcd-s3-skip-ssl-verify` | `false` | Skip TLS verification (labs only; prefer `--etcd-s3-endpoint-ca`) |
| `--etcd-s3-config-secret` | — | Name of a Kubernetes Secret holding the S3 settings and credentials, so they stay out of `config.yaml` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Scheduled Snapshots

> **etcd (HA) only.** On a SQLite node these settings are silently ignored and no snapshots are taken; use [Automating SQLite Backups with Cron](#automating-sqlite-backups-with-cron) instead.

k3s can take snapshots automatically on a cron schedule. Configure the schedule via the k3s server
configuration file or command-line flags.

### Configuration via `/etc/rancher/k3s/config.yaml`

```yaml
# /etc/rancher/k3s/config.yaml (server node)
etcd-snapshot-schedule-cron: "0 */6 * * *"   # Every 6 hours
etcd-snapshot-retention: 5                    # Keep the 5 most recent snapshots
etcd-snapshot-dir: /var/lib/rancher/k3s/server/db/snapshots
```

### Configuration via a `config.yaml.d` Drop-In

The snapshot flags have no `K3S_*` environment variables, so a systemd `Environment=` line does
nothing. Put them in a drop-in file instead; k3s merges `/etc/rancher/k3s/config.yaml.d/*.yaml`
after `config.yaml`:

```yaml
# /etc/rancher/k3s/config.yaml.d/50-snapshots.yaml (server node)
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 5
```

After editing, restart k3s:

```bash
sudo systemctl restart k3s
```

### Verifying Scheduled Snapshots Are Active

```bash
# Check recent k3s logs for the snapshot scheduler
# (to follow live, run `sudo journalctl -u k3s -f | grep -i snapshot` on its own; Ctrl+C to stop)
sudo journalctl -u k3s --since "-6h" --no-pager | grep -i snapshot

# List local snapshots to confirm they are being created
sudo /usr/local/bin/k3s etcd-snapshot list
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Snapshot Storage — Local and S3-Compatible

### Local Storage

By default, snapshots are saved to the local filesystem of the control-plane node:

```
/var/lib/rancher/k3s/server/db/snapshots/
├── etcd-snapshot-server1-1772344800    # <name>-<node>-<unix-timestamp>
├── etcd-snapshot-server1-1772366400
└── .metadata/                          # hidden directory with one metadata file per snapshot
```

Scheduled snapshots use the default name `etcd-snapshot`, so the files read
`etcd-snapshot-<node>-<unix-timestamp>`; with `--name X` they read `X-<node>-<unix-timestamp>`.
Snapshot metadata is kept in the hidden `.metadata/` directory next to the snapshots.

### S3-Compatible Storage

k3s can upload snapshots directly to any S3-compatible object store (AWS S3, SeaweedFS, Ceph RADOS GW). MinIO's community repository is archived, so this course uses SeaweedFS as the self-hosted example.

> **etcd (HA) only**, like every `k3s etcd-snapshot` command. SQLite nodes: copy the backups from [SQLite Backup](#sqlite-backup-for-single-node-clusters) to S3 yourself.

**Inline flags (on-demand):**

```bash
sudo /usr/local/bin/k3s etcd-snapshot save \
  --etcd-s3 \
  --etcd-s3-bucket my-k3s-backups \
  --etcd-s3-region us-east-1 \
  --etcd-s3-access-key "$AWS_ACCESS_KEY_ID" \
  --etcd-s3-secret-key "$AWS_SECRET_ACCESS_KEY"
```

**Persistent configuration in `/etc/rancher/k3s/config.yaml`:**

```yaml
etcd-s3: true
etcd-s3-bucket: my-k3s-backups
etcd-s3-region: us-east-1
etcd-s3-access-key: AKIAIOSFODNN7EXAMPLE
etcd-s3-secret-key: wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
etcd-s3-folder: snapshots/prod-cluster/
# For SeaweedFS or other compatible endpoints (host[:port], NO scheme):
# etcd-s3-endpoint: seaweedfs-s3.internal:8333
# etcd-s3-insecure: true            # plain HTTP; drop this line for HTTPS
# etcd-s3-skip-ssl-verify: true     # labs only, for self-signed HTTPS
```

**Using SeaweedFS as a local S3-compatible target:**

```bash
# Start a single-container SeaweedFS with its S3 gateway on port 8333 (lab/testing only)
podman run -d --name seaweedfs \
  -p 8333:8333 \
  docker.io/chrislusf/seaweedfs:4.56 server -s3

# Create the bucket with the AWS CLI (any credentials work until you configure an S3 identity file)
podman run --rm --network host \
  -e AWS_ACCESS_KEY_ID=lab -e AWS_SECRET_ACCESS_KEY=lab-secret -e AWS_DEFAULT_REGION=us-east-1 \
  docker.io/amazon/aws-cli:2.43.3 --endpoint-url http://127.0.0.1:8333 s3 mb s3://my-k3s-backups
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Listing Snapshots

> **etcd (HA) only.** On a SQLite node, list your backups with `sudo ls -lt /var/lib/rancher/k3s/backups/`.

```bash
# List local snapshots (tabular output)
sudo /usr/local/bin/k3s etcd-snapshot list

# Example output:
# Name                                Location                                                         Size     Created
# etcd-snapshot-server1-1772344800    file:///var/lib/rancher/k3s/server/db/snapshots/etcd-snapshot-server1-1772344800   2.3 MB   2026-03-01T06:00:00Z
# etcd-snapshot-server1-1772366400    file:///var/lib/rancher/k3s/server/db/snapshots/etcd-snapshot-server1-1772366400   2.3 MB   2026-03-01T12:00:00Z

# List snapshots stored on S3 (requires S3 flags or config.yaml)
sudo /usr/local/bin/k3s etcd-snapshot ls --etcd-s3

# Delete a snapshot by name (positional argument), or keep only the newest 5
sudo /usr/local/bin/k3s etcd-snapshot delete etcd-snapshot-server1-1772344800
sudo /usr/local/bin/k3s etcd-snapshot prune --snapshot-retention 5

# Show the metadata kept for a snapshot (hidden .metadata directory)
sudo ls /var/lib/rancher/k3s/server/db/snapshots/.metadata/
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Restoring from a Snapshot

> **Warning:** Restoring from an etcd snapshot is a destructive operation. It replaces the entire
> cluster state with the state at the time of the snapshot. All changes made after the snapshot
> was taken will be lost. Always confirm with all team members before proceeding.

> **etcd (HA) only.** `--cluster-reset` does not work on a SQLite node; use [SQLite Restore](#sqlite-restore) instead.

### Snapshot → Restore Flow

```mermaid
sequenceDiagram
    actor Operator
    participant Server1 as k3s Server 1 (leader)
    participant Server2 as k3s Server 2
    participant Server3 as k3s Server 3
    participant Snapshot as Snapshot File

    Operator->>Server1: sudo /usr/local/bin/k3s etcd-snapshot save
    Server1->>Snapshot: Write snapshot + metadata

    Note over Operator: --- Disaster occurs ---

    Operator->>Server1: sudo systemctl stop k3s
    Operator->>Server2: sudo systemctl stop k3s
    Operator->>Server3: sudo systemctl stop k3s

    Operator->>Server1: sudo /usr/local/bin/k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>
    Server1->>Server1: Restore state from snapshot
    Server1->>Server1: Reset etcd cluster membership

    Operator->>Server1: sudo systemctl start k3s
    Note over Server1: Comes up as single-node cluster

    Operator->>Server2: Remove /var/lib/rancher/k3s/server/db/
    Operator->>Server3: Remove /var/lib/rancher/k3s/server/db/

    Operator->>Server2: sudo systemctl start k3s
    Operator->>Server3: sudo systemctl start k3s
    Note over Server2,Server3: Re-join the restored cluster
```

### Step-by-Step Restore Procedure

**Prerequisites:**
- You have the snapshot file path (local) or know the snapshot name (S3)
- You have access to all server nodes
- The `K3S_TOKEN` / `--token` value is available (required for HA re-join)

**Step 1 — Stop all k3s server nodes**

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
# On EVERY server node (not just the leader):
sudo systemctl stop k3s
)
```

**Step 2 — Restore on the first server node only**

Choose ONE: a local snapshot or an S3 snapshot. Replace the example snapshot name with yours (from `etcd-snapshot list`).

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
# Local snapshot:
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/k3s/server/db/snapshots/etcd-snapshot-server1-1772344800
)
```

```bash
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
# S3 snapshot (k3s downloads it automatically):
sudo /usr/local/bin/k3s server \
  --cluster-reset \
  --cluster-reset-restore-path=etcd-snapshot-server1-1772344800 \
  --etcd-s3 \
  --etcd-s3-endpoint=seaweedfs-s3.internal:8333 \
  --etcd-s3-insecure \
  --etcd-s3-bucket=my-k3s-backups \
  --etcd-s3-access-key="$AWS_ACCESS_KEY_ID" \
  --etcd-s3-secret-key="$AWS_SECRET_ACCESS_KEY"
)
```

When the reset is done, k3s stops and logs a message like:
```
Managed etcd cluster membership has been reset, restart without --cluster-reset flag now. Backup and delete ${datadir}/server/db on each peer etcd server and rejoin the nodes
```

**Step 3 — Start the restored server**

```bash
sudo systemctl start k3s

# Wait for it to become Ready:
sudo /usr/local/bin/k3s kubectl get nodes
```

**Step 4 — Re-join other server nodes**

On each additional server node (perform one at a time).

> **Run this on the OTHER server nodes only, never on the restored one.** It deletes the node's local etcd data. The guard refuses to run on the host named in `RESTORE_NODE`.

```bash
RESTORE_NODE="REPLACE_ME"   # hostname of the server where you ran --cluster-reset
if [ "$RESTORE_NODE" = REPLACE_ME ]; then
  echo "set RESTORE_NODE first"
elif [ "$(hostname)" = "$RESTORE_NODE" ]; then
  echo "this is the restored server: do NOT delete its db here"
else (
  sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
  # Remove the stale etcd data, then restart k3s; it re-joins the restored cluster
  sudo rm -rf /var/lib/rancher/k3s/server/db/
  sudo systemctl start k3s
) fi
```

**Step 5 — Re-join agent nodes**

Agent nodes do not store etcd data. Simply restart them:

```bash
if systemctl cat k3s-agent >/dev/null 2>&1; then sudo systemctl restart k3s-agent; else echo "no k3s-agent on this host: run this on agent nodes only"; fi
```

**Step 6 — Verify cluster health**

```bash
sudo /usr/local/bin/k3s kubectl get nodes
sudo /usr/local/bin/k3s kubectl get pods -A
sudo /usr/local/bin/k3s kubectl cluster-info
```

> **Note on tokens:** The snapshot's bootstrap data is encrypted with the server token that was in use
> when the snapshot was taken. The restoring server needs that token too: on a new node, pass it with
> `--token` (or `token:` in config.yaml) on the `--cluster-reset` run. If you changed `K3S_TOKEN`
> since the snapshot, servers and agents will fail to join until all nodes use the snapshot-time token.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## SQLite Backup for Single-Node Clusters

Single-node k3s installations use SQLite by default (`/var/lib/rancher/k3s/server/db/state.db`).
The `k3s etcd-snapshot` command is **not available** for SQLite clusters.

Options 1 and 2 below need the `sqlite3` CLI, which most k3s hosts do not have. Install it first, or use Option 3, which needs no extra tools. Also back up the server token (`/var/lib/rancher/k3s/server/token`): you need it to restore. Back up `/var/lib/rancher/k3s/server/cred/` with every backup too: it holds the node credentials and, once you turn on secrets encryption ([Module 09, Lesson 04](../09_security/04_secrets_management.md)), its key. Without the matching key, restored Secrets can't be decrypted.

```bash
sudo dnf install -y sqlite
```

The examples write to `/var/lib/rancher/k3s/backups/`, the same folder the cron job and [Lesson 03](03_cluster_restore.md) use. Don't keep backups in `/tmp`: it is cleaned automatically. For real protection, also copy them off the node.

### Manual SQLite Backup

Choose ONE of the three options. After it, run the [key and token backup](#key-and-token-backup) block below.

**Option 1:** SQLite's `.backup` command (online backup API; safe while k3s is running):

```bash
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db \
  ".backup /var/lib/rancher/k3s/backups/state-$(date +%Y%m%d-%H%M%S).db"
```

**Option 2:** `VACUUM INTO` (writes a compacted copy; also safe while k3s is running):

```bash
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db \
  "VACUUM INTO '/var/lib/rancher/k3s/backups/state-$(date +%Y%m%d-%H%M%S).db'"
```

**Option 3:** copy the entire data directory (no sqlite3 needed; stops k3s briefly for consistency):

```bash
sudo install -d -m 700 /var/lib/rancher/k3s/backups   # root-only: backups hold the token and keys
sudo systemctl stop k3s
sudo tar czf /var/lib/rancher/k3s/backups/k3s-db-$(date +%Y%m%d-%H%M%S).tar.gz \
  -C /var/lib/rancher/k3s/server db
sudo systemctl start k3s
```

#### Key and token backup

Run this after any of the options. It copies the token and the `cred/` directory (with the encryption key, if Module 09 turned it on). Both hold secrets, so the files are readable by root only:

```bash
sudo cp /var/lib/rancher/k3s/server/token /var/lib/rancher/k3s/backups/token
sudo sh -c 'umask 077; tar czf "/var/lib/rancher/k3s/backups/k3s-cred-$(date +%Y%m%d-%H%M%S).tar.gz" -C /var/lib/rancher/k3s/server cred' || echo "cred backup FAILED"
sudo ls -l /var/lib/rancher/k3s/backups/
```

### SQLite Restore

> **This replaces the cluster state** with the backup's. Everything changed since the backup is lost. Run it on the server node.

The block does nothing until you set `CONFIRM=yes` in its first line. It then picks the newest `state-*.db` backup and stops before touching the database if none is found. To restore an Option 3 archive instead, stop k3s, move `server/db` aside and extract the archive with `sudo tar xzf ARCHIVE -C /var/lib/rancher/k3s/server`.

```bash
( CONFIRM=REPLACE_ME   # set to yes to replace the cluster state with the newest backup
[ "$CONFIRM" = yes ] || { echo "Skipped: set CONFIRM=yes to restore"; exit 0; }
BACKUP=$(sudo sh -c 'ls -t /var/lib/rancher/k3s/backups/state-*.db 2>/dev/null' | head -1)
if [ -z "$BACKUP" ]; then
  echo "no state-*.db backup found in /var/lib/rancher/k3s/backups: nothing changed"
else
  echo "restoring $BACKUP"
  sudo systemctl stop k3s
  # Keep the current database files, then replace them with the backup
  sudo mkdir -p /var/lib/rancher/k3s/db-before-restore
  sudo sh -c 'cp -a /var/lib/rancher/k3s/server/db/state.db* /var/lib/rancher/k3s/db-before-restore/'
  sudo cp "$BACKUP" /var/lib/rancher/k3s/server/db/state.db
  # Remove the old write-ahead log files, or SQLite may replay them over the restored database
  sudo rm -f /var/lib/rancher/k3s/server/db/state.db-wal \
             /var/lib/rancher/k3s/server/db/state.db-shm
  sudo chown root:root /var/lib/rancher/k3s/server/db/state.db
  sudo chmod 600 /var/lib/rancher/k3s/server/db/state.db
  sudo systemctl start k3s
fi)
```

Restoring on the same node keeps its current key, which is right unless you rotated the key after this backup was taken. On a new node, or after a rotation, stop k3s, extract the matching `k3s-cred-*.tar.gz` with `sudo tar xzf ARCHIVE -C /var/lib/rancher/k3s/server` and put the backed-up `token` back before you start k3s.

### Automating SQLite Backups with Cron

Cron does not support `\` line continuation, so put the work in a script and call it from a
one-line cron entry. This block writes the script and the cron entry (it needs `sqlite3`, installed above):

```bash
sudo tee /usr/local/sbin/k3s-sqlite-backup.sh >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
BACKUP_DIR=/var/lib/rancher/k3s/backups
umask 077   # backups hold the token and keys: root-only
install -d -m 700 "${BACKUP_DIR}"
sqlite3 /var/lib/rancher/k3s/server/db/state.db \
  "VACUUM INTO '${BACKUP_DIR}/state-$(date +%Y%m%d-%H%M%S).db'"
cp /var/lib/rancher/k3s/server/token "${BACKUP_DIR}/token"
# Node credentials, plus the secrets-encryption key once Module 09 turned it on
tar czf "${BACKUP_DIR}/k3s-cred-$(date +%Y%m%d-%H%M%S).tar.gz" -C /var/lib/rancher/k3s/server cred
find "${BACKUP_DIR}" \( -name 'state-*.db' -o -name 'k3s-cred-*.tar.gz' \) -mtime +7 -delete
EOF
sudo chmod 700 /usr/local/sbin/k3s-sqlite-backup.sh

# Run every 6 hours, keep 7 days of backups
echo '0 */6 * * * root /usr/local/sbin/k3s-sqlite-backup.sh' \
  | sudo tee /etc/cron.d/k3s-sqlite-backup >/dev/null

# Test it once now
sudo /usr/local/sbin/k3s-sqlite-backup.sh && sudo ls -lt /var/lib/rancher/k3s/backups/ | head -3
```

Rocky/RHEL runs `/etc/cron.d` jobs through `cronie` (`sudo systemctl enable --now crond` if it is not running).

With four runs a day and 7 days kept, the job holds about 28 database copies, which adds up on the 20 GB course disk. When you no longer want the scheduled backups (for example after Module 13), remove the job and its script. The block does nothing until you set `STOP_BACKUPS=yes`; it keeps the backups already taken, and the last line shows how to delete those too.

```bash
( STOP_BACKUPS=REPLACE_ME   # set to yes to remove the scheduled SQLite backup
[ "$STOP_BACKUPS" = yes ] || { echo "Skipped: set STOP_BACKUPS=yes"; exit 0; }
sudo rm -f /etc/cron.d/k3s-sqlite-backup /usr/local/sbin/k3s-sqlite-backup.sh
sudo du -sh /var/lib/rancher/k3s/backups 2>/dev/null
)
# To delete the old backups as well:
#   sudo sh -c 'rm -f /var/lib/rancher/k3s/backups/state-*.db /var/lib/rancher/k3s/backups/k3s-cred-*.tar.gz'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Best Practices and RTO/RPO Considerations

### RPO (Recovery Point Objective)

RPO defines the maximum acceptable data loss measured in time.

| Snapshot Frequency | RPO | Suitable For |
|---|---|---|
| Hourly | ~1 hour | Production clusters with frequent changes |
| Every 6 hours | ~6 hours | Standard production |
| Daily | ~24 hours | Development/staging |

**Recommendation:** For production clusters, take snapshots every 1–6 hours and ship them off-node
(S3, for example SeaweedFS) immediately.

### RTO (Recovery Time Objective)

RTO defines the maximum acceptable downtime during a restore.

Typical k3s etcd restore duration:

| Cluster Size | Snapshot Size | Typical Restore Time |
|---|---|---|
| Single server | < 50 MB | 2–5 minutes |
| 3-server HA | < 50 MB | 5–15 minutes (including node re-join) |
| 3-server HA | 100–500 MB | 15–30 minutes |

### Checklist of Best Practices

- **Store snapshots off-node.** A local snapshot is lost if the node's disk fails. Use S3 or a
  remote NFS mount.
- **Test restores regularly.** A backup that has never been tested is of unknown value. Run DR
  drills quarterly (see `03_cluster_restore.md`).
- **Retain at least 5 snapshots.** In case corruption is not noticed immediately, older snapshots
  may be the only clean ones.
- **Snapshot before every upgrade.** Always take a manual snapshot before you re-run the install
  script with a new version or the `system-upgrade-controller` runs.
- **Monitor snapshot age.** Alert if the most recent snapshot is older than 2× the scheduled
  interval.
- **Encrypt secrets in transit and at rest.** If snapshots contain Secrets (they do), ensure S3
  buckets have encryption enabled and access is restricted.
- **Document the token.** The `K3S_TOKEN` / `--token` is required to re-join nodes after a
  restore. Store it in a secrets manager.

### Snapshot Monitoring Alert (Prometheus/Alertmanager example)

```yaml
# PrometheusRule: alert when latest snapshot is too old
groups:
  - name: k3s-backup
    rules:
      - alert: K3sSnapshotTooOld
        # Illustrative: k3s does not export this metric itself. Feed it from a textfile
        # collector or a small exporter that reports the newest snapshot's unix timestamp.
        expr: time() - k3s_etcd_snapshot_last_created_timestamp_seconds > 43200
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "k3s etcd snapshot is older than 12 hours"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [k3s — Backup and Restore](https://docs.k3s.io/datastore/backup-restore)
- [k3s — etcd-snapshot CLI](https://docs.k3s.io/cli/etcd-snapshot)
- [Backup & DR Cheatsheet](../cheatsheets/backup-dr-cheatsheet.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

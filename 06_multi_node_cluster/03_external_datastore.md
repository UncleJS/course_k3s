# External Datastore

> Module 06 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Overview](#overview)
- [When to Use an External Datastore](#when-to-use-an-external-datastore)
- [Supported Datastores](#supported-datastores)
- [What k3s Stores in the Database](#what-k3s-stores-in-the-database)
- [Setting Up MySQL / MariaDB](#setting-up-mysql--mariadb)
- [Setting Up PostgreSQL](#setting-up-postgresql)
- [Bootstrapping k3s with an External Datastore](#bootstrapping-k3s-with-an-external-datastore)
- [Adding More Server Nodes](#adding-more-server-nodes)
- [Connection Pooling Considerations](#connection-pooling-considerations)
- [HA Database Setups](#ha-database-setups)
  - [MariaDB Galera Cluster](#mariadb-galera-cluster)
  - [PostgreSQL + Patroni](#postgresql--patroni)
  - [Managed cloud databases](#managed-cloud-databases)
- [Connecting Agents](#connecting-agents)
- [Migrating from SQLite to External Datastore](#migrating-from-sqlite-to-external-datastore)
- [Datastore vs Embedded etcd: Decision Guide](#datastore-vs-embedded-etcd-decision-guide)
- [Lab](#lab)
  - [Prerequisites](#prerequisites)
  - [Option A: Quick lab with local MariaDB container](#option-a-quick-lab-with-local-mariadb-container)
  - [Option B: Inspect the kine table](#option-b-inspect-the-kine-table)
- [Further Reading](#further-reading)

---

## Overview

While embedded etcd is the recommended HA path for most users (Module 06 Lesson 02), k3s also supports **external datastores** via the `--datastore-endpoint` flag. This lets you use an existing managed database — MySQL, MariaDB, PostgreSQL, or etcd — that your organisation already operates.

The design philosophy: k3s translates all Kubernetes API objects (Pods, Services, Secrets, etc.) into rows in a relational table. The kine library (Kubernetes IS Not Etcd) provides an etcd-compatible interface over SQL, so the rest of k3s doesn't need to know it's talking to MySQL.

```mermaid
flowchart TD
    API["k3s API Server"] --> KINE["kine library<br/>(etcd translation layer)"]
    KINE --> MYSQL["MySQL / MariaDB<br/>mysql://k3s@host/k3s"]
    KINE --> PG["PostgreSQL<br/>postgres://k3s@host/k3s"]
    KINE --> ETCD["External etcd<br/>https://etcd-host:2379"]
    KINE --> SQLITE["SQLite (default)<br/>/var/lib/rancher/k3s/server/db/state.db"]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## When to Use an External Datastore

```mermaid
flowchart TD
    A{"Do you have an existing managed DB<br/>with SLAs and DBA support?"} -->|Yes| B["External Datastore<br/>(MySQL / MariaDB / PostgreSQL)"]
    A -->|No| C{"Need HA?"}
    C -->|Yes| D["Embedded etcd HA<br/>(recommended — self-contained)"]
    C -->|No| E["SQLite single-node<br/>(development / edge)"]
    B --> F{"Existing DB is HA?<br/>(Galera, Patroni, RDS Multi-AZ)"}
    F -->|Yes| G["Full HA k3s cluster<br/>(no single point of failure)"]
    F -->|No| H["Single-point DB failure<br/>→ k3s control plane unavailable"]
```

**Use an external datastore when:**
- You already have a managed MySQL/PostgreSQL cluster (AWS RDS, Azure Database for MySQL, Google Cloud SQL)
- Your DBA team manages the database lifecycle (backups, patching, failover)
- You want to share one database cluster across multiple k3s environments
- You need point-in-time recovery through existing database backup infrastructure
- Your organisation has compliance requirements that mandate specific database platforms

**Use embedded etcd when:**
- You want a fully self-contained cluster with no external dependencies
- You don't have existing database infrastructure
- You want simpler operations (fewer moving parts to monitor)
- You're building greenfield infrastructure and can choose freely

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Supported Datastores

| Datastore | Connection String Prefix | Notes |
|-----------|--------------------------|-------|
| MySQL / MariaDB | `mysql://` | Most common external option; k3s certifies MySQL 8.0/8.4 and MariaDB 10.11/11.4 |
| PostgreSQL | `postgres://` | Fully supported; k3s certifies PostgreSQL 15.12, 16.7 and 17.3 |
| External etcd | `https://` | Use existing etcd cluster with client certs |
| SQLite | *(default, no flag)* | Single node only; not HA |
| Embedded etcd | *(via `--cluster-init`)* | HA, no external DB; recommended for new clusters |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What k3s Stores in the Database

Understanding the database schema helps you estimate database size and design backup strategies. The kine library creates a single table:

```sql
-- kine creates this table
CREATE TABLE IF NOT EXISTS kine (
    id          INTEGER     PRIMARY KEY AUTOINCREMENT,
    name        TEXT,           -- key path, e.g. "/registry/pods/default/my-pod"
    created     INTEGER,        -- revision when created
    deleted     INTEGER,        -- revision when deleted (0 = not deleted)
    create_revision INTEGER,
    prev_revision INTEGER,
    lease       INTEGER,
    value       BLOB,           -- the serialised API object (JSON)
    old_value   BLOB            -- previous value for watch events
);
CREATE INDEX IF NOT EXISTS kine_name_index ON kine (name);
CREATE INDEX IF NOT EXISTS kine_name_id_index ON kine (name, id);
```

Each Kubernetes object (Pod, Service, Deployment, Secret, etc.) becomes one or more rows. Size estimates:

| Cluster size | Approx DB size |
|-------------|---------------|
| 10 pods, 5 services | ~10 MB |
| 100 pods, 50 services | ~50 MB |
| 1000 pods, 200 services | ~200 MB |
| 10,000 objects | ~500 MB–1 GB |

> **Compaction:** The database grows over time as old revisions accumulate. k3s runs a periodic compaction that deletes old revisions. This is automatic (kine compacts the table itself) — but on very busy clusters, monitor database size and use the database's own maintenance tools. `k3s etcd-snapshot` does not apply to an external datastore; back it up with the database's tools instead.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Setting Up MySQL / MariaDB

```sql
-- Run on your MySQL/MariaDB server as root
CREATE DATABASE k3s CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
-- Use a generated password (e.g. from: openssl rand -hex 16), never an example one
CREATE USER 'k3s'@'%' IDENTIFIED BY 'REPLACE_ME';
GRANT ALL PRIVILEGES ON k3s.* TO 'k3s'@'%';
FLUSH PRIVILEGES;

-- Verify the user can connect and create tables
-- (k3s will auto-create the kine table on first start)
```

> **MariaDB note:** k3s certifies MariaDB 10.11 and 11.4 (see [Cluster Datastore](https://docs.k3s.io/datastore)); other versions, including the newer LTS used in the lab below, are not on that list. Use the `mysql://` prefix — the MariaDB connector is compatible. For MariaDB Galera Cluster, point k3s at the cluster's VIP or ProxySQL endpoint.

Verify connectivity from your k3s server nodes before installing:

```bash
# Install the MariaDB client (RHEL/Rocky; Ubuntu/Debian: sudo apt-get install -y mariadb-client)
sudo dnf install -y mariadb

DB_HOST="REPLACE_ME"   # the database server's IP or DNS name
if [ "$DB_HOST" = REPLACE_ME ]; then
  echo "Set DB_HOST first"
else
  # Asks for the k3s user's password once (not stored, not in shell history)
  read -rsp "k3s database password: " DB_PASS; echo
  # Test connection (expected: 1)
  mysql -h "$DB_HOST" -u k3s -p"$DB_PASS" k3s -e "SELECT 1"
  # Test that k3s user can create tables
  mysql -h "$DB_HOST" -u k3s -p"$DB_PASS" k3s \
    -e "CREATE TABLE test (id INT); DROP TABLE test;"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Setting Up PostgreSQL

```sql
-- Run as PostgreSQL superuser (postgres user)
-- Use a generated password (e.g. from: openssl rand -hex 16), never an example one
CREATE USER k3s WITH PASSWORD 'REPLACE_ME';
CREATE DATABASE k3s OWNER k3s;
GRANT ALL PRIVILEGES ON DATABASE k3s TO k3s;

-- For PostgreSQL 15+ you also need:
GRANT USAGE ON SCHEMA public TO k3s;
GRANT ALL ON SCHEMA public TO k3s;
```

Verify connectivity:

```bash
sudo dnf install -y postgresql   # PostgreSQL client

DB_HOST="REPLACE_ME"   # the database server's IP or DNS name
if [ "$DB_HOST" = REPLACE_ME ]; then
  echo "Set DB_HOST first"
else
  # Asks for the k3s user's password once (not stored, not in shell history)
  read -rsp "k3s database password: " PGPASSWORD; echo; export PGPASSWORD
  # Test connection (expected: 1)
  psql -h "$DB_HOST" -U k3s -d k3s -c "SELECT 1"
  # Test that k3s user can create tables
  psql -h "$DB_HOST" -U k3s -d k3s \
    -c "CREATE TABLE test (id INT); DROP TABLE test;"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Bootstrapping k3s with an External Datastore

**Never put the connection string in process flags** — it will appear in `ps aux` output. Always use the config file:

```yaml
# /etc/rancher/k3s/config.yaml (create before installing)
# (mode 600 — contains database password)
# Replace PASSWORD with the k3s user's password. A hex password (openssl rand
# -hex 16) needs no escaping; other special characters must be URL-encoded.

# MySQL / MariaDB
datastore-endpoint: "mysql://k3s:PASSWORD@tcp(192.168.1.50:3306)/k3s"
tls-san:
  - "192.168.1.100"           # load balancer VIP
  - "k3s-api.example.com"     # DNS name for the API

# Disable components you don't need (reduces memory usage)
disable:
  - traefik      # if using another ingress or Gateway API controller
```

> **Fresh server VM only.** On a host where k3s already runs, a `datastore-endpoint` switches the cluster to the (empty) database. To move an existing cluster, use [Migrating from SQLite](#migrating-from-sqlite-to-external-datastore).

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
sudo test -s /etc/rancher/k3s/config.yaml || { echo "Write /etc/rancher/k3s/config.yaml first"; exit 1; }
sudo chmod 600 /etc/rancher/k3s/config.yaml
# Install k3s (reads config.yaml automatically)
curl -sfL https://get.k3s.io | sh -
)

# Verify the kine table was created (on that VM, with your DB host; asks for the password)
# mysql -h 192.168.1.50 -u k3s -p k3s -e "SHOW TABLES;"
# +-------------------+
# | Tables_in_k3s     |
# +-------------------+
# | kine              |
# +-------------------+

kubectl get nodes
```

For PostgreSQL, the connection string format is:

```yaml
# TLS disabled (dev/internal)
datastore-endpoint: "postgres://k3s:PASSWORD@192.168.1.50:5432/k3s?sslmode=disable"

# TLS enabled (verify CA)
datastore-endpoint: "postgres://k3s:PASSWORD@192.168.1.50:5432/k3s?sslmode=verify-full&sslrootcert=/etc/ssl/certs/ca.crt"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Adding More Server Nodes

With an external datastore there is no `--cluster-init` flag and no peer-to-peer raft consensus — the database is the shared coordination mechanism. Simply point each server at the same database:

```mermaid
graph LR
    subgraph "Database HA Layer"
        DB["MySQL Primary<br/>192.168.1.50"] <-->|"replication"| DBR["MySQL Replica<br/>192.168.1.51"]
    end
    S1["k3s server-01"] --> DB
    S2["k3s server-02"] --> DB
    S3["k3s server-03"] --> DB
    LB["Load Balancer<br/>192.168.1.100:6443"] --> S1 & S2 & S3
    W1["Agent nodes"] --> LB
```

```yaml
# /etc/rancher/k3s/config.yaml on server-02 and server-03
datastore-endpoint: "mysql://k3s:PASSWORD@tcp(192.168.1.50:3306)/k3s"
token: "K10abc123::server:def456..."     # must match server-01
tls-san:
  - "192.168.1.100"
  - "k3s-api.example.com"
```

```bash
# On server-02 and server-03 (fresh VMs)
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this example is for a fresh host only"; exit 1; }
sudo test -s /etc/rancher/k3s/config.yaml || { echo "Write /etc/rancher/k3s/config.yaml first"; exit 1; }
sudo chmod 600 /etc/rancher/k3s/config.yaml
curl -sfL https://get.k3s.io | sh -
)

# Verify all servers appear
kubectl get nodes
```

> **No datastore leader:** Unlike embedded etcd (which uses raft), external-datastore k3s uses optimistic locking on the SQL database for coordination. All server nodes can serve API requests simultaneously, and the database itself provides consistency via transactions. The scheduler and controller-manager still use leader election (Kubernetes leases), so only one copy of each is active at a time.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Connection Pooling Considerations

Each k3s server node opens multiple connections to the database. With 3 server nodes and default settings, expect 30–60 total connections. For large clusters or busy databases, this can be a concern.

```mermaid
graph LR
    S1["k3s server-01<br/>~20 connections"] --> DB["MySQL<br/>max_connections: 151"]
    S2["k3s server-02<br/>~20 connections"] --> DB
    S3["k3s server-03<br/>~20 connections"] --> DB
    TOTAL["Total: ~60 connections<br/>(well within default limits)"]
```

For larger deployments, insert **ProxySQL** or **PgBouncer** between k3s and the database:

```mermaid
flowchart LR
    K3S["k3s servers"] --> PROXY["ProxySQL<br/>(connection pooling)"]
    PROXY --> PRIMARY["MySQL Primary"]
    PROXY -->|"read queries"| REPLICA["MySQL Replica"]
```

Set connection limits on the k3s user as a safeguard:

```sql
-- MySQL: limit connections per user
ALTER USER 'k3s'@'%' WITH MAX_USER_CONNECTIONS 50;

-- Check current connections
SELECT user, host, db, command, time 
FROM information_schema.processlist 
WHERE user = 'k3s';
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HA Database Setups

The database is a single point of failure unless it is itself highly available.

### MariaDB Galera Cluster

Galera provides synchronous multi-master replication. All nodes are writable. For k3s, point the connection string at a VIP managed by Keepalived, or use ProxySQL to route writes to the primary:

```mermaid
flowchart LR
    K3S["k3s servers"] --> VIP["Keepalived VIP<br/>192.168.1.50"]
    VIP --> G1["Galera node-1<br/>(active)"]
    VIP -.->|"failover"| G2["Galera node-2"]
    VIP -.->|"failover"| G3["Galera node-3"]
    G1 <-->|"wsrep sync"| G2 <-->|"wsrep sync"| G3
```

### PostgreSQL + Patroni

Patroni manages automatic failover for PostgreSQL. Use HAProxy or a virtual IP to route k3s connections to the current primary:

```yaml
# Connection string for Patroni-managed PostgreSQL
datastore-endpoint: "postgres://k3s:pass@patroni-vip:5432/k3s?sslmode=disable"
```

### Managed cloud databases

Cloud-managed databases (AWS RDS Multi-AZ, Google Cloud SQL HA, Azure Database for MySQL Flexible Server) handle failover automatically. Use the provided endpoint — they handle DNS failover for you:

```yaml
# AWS RDS Multi-AZ example
datastore-endpoint: "mysql://k3s:pass@tcp(my-cluster.cluster-xyz.us-east-1.rds.amazonaws.com:3306)/k3s"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Connecting Agents

Agents don't need the datastore endpoint — they only talk to the server's API via the WebSocket tunnel:

```bash
# On each WORKER VM (not on a server)
(
systemctl is-active --quiet k3s && { echo "This host runs the k3s server: run this on a worker VM"; exit 1; }
LB_IP="REPLACE_ME"
NODE_TOKEN="REPLACE_ME"   # from a server: sudo cat /var/lib/rancher/k3s/server/node-token
if [ "$LB_IP" = REPLACE_ME ] || [ "$NODE_TOKEN" = REPLACE_ME ]; then
  echo "Set LB_IP and NODE_TOKEN first"; exit 1
fi
curl -sfL https://get.k3s.io | \
  K3S_URL="https://${LB_IP}:6443" \
  K3S_TOKEN="$NODE_TOKEN" \
  sh -
)
```

The `NODE_TOKEN` must be copied from one of the server nodes:

```bash
# On any server node
sudo cat /var/lib/rancher/k3s/server/node-token
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Migrating from SQLite to External Datastore

> ⚠️ This is a **destructive** operation — the SQLite data does NOT migrate automatically. You must back up and restore all workloads manually.

```mermaid
flowchart TD
    BACKUP["Step 1: Export workloads<br/>kubectl get -o json, filtered by jq"] --> SWITCH
    subgraph SWITCH["Step 2: Switch the datastore (one block)"]
        STOP["Stop k3s<br/>systemctl stop k3s"] --> EXPORT["SQLite dump (optional reference)<br/>sqlite3 state.db .dump"]
        EXPORT --> CONFIG["Add datastore-endpoint<br/>to /etc/rancher/k3s/config.yaml"]
        CONFIG --> REMOVE["Move old SQLite state aside<br/>mv server/db server/db.sqlite-DATE"]
        REMOVE --> START["Start k3s<br/>(creates a fresh DB via kine)"]
    end
    SWITCH --> RESTORE["Step 3: Re-apply all workloads<br/>kubectl apply -f cluster-backup/"]
```

> **Warning: this replaces the cluster's datastore.** Run it on the server, and only after the export in Step 1 has passed its checks. Steps 1 to 3 are each one block: paste them one at a time and read the output before you go on. Nothing is deleted: the old SQLite directory is moved aside, so you can go back to it (see "Roll back" below).

Install the tools first (minimal RHEL has neither `jq` nor `sqlite`):

```bash
sudo dnf install -y jq sqlite   # Ubuntu/Debian: sudo apt-get install -y jq sqlite3
```

**Step 1: export your workloads**, one file per kind. This drops kube-system (k3s recreates it), the per-namespace kube-root-ca.crt ConfigMap, and the fields that kubectl refuses on create (resourceVersion, uid, status, ...). It keeps PV data links by removing only the old claim uid. The block stops if any export fails or comes out empty.

```bash
(
set -euo pipefail
umask 077   # the secrets export holds every Secret in clear text
command -v jq >/dev/null || { echo "jq is not installed: run the dnf line above"; exit 1; }
mkdir -p cluster-backup
chmod 700 cluster-backup
FILTER='.items |= map(select(.metadata.namespace != "kube-system" and .metadata.name != "kube-root-ca.crt"))
  | del(.items[].metadata.resourceVersion, .items[].metadata.uid,
        .items[].metadata.creationTimestamp, .items[].metadata.managedFields,
        .items[].status, .items[].spec.claimRef.uid, .items[].spec.claimRef.resourceVersion)
  | .items[] |= (if .kind == "Service" and .spec.clusterIP != "None"
                 then del(.spec.clusterIP, .spec.clusterIPs) else . end)'
for kind in namespaces persistentvolumes persistentvolumeclaims configmaps secrets \
            serviceaccounts services deployments statefulsets daemonsets cronjobs ingresses; do
  kubectl get "$kind" --all-namespaces -o json | jq "$FILTER" > "cluster-backup/${kind}.json"
  [ -s "cluster-backup/${kind}.json" ] || { echo "cluster-backup/${kind}.json is empty: stop here"; exit 1; }
done
chmod 600 cluster-backup/*.json   # the secrets export holds every Secret in clear text
echo "Export OK: $(ls cluster-backup | wc -l) files in cluster-backup/"
)
# Not covered: CRDs and custom resources, RBAC, NetworkPolicies, HelmCharts, etc.
# Add those kinds to the list if you use them, or use Velero (Module 13).
```

**Step 2: stop k3s, keep a SQLite dump, and point k3s at the new datastore.** Fill in `DATASTORE` first. The block refuses to run if Step 1 did not finish, and it adds the line to `config.yaml` instead of opening an editor.

```bash
(
set -euo pipefail
DATASTORE="REPLACE_ME"   # e.g. mysql://k3s:PASSWORD@tcp(DB_HOST:3306)/k3s
[ "$DATASTORE" != REPLACE_ME ] || { echo "Set DATASTORE first"; exit 1; }
[ -s cluster-backup/deployments.json ] || { echo "Run Step 1 first"; exit 1; }
! sudo grep -q '^datastore-endpoint:' /etc/rancher/k3s/config.yaml 2>/dev/null || { echo "config.yaml already has a datastore-endpoint"; exit 1; }
umask 077
# If the dump fails, start k3s again on the old datastore
trap 'echo "Failed: starting k3s again on SQLite"; sudo systemctl start k3s' ERR
sudo systemctl stop k3s
# SQLite dump for reference (optional)
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db .dump > sqlite-dump.sql
chmod 600 sqlite-dump.sql
trap - ERR
sudo mkdir -p /etc/rancher/k3s
# Append the key; add a newline first if config.yaml does not end with one
{ sudo test -s /etc/rancher/k3s/config.yaml && [ -n "$(sudo tail -c1 /etc/rancher/k3s/config.yaml)" ] && echo
  echo "datastore-endpoint: \"${DATASTORE}\""; } | sudo tee -a /etc/rancher/k3s/config.yaml >/dev/null
sudo chmod 600 /etc/rancher/k3s/config.yaml
# Move the old SQLite state aside (not deleted) so k3s starts clean
sudo mv /var/lib/rancher/k3s/server/db "/var/lib/rancher/k3s/server/db.sqlite-$(date -u '+%Y%m%d%H%M%S')"
sudo systemctl start k3s
)
```

**Step 3: re-apply the exported resources** (namespaces and PVs first), once `kubectl get nodes` shows the node Ready again:

```bash
# The new datastore is empty: wait for the node to register, then to be Ready
timeout 180 sh -c 'until kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl apply -f cluster-backup/namespaces.json
kubectl apply -f cluster-backup/persistentvolumes.json
kubectl apply -f cluster-backup/
```

**Roll back** (only if the new datastore does not work): stop k3s, remove the `datastore-endpoint:` line from `/etc/rancher/k3s/config.yaml` (`sudo vi /etc/rancher/k3s/config.yaml`), move the newest `/var/lib/rancher/k3s/server/db.sqlite-*` directory back to `/var/lib/rancher/k3s/server/db`, and start k3s.

> **Note:** User workloads stored in SQLite are **not** automatically migrated. They must be re-applied from backup. Internal k3s state (node certificates, etc.) is regenerated on first boot.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Datastore vs Embedded etcd: Decision Guide

| Factor | External Datastore | Embedded etcd |
|--------|-------------------|---------------|
| Operational complexity | Higher (manage DB + k3s) | Lower (fully self-contained) |
| Existing DB team / SLAs | ✅ Leverage existing ops | ❌ New system to manage |
| Network dependency | Yes (DB must be reachable) | No (etcd is colocated) |
| Point-in-time recovery | Via DB backup tools (mysqldump, pg_dump, cloud snapshots) | Via etcd snapshots (`k3s etcd-snapshot`) |
| Storage efficiency | Depends on DB overhead | ~100 MB etcd WAL |
| Write latency | Slightly higher (network round-trip to DB) | Lower (local writes) |
| Number of server nodes | Unlimited (all connect to DB) | Odd numbers: 3, 5, 7 (raft quorum) |
| Failure domain | DB failure = control plane down | etcd majority failure = control plane down |
| Backup tooling | Standard DB tools | k3s built-in snapshot commands |
| Recommendation | When existing DB infra exists | **Default choice** for new clusters |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Prerequisites

- A MariaDB or MySQL server reachable from your k3s host, or run one locally as in Option A (MariaDB 12.3 LTS in a rootless Podman Quadlet unit)
- A **fresh VM where k3s is not installed yet**. On your existing cluster, use the migration procedure above instead.

> **Warning: fresh VM only.** If k3s already runs on this host, the config below switches it to an empty MariaDB datastore: every workload seems to vanish, and the old config.yaml is overwritten. The first block below refuses to run where k3s is installed.

### Option A: Quick lab with local MariaDB container

MariaDB runs as a **rootless Podman Quadlet** unit owned by your normal user: systemd starts it at boot, restarts it if it fails, and keeps its data in a named Podman volume. The image is the current MariaDB LTS release, pinned to its major.minor version.

```mermaid
flowchart LR
    subgraph VM["Lab VM"]
        subgraph USER["systemd --user (rootless Podman)"]
            DB["mariadb-k3s.container<br/>mariadb:12.3"]
            VOL[("mariadb-k3s.volume<br/>named volume")]
            DB --- VOL
        end
        K3S["k3s server<br/>(system service, root)"]
        K3S -->|"mysql://k3s@tcp(127.0.0.1:3306)/k3s"| DB
    end
```

> **Lab exception: port 3306 is published on the host.** A database normally stays private inside a pod with its app. Here k3s runs directly on the host as a system service, not in a pod, so it can only reach MariaDB through a published port. The unit publishes it on **127.0.0.1 only**, so nothing outside this VM can connect. For a real multi-server setup, run the database on its own host (or use a managed one) and open 3306 in firewalld **only** to the server IPs, for example `sudo firewall-cmd --permanent --zone=public --add-rich-rule='rule family="ipv4" source address="SERVER_IP/32" port port="3306" protocol="tcp" accept'`.

Run these blocks as your **normal user**, logged in directly over SSH (not through `sudo su` or `su -`: `systemctl --user` needs your own login session).

**Step A1: install the tools and let your user services run at boot.**

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this lab is for a fresh VM only"; exit 1; }
sudo dnf install -y podman mariadb openssl
# Start your user's systemd instance at boot, even when you are not logged in
sudo loginctl enable-linger "$USER"
loginctl show-user "$USER" --property=Linger   # expect: Linger=yes
)
```

**Step A2: create the secrets and the Quadlet units, then start MariaDB.** The k3s user's password is saved to `~/.mariadb-k3s.pass` (mode 600), because k3s needs it in its config file; the root password goes only into a Podman secret. A re-run reuses both, so they keep matching the data in the volume.

> **Ran this step before 2026-12-07 and get `Access denied`?** An older version of this block saved the password with a trailing newline, and a re-run reuses that file, secret and volume. Run the MariaDB part of [Remove the lab](#option-a-quick-lab-with-local-mariadb-container) (the second block: it removes the units, volume, secrets and password file, but not k3s), then run this step again.

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this lab is for a fresh VM only"; exit 1; }
set -euo pipefail

# 1. Passwords as Podman secrets (not in the unit files, not on the command line)
# tr -d '\n': a secret keeps a trailing newline, but $(cat ...) below strips it,
# so the password would not match
[ -s ~/.mariadb-k3s.pass ] || ( umask 077; openssl rand -hex 16 | tr -d '\n' > ~/.mariadb-k3s.pass )
podman secret exists mariadb-k3s-pass || podman secret create mariadb-k3s-pass ~/.mariadb-k3s.pass
podman secret exists mariadb-k3s-root || openssl rand -hex 16 | tr -d '\n' | podman secret create mariadb-k3s-root -

# 2. Quadlet units (rootless, under your home directory)
mkdir -p ~/.config/containers/systemd
cat > ~/.config/containers/systemd/mariadb-k3s.volume <<'EOF'
[Volume]
VolumeName=mariadb-k3s-data
EOF
cat > ~/.config/containers/systemd/mariadb-k3s.container <<'EOF'
[Unit]
Description=MariaDB datastore for the k3s external-datastore lab

[Container]
ContainerName=mariadb-k3s
Image=docker.io/library/mariadb:12.3
Volume=mariadb-k3s.volume:/var/lib/mysql
Environment=MARIADB_DATABASE=k3s
Environment=MARIADB_USER=k3s
Secret=mariadb-k3s-pass,type=env,target=MARIADB_PASSWORD
Secret=mariadb-k3s-root,type=env,target=MARIADB_ROOT_PASSWORD
# Lab exception: k3s runs on the host, so publish to loopback only
PublishPort=127.0.0.1:3306:3306
HealthCmd=healthcheck.sh --connect --innodb_initialized
HealthInterval=10s
HealthStartPeriod=60s
# "systemctl --user start" returns only once MariaDB is healthy
Notify=healthy

[Service]
Restart=on-failure
# the first start pulls the image and initialises the data directory
TimeoutStartSec=600

[Install]
WantedBy=default.target
EOF

# 3. Generate the services and start MariaDB
systemctl --user daemon-reload
systemctl --user start mariadb-k3s.service
systemctl --user is-active mariadb-k3s.service

# 4. Verify connectivity as the k3s user (expected: 1)
mysql -h 127.0.0.1 -u k3s -p"$(cat ~/.mariadb-k3s.pass)" k3s -e "SELECT 1"
)
```

Quadlet units are started at boot through their `[Install]` section: there is no `systemctl --user enable` step (the unit is generated, so `enable` would fail).

**Step A3: install k3s on this fresh VM, pointed at MariaDB.**

```bash
(
[ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: this lab is for a fresh VM only"; exit 1; }
# A file holding only "selinux: true" (from the quickstart) is fine: it is kept below.
if [ -e /etc/rancher/k3s/config.yaml ] && [ "$(sudo cat /etc/rancher/k3s/config.yaml)" != "selinux: true" ]; then
  echo "/etc/rancher/k3s/config.yaml exists: not overwriting it"; exit 1
fi
SELINUX_LINE=""
if command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; then SELINUX_LINE="selinux: true"; fi
set -euo pipefail
systemctl --user is-active --quiet mariadb-k3s.service || { echo "MariaDB is not running: do Step A2 first"; exit 1; }
DB_PASS="$(cat ~/.mariadb-k3s.pass)"

# Configure k3s to use MariaDB (unquoted EOF so $DB_PASS is expanded; mode 600)
sudo mkdir -p /etc/rancher/k3s
sudo install -m 600 /dev/null /etc/rancher/k3s/config.yaml
sudo tee /etc/rancher/k3s/config.yaml > /dev/null <<EOF
datastore-endpoint: "mysql://k3s:${DB_PASS}@tcp(127.0.0.1:3306)/k3s"
${SELINUX_LINE}
EOF

# Install k3s (reads config.yaml)
curl -sfL https://get.k3s.io | sh -
)
```

Verify that the cluster uses the database:

```bash
# Wait for the node to register, then to be Ready
timeout 180 sh -c 'until sudo /usr/local/bin/k3s kubectl get nodes --no-headers 2>/dev/null | grep -q .; do sleep 2; done'
sudo /usr/local/bin/k3s kubectl wait --for=condition=Ready node --all --timeout=180s
sudo /usr/local/bin/k3s kubectl get nodes   # ROLES: control-plane
mysql -h 127.0.0.1 -u k3s -p"$(cat ~/.mariadb-k3s.pass)" k3s -e "SELECT COUNT(*) AS row_count FROM kine;"
# row_count should be > 100 (all the default k3s API objects)
```

> **After a reboot:** your user's systemd instance (thanks to linger) starts MariaDB, and the k3s system service starts on its own. If k3s comes up before MariaDB is ready, it fails to reach the datastore and systemd restarts it every few seconds until MariaDB answers, so give it a minute. Check both with `systemctl --user status mariadb-k3s` and `systemctl status k3s`.

**Remove the lab.** Warning: the first block **uninstalls k3s and deletes the cluster** on this VM; run it only on the lab VM, when you are done.

```bash
(
# Proceed only on the lab VM: k3s points at the local MariaDB from Step A3
sudo grep -qF '@tcp(127.0.0.1:3306)/k3s"' /etc/rancher/k3s/config.yaml 2>/dev/null \
  && [ -e ~/.config/containers/systemd/mariadb-k3s.container ] \
  || { echo "Not the external-datastore lab VM: nothing removed"; exit 0; }
sudo /usr/local/bin/k3s-uninstall.sh
)
```

Then remove MariaDB, its data and its secrets (this deletes the lab database for good):

```bash
systemctl --user stop mariadb-k3s.service 2>/dev/null || true
rm -f ~/.config/containers/systemd/mariadb-k3s.container ~/.config/containers/systemd/mariadb-k3s.volume
systemctl --user daemon-reload
systemctl --user reset-failed 2>/dev/null || true
podman volume rm -f mariadb-k3s-data
podman secret rm --ignore mariadb-k3s-pass mariadb-k3s-root
podman image rm --ignore docker.io/library/mariadb:12.3
rm -f ~/.mariadb-k3s.pass
# Optional, if no other user service needs to run at boot:
# sudo loginctl disable-linger "$USER"
```

### Option B: Inspect the kine table

```bash
# See what Kubernetes objects look like in the database
mysql -h 127.0.0.1 -u k3s -p"$(cat ~/.mariadb-k3s.pass)" k3s -e "
SELECT name, LENGTH(value) as size_bytes
FROM kine
WHERE name LIKE '/registry/pods/%'
LIMIT 10;
"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — High Availability with an External DB](https://docs.k3s.io/datastore/ha)
- [kine (etcd-shim datastore)](https://github.com/k3s-io/kine)
- [k3s — Datastore Endpoint Format](https://docs.k3s.io/datastore#datastore-endpoint-format-and-functionality)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

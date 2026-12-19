# Install Rancher on k3s (Helm)
> Module 18 · Lesson 02 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

> **Optional module: it needs extra hardware. Do not install Rancher on the 4 GB course VM.**
> Upstream sizes the Rancher v2.16 server on K3s at **4 vCPUs and 16 GB RAM per node** as its
> smallest tier, with three nodes for production
> ([Rancher installation requirements](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-requirements)).
> To run the labs you need:
> - a separate **management VM** (Rocky/RHEL 10) with at least 4 vCPUs, 16 GB RAM and an SSD, for Rancher
>   ([Lesson 02](02_install_rancher_on_k3s.md#set-up-the-management-vm)), and
> - for Lessons 03 and 04, a second, small **downstream VM** running its own single-node k3s
>   (k3s server minimum: 2 cores, 2 GB RAM;
>   [Lesson 03](03_import_existing_clusters.md#set-up-the-downstream-vm)). Lessons 03 and 04
>   **cannot** be done with one cluster: Rancher must not import the cluster it runs on.
>
> **If you skip the labs**, you miss hands-on time with the Rancher UI, importing a cluster and
> Fleet multi-cluster GitOps. Lesson 01 and the explanations in Lessons 02-04 still make sense
> without any VM. **Nothing later depends on this module:** Module 19 uses Flux
> ([Module 11](../11_gitops/02_flux_install_and_setup.md)), not Rancher or Fleet.

## Table of Contents
- [Prerequisites](#prerequisites)
  - [Set up the management VM](#set-up-the-management-vm)
  - [Resource Sizing Quick Reference](#resource-sizing-quick-reference)
- [Choosing Rancher Version for Your k3s Cluster](#choosing-rancher-version-for-your-k3s-cluster)
  - [Determine Your k3s Version](#determine-your-k3s-version)
  - [Compatibility Table](#compatibility-table)
  - [Pinning the Version](#pinning-the-version)
- [Choose a Hostname and TLS Strategy](#choose-a-hostname-and-tls-strategy)
- [TLS Strategy Decision Tree](#tls-strategy-decision-tree)
  - [Creating a BYO Certificate Secret](#creating-a-byo-certificate-secret)
- [Install cert-manager](#install-cert-manager)
- [Install Rancher with Helm](#install-rancher-with-helm)
  - [1. Add the Rancher Helm Repo](#1-add-the-rancher-helm-repo)
  - [2. Create the Rancher Namespace](#2-create-the-rancher-namespace)
  - [3. Install Using Helm](#3-install-using-helm)
  - [Key Helm Values Explained](#key-helm-values-explained)
- [Install Flow Sequence](#install-flow-sequence)
- [Upgrade Path](#upgrade-path)
  - [Rancher Upgrade Steps](#rancher-upgrade-steps)
  - [Supported Upgrade Paths](#supported-upgrade-paths)
- [Verify the Installation](#verify-the-installation)
- [Post-Install Checklist](#post-install-checklist)
- [Production Considerations](#production-considerations)
  - [Replica Count and HA](#replica-count-and-ha)
  - [Persistence](#persistence)
  - [Resource Sizing for Production](#resource-sizing-for-production)
  - [Backup](#backup)
- [Lab Scripts](#lab-scripts)
  - [`install-rancher.sh`](#install-ranchersh)
  - [`uninstall-rancher.sh`](#uninstall-ranchersh)
- [Uninstall](#uninstall)
- [Common Issues](#common-issues)
- [Further Reading](#further-reading)

---

## Prerequisites

Before installing Rancher, confirm these components are in place:

- **k3s cluster** — a working single-node or multi-node k3s cluster with `kubectl` access (Module 02)
- **Ingress controller** — k3s includes Traefik by default; confirm it is running: `kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik`
- **Helm** — Helm 4 (the course pins 4.3.2; Helm 3.22.x also works) installed on the node (Module 08)
- **DNS name** — either a real DNS record pointing to your node's IP, or a wildcard DNS service like `sslip.io` for local labs
- **kubectl context** — your `~/.kube/config` must be pointing at the intended management cluster

Recommended: install Rancher on a **dedicated management cluster** separate from production workloads. This keeps the Rancher blast radius isolated and simplifies version management.

> **Use a separate management VM, not the 4 GB course VM.** The upstream Rancher v2.16
> [installation requirements](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-requirements) list **4 vCPUs and 16 GB RAM per node** as the
> smallest K3s tier ("Small"), and three nodes for production. Upstream gives no smaller lab
> minimum. On the course VM, which already runs kube-prometheus-stack, Flux, Velero and
> cert-manager, Rancher, `rancher-webhook` and Fleet cause OOMKilled or evicted pods, or a node that
> stops responding. If you installed Rancher there anyway, remove it with
> [`uninstall-rancher.sh`](labs/uninstall-rancher.sh) (see [Uninstall](#uninstall)) before
> Module 19, **without** `--remove-cert-manager`: Modules 10 and 16 use cert-manager and the
> `lab-ca` ClusterIssuer from Module 07.

### Set up the management VM

Every command in Lessons 02-04 runs on this VM unless a step says otherwise.

- **Size:** at least 4 vCPUs and 16 GB RAM (upstream minimum), SSD disk. Upstream gives no disk
  figure; 40 GB is a practical lab size, not an upstream number.
- **OS:** Rocky/RHEL 10 with firewalld, like the course VM.
- **Kubernetes version:** Rancher 2.16 supports Kubernetes 1.35-1.37, and its Helm chart refuses
  1.38 or newer (`kubeVersion: < 1.38.0-0`). Pin k3s instead of taking the latest release.

Open the ports and install k3s (run ON THE MANAGEMENT VM):

```bash
# API server, plus HTTP/HTTPS for the Rancher ingress (browser and downstream agents use 443)
sudo firewall-cmd --permanent --add-port=6443/tcp
sudo firewall-cmd --permanent --add-service=http --add-service=https
# Pod and Service networks, as in Module 02
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --reload

# k3s pinned to a version Rancher 2.16 supports (the course version)
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -
```

Then set up `kubectl` as in Module 02,
[Configure kubectl Access, Option C](../02_installation/01_single_node_quickstart.md#configure-kubectl-access),
and install Helm as in [Module 08](../08_helm/01_helm_basics.md#installing-helm). Check:

```bash
kubectl get nodes          # one node, Ready, VERSION v1.37.3+k3s1
helm version --short
free -h                    # expect about 15 GB total
```

### Resource Sizing Quick Reference

Upstream K3s figures for Rancher v2.16 (per node of the management cluster; SSD disks recommended):

| Deployment size | Max clusters | Max nodes | vCPUs per node | RAM per node |
|-----------------|-------------|-----------|----------------|--------------|
| Small | 150 | 1,500 | 4 | 16 GB |
| Medium | 300 | 3,000 | 8 | 32 GB |
| Large | 500 | 5,000 | 16 | 64 GB |

Source: [Rancher installation requirements](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-requirements). For the single-node management VM, use `replicas=1`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Choosing Rancher Version for Your k3s Cluster

This step is often skipped and causes pain later. Rancher certifies compatibility with specific Kubernetes minor versions. Before running `helm upgrade --install`, determine which Rancher version is compatible with the k3s version you are running.

### Determine Your k3s Version

```bash
k3s --version
# Example output: k3s version v1.37.3+k3s1 (abc12345)
# Kubernetes minor version: 1.37
```

### Compatibility Table

| Rancher Version | Min k8s | Max k8s | Recommended For |
|-----------------|---------|---------|-----------------|
| 2.13.x | see SUSE matrix | see SUSE matrix | Maintained older line; plan an upgrade |
| 2.14.x | see SUSE matrix | see SUSE matrix | Maintained older line |
| 2.15.x | see SUSE matrix | see SUSE matrix | Previous release (2.15.4) |
| 2.16.x | 1.35 | 1.37 | Current (2.16.0); dropped k8s 1.34 |

### Pinning the Version

Always pin the Helm chart version explicitly. Never rely on "latest stable" in production:

```bash
# List available versions
helm search repo rancher-stable/rancher --versions | head -20

# Install a pinned version
helm upgrade --install rancher rancher-stable/rancher \
  --namespace cattle-system \
  --version 2.16.0 \
  ...
```

The SUSE support matrix URL is `https://www.suse.com/suse-rancher/support-matrix/`. Consult it before every Rancher upgrade.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Choose a Hostname and TLS Strategy

Rancher **requires HTTPS**. There is no HTTP-only mode. The hostname you choose must:

1. Resolve to your k3s node's IP (or load balancer IP) from your browser
2. Resolve to the same IP from inside downstream cluster nodes (agent egress)
3. Be stable — changing the Rancher hostname after import is complex and error-prone

Three TLS strategies are available via the `ingress.tls.source` Helm value:

| Strategy | `tls.source` value | Requirements | Best For |
|----------|-------------------|--------------|---------|
| Rancher self-signed | `rancher` | cert-manager | Local labs, internal-only |
| Let's Encrypt | `letsEncrypt` | cert-manager + public DNS + port 80 open | Internet-accessible deployments |
| Bring Your Own | `secret` | Pre-created `tls-rancher-ingress` Secret in `cattle-system` | Enterprise CA, wildcard certs |

For local testing without public DNS, use `rancher.<node-ip>.sslip.io`. The `sslip.io` service resolves any hostname of the form `anything.<ip>.sslip.io` back to that IP with zero DNS configuration.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## TLS Strategy Decision Tree

```mermaid
flowchart TD
  START(["Start: TLS Strategy"])
  START --> PD{"Public DNS record<br/>available?"}
  PD -->|"Yes"| LE{"Port 80 open<br/>for ACME HTTP-01?"}
  PD -->|"No"| INT{"Internal / lab<br/>environment?"}

  LE -->|"Yes"| LETSENCRYPT["Use letsEncrypt<br/>ingress.tls.source=letsEncrypt<br/>Requires cert-manager"]
  LE -->|"No"| DNS01["Use DNS-01 challenge<br/>or BYO cert"]

  INT -->|"Yes — local lab"| SELF["Use rancher self-signed<br/>ingress.tls.source=rancher<br/>Requires cert-manager<br/>Use sslip.io hostname"]
  INT -->|"Enterprise internal"| ERCA{"Enterprise CA<br/>available?"}

  ERCA -->|"Yes"| SECRET["Use BYO cert (secret)<br/>ingress.tls.source=secret<br/>Create tls-rancher-ingress Secret<br/>Set privateCA=true"]
  ERCA -->|"No"| SELF

  DNS01 --> SECRET
```

### Creating a BYO Certificate Secret

If you are using `ingress.tls.source=secret`, create the Secret before running Helm:

```bash
# Idempotent: does not fail if the namespace already exists
kubectl create namespace cattle-system --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret tls tls-rancher-ingress \
  --cert=/path/to/tls.crt \
  --key=/path/to/tls.key \
  -n cattle-system
```

If your certificate was issued by a private CA, also create the CA bundle secret:

```bash
kubectl create secret generic tls-ca \
  --from-file=cacerts.pem=/path/to/ca-chain.pem \
  -n cattle-system
```

And add `--set privateCA=true` to your Helm command.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Install cert-manager

cert-manager is required for both `rancher` (self-signed) and `letsEncrypt` TLS modes. It manages the Certificate CRDs that Rancher's ingress relies on. Skip this section only if you are using `ingress.tls.source=secret`.

> **Already installed in Module 07?** Then skip the install block and go straight to the
> `rollout status` checks below. Installing the Helm chart over a cert-manager that was applied
> with `kubectl apply -f cert-manager.yaml` fails on resource ownership (and the reverse breaks the
> Helm release). Check first: `kubectl get deploy -n cert-manager` and `helm list -n cert-manager`.

```bash
# Only if cert-manager is NOT installed yet
# Add the Jetstack Helm repo
helm repo add jetstack https://charts.jetstack.io
helm repo update

# Install cert-manager with CRDs (skipped automatically if a cert-manager Deployment exists)
kubectl get deploy cert-manager -n cert-manager >/dev/null 2>&1 && echo "cert-manager already installed: skipping" || \
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --version v1.21.3 \
  --set crds.enabled=true

```

```bash
# Verify cert-manager is running
kubectl get pods -n cert-manager
# Expected: cert-manager, cert-manager-cainjector, cert-manager-webhook all Running
```

Wait for all three cert-manager pods to reach `Running` before proceeding. The webhook pod must be healthy before Rancher install; if the webhook is unavailable, cert-manager CRD admission will fail.

```bash
kubectl rollout status deployment/cert-manager -n cert-manager --timeout=180s
kubectl rollout status deployment/cert-manager-cainjector -n cert-manager --timeout=180s
kubectl rollout status deployment/cert-manager-webhook -n cert-manager --timeout=180s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Install Rancher with Helm

### 1. Add the Rancher Helm Repo

```bash
helm repo add rancher-stable https://releases.rancher.com/server-charts/stable
helm repo update
```

The `rancher-stable` channel receives thoroughly tested releases. The `rancher-latest` channel has newer releases but with less soak time. Use `rancher-stable` for production and lab work unless you specifically need a feature in latest.

### 2. Create the Rancher Namespace

```bash
# Idempotent: does not fail if the namespace already exists (for example from the BYO step)
kubectl create namespace cattle-system --dry-run=client -o yaml | kubectl apply -f -
```

### 3. Install Using Helm

Set the bootstrap password in your shell first instead of hard-coding a well-known default (the lab script reads `RANCHER_BOOTSTRAP_PASSWORD`, or generates a random one and prints it once):

```bash
export RANCHER_BOOTSTRAP_PASSWORD="$(openssl rand -base64 18)"
echo "Bootstrap password: $RANCHER_BOOTSTRAP_PASSWORD"   # save it; Rancher forces a change at first login
```

> **Helm 4:** these commands work unchanged with Helm 4.3.2. Helm 3.22.x is still patched if you have not migrated.

Choose ONE of the options below.

**Option A — Rancher self-signed TLS (lab/internal):**

```bash
# Hostname from this node's first IP (sslip.io resolves rancher.<ip>.sslip.io to <ip>)
NODE_IP=$(hostname -I | awk '{print $1}')
RANCHER_HOST="rancher.${NODE_IP}.sslip.io"
echo "Rancher hostname: $RANCHER_HOST"
helm upgrade --install rancher rancher-stable/rancher \
  --namespace cattle-system \
  --version 2.16.0 \
  --set hostname="$RANCHER_HOST" \
  --set bootstrapPassword="$RANCHER_BOOTSTRAP_PASSWORD" \
  --set replicas=1 \
  --set ingress.tls.source=rancher
```

**Option B — Let's Encrypt (public DNS; set a real domain and address you control).** The block is guarded: pasted as is, it does nothing. Run over Option A, it would re-point the running Rancher to the new hostname.

```bash
( LE_HOST="REPLACE_ME"    # e.g. rancher.example.com: resolves to this VM, port 80 open
  LE_EMAIL="REPLACE_ME"   # your email for Let's Encrypt
  [ "$LE_HOST" != REPLACE_ME ] && [ "$LE_EMAIL" != REPLACE_ME ] || { echo "Skipped: set LE_HOST and LE_EMAIL (Option B)"; exit 0; }
  helm upgrade --install rancher rancher-stable/rancher \
    --namespace cattle-system \
    --version 2.16.0 \
    --set hostname="$LE_HOST" \
    --set bootstrapPassword="$RANCHER_BOOTSTRAP_PASSWORD" \
    --set replicas=3 \
    --set ingress.tls.source=letsEncrypt \
    --set letsEncrypt.email="$LE_EMAIL" \
    --set letsEncrypt.environment=production \
    --set letsEncrypt.ingress.class=traefik )
```

**Option C — BYO Certificate (set the name on your certificate).** Guarded like Option B. It needs the `tls-rancher-ingress` Secret (and `tls-ca` for a private CA) in `cattle-system` first; the block stops if the Secret is missing. It sets `privateCA=true` only when the `tls-ca` Secret exists; a certificate from a public CA needs no `tls-ca`.

```bash
( BYO_HOST="REPLACE_ME"   # the name on your certificate, e.g. rancher.example.com
  [ "$BYO_HOST" != REPLACE_ME ] || { echo "Skipped: set BYO_HOST (Option C)"; exit 0; }
  kubectl -n cattle-system get secret tls-rancher-ingress >/dev/null 2>&1 \
    || { echo "Skipped: create the tls-rancher-ingress Secret in cattle-system first"; exit 0; }
  helm upgrade --install rancher rancher-stable/rancher \
    --namespace cattle-system \
    --version 2.16.0 \
    --set hostname="$BYO_HOST" \
    --set bootstrapPassword="$RANCHER_BOOTSTRAP_PASSWORD" \
    --set replicas=3 \
    --set ingress.tls.source=secret \
    $(kubectl -n cattle-system get secret tls-ca >/dev/null 2>&1 && echo --set privateCA=true) )
```

### Key Helm Values Explained

| Value | Default | Description |
|-------|---------|-------------|
| `hostname` | *(required)* | FQDN for Rancher ingress; must resolve to your ingress IP |
| `bootstrapPassword` | *(empty)* | First-login password; if unset, Rancher generates a random one in the `bootstrap-secret` Secret. Rancher forces a change after use |
| `replicas` | `3` | Number of Rancher server pods; use `1` for labs |
| `ingress.tls.source` | `rancher` | TLS certificate source |
| `privateCA` | `false` | Set `true` if using a private/enterprise CA |
| `auditLog.enabled` | `false` | Turn on the API audit log |
| `auditLog.level` | `0` | Audit log detail when enabled (0=metadata only, 1-3=more detail) |
| `resources` | `{}` | Requests and limits for the Rancher pods (none set by default) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Install Flow Sequence

The following sequence diagram shows what happens between `helm upgrade --install` and a successful first login:

```mermaid
sequenceDiagram
  participant Op as "Operator (helm)"
  participant K as "k3s API Server"
  participant CM as "cert-manager"
  participant R as "Rancher Pods"
  participant T as "Traefik Ingress"
  participant Br as "Browser"

  Op->>K: helm upgrade --install rancher
  K->>K: Create cattle-system namespace
  K->>K: Apply Rancher Deployment, Service, Ingress
  K->>CM: Ingress annotation triggers Certificate request
  CM->>CM: Issue self-signed cert (or ACME challenge)
  CM->>K: Store cert in tls-rancher-ingress Secret
  K->>R: Schedule Rancher pods (image pull ~1-2 min)
  R->>R: Initialize state in the cluster datastore
  R->>K: Register Rancher CRDs
  R->>K: Start Fleet controllers
  R-->>K: Readiness probe passes
  K->>T: Ingress becomes active with TLS cert
  Br->>T: HTTPS GET https://rancher.hostname
  T->>R: Proxy to Rancher pod
  R-->>Br: Serve login page
```

Key timing notes:
- **cert-manager certificate issuance** typically takes 10–30 seconds for self-signed and 60–120 seconds for Let's Encrypt (HTTP-01 challenge)
- **Rancher image pull** can take 2–5 minutes on a slow connection (~1 GB image)
- **CRD registration** happens once on first start; subsequent restarts are faster
- **Total time from `helm install` to first login** is typically 3–8 minutes on a well-resourced lab cluster

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Upgrade Path

When upgrading Rancher (to access new features or security patches) and k3s together, the upgrade order is critical.

```mermaid
graph LR
  subgraph "Step 1: Upgrade Rancher"
    R1["Current Rancher<br/>(e.g. 2.15.4)"] -->|"helm upgrade"| R2["New Rancher<br/>(e.g. 2.16.0)"]
    R2 --> RV["Verify: all pods Running<br/>all downstream clusters Active"]
  end

  subgraph "Step 2: Upgrade k3s Clusters"
    RV --> K1["Upgrade management<br/>cluster k3s version"]
    K1 --> K2["Upgrade downstream<br/>clusters one at a time"]
    K2 --> KV["Verify: nodes Ready<br/>Rancher UI cluster Active"]
  end
```

### Rancher Upgrade Steps

```bash
# 1. Update the Helm repo
helm repo update

# 2. Check what version you currently have
helm list -n cattle-system

# 3. Upgrade to new version
helm upgrade rancher rancher-stable/rancher \
  --namespace cattle-system \
  --version 2.16.0 \
  --reuse-values

# 4. Watch rollout
kubectl -n cattle-system rollout status deploy/rancher --timeout=600s
```

The `--reuse-values` flag preserves your existing hostname, TLS source, and other values from the previous install. Always verify the result in the Rancher UI after upgrade before touching downstream clusters.

### Supported Upgrade Paths

Rancher supports upgrading **one minor version at a time** for the Rancher version itself. For example:

- 2.15.x → 2.16.x: Supported
- 2.14.x → 2.16.x (skipping 2.15): **Not supported** — upgrade to 2.15.x first

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Verify the Installation

After Helm returns, verify that all components are healthy:

```bash
# Wait for Rancher deployment to be fully rolled out
kubectl -n cattle-system rollout status deploy/rancher --timeout=600s

# Check all pods in cattle-system
kubectl -n cattle-system get pods
# Expected: rancher-<hash> pods all Running and Ready

# Check the Ingress has an address
kubectl -n cattle-system get ingress
# Expected: rancher ingress shows ADDRESS field populated

# Check the TLS certificate was issued
kubectl -n cattle-system get certificate
# Expected: tls-rancher-ingress Certificate with READY=True

# Check Fleet controllers are running
kubectl -n cattle-fleet-system get pods
# Expected: fleet-controller, fleet-webhook pods Running
```

Then browse to `https://<hostname>` and log in as `admin` with your bootstrap password. Rancher will immediately prompt you to change the password.

On first login, Rancher will also ask you to confirm the Server URL. Accept the default (which reflects your hostname) unless you need to change it. **This URL is baked into the registration manifests for downstream clusters** — changing it later requires re-importing all downstream clusters.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Post-Install Checklist

Run through these eight steps after every new Rancher installation:

1. **Change the bootstrap password** — Log in at `https://<hostname>` and set a strong admin password. The bootstrap password is visible in Helm values; rotate it immediately.

2. **Confirm server URL** — In Rancher UI → Global Settings → `server-url`. Must match the hostname you configured. Downstream agents use this URL; it must be resolvable from downstream cluster nodes.

3. **Verify TLS certificate** — Check the padlock in your browser. For self-signed certs, accept the warning only if the CA is known. For Let's Encrypt, the cert should be valid with no warnings.

4. **Check Fleet controllers** — `kubectl -n cattle-fleet-system get pods`. All Fleet controller pods must be Running before you import clusters.

5. **Set up authentication** — Navigate to Users & Authentication → Auth Provider. Configure LDAP, OIDC, or GitHub SSO if required. Do not rely solely on the local `admin` account in production.

6. **Configure audit logging** — Audit logging is a Helm value, not a UI setting: set `auditLog.enabled=true` and `auditLog.level=1` (or 2) with `helm upgrade --reuse-values`. By default the log goes to a sidecar container (`rancher-audit-log`) in the Rancher pods; capture it with your log aggregation system.

7. **Review resource limits** — `kubectl -n cattle-system top pods`. For production, add resource limits/requests to the Helm values to prevent Rancher pods from starving other workloads on the management cluster.

8. **Test proxy access to local cluster** — In the Rancher UI, navigate to the `local` cluster → Workloads. If this view is blank or errors, the cattle-system agent inside the management cluster has a problem — investigate before importing downstream clusters.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Production Considerations

### Replica Count and HA

Use `replicas: 3` for production deployments. This requires a multi-node management cluster where pods can be spread across nodes. Combine with a PodDisruptionBudget:

```yaml
# Add to your Helm values or apply separately
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: rancher-pdb
  namespace: cattle-system
spec:
  minAvailable: 2
  selector:
    matchLabels:
      app: rancher
```

### Persistence

Rancher running on k3s stores its state as Kubernetes objects in the **management cluster's datastore** (k3s's kine/SQLite or embedded etcd) — it does **not** run its own SQLite database on a dedicated PVC. In production, protect that state with regular k3s datastore backups (etcd snapshots or the SQLite backup from Module 13) **and** the Rancher Backup Operator. Losing the datastore without a backup requires a full Rancher reinstall and re-import of all clusters.

### Resource Sizing for Production

| Component | CPU Request | CPU Limit | Memory Request | Memory Limit |
|-----------|-------------|-----------|----------------|--------------|
| `rancher` (each pod) | 250m | 2000m | 512Mi | 4Gi |
| `cert-manager` | 10m | 200m | 64Mi | 256Mi |
| `fleet-controller` | 100m | 1000m | 128Mi | 1Gi |
| `fleet-agent` (downstream) | 50m | 500m | 64Mi | 512Mi |

### Backup

Install the Rancher Backup Operator and configure automated backups to S3 or a local PVC:

```bash
# rancher-backup lives in the rancher-charts repo, not in rancher-stable
helm repo add rancher-charts https://charts.rancher.io
helm repo update

# Install the CRD chart first, then the operator
helm upgrade --install rancher-backup-crd rancher-charts/rancher-backup-crd \
  --namespace cattle-resources-system \
  --create-namespace
helm upgrade --install rancher-backup rancher-charts/rancher-backup \
  --namespace cattle-resources-system
```

Configure a Backup CRD to snapshot Rancher's state daily. Without backups, a management cluster failure means losing all cluster registrations, Projects, and role assignments.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab Scripts

Both scripts live in `18_rancher/labs/` and are executable. Every mutating step is wrapped in a `run()` helper, meaning `--dry-run` prints the full command without executing it — making it safe to rehearse on any live cluster.

---

### `install-rancher.sh`

A single script that drives the entire install flow from preflight through to a printed post-install summary, with no manual steps required for a standard lab setup.

#### Preflight Checks

The script runs seven checks plus a Kubernetes version check (Rancher 2.16 supports k8s 1.35–1.37; an unsupported version is flagged before anything is installed) and a resource check (a warning when the node has fewer than 4 vCPUs or about 16 GB RAM, the upstream minimum) before touching anything on the cluster:

| # | Check | Pass | Fail |
|---|-------|------|------|
| 1 | Root / sudo | `✔ Root: OK` | Hard fail |
| 2 | k3s service active | `✔ k3s service: active` | Hard fail |
| 3 | At least one Ready node | `✔ Ready nodes: N` | Hard fail |
| 4 | kubectl binary | `✔ kubectl: vX.Y.Z` | Hard fail |
| 5 | helm binary | `✔ helm: vX.Y.Z` | Hard fail |
| 6 | Traefik pods running | `✔ Traefik: N pods` | Warning only |
| 7 | cattle-system exists | `✔ Namespace: not present` | Warning only |

For `--tls letsencrypt` an eighth check verifies DNS resolution for the hostname.

#### cert-manager Handling

The script detects whether cert-manager is already installed and reacts accordingly — no manual cert-manager install is needed for a clean cluster. If already running, the install step is skipped. If missing, it installs cert-manager with `--set crds.enabled=true` (cert-manager v1.21.3) and waits for rollout.

#### Flag Reference

| Flag | Default | Description |
|------|---------|-------------|
| `--hostname <host>` | `rancher.<node-ip>.sslip.io` | Hostname for Rancher ingress |
| `--tls <rancher\|letsencrypt\|secret>` | `rancher` | TLS certificate source |
| `--le-email <email>` | *(none)* | Let's Encrypt email; required for `letsencrypt` mode |
| env `RANCHER_BOOTSTRAP_PASSWORD` | generated and printed once | First-login bootstrap password (min. 12 chars). Passed via a private temp values file, never on the command line; there is no `--bootstrap-password` flag and no `changeme` default |
| `--replicas <n>` | `1` | Rancher pod replica count |
| `--rancher-version <ver>` | `2.16.0` | Pin Helm chart version |
| `--cert-manager-version <ver>` | `v1.21.3` | cert-manager chart version |
| `--skip-k8s-check` | off | Do not enforce Rancher 2.16's Kubernetes range (1.35–1.37) |
| `--skip-cert-manager` | off | Skip cert-manager detection and install |
| `--dry-run` | off | Print commands; do not execute |
| `--force` | off | Skip all confirmation prompts |

#### Usage Examples

The scripts run on the management VM, which does not have the course yet. Clone it there and work from the `labs/` folder:

```bash
# Get the course on this VM (skipped if it is already there), then go to the scripts
command -v git >/dev/null || sudo dnf install -y git   # Ubuntu/Debian: sudo apt-get install -y git
[ -d ~/course_k3s ] || git clone https://github.com/UncleJS/course_k3s.git ~/course_k3s
cd ~/course_k3s/18_rancher/labs
```

`sudo` drops your environment, so use `sudo -E` to pass an exported `RANCHER_BOOTSTRAP_PASSWORD` (from step 3 above) through to the script; without it, the script generates a password and prints it once.

```bash
cd ~/course_k3s/18_rancher/labs
# Dry-run first to review every command
sudo -E ./install-rancher.sh --dry-run

# Quickstart — zero config, auto-detect hostname, self-signed cert
sudo -E ./install-rancher.sh
```

The next two examples change a running install (public hostname and Let's Encrypt, or 3 replicas). They are guarded: set the values first.

```bash
# Let's Encrypt with a real public domain that resolves to this VM, port 80 open
( cd ~/course_k3s/18_rancher/labs
  LE_HOST="REPLACE_ME"    # e.g. rancher.example.com (a domain you control)
  LE_EMAIL="REPLACE_ME"   # your email for Let's Encrypt
  [ "$LE_HOST" != REPLACE_ME ] && [ "$LE_EMAIL" != REPLACE_ME ] || { echo "Skipped: set LE_HOST and LE_EMAIL"; exit 0; }
  sudo -E ./install-rancher.sh \
    --tls letsencrypt \
    --hostname "$LE_HOST" \
    --le-email "$LE_EMAIL" )

# Pin version, 3 replicas, password from the environment, skip confirmation.
# 3 replicas need a multi-node management cluster.
( cd ~/course_k3s/18_rancher/labs
  THREE_REPLICAS=REPLACE_ME   # set to yes on a 3-node management cluster
  [ "$THREE_REPLICAS" = yes ] || { echo "Skipped: set THREE_REPLICAS=yes"; exit 0; }
  export RANCHER_BOOTSTRAP_PASSWORD="${RANCHER_BOOTSTRAP_PASSWORD:-$(openssl rand -base64 18)}"
  sudo -E ./install-rancher.sh \
    --rancher-version 2.16.0 \
    --replicas 3 \
    --force )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

### `uninstall-rancher.sh`

Removes Rancher and all cluster resources created during the install. Every step is idempotent — if a resource is already gone, the step logs a warning and continues.

#### Removal Sequence

1. **Preflight** — verifies root, `kubectl` reachability, and `helm`
2. **Confirmation** — prints what will be deleted; requires `YES`
3. **Helm releases** — `helm -n cattle-system uninstall rancher`, then `rancher-webhook`, then the Rancher admission webhook configurations (they fail closed once their Service is gone)
4. **cattle-system namespace** — deletes and polls for termination (60 s timeout)
5. **Lingering namespaces** — scans for `cattle-*`, `fleet-*`, `rancher-*`, `local`
6. **Rancher CRDs** — removes Rancher's `.cattle.io` CRDs but **excludes** k3s's own `helm.cattle.io` and `k3s.cattle.io` CRDs (deleting those breaks k3s's bundled Helm controller and addons). For a complete cleanup of a cluster that hosted Rancher, use the official `rancher-cleanup` tool
7. **cert-manager** — only when `--remove-cert-manager` is passed
8. **Post-uninstall audit** — lists leftover namespaces (including Rancher project/cluster/user namespaces such as `p-xxxxx`), CRDs and webhooks, and exits non-zero if anything remains

#### Flag Reference

| Flag | Description |
|------|-------------|
| `--remove-cert-manager` | Also uninstall cert-manager release and CRDs |
| `--dry-run` | Print commands; do not execute |
| `--force` | Skip all confirmation prompts |

```bash
cd ~/course_k3s/18_rancher/labs   # see "Usage Examples" above for the clone
# Dry-run first: inspect everything that would be removed
sudo ./uninstall-rancher.sh --dry-run
```

Then the real removal. It asks for confirmation, so run it on its own:

```bash
# Standard interactive removal (keeps cert-manager)
cd ~/course_k3s/18_rancher/labs && sudo ./uninstall-rancher.sh
```

> **Never run the next block on the course VM.** `--remove-cert-manager` deletes cert-manager and
> its CRDs, which also deletes every Certificate, Issuer and ClusterIssuer, including `lab-ca`.
> Modules 10 and 16 use cert-manager and `lab-ca`. Use it only on a dedicated management VM that you are
> tearing down completely.

```bash
# Full teardown including cert-manager, no prompts (management VM only)
( REMOVE_CERT_MANAGER=REPLACE_ME   # set to yes only on a management VM you are tearing down
  [ "$REMOVE_CERT_MANAGER" = yes ] || { echo "Skipped: set REMOVE_CERT_MANAGER=yes"; exit 0; }
  cd ~/course_k3s/18_rancher/labs
  sudo ./uninstall-rancher.sh --remove-cert-manager --force )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Uninstall

> **Warning: order matters.** Rancher installs a second Helm release, `rancher-webhook`, and
> registers `rancher.cattle.io` validating and mutating webhooks with `failurePolicy: Fail`. If you
> delete `cattle-system` while those webhook configurations still exist, the API server can no
> longer reach the webhook and rejects every matching request cluster-wide: creating namespaces,
> Secrets and RBAC objects fails, which breaks Helm, cert-manager and Flux. The lab script
> [`uninstall-rancher.sh`](labs/uninstall-rancher.sh) does this in the right order and is the
> recommended path. The manual equivalent removes the webhooks **before** the namespace:

```bash
# 1. Remove both Helm releases (rancher-webhook first, then rancher)
helm -n cattle-system uninstall rancher-webhook --wait 2>/dev/null || true
helm -n cattle-system uninstall rancher --wait

# 2. Delete Rancher's admission webhook configurations (names contain rancher or cattle)
for kind in validatingwebhookconfiguration mutatingwebhookconfiguration; do
  kubectl get "$kind" -o name | grep -E 'rancher|cattle' | xargs -r kubectl delete
done

# 3. Only when no Rancher webhook is left: delete the namespace (bounded wait)
if kubectl get validatingwebhookconfiguration,mutatingwebhookconfiguration -o name | grep -E 'rancher|cattle'; then
  echo "STOP: the Rancher webhooks above still exist; do not delete cattle-system yet"
else
  kubectl delete namespace cattle-system --wait=false
  kubectl wait --for=delete namespace/cattle-system --timeout=180s
fi
```

If you installed cert-manager only for Rancher and no longer need it, remove it separately.

> **Never run this on the course VM.** Deleting the cert-manager CRDs also deletes every
> Certificate, Issuer and ClusterIssuer, including `lab-ca`. Modules 10 and 16 use cert-manager and
> `lab-ca`. Run it only on a management VM that installed cert-manager just for Rancher.

```bash
( REMOVE_CERT_MANAGER=REPLACE_ME   # set to yes only on a management VM, never on the course VM
  [ "$REMOVE_CERT_MANAGER" = yes ] || { echo "Skipped: set REMOVE_CERT_MANAGER=yes"; exit 0; }
  helm -n cert-manager uninstall cert-manager
  kubectl delete namespace cert-manager --ignore-not-found
  kubectl delete --ignore-not-found -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.crds.yaml )
```

> **Note:** `helm uninstall` leaves Rancher's CRDs and many `cattle-*` namespaces behind. Do not bulk-delete every `*.cattle.io` CRD: k3s itself uses `helm.cattle.io` and `k3s.cattle.io`. For a thorough cleanup use SUSE's [`rancher-cleanup`](https://github.com/rancher/rancher-cleanup) job.

> **Tip:** Use the [uninstall-rancher.sh](labs/uninstall-rancher.sh) lab script for a guided teardown that also cleans up lingering namespaces and CRDs.

Stuck namespaces with finalizers are the most common uninstall problem. If a namespace hangs in `Terminating`:

```bash
# Inspect why: the namespace status lists the resources and finalizers still blocking it
kubectl get namespace cattle-system -o jsonpath='{.status.conditions}'; echo
kubectl api-resources --verbs=list --namespaced -o name \
  | xargs -n 1 kubectl get --show-kind --ignore-not-found -n cattle-system
```

**Last resort, only if Rancher is fully gone:** the blocker is the `kubernetes` entry in
`spec.finalizers`, which a normal `kubectl patch` cannot clear. This skips the clean-up of whatever
is still in the namespace. Needs `jq` (`sudo dnf install -y jq`).

```bash
kubectl get namespace cattle-system -o json \
  | jq '.spec.finalizers = []' \
  | kubectl replace --raw /api/v1/namespaces/cattle-system/finalize -f -
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Issues

| Symptom | Root Cause | Fix |
|---------|-----------|-----|
| **Ingress not reachable — connection refused** | Traefik is not running or has no external IP | `kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik`; check service type and node port binding |
| **Certificate stuck in Pending state** | cert-manager webhook not ready; or ACME HTTP-01 challenge failing because port 80 is blocked | `kubectl describe certificate -n cattle-system`; check cert-manager pod logs; for Let's Encrypt verify port 80 is open and DNS resolves |
| **Rancher pods CrashLoopBackOff on startup** | Image pull failure, insufficient memory, or a missing secret/ConfigMap | `kubectl describe pod -n cattle-system -l app=rancher` → check Events; increase memory limit or fix the missing resource |
| **PodSecurity admission blocking Rancher pods** | Management cluster has a restrictive PodSecurity admission policy | Label `cattle-system` namespace with `pod-security.kubernetes.io/enforce: privileged` |
| **Downstream agents reject Rancher TLS cert — x509 error** | Rancher uses a self-signed or private CA cert not trusted by the agent's OS trust store | Set `privateCA: true` in Helm values; create `tls-ca` Secret with the CA bundle in `cattle-system` |
| **First login fails — incorrect password** | Bootstrap password was not set correctly or a previous install left state | `kubectl -n cattle-system exec deploy/rancher -c rancher -- reset-password` |
| **`helm upgrade --install` fails with "rendered manifests contain a resource already exists"** | Previous partial install left orphaned resources | `helm -n cattle-system uninstall rancher` then retry; or use `kubectl delete` to remove the conflicting resources |
| **Fleet controllers not starting** | Usually a symptom of Rancher pod not fully ready | Wait for Rancher pod readiness; check `kubectl -n cattle-fleet-system logs -l app=fleet-controller` |
| **Ingress reports TLS cert from wrong hostname** | Multiple Ingress objects exist for `cattle-system` from previous attempts | `kubectl -n cattle-system get ingress`; delete stale Ingress resources |
| **Memory OOMKilled after hours of operation** | Default memory limit too low for clusters with many resources | Increase `resources.limits.memory` in Helm values to at least `4Gi` per pod for production |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Rancher — Install/Upgrade on Kubernetes](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/install-upgrade-on-a-kubernetes-cluster)
- [Rancher — Helm Chart Options](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-references/helm-chart-options)
- [Rancher — Backups and Disaster Recovery](https://ranchermanager.docs.rancher.com/how-to-guides/new-user-guides/backup-restore-and-disaster-recovery)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

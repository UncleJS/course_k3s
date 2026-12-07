# Import Existing Clusters into Rancher
> Module 18 · Lesson 03 | [↑ Course Index](../README.md)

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
- [What Import Means](#what-import-means)
- [Import vs Provision](#import-vs-provision)
- [What the Registration Manifest Deploys](#what-the-registration-manifest-deploys)
  - [Namespace: cattle-system](#namespace-cattle-system)
  - [ServiceAccount: cattle](#serviceaccount-cattle)
  - [ClusterRole and ClusterRoleBinding](#clusterrole-and-clusterrolebinding)
  - [cattle-cluster-agent Deployment](#cattle-cluster-agent-deployment)
  - [cattle-node-agent DaemonSet](#cattle-node-agent-daemonset)
  - [cattle-credentials Secret](#cattle-credentials-secret)
- [Full Import Flow](#full-import-flow)
  - [Token Security](#token-security)
- [Agent Lifecycle](#agent-lifecycle)
  - [Understanding Each State](#understanding-each-state)
  - [Agent Reconnection Behaviour](#agent-reconnection-behaviour)
- [Network Requirements](#network-requirements)
  - [Required Egress from Downstream Cluster](#required-egress-from-downstream-cluster)
  - [No Inbound Ports Required](#no-inbound-ports-required)
  - [DNS Requirements](#dns-requirements)
  - [Proxy Configuration](#proxy-configuration)
  - [NetworkPolicy Considerations](#networkpolicy-considerations)
- [Security Model](#security-model)
  - [How Agents Authenticate](#how-agents-authenticate)
  - [CA Pinning](#ca-pinning)
  - [What Rancher CAN Do After Import](#what-rancher-can-do-after-import)
  - [What Rancher CANNOT Do After Import](#what-rancher-cannot-do-after-import)
  - [kubeconfig After Import](#kubeconfig-after-import)
- [Managing Multiple Clusters After Import](#managing-multiple-clusters-after-import)
  - [Navigating Clusters in the UI](#navigating-clusters-in-the-ui)
  - [Projects Across Clusters](#projects-across-clusters)
  - [kubectl Access Per Cluster](#kubectl-access-per-cluster)
  - [Cluster Labels for Fleet Targeting](#cluster-labels-for-fleet-targeting)
- [Troubleshooting](#troubleshooting)
  - [Agent Pod CrashLoopBackOff](#agent-pod-crashloopbackoff)
  - [TLS and CA Certificate Errors](#tls-and-ca-certificate-errors)
  - [DNS Failures](#dns-failures)
  - [NetworkPolicy Blocking Egress](#networkpolicy-blocking-egress)
  - [Cluster Stuck in Waiting State (> 10 minutes)](#cluster-stuck-in-waiting-state--10-minutes)
  - [Re-import After Removing from Rancher](#re-import-after-removing-from-rancher)
- [Lab: Step-by-Step Import Walkthrough](#lab-step-by-step-import-walkthrough)
  - [Set up the downstream VM](#set-up-the-downstream-vm)
  - [Prerequisites](#prerequisites)
  - [Step 1: Create the Import Record in Rancher](#step-1-create-the-import-record-in-rancher)
  - [Step 2: Inspect the Manifest (Optional but Recommended)](#step-2-inspect-the-manifest-optional-but-recommended)
  - [Step 3: Apply the Manifest to the Downstream Cluster](#step-3-apply-the-manifest-to-the-downstream-cluster)
  - [Step 4: Watch the Agent Start](#step-4-watch-the-agent-start)
  - [Step 5: Verify Agent Logs Show Connected](#step-5-verify-agent-logs-show-connected)
  - [Step 6: Confirm Active State in Rancher UI](#step-6-confirm-active-state-in-rancher-ui)
  - [Step 7: Test kubectl Access Through Rancher Proxy](#step-7-test-kubectl-access-through-rancher-proxy)
  - [Step 8: Verify Fleet Agent Deployed](#step-8-verify-fleet-agent-deployed)
  - [Using the Automation Script](#using-the-automation-script)
- [Further Reading](#further-reading)

---

## What Import Means

**Importing** a cluster into Rancher means placing an existing, independently-running Kubernetes cluster under Rancher's management umbrella — without changing how the cluster was installed, what CNI it uses, or what workloads are already running on it.

The word "import" can be slightly misleading. Rancher does not copy or replicate the cluster's data. Instead, it:
1. Creates a `Cluster` CRD record on the management cluster representing the downstream cluster
2. Generates a registration manifest (a set of Kubernetes YAML objects)
3. You apply that manifest to the downstream cluster
4. The downstream cluster's newly-created agent pod initiates a persistent outbound websocket connection to the Rancher server
5. Rancher "discovers" the cluster through that tunnel and begins managing it

From this point forward, Rancher can proxy `kubectl` commands, enforce RBAC, deploy workloads via Fleet, and display cluster health — all through the established tunnel. The downstream cluster continues operating independently; it does not need the Rancher management cluster to be available to serve application traffic.

Import is the correct mode for:
- Existing k3s clusters at the edge or in data centres
- Managed cloud clusters (EKS, GKE, AKS) that you want to view in a unified UI
- Clusters whose lifecycle is managed by another tool (Terraform, Cluster API)
- Any cluster where you want the non-destructive "connect without changing" approach

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Import vs Provision

It is important to understand the distinction before choosing a mode:

| Dimension | Import | Provision |
|-----------|--------|-----------|
| Cluster creation | You created the cluster externally | Rancher creates the cluster |
| Installation method | Any (k3s, RKE2, kubeadm, managed cloud) | RKE2, k3s, or cloud driver |
| Lifecycle ownership | Your tooling (k3s systemd, Terraform, etc.) | Rancher owns the full lifecycle |
| Kubernetes upgrades | You upgrade via your tooling | Rancher UI drives the upgrade |
| Node management | External | Rancher node pools |
| etcd backups | External | Rancher automates them |
| Impact of Rancher downtime | Cluster keeps running; Rancher features unavailable | Cluster keeps running; no changes possible |
| De-registration | Remove agents; cluster continues unchanged | Removing from Rancher is destructive |
| When to use | Any existing cluster you want to govern | New clusters where you want Rancher full lifecycle |

For k3s courses and edge deployments, **import is the primary mode**. You install k3s your way — automated with your configuration — then import it into Rancher for governance and GitOps.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What the Registration Manifest Deploys

When Rancher generates the registration manifest, it produces a multi-document YAML file that creates the following resources **on the downstream cluster**:

### Namespace: cattle-system

All Rancher agent resources live here. This namespace is created if it does not already exist. Never add your own workloads to `cattle-system` — it is reserved for Rancher agent components.

### ServiceAccount: cattle

A ServiceAccount in `cattle-system` used by the agents to interact with the downstream cluster's own Kubernetes API — to report resource inventory, enforce RBAC, and apply Fleet deployments.

### ClusterRole and ClusterRoleBinding

A ClusterRole granting the `cattle` ServiceAccount full `cluster-admin` access to the downstream cluster. This is necessary because Rancher agents must be able to enumerate all resources, create namespaces, apply RBAC bindings, and deploy workloads on behalf of Rancher operators.

The broad permission scope is a deliberate design choice: Rancher acts as a transparent proxy for cluster-admin operations initiated by authorised Rancher users. The agent does not initiate actions independently — it only acts on instructions from the Rancher server received through the tunnel.

### cattle-cluster-agent Deployment

The primary agent. A single-replica (by default) Deployment running the `rancher/rancher-agent` container image. This pod:
- Initiates a TLS websocket connection to the Rancher server at `https://<rancher-hostname>/v3/connect`
- Authenticates using a token stored in the `cattle-credentials-<hash>` Secret
- Maintains the tunnel and responds to Rancher API proxy requests
- Reports node and pod inventory to Rancher
- Applies Fleet BundleDeployments to the cluster

### cattle-node-agent DaemonSet

A DaemonSet running one pod per node on Rancher-provisioned clusters, for node-level operations that need local node access. It is **not deployed on imported clusters**, so you will not see it in `cattle-system` after an import.

### cattle-credentials Secret

A Secret containing the cluster registration token that the cattle-cluster-agent uses to authenticate to the Rancher server. This token is cluster-specific and is rotated periodically by Rancher. If this Secret is deleted, the agent loses its ability to authenticate and the cluster transitions to `Disconnected` state.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Full Import Flow

```mermaid
sequenceDiagram
  participant Op as "Operator"
  participant UI as "Rancher UI"
  participant RA as "Rancher API"
  participant MC as "Management Cluster etcd"
  participant DS as "Downstream kubectl"
  participant AG as "cattle-cluster-agent"
  participant WS as "Rancher WSS Endpoint"

  Op->>UI: Cluster Import Existing — enter name
  UI->>RA: POST /v3/clusters with type=import
  RA->>MC: Create Cluster CRD — state=Pending
  RA-->>UI: Return registration manifest URL
  UI-->>Op: Display kubectl apply -f manifest-url
  Op->>DS: kubectl apply -f https://rancher.host/v3/import/token.yaml
  DS->>DS: Create cattle-system namespace
  DS->>DS: Create ServiceAccount and ClusterRoleBinding
  DS->>DS: Create cattle-credentials Secret
  DS->>DS: Deploy cattle-cluster-agent
  AG->>WS: WSS connect to /v3/connect with cluster token
  WS->>RA: Authenticate token — verify cluster ID
  RA->>MC: Update Cluster state=Waiting
  AG->>RA: Report k8s version and node inventory
  RA->>MC: Update Cluster state=Active
  RA-->>UI: Cluster shows Active
  UI-->>Op: Cluster ready for use
```

### Token Security

The registration URL contains a one-time registration token in the path. This token is used only during the initial registration handshake to establish the persistent cluster credentials. The URL is single-use in a security sense — treat it as sensitive. However, the resources the manifest creates are idempotent: re-applying the same manifest to update agent images is safe.

After the initial handshake, the `cattle-credentials-*` Secret on the downstream cluster contains a long-lived cluster token. Rancher rotates this token periodically. If it is invalidated (by cluster removal or manual deletion), the agent must re-register.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Agent Lifecycle

```mermaid
flowchart TD
  PENDING["Pending<br/>(Cluster CRD created,<br/>manifest not yet applied)"]
  CONNECTING["Connecting<br/>(Agent pod started,<br/>WSS handshake in progress)"]
  WAITING["Waiting<br/>(Agent connected,<br/>Rancher applying system resources)"]
  ACTIVE["Active<br/>(Fully managed,<br/>tunnel healthy)"]
  DISCONNECTED["Disconnected<br/>(Agent lost connection,<br/>cluster running independently)"]
  ERROR["Error<br/>(Registration failed<br/>or unrecoverable state)"]

  PENDING -->|"kubectl apply manifest"| CONNECTING
  CONNECTING -->|"WSS handshake success"| WAITING
  WAITING -->|"system resources applied"| ACTIVE
  ACTIVE -->|"network interruption"| DISCONNECTED
  DISCONNECTED -->|"agent reconnects"| ACTIVE
  CONNECTING -->|"auth failure or timeout"| ERROR
  ERROR -->|"re-apply manifest"| CONNECTING
```

### Understanding Each State

**Pending** — The Cluster CRD exists in the management cluster's etcd, but no agent has connected yet. This is the state immediately after creating the import record in the UI, before you have applied the manifest to the downstream cluster.

**Connecting** — The cattle-cluster-agent pod has started and is attempting the websocket handshake with the Rancher server. The TLS certificate is being validated (CA pinning), and the cluster token is being verified. This state typically lasts 10–30 seconds.

**Waiting** — The websocket connection is established. Rancher is now applying system resources to the downstream cluster: creating the `fleet-agent` Deployment, applying Project defaults, and registering the cluster's node inventory. This state typically lasts 30–90 seconds.

**Active** — The cluster is fully managed. The websocket tunnel is healthy, Fleet is deployed, and the cluster appears in the Rancher UI ready for use. This is the desired steady state.

**Disconnected** — The websocket connection dropped. The downstream cluster continues running all its workloads normally. The agent keeps retrying the connection with a backoff — it will automatically re-establish the tunnel once the network issue resolves. No operator intervention is needed for transient disconnections.

**Error** — The registration failed in a way that requires operator intervention (expired token, mismatched CA, etc.). Re-apply a fresh registration manifest to recover.

### Agent Reconnection Behaviour

If the websocket drops (network blip, Rancher pod restart, downstream cluster node restart), the cattle-cluster-agent automatically retries with exponential backoff:
- The retry interval grows with repeated failures up to a maximum (the exact timings are not documented and vary by version).

The cluster transitions `Active → Disconnected` after the first missed heartbeat. It transitions back to `Active` as soon as the tunnel is re-established. No data loss occurs during disconnection.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Network Requirements

```mermaid
graph LR
  subgraph "Downstream Cluster"
    AG["cattle-cluster-agent<br/>(Deployment)"]
    FA["fleet-agent<br/>(Deployment)"]
    PODS["Application Pods"]
  end

  subgraph "Egress via Firewall"
    FW["Firewall / NAT"]
  end

  subgraph "Rancher Management Cluster"
    RS["Rancher Server<br/>port 443"]
    GIT["Git Repository<br/>port 443 or 22"]
  end

  AG -->|"TCP 443 out — WSS tunnel"| FW
  FA -->|"TCP 443 out — HTTPS"| FW
  FW --> RS
  RS -->|"Fleet clones Git here, on the management cluster"| GIT
```

### Required Egress from Downstream Cluster

| Destination | Port | Protocol | Purpose |
|-------------|------|----------|---------|
| Rancher hostname | 443 | HTTPS / WSS | cattle-cluster-agent tunnel |
| Rancher hostname | 443 | HTTPS | fleet-agent status reporting |
| Git host (GitHub, GitLab, Gitea) | 443 | HTTPS | Fleet GitRepo polling |
| Git host | 22 | SSH | Fleet GitRepo (SSH repos) |
| Container registry | 443 | HTTPS | Agent image pulls |

### No Inbound Ports Required

Rancher agents initiate all connections **outbound**. You do not need to open any inbound ports on downstream cluster nodes or firewall rules allowing Rancher to initiate connections to the downstream cluster. This is a key design advantage for edge deployments behind NAT or strict firewalls.

### DNS Requirements

The Rancher hostname must resolve from **inside** the downstream cluster's pods. Agents look up the hostname using the cluster's DNS resolver (CoreDNS). If the hostname only resolves from the operator's workstation but not from inside cluster pods, agents will fail to connect with a DNS lookup error.

Test DNS from inside the cluster:
```bash
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" run dnstest --image=busybox:1.38 --rm --attach --restart=Never -- \
  nslookup rancher.example.com
```

If using an `sslip.io` hostname like `rancher.192.168.1.10.sslip.io`, note that `sslip.io` requires external DNS resolution. In an air-gapped environment, add a CoreDNS override through the `coredns-custom` ConfigMap (see [DNS Failures](#dns-failures)) or use an actual DNS record.

### Proxy Configuration

If downstream cluster pods route egress through an HTTP proxy, configure the agent's environment variables:

```yaml
# In the cattle-cluster-agent Deployment env section:
- name: HTTP_PROXY
  value: "http://proxy.corp.example.com:3128"
- name: HTTPS_PROXY
  value: "http://proxy.corp.example.com:3128"
- name: NO_PROXY
  value: "localhost,127.0.0.0/8,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,.svc,.cluster.local"
```

### NetworkPolicy Considerations

If the downstream cluster enforces `NetworkPolicy`, ensure the `cattle-system` namespace has egress rules allowing agent pods to reach the Rancher hostname on port 443. A missing egress rule is a silent failure — the agent pod appears `Running` and `Ready` but cannot establish the tunnel, leaving the cluster in `Connecting` state indefinitely.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-rancher-egress
  namespace: cattle-system
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    # Rancher server (HTTPS websocket tunnel)
    - ports:
        - port: 443
          protocol: TCP
        - port: 22
          protocol: TCP
    # DNS: the agent must resolve the Rancher hostname and in-cluster names
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - port: 53
          protocol: UDP
        - port: 53
          protocol: TCP
    # Kubernetes API server. The agent talks to kubernetes.default (10.43.0.1:443),
    # but the policy sees the packet after it is rewritten to the server node's
    # real address on port 6443, so 6443 must be allowed.
    - ports:
        - port: 6443
          protocol: TCP
```

Without the DNS rule, `cattle-cluster-agent` fails with `no such host` for the Rancher hostname. Without the 6443 rule, it cannot read or change anything in its own cluster, so Rancher shows the cluster as unavailable even when the tunnel is up.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Security Model

### How Agents Authenticate

Authentication between the cattle-cluster-agent and the Rancher server uses a cluster-specific bearer token:

1. Rancher generates a unique cluster registration token when the import record is created
2. The token is embedded in the registration manifest as a Kubernetes Secret (`cattle-credentials-<clusterID>`)
3. The cattle-cluster-agent mounts this Secret and presents the token in the `Authorization: Bearer` header of the websocket upgrade request
4. Rancher validates the token against its internal token store (backed by the management cluster's etcd)
5. On success, the websocket connection is established

Tokens are cluster-specific. A token for Cluster A cannot be used to connect Cluster B.

### CA Pinning

The agent does not blindly trust the Rancher TLS certificate using the OS trust store. Instead, Rancher embeds a hash of the management cluster's CA certificate in the registration manifest. The agent verifies the Rancher server's TLS certificate against this pinned CA hash during the websocket handshake. This prevents man-in-the-middle attacks even in environments where the agent OS trust store does not include the Rancher CA.

If you change the Rancher TLS certificate after clusters are imported, agents will reject the new certificate (CA hash mismatch) and the cluster will go to `Disconnected`. The agent reads the CA hash from the `CATTLE_CA_CHECKSUM` environment variable of the `cattle-cluster-agent` Deployment, so re-apply the import manifest (or update that variable) with the new hash.

### What Rancher CAN Do After Import

Through the established tunnel, Rancher can (subject to Rancher RBAC):
- Enumerate all resources in all namespaces (using the `cattle` ServiceAccount which has cluster-admin)
- Create, update, and delete namespaces, workloads, and RBAC bindings
- Execute commands in running containers (`kubectl exec`) — proxied through the tunnel
- Stream pod logs
- Deploy Fleet bundles (GitOps deployments)
- Create Projects and enforce Project resource quotas

All actions are gated by Rancher's own RBAC layer. A Rancher user with `project-member` cannot do cluster-admin operations even though the agent itself has cluster-admin on the downstream cluster.

### What Rancher CANNOT Do After Import

- Access the container runtime directly (containerd sockets)
- Modify the k3s installation (config files, restart the k3s service, change kernel settings)
- Access the downstream cluster's etcd directly
- Modify operating system users or SSH keys on nodes
- Perform any actions if the agent's tunnel is disconnected

### kubeconfig After Import

After import, Rancher generates a kubeconfig that routes all traffic through the Rancher proxy. This can be downloaded from the Rancher UI (Cluster → `⋮` → Download KubeConfig).

The Rancher-generated kubeconfig uses a Rancher API token as authentication, subject to Rancher RBAC. It does **not** bypass Rancher. For break-glass scenarios where Rancher is unavailable, use the original kubeconfig on the cluster's control plane node at `/etc/rancher/k3s/k3s.yaml`.

The `rancher` CLI is a separate download: get the Linux binary from
[github.com/rancher/cli/releases](https://github.com/rancher/cli/releases) and move it to
`/usr/local/bin`. Create an API key in the UI (avatar → Account & API Keys) and export it as
`RANCHER_TOKEN` first (`read -rs RANCHER_TOKEN; export RANCHER_TOKEN`), and replace
`rancher.example.com` with your Rancher hostname.

```bash
# Download via Rancher CLI
rancher login https://rancher.example.com --token "$RANCHER_TOKEN"
rancher clusters kubeconfig my-downstream-k3s > my-cluster.yaml
export KUBECONFIG=my-cluster.yaml
kubectl get nodes
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Managing Multiple Clusters After Import

### Navigating Clusters in the UI

After importing multiple clusters, the Rancher UI provides several navigation patterns:

- **Cluster picker** (top-left dropdown) — switch between clusters; each has its own Dashboard, Workloads, Apps, and Storage sections
- **Home screen** — all clusters with health status, Kubernetes version, node count, CPU/memory at a glance
- **Apps** (Marketplace) — install a chart on the selected cluster; to deploy to many clusters at once, use Fleet
- **Fleet** (Continuous Delivery) — manage GitRepo CRDs across all clusters from one place

### Projects Across Clusters

Projects are per-cluster constructs. A Project in Cluster A is entirely separate from one in Cluster B. For consistent policy across clusters:
1. Define role templates in Rancher (once)
2. Apply them per cluster (Rancher propagates the ClusterRole/Binding objects automatically)
3. Use Fleet to deploy `Namespace` + `ResourceQuota` manifests across clusters with a GitRepo

### kubectl Access Per Cluster

```bash
# List clusters (Rancher CLI)
rancher login https://rancher.example.com --token "$RANCHER_TOKEN"
rancher clusters ls

# Select the cluster (interactive picker), then run kubectl through Rancher
rancher context switch
rancher kubectl get pods -A

# Or download and use kubeconfig directly
export KUBECONFIG=my-cluster.yaml
kubectl get nodes
kubectl get pods -A
```

All `kubectl` commands through the Rancher proxy are captured in the Rancher audit log with the requesting user's identity.

### Cluster Labels for Fleet Targeting

Add labels to clusters in Rancher UI (Cluster → Edit Config → Labels). Fleet uses these labels in `clusterSelector` and `ClusterGroup` definitions to target deployments. Plan your label schema before importing many clusters:

```
env=production / env=staging / env=dev
region=us-west / region=eu-central / region=ap-south
tier=core / tier=edge / tier=dmz
```

A well-designed label schema lets you deploy to "all production clusters in EU" with a single GitRepo selector, without enumerating cluster names.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Troubleshooting

### Agent Pod CrashLoopBackOff

The agent runs on the **downstream** cluster, so these commands use its kubeconfig (`$HOME/.kube/downstream.yaml`, set up in [Set up the downstream VM](#set-up-the-downstream-vm) below). On the management cluster, `cattle-system` holds Rancher itself.

```bash
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system get pods
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system describe pod -l app=cattle-cluster-agent
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system logs deploy/cattle-cluster-agent --previous
```

**Common causes and fixes:**

| Cause | Symptoms in logs | Fix |
|-------|-----------------|-----|
| Image pull failure | `ErrImagePull` in Events | Check registry connectivity; configure imagePullSecrets if using private registry |
| OOMKilled | `Reason: OOMKilled` in pod status | Increase memory limit on the Deployment |
| Token expired / invalid | `401 Unauthorized` | Delete `cattle-credentials` Secret and re-apply registration manifest |
| DNS failure at start | `no such host` | Fix CoreDNS; add custom resolver entry if needed |

### TLS and CA Certificate Errors

Symptom: logs show `x509: certificate signed by unknown authority` or `x509: certificate is valid for rancher.com, not your-host.com`.

```bash
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system logs deploy/cattle-cluster-agent | grep -i "x509\|tls\|cert\|verify"
```

**Fix 1 — CA hash mismatch (Rancher cert changed after import):**
Remove the agent from the **downstream** cluster and re-apply the new registration manifest from the
Rancher UI, as in [Re-import After Removing from Rancher](#re-import-after-removing-from-rancher).
Never delete `cattle-system` on the cluster that runs Rancher: that namespace *is* Rancher.

**Fix 2 — Private enterprise CA not trusted:**
On the management cluster, reinstall Rancher with `--set privateCA=true` and create the `tls-ca` Secret. Then re-import downstream clusters.

**Fix 3 — SAN mismatch:**
Ensure the Rancher server URL (Global Settings → `server-url`) exactly matches the hostname in the TLS certificate Subject Alternative Names.

### DNS Failures

Symptom: `dial tcp: lookup rancher.example.com: no such host` or connection timeouts with no TLS error.

```bash
# Test DNS resolution from inside the downstream cluster
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" run dnstest --image=busybox:1.38 --rm --attach --restart=Never -- \
  nslookup rancher.example.com

# Check CoreDNS health on the downstream cluster
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n kube-system get pods -l k8s-app=kube-dns
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n kube-system logs -l k8s-app=kube-dns --tail=30
```

**Fix:** Add the Rancher hostname to CoreDNS if internal DNS cannot resolve it. On k3s, do not edit the `coredns` ConfigMap: k3s rewrites it on restart. Use the `coredns-custom` ConfigMap instead; keys ending in `.server` are loaded as extra server blocks.

> **Warning:** this applies to the **downstream** cluster and **replaces** an existing
> `coredns-custom` ConfigMap there, dropping any other keys it holds. Check first with
> `kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n kube-system get configmap coredns-custom -o yaml`
> and merge by hand if it exists. Set the Rancher IP and hostname; the block skips while either is `REPLACE_ME`.

```bash
( RANCHER_IP="REPLACE_ME"     # the management VM's IP, e.g. 192.168.1.10
  RANCHER_NAME="REPLACE_ME"   # the Rancher hostname, e.g. rancher.example.com
  [ "$RANCHER_IP" != REPLACE_ME ] && [ "$RANCHER_NAME" != REPLACE_ME ] || { echo "Skipped: set RANCHER_IP and RANCHER_NAME"; exit 0; }
  KC="$HOME/.kube/downstream.yaml"
  [ -f "$KC" ] || { echo "Skipped: missing $KC"; exit 0; }
  kubectl --kubeconfig "$KC" apply -f - <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  rancher.server: |
    ${RANCHER_NAME}:53 {
      hosts {
        ${RANCHER_IP} ${RANCHER_NAME}
      }
    }
EOF
  kubectl --kubeconfig "$KC" -n kube-system rollout restart deployment coredns )
```

### NetworkPolicy Blocking Egress

Symptom: agent pod is `Running` and `Ready` but the cluster stays in `Connecting` indefinitely. No TLS errors in logs — just timeout.

```bash
# Check for NetworkPolicy in cattle-system (downstream cluster)
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system get networkpolicy

# Test connectivity from inside the agent pod
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system exec deploy/cattle-cluster-agent -- \
  wget -qO- --timeout=5 https://rancher.example.com/healthz
# Should return: ok
```

**Fix:** Apply the egress NetworkPolicy shown in the [Network Requirements](#network-requirements) section.

### Cluster Stuck in Waiting State (> 10 minutes)

```bash
# Step 1: Verify agent pod is Running (downstream cluster)
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system get pods

# Step 2: Check agent logs for tunnel establishment (downstream cluster)
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system logs deploy/cattle-cluster-agent | tail -30

# Step 3: Check Rancher logs (management cluster: your default kubeconfig)
kubectl -n cattle-system logs -l app=rancher --tail=100 | grep -i "error\|warn"

# Step 4: Check Fleet controller logs
kubectl -n cattle-fleet-system logs -l app=fleet-controller --tail=50
```

### Re-import After Removing from Rancher

If you remove a cluster from Rancher (Cluster → Delete) and want to re-import it:

> **Warning: run this only against a DOWNSTREAM cluster.** On the course's single node, the only
> cluster is the management cluster, and its `cattle-system` namespace holds Rancher itself.
> Deleting it removes Rancher and can leave its fail-closed admission webhooks behind, which
> blocks namespace and Secret changes cluster-wide (see
> [Lesson 02 Uninstall](02_install_rancher_on_k3s.md#uninstall)). The guard below refuses to run if
> the current context has a Rancher Deployment.

```bash
# On the downstream cluster — clean up the old agents
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ ! -f "$DOWNSTREAM_KUBECONFIG" ]; then
  echo "missing $DOWNSTREAM_KUBECONFIG"
elif kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get deploy rancher >/dev/null 2>&1; then
  echo "STOP: $DOWNSTREAM_KUBECONFIG runs Rancher (management cluster), not a downstream cluster."
else
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" delete namespace cattle-system --wait=false
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" wait --for=delete namespace/cattle-system --timeout=180s
fi
```

```bash
# In Rancher UI — create a new import record, then paste its URL here
IMPORT_URL="REPLACE_ME"     # https://RANCHER_HOST/v3/import/....yaml from the UI
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ "$IMPORT_URL" = REPLACE_ME ]; then
  echo "set IMPORT_URL first"
elif kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get deploy rancher >/dev/null 2>&1; then
  echo "STOP: $DOWNSTREAM_KUBECONFIG runs Rancher (management cluster)"
else
  # self-signed Rancher cert: the UI offers the same command with curl --insecure
  curl --insecure -sfL "$IMPORT_URL" | kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" apply -f -
fi
```

Do not re-apply the old manifest — the registration token it contains has been revoked.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab: Step-by-Step Import Walkthrough

This lab imports a downstream k3s cluster into a Rancher management cluster. You need **two
clusters**: the management VM from [Lesson 02](02_install_rancher_on_k3s.md#set-up-the-management-vm),
which runs Rancher, and a second VM to import (the downstream cluster).

> **This lab cannot be done with one cluster.** Rancher already shows the cluster it runs on as
> `local`; importing that cluster into itself rewrites Rancher's own `cattle-system` agent, and the
> clean-up steps in this lesson delete Rancher. Never run the downstream steps against the
> management VM or the 4 GB course VM. Without a second VM, read the lab without running it.

### Set up the downstream VM

The cheapest path is a second small VM with its own single-node k3s:

- **Size:** 2 vCPUs, 2 GB RAM (the k3s server minimum; 4 GB is more comfortable), 20 GB disk.
- **OS:** Rocky/RHEL 10 with firewalld, on a network where it can reach the management VM on
  port 443 and the management VM can reach it on port 6443.
- **Kubernetes version:** 1.35-1.37 (what Rancher 2.16 supports), so pin k3s as on the management
  VM.

**1. On the DOWNSTREAM VM:** open the ports and install k3s.

```bash
# API server (the management VM runs kubectl against it), plus Pod and Service networks
sudo firewall-cmd --permanent --add-port=6443/tcp
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --reload

# Same pinned version as the management VM
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -
sudo /usr/local/bin/k3s kubectl get nodes     # one node, Ready
```

**2. On the DOWNSTREAM VM:** make a copy of its kubeconfig that points at the VM's own IP instead of
`127.0.0.1` (k3s puts the node IP in the API server certificate, so TLS still verifies).

```bash
DS_IP=$(hostname -I | awk '{print $1}')
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml "$HOME/downstream.yaml"
sed -i "s#https://127.0.0.1:6443#https://${DS_IP}:6443#" "$HOME/downstream.yaml"
grep 'server:' "$HOME/downstream.yaml"
echo "Downstream IP: $DS_IP   user: $(id -un)"
```

**3. On the MANAGEMENT VM:** copy that file over and test it. Set the two values the previous step
printed.

```bash
DOWNSTREAM_IP="REPLACE_ME"     # the "Downstream IP" printed above
DOWNSTREAM_USER="REPLACE_ME"   # the "user" printed above
if [ "$DOWNSTREAM_IP" = REPLACE_ME ] || [ "$DOWNSTREAM_USER" = REPLACE_ME ]; then
  echo "set DOWNSTREAM_IP and DOWNSTREAM_USER first"
else
  mkdir -p "$HOME/.kube"
  scp "${DOWNSTREAM_USER}@${DOWNSTREAM_IP}:downstream.yaml" "$HOME/.kube/downstream.yaml" \
    && chmod 600 "$HOME/.kube/downstream.yaml" \
    && kubectl --kubeconfig "$HOME/.kube/downstream.yaml" get nodes
fi
```

The rest of this lesson and Lesson 04 use `$HOME/.kube/downstream.yaml` as the downstream
kubeconfig, and the management VM's own `$HOME/.kube/config` for Rancher.

### Prerequisites

Run these ON THE MANAGEMENT VM. Every later block sets the variables it needs, so you can paste
them in a new shell.

```bash
# Rancher is running on the management cluster
kubectl --kubeconfig "$HOME/.kube/config" -n cattle-system get pods
# All rancher-* pods should be Running and Ready

# The downstream cluster is reachable and is NOT the management cluster
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ ! -f "$DOWNSTREAM_KUBECONFIG" ]; then
  echo "missing $DOWNSTREAM_KUBECONFIG: do Set up the downstream VM first"
elif kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get deploy rancher >/dev/null 2>&1; then
  echo "STOP: $DOWNSTREAM_KUBECONFIG points at the cluster that runs Rancher"
else
  kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" get nodes
  # All nodes should be Ready
fi
```

### Step 1: Create the Import Record in Rancher

Navigate to: **Rancher UI → Cluster Management → Create → Import Existing**

- Name: `my-downstream-k3s`
- Description: `Lab downstream cluster` (optional)
- Labels: add `env=staging` and `region=local` (used later by Fleet)
- Click **Create**

Rancher creates the `Cluster` CRD and displays the `kubectl apply` command.

### Step 2: Inspect the Manifest (Optional but Recommended)

The UI shows a command like `curl --insecure -sfL https://RANCHER_HOST/v3/import/....yaml | kubectl apply -f -`
(the `--insecure` variant is for a self-signed Rancher certificate, as in this lab). Copy only the
URL. The same `IMPORT_URL` is used in Step 3, so set it again there if you open a new shell.

```bash
IMPORT_URL="REPLACE_ME"     # https://RANCHER_HOST/v3/import/....yaml from the UI
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ "$IMPORT_URL" = REPLACE_ME ]; then
  echo "set IMPORT_URL first"
else
  # Review what will be created; nothing is changed (--dry-run=client)
  curl --insecure -sfL "$IMPORT_URL" | kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" apply --dry-run=client -f -
fi
```

The dry-run output should list: namespace, serviceaccount, clusterrole, clusterrolebinding, secret and deployment, in `cattle-system`.

### Step 3: Apply the Manifest to the Downstream Cluster

`kubectl apply -f URL` fails with an x509 error against a self-signed Rancher, so the manifest is
fetched with `curl --insecure`. The guard refuses to run against the cluster that runs Rancher.

```bash
IMPORT_URL="${IMPORT_URL:-REPLACE_ME}"     # set in Step 2; paste it here in a new shell
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ "$IMPORT_URL" = REPLACE_ME ]; then
  echo "set IMPORT_URL first"
elif [ ! -f "$DOWNSTREAM_KUBECONFIG" ]; then
  echo "missing $DOWNSTREAM_KUBECONFIG: do Set up the downstream VM first"
elif kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get deploy rancher >/dev/null 2>&1; then
  echo "STOP: $DOWNSTREAM_KUBECONFIG points at the cluster that runs Rancher"
else
  curl --insecure -sfL "$IMPORT_URL" | kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" apply -f -
fi
```

Expected output:
```
namespace/cattle-system created
serviceaccount/cattle created
clusterrolebinding.rbac.authorization.k8s.io/cattle-admin-binding created
clusterrole.rbac.authorization.k8s.io/cattle-admin created
secret/cattle-credentials-abc123 created
deployment.apps/cattle-cluster-agent created
```

### Step 4: Watch the Agent Start

```bash
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system rollout status deploy/cattle-cluster-agent --timeout=300s
kubectl --kubeconfig "$DOWNSTREAM_KUBECONFIG" -n cattle-system get pods
# Expect: cattle-cluster-agent-... 1/1 Running
```

### Step 5: Verify Agent Logs Show Connected

```bash
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-system logs -l app=cattle-cluster-agent --tail=30
```

Look for lines containing:
```
connecting to wss://rancher.example.com/v3/connect
connection established
cluster state: active
```

### Step 6: Confirm Active State in Rancher UI

Navigate to **Cluster Management**. The cluster should reach `Active` state within 2–3 minutes of the agent pod becoming `Running`.

### Step 7: Test kubectl Access Through Rancher Proxy

```bash
# Download the Rancher-proxied kubeconfig first:
# UI: Cluster → ⋮ → Download KubeConfig → save it as $HOME/.kube/rancher-downstream.yaml
PROXY_KUBECONFIG="$HOME/.kube/rancher-downstream.yaml"
if [ ! -f "$PROXY_KUBECONFIG" ]; then
  echo "save the downloaded kubeconfig as $PROXY_KUBECONFIG first"
else
  kubectl --kubeconfig "$PROXY_KUBECONFIG" get nodes
  kubectl --kubeconfig "$PROXY_KUBECONFIG" get pods -A
  # All output should come from the downstream cluster via the Rancher proxy
fi
```

### Step 8: Verify Fleet Agent Deployed

```bash
kubectl --kubeconfig "$HOME/.kube/downstream.yaml" -n cattle-fleet-system get pods
# Should show fleet-agent pod Running
```

Fleet is automatically deployed to imported clusters by Rancher. You can now create GitRepo resources targeting this cluster.

### Using the Automation Script

For repeatable imports across many clusters. Use it **instead of** Steps 1-3, not after them: a
cluster that is already imported must not be imported again. Run it from the course root
(`~/course_k3s`) on the management VM; the block clones the course there if it is missing. It needs `curl`, `jq` and `kubectl`, and refuses a `--kubeconfig` whose cluster runs
Rancher.

```bash
sudo dnf install -y jq
command -v git >/dev/null || sudo dnf install -y git   # Ubuntu/Debian: sudo apt-get install -y git
[ -d ~/course_k3s ] || git clone https://github.com/UncleJS/course_k3s.git ~/course_k3s
cd ~/course_k3s

RANCHER_URL="REPLACE_ME"          # e.g. https://rancher.192.168.1.10.sslip.io (your RANCHER_HOST)
DOWNSTREAM_KUBECONFIG="$HOME/.kube/downstream.yaml"
if [ "$RANCHER_URL" = REPLACE_ME ]; then
  echo "set RANCHER_URL first"
else
  # API key from the UI (avatar → Account & API Keys); read hidden, never put on the command line
  read -rsp "Rancher API token: " RANCHER_TOKEN; echo; export RANCHER_TOKEN

  # Dry-run first. --insecure only because the lab Rancher uses a self-signed certificate.
  18_rancher/labs/rancher-import-cluster.sh \
    --rancher-url "$RANCHER_URL" \
    --cluster-name my-downstream-k3s \
    --kubeconfig "$DOWNSTREAM_KUBECONFIG" \
    --insecure \
    --dry-run
fi
```

If the dry-run looks right, run the same command again without `--dry-run`:

```bash
cd ~/course_k3s
RANCHER_URL="${RANCHER_URL:-REPLACE_ME}"
if [ "$RANCHER_URL" = REPLACE_ME ] || [ -z "${RANCHER_TOKEN:-}" ]; then
  echo "set RANCHER_URL and RANCHER_TOKEN first (previous block)"
else
  18_rancher/labs/rancher-import-cluster.sh \
    --rancher-url "$RANCHER_URL" \
    --cluster-name my-downstream-k3s \
    --kubeconfig "$HOME/.kube/downstream.yaml" \
    --insecure
fi
```

Drop `--insecure` when Rancher has a certificate from a trusted CA. The script performs preflight checks, calls the Rancher API, applies the manifest, and polls until the cluster reaches `Active` state (5-minute timeout).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Rancher — Importing Existing Clusters](https://ranchermanager.docs.rancher.com/how-to-guides/new-user-guides/kubernetes-clusters-in-rancher-setup/register-existing-clusters)
- [Rancher — Cluster Agents](https://ranchermanager.docs.rancher.com/reference-guides/rancher-manager-architecture/communicating-with-downstream-user-clusters)
- [Rancher Documentation](https://ranchermanager.docs.rancher.com/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# DNS & CoreDNS

> Module 04 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [How DNS Works in k3s](#how-dns-works-in-k3s)
- [CoreDNS Architecture & Plugin Chain](#coredns-architecture--plugin-chain)
- [The kubernetes Plugin](#the-kubernetes-plugin)
  - [What the kubernetes plugin serves](#what-the-kubernetes-plugin-serves)
- [DNS Name Formats](#dns-name-formats)
- [Configuring CoreDNS](#configuring-coredns)
  - [Forward to custom DNS servers](#forward-to-custom-dns-servers)
  - [Multiple upstream resolvers with health checking](#multiple-upstream-resolvers-with-health-checking)
- [Adding Custom DNS Entries](#adding-custom-dns-entries)
  - [Method 1: hosts plugin (static entries)](#method-1-hosts-plugin-static-entries)
  - [Method 2: rewrite plugin (DNS aliasing)](#method-2-rewrite-plugin-dns-aliasing)
  - [Method 3: file plugin (custom zone file)](#method-3-file-plugin-custom-zone-file)
- [Stub Zones for On-Prem Environments](#stub-zones-for-on-prem-environments)
- [DNS for Pods](#dns-for-pods)
  - [DNS policy options](#dns-policy-options)
  - [Custom DNS configuration per pod](#custom-dns-configuration-per-pod)
  - [Pod hostname and subdomain (StatefulSet DNS)](#pod-hostname-and-subdomain-statefulset-dns)
- [ndots & Search Domains — Performance Impact](#ndots--search-domains--performance-impact)
  - [Reducing ndots overhead](#reducing-ndots-overhead)
- [Debugging DNS Issues](#debugging-dns-issues)
- [Common Pitfalls](#common-pitfalls)
- [Lab](#lab)
  - [Exercise 1 — Explore DNS resolution](#exercise-1--explore-dns-resolution)
  - [Exercise 2 — Add a custom hosts entry](#exercise-2--add-a-custom-hosts-entry)
  - [Exercise 3 — Stub zone for on-prem](#exercise-3--stub-zone-for-on-prem)
  - [Clean up](#clean-up)
- [Further Reading](#further-reading)

---

## How DNS Works in k3s

Every pod in k3s automatically uses **CoreDNS** for name resolution. When a pod starts, its `/etc/resolv.conf` is configured by the kubelet to point to the CoreDNS ClusterIP:

```bash
# Inside any pod:
cat /etc/resolv.conf
# nameserver 10.43.0.10        ← CoreDNS ClusterIP (always .10 in k3s default CIDR)
# search default.svc.cluster.local svc.cluster.local cluster.local
# options ndots:5
```

The flow from a pod name resolution to a response:

```mermaid
sequenceDiagram
    participant P as "Pod"
    participant R as "/etc/resolv.conf"
    participant C as "CoreDNS (10.43.0.10)"
    participant K as "Kubernetes API"
    participant U as "Upstream DNS (8.8.8.8)"

    P->>R: Resolve "my-service"
    R->>C: "Query: my-service.default.svc.cluster.local"
    C->>K: Watch Services (kubernetes plugin)
    K-->>C: ClusterIP = 10.43.0.55
    C-->>P: A record: 10.43.0.55

    P->>R: Resolve "google.com"
    R->>C: "Query: google.com"
    C->>U: Forward to upstream
    U-->>C: 142.250.x.x
    C-->>P: A record: 142.250.x.x
```

CoreDNS is deployed as a `Deployment` (typically 1–2 replicas) in the `kube-system` namespace, exposed via the `kube-dns` Service at a well-known ClusterIP.

```bash
# View CoreDNS deployment
kubectl get deployment coredns -n kube-system
kubectl get pods -n kube-system -l k8s-app=kube-dns

# View CoreDNS Service (the nameserver IP in /etc/resolv.conf)
kubectl get svc kube-dns -n kube-system
# NAME       TYPE        CLUSTER-IP   EXTERNAL-IP   PORT(S)                  AGE
# kube-dns   ClusterIP   10.43.0.10   <none>        53/UDP,53/TCP,9153/TCP   30d
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CoreDNS Architecture & Plugin Chain

CoreDNS processes DNS queries through a **plugin chain** — a sequence of plugins applied in order to every incoming query. This is fundamentally different from traditional DNS servers with static zone files. Each plugin can modify the query, serve a response, or pass the query to the next plugin.

```mermaid
flowchart TD
    QUERY["Incoming DNS query<br/>from pod"] --> ERRORS["errors plugin<br/>log errors to stderr"]
    ERRORS --> HEALTH["health plugin<br/>/health endpoint for k8s probe"]
    HEALTH --> READY["ready plugin<br/>/ready endpoint signals readiness"]
    READY --> K8S["kubernetes plugin<br/>*.cluster.local zone<br/>watches API server"]
    K8S --> |"*.cluster.local matched"| RESP["Return ClusterIP or Pod IP"]
    K8S --> |"not *.cluster.local"| PROMETHEUS["prometheus plugin<br/>expose :9153 metrics"]
    PROMETHEUS --> FORWARD["forward plugin<br/>send to /etc/resolv.conf (node DNS)"]
    FORWARD --> CACHE["cache plugin<br/>TTL: 30s"]
    CACHE --> LOOP["loop plugin<br/>detect DNS loops"]
    LOOP --> RELOAD["reload plugin<br/>watch Corefile for changes"]
    RELOAD --> LB["loadbalance plugin<br/>round-robin A records"]

    style K8S fill:#6366f1,color:#fff
    style FORWARD fill:#22c55e,color:#fff
```

> **Plugin order:** the diagram follows the Corefile from top to bottom to show what each plugin does. At runtime CoreDNS runs plugins in a fixed order compiled into the binary, not in the order you write them. For example, `cache` answers before `kubernetes` and `forward` are asked, and `forward` is last.

The default CoreDNS configuration (Corefile) in k3s:

```
.:53 {
    errors
    health
    ready
    kubernetes cluster.local in-addr.arpa ip6.arpa {
      pods insecure
      fallthrough in-addr.arpa ip6.arpa
    }
    hosts /etc/coredns/NodeHosts {
      ttl 60
      reload 15s
      fallthrough
    }
    prometheus :9153
    cache 30
    loop
    reload
    loadbalance
    import /etc/coredns/custom/*.override
    forward . /etc/resolv.conf
}
import /etc/coredns/custom/*.server
```

Three parts of this are k3s-specific:

- **`hosts /etc/coredns/NodeHosts`**: k3s keeps a `NodeHosts` key in the `coredns` ConfigMap with one line per node (`<node-ip> <node-name>`), so pods can resolve node names.
- **`import /etc/coredns/custom/*.override`**: extra plugins from the optional `coredns-custom` ConfigMap, loaded inside the main `.:53` block.
- **`import /etc/coredns/custom/*.server`**: extra server blocks (for example, other zones) from the same `coredns-custom` ConfigMap.

View the live config:

```bash
kubectl get configmap coredns -n kube-system -o yaml
```

> **Don't edit the `coredns` ConfigMap.** It starts with `# File managed by k3s. DO NOT EDIT.` k3s re-applies its packaged `coredns.yaml` manifest when the server starts (and when the file changes), so your edits are reverted. Put your changes in the `coredns-custom` ConfigMap instead; see [Configuring CoreDNS](#configuring-coredns).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The kubernetes Plugin

The `kubernetes` plugin is the heart of Kubernetes DNS. It watches the Kubernetes API server for changes to Services, Endpoints, and Pods, maintains an in-memory DNS zone, and responds to queries without going to disk or an external resolver.

```mermaid
sequenceDiagram
    participant WATCHER as "kubernetes plugin<br/>(watch loop)"
    participant API as "k3s API Server"
    participant ZONE as "In-memory DNS zone"
    participant QUERY as "Incoming DNS query"

    WATCHER->>API: Watch /api/v1/services (streaming)
    API-->>WATCHER: Event: ADDED my-svc ClusterIP=10.43.0.55
    WATCHER->>ZONE: Update: my-svc.default.svc.cluster.local → 10.43.0.55

    API-->>WATCHER: Event: MODIFIED my-svc (endpoint changed)
    WATCHER->>ZONE: Update endpoints

    QUERY->>ZONE: Query: my-svc.default.svc.cluster.local?
    ZONE-->>QUERY: A 10.43.0.55 (TTL 30)
```

Key kubernetes plugin options:

```
kubernetes cluster.local in-addr.arpa ip6.arpa {
    pods insecure      # generate pod DNS entries (ip-with-dashes.ns.pod.cluster.local)
    fallthrough in-addr.arpa ip6.arpa  # pass PTR queries to next plugin if not found
    ttl 30             # TTL for returned records (seconds)
    endpoint_pod_names # use pod hostnames instead of IPs in endpoint DNS
}
```

### What the kubernetes plugin serves

| Query type | Zone | Example |
|-----------|------|---------|
| Service A records | `<svc>.<ns>.svc.cluster.local` | `my-api.default.svc.cluster.local` |
| Headless pod A records | `<pod>.<svc>.<ns>.svc.cluster.local` | `redis-0.redis.default.svc.cluster.local` |
| Pod A records (with `pods insecure`) | `<ip-dashes>.<ns>.pod.cluster.local` | `10-42-0-5.default.pod.cluster.local` |
| PTR (reverse DNS) | `in-addr.arpa` | `5.0.42.10.in-addr.arpa → 10-42-0-5...` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DNS Name Formats

| Name format | Resolves to | Notes |
|------------|-------------|-------|
| `<service>` | Service in same namespace | Works due to search domains |
| `<service>.<namespace>` | Service in any namespace | Preferred for cross-namespace |
| `<service>.<namespace>.svc` | Explicit svc subdomain | Rarely needed |
| `<service>.<namespace>.svc.cluster.local` | Fully qualified (FQDN) | Unambiguous, no search expansion |
| `<pod-ip-dashes>.<namespace>.pod.cluster.local` | Direct pod IP | e.g., `10-42-0-5.default.pod.cluster.local` |
| `<pod-hostname>.<svc>.<namespace>.svc.cluster.local` | Pod via headless svc | StatefulSet pods |

```bash
# Test each format from a debug pod
# (agnhost has a reliable nslookup/dig; busybox's nslookup can mislead with search domains)
kubectl run -it --rm dns-test --image=registry.k8s.io/e2e-test-images/agnhost:2.67.0 --restart=Never --command -- sh

# Inside the pod:
nslookup kubernetes
nslookup kubernetes.default
nslookup kubernetes.default.svc
nslookup kubernetes.default.svc.cluster.local
nslookup kube-dns.kube-system.svc.cluster.local   # the CoreDNS Service is named kube-dns
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Configuring CoreDNS

In k3s you customize CoreDNS through a second ConfigMap, **`coredns-custom`** in `kube-system`. It doesn't exist by default. The CoreDNS pod mounts it (as optional) at `/etc/coredns/custom/`, and the default Corefile imports its keys by name:

| Key name | Where it goes | Use it for |
|----------|---------------|------------|
| `<name>.override` | Inside the main `.:53` block | Extra plugins for all queries, such as `log` or `rewrite` |
| `<name>.server` | As its own server block | Other zones, such as stub zones or a `hosts` zone |
| any other key | Not imported, but mounted | Data files, such as a zone file for the `file` plugin |

```bash
# Example: log every query (handy while debugging)
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  log.override: |
    log
EOF

# The reload plugin picks up changes after the kubelet syncs the mounted
# ConfigMap (about a minute). Restart CoreDNS for an immediate effect:
kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system
```

Each `kubectl apply` of `coredns-custom` replaces the whole `data` section, so keep all your keys in one manifest.

### Forward to custom DNS servers

The default `forward . /etc/resolv.conf` sends external queries to the nameservers in the resolv.conf that the kubelet passes to CoreDNS. To change the upstream servers for everything, point k3s at a different resolv.conf instead of editing the Corefile:

> **Optional, and only with real DNS servers.** You do not need this for the course: the default already uses the node's resolvers. If the addresses you put here are not working DNS servers, every external name lookup from every pod fails until you undo it. The block first tests each server from the node and stops if one does not answer.

```bash
sudo dnf install -y bind-utils   # provides dig, used for the check below
(
DNS1="REPLACE_ME"   # a DNS server your node can reach, e.g. your router
DNS2="REPLACE_ME"   # a second one (or the same value again)
if [ "$DNS1" = REPLACE_ME ] || [ "$DNS2" = REPLACE_ME ]; then
  echo "Set DNS1 and DNS2 first"; exit 1
fi
for d in "$DNS1" "$DNS2"; do
  dig +short +time=2 +tries=1 example.com "@$d" | grep -q . || { echo "$d did not answer a DNS query: not changing anything"; exit 1; }
done
printf 'nameserver %s\nnameserver %s\n' "$DNS1" "$DNS2" | sudo tee /etc/rancher/k3s/resolv.conf
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'resolv-conf: /etc/rancher/k3s/resolv.conf' | sudo tee /etc/rancher/k3s/config.yaml.d/60-resolv-conf.yaml
sudo systemctl restart k3s
kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system --timeout=120s
)
```

**Undo** (back to the node's own resolvers):

```bash
(
[ -e /etc/rancher/k3s/config.yaml.d/60-resolv-conf.yaml ] || { echo "Nothing to undo"; exit 0; }
sudo rm -f /etc/rancher/k3s/config.yaml.d/60-resolv-conf.yaml /etc/rancher/k3s/resolv.conf
sudo systemctl restart k3s
kubectl rollout restart deployment/coredns -n kube-system
)
```

The main block already has a `forward` plugin, so don't add a second one through a `.override` key (CoreDNS rejects the duplicate). Use a `.server` key with its own `forward` for specific zones; see [Stub Zones](#stub-zones-for-on-prem-environments).

### Multiple upstream resolvers with health checking

These `forward` options work in any server block, for example a stub zone in a `.server` key:

```
corp.internal:53 {
    forward . 10.0.0.53 10.0.0.54 {
        policy sequential   # default is random; sequential always tries 10.0.0.53 first
        max_fails 3         # mark an upstream down after 3 failed health checks (default 2)
        expire 10s          # close cached upstream connections after 10s idle (default 10s)
        health_check 5s     # health check interval (default 0.5s)
    }
}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Adding Custom DNS Entries

### Method 1: hosts plugin (static entries)

Add static host entries for legacy systems or on-prem services that don't have DNS. The main block already has a `hosts` plugin (for NodeHosts), so put your entries in their own server block for the `internal` zone, through a `.server` key in `coredns-custom`:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  internal.server: |
    internal:53 {
        errors
        cache 30
        hosts {
          192.168.1.50  legacy-db.internal
          192.168.1.51  legacy-api.internal
          192.168.1.52  old-ldap.internal
        }
    }
```

Names under `.internal` that aren't listed get SERVFAIL (the `hosts` plugin has no SOA record to build an NXDOMAIN answer from). Add `fallthrough` plus a `forward` line inside the block if an internal DNS server also serves that zone.

### Method 2: rewrite plugin (DNS aliasing)

Rename services or provide backwards-compatible DNS names. `rewrite` must run inside the main block, so use a `.override` key:

```yaml
data:
  rewrite.override: |
    rewrite name my-old-service.default.svc.cluster.local my-new-service.default.svc.cluster.local
    rewrite name api.internal api-gateway.apps.svc.cluster.local
```

> The `api.internal` rewrite only runs if no separate `internal:53` server block (Method 1) exists: a more specific server block takes the query first and the main block never sees it.

### Method 3: file plugin (custom zone file)

For complete control over a zone, store the zone file as another key in `coredns-custom`. Every key is mounted under `/etc/coredns/custom/`:

```yaml
data:
  example.server: |
    example.internal:53 {
        errors
        file /etc/coredns/custom/example.internal.db
    }
  example.internal.db: |
    $ORIGIN example.internal.
    @     3600 IN SOA ns1.example.internal. admin.example.internal. 2026120601 7200 3600 1209600 3600
    @     3600 IN NS  ns1.example.internal.
    ns1   3600 IN A   192.168.1.53
    app   3600 IN A   192.168.1.60
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Stub Zones for On-Prem Environments

Enterprise environments often have an internal DNS zone (like `corp.internal` or `ad.company.com`) served by internal DNS servers (Active Directory, BIND, Unbound). CoreDNS can forward queries for those zones to the right resolver while sending everything else to public DNS.

```mermaid
flowchart TD
    POD["Pod DNS query"] --> COREDNS["CoreDNS"]
    COREDNS --> Z1{"Zone?"}
    Z1 -->|"*.cluster.local"| K8SPLUGIN["kubernetes plugin<br/>(return ClusterIP)"]
    Z1 -->|"*.corp.internal"| CORPNS["forward to<br/>10.0.0.53 (AD DNS)"]
    Z1 -->|"*.database.internal"| DBNS["forward to<br/>10.0.0.54 (DB DNS)"]
    Z1 -->|"everything else"| PUBLICNS["forward to<br/>8.8.8.8 (public DNS)"]
```

Configuration with multiple stub zones, as `.server` keys in `coredns-custom`. The main `.:53` block stays as k3s ships it; it forwards everything else to the node's resolvers (change those with `resolv-conf`, see [Configuring CoreDNS](#configuring-coredns)):

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  # Active Directory / internal zone
  corp.server: |
    corp.internal:53 {
        errors
        cache 30
        forward . 10.0.0.53 10.0.0.54
    }
  # Database infrastructure zone
  database.server: |
    database.internal:53 {
        errors
        cache 30
        forward . 10.0.0.100
    }
```

> **Why this matters for air-gapped clusters:** In air-gapped environments, pods cannot reach public DNS at all. If your `forward` plugin points to an unreachable IP, all external DNS resolution hangs until timeout. Configure the forward plugin to point to your internal DNS proxy, or use an explicit `cache` + `hosts` setup for known external names.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DNS for Pods

### DNS policy options

Each pod can override the default DNS behaviour:

```yaml
spec:
  dnsPolicy: ClusterFirst    # default: use CoreDNS, fall back to node DNS
  # Other options:
  # ClusterFirstWithHostNet  # use CoreDNS even when hostNetwork: true
  # Default                  # use node's /etc/resolv.conf (bypass CoreDNS)
  # None                     # fully custom — requires dnsConfig
```

### Custom DNS configuration per pod

```yaml
spec:
  dnsPolicy: None
  dnsConfig:
    nameservers:
      - 10.0.0.53          # internal AD DNS
      - 8.8.8.8            # fallback
    searches:
      - default.svc.cluster.local
      - svc.cluster.local
      - cluster.local
      - corp.internal      # add corporate domain to search list
    options:
      - name: ndots
        value: "2"         # reduce extra lookups (see ndots section)
      - name: timeout
        value: "3"
      - name: attempts
        value: "2"
```

### Pod hostname and subdomain (StatefulSet DNS)

```yaml
spec:
  hostname: redis-0
  subdomain: redis-headless   # must be a headless Service name
  # Resulting DNS: redis-0.redis-headless.namespace.svc.cluster.local
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ndots & Search Domains — Performance Impact

The `ndots:5` option in `/etc/resolv.conf` has a significant performance impact that surprises many Kubernetes users.

**What ndots does:** If the name being resolved contains fewer dots than `ndots`, the resolver tries appending each search domain before trying the name as-is. With `ndots:5` and 3 search domains, resolving `google.com` (1 dot < 5) triggers **4 DNS queries**:

```mermaid
flowchart TD
    Q["Query: google.com<br/>(1 dot)"] --> DOTS{"Dots < ndots (5)?"}
    DOTS -->|"Yes"| S1["Try: google.com.default.svc.cluster.local"]
    S1 -->|"NXDOMAIN"| S2["Try: google.com.svc.cluster.local"]
    S2 -->|"NXDOMAIN"| S3["Try: google.com.cluster.local"]
    S3 -->|"NXDOMAIN"| S4["Try: google.com (as-is)"]
    S4 -->|"Found"| FOUND["142.250.x.x ✓"]
    DOTS -->|"No (5+ dots)"| DIRECT["Try: name directly (single query)"]
```

This means any app making frequent external HTTP calls with short domains pays 3 extra DNS round-trips per connection. At scale — thousands of pods making hundreds of connections per second — this adds measurable latency and increases load on CoreDNS.

### Reducing ndots overhead

**Option 1: Use FQDNs with trailing dot** (no resolver change needed)

```python
# In your application config, use trailing dot
import requests
response = requests.get("https://api.stripe.com./v1/charges")
# The trailing dot marks it as FQDN → no search domain expansion
```

**Option 2: Lower ndots per pod**

```yaml
spec:
  dnsConfig:
    options:
      - name: ndots
        value: "2"   # only search-expand names with < 2 dots
```

**Option 3: Cluster-wide ndots reduction**

The kubelet always writes `ndots:5` for `ClusterFirst` pods, and neither the CoreDNS ConfigMap nor a kubelet setting changes that. To lower it for many workloads, set `dnsConfig` in your Helm charts or templates, or add it with a mutating admission policy. Lowering ndots to 1 or 2 cuts DNS traffic without breaking internal service discovery: short names like `my-service` (0 dots) still expand via search domains.

With `ndots:2`, `<service>.<namespace>` (1 dot) is still search-expanded on the first try. A name with 2 or more dots, such as `<service>.<namespace>.svc`, is tried as-is first and only then with the search domains: it still resolves, but costs an extra query. Use the full `.svc.cluster.local.` name in that case.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Debugging DNS Issues

A systematic DNS debugging workflow:

```mermaid
flowchart TD
    START["DNS resolution failing"] --> CHECK1["kubectl get pods -n kube-system<br/>-l k8s-app=kube-dns<br/>All Running?"]
    CHECK1 -->|No| FIX1["Check CoreDNS logs<br/>kubectl logs -n kube-system<br/>-l k8s-app=kube-dns"]
    CHECK1 -->|Yes| CHECK2["kubectl exec netshoot --<br/>nslookup kubernetes<br/>Resolves?"]
    CHECK2 -->|No| FIX2["Check /etc/resolv.conf<br/>in the failing pod<br/>Points to CoreDNS IP?"]
    CHECK2 -->|Yes| CHECK3["External names resolve?<br/>nslookup google.com"]
    CHECK3 -->|No| FIX3["Check forward plugin<br/>in CoreDNS ConfigMap<br/>Check node DNS settings"]
    CHECK3 -->|Yes| CHECK4["Cross-namespace names?<br/>Try FQDN"]
    FIX1 --> DONE["Fix identified"]
    FIX2 --> DONE
    FIX3 --> DONE
    CHECK4 --> DONE
```

```bash
# --- Step 1: Check CoreDNS is running ---
kubectl get pods -n kube-system -l k8s-app=kube-dns
kubectl get svc kube-dns -n kube-system
```

**Step 2: run a debug pod with full network tools.** This opens a shell inside the pod; type the commands in the next block there, then `exit` (the pod is removed on exit).

```bash
kubectl run -it --rm dns-debug \
  --image=nicolaka/netshoot:v0.17 \
  --restart=Never -- bash
```

```bash
# Inside netshoot:
# Basic service resolution
nslookup kubernetes.default.svc.cluster.local
dig kubernetes.default.svc.cluster.local

# Check resolv.conf (should point to CoreDNS IP)
cat /etc/resolv.conf

# Test external DNS
nslookup google.com

# Query CoreDNS directly, bypassing resolv.conf
dig kubernetes.default.svc.cluster.local @10.43.0.10

# Check for NXDOMAIN vs timeout (timeout = network issue; NXDOMAIN = name issue)
dig @10.43.0.10 nonexistent.default.svc.cluster.local +timeout=2
```

Back on the host:

```bash
# --- Step 3: Check CoreDNS logs ---
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=50

# Enable query logging temporarily: add a log.override key to coredns-custom
# (see Configuring CoreDNS), then remove it when done

# --- Step 4: Verify CoreDNS ConfigMap is valid ---
kubectl get configmap coredns -n kube-system -o yaml

# --- Step 5: Check CoreDNS metrics (Prometheus endpoint) ---
# port-forward runs in the background here and is stopped afterwards
kubectl port-forward -n kube-system svc/kube-dns 9153:9153 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
curl -s http://localhost:9153/metrics | grep coredns_dns_requests_total
kill "$PF_PID"

# --- Step 6: Check from the specific failing pod ---
FAILING_POD="REPLACE_ME"   # name of the pod whose DNS fails
if [ "$FAILING_POD" = REPLACE_ME ]; then
  echo "Set FAILING_POD first"
else
  kubectl exec "$FAILING_POD" -- nslookup kubernetes 10.43.0.10
fi
# If this works but service DNS fails → wrong namespace or selector
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| CoreDNS crashlooping | DNS resolution fails cluster-wide | Check logs; often caused by bad syntax in a `coredns-custom` key, or a plugin used twice in one block |
| Edits to the `coredns` ConfigMap disappear | Custom entries vanish after a k3s restart | k3s re-applies its manifest; use the `coredns-custom` ConfigMap |
| Wrong upstream DNS | External names don't resolve | Check the node's resolv.conf (or k3s `resolv-conf`); test with `nslookup google.com <node-dns-ip>` |
| ndots causing extra lookups | Slow DNS for apps connecting to external services | Lower `ndots` to 2 or use FQDN with trailing dot |
| Cross-namespace DNS fails | `service not found` errors | Use full FQDN: `svc.namespace.svc.cluster.local` |
| Loop plugin CPU spike | CoreDNS consumes 100% CPU | Node's `/etc/resolv.conf` points back to CoreDNS — remove the loop |
| SELinux blocking DNS | CoreDNS `permission denied` errors | The k3s installer normally installs `k3s-selinux` from the Rancher RPM repo (plain `dnf` cannot find it without that repo). Check with `rpm -q k3s-selinux`, and set `selinux: true` in `/etc/rancher/k3s/config.yaml` (see the [k3s SELinux docs](https://docs.k3s.io/advanced#selinux-support)) |
| `reload` plugin not applying changes | `coredns-custom` changes not taking effect | The kubelet syncs mounted ConfigMaps after up to about a minute; or `kubectl rollout restart deployment/coredns -n kube-system` |
| DNS works for some pods but not others | Pod running with `dnsPolicy: Default` | Ensure pod spec uses `ClusterFirst` or `ClusterFirstWithHostNet` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Exercise 1 — Explore DNS resolution

```bash
# 1. Launch a debug pod
kubectl run -it --rm dns-lab --image=nicolaka/netshoot:v0.17 --restart=Never -- bash

# Inside netshoot:
# 2. Check /etc/resolv.conf
cat /etc/resolv.conf

# 3. Test all DNS name formats
nslookup kubernetes
nslookup kubernetes.default
nslookup kubernetes.default.svc
nslookup kubernetes.default.svc.cluster.local

# 4. See the extra queries ndots causes
dig google.com +search +showsearch 2>&1 | grep -E "^;; QUERY|ANSWER"

# 5. Compare with FQDN (trailing dot = no search expansion)
dig google.com. 2>&1 | grep -E "^;; QUERY|ANSWER"
```

### Exercise 2 — Add a custom hosts entry

```bash
# 1. Add a static hosts entry to CoreDNS through coredns-custom
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  internal.server: |
    internal:53 {
        errors
        hosts {
          192.168.1.99  test-legacy.internal
        }
    }
EOF

# 2. Restart CoreDNS
kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system

# 3. Verify from a pod
kubectl run -it --rm dns-check --image=registry.k8s.io/e2e-test-images/agnhost:2.67.0 --restart=Never --command -- \
  nslookup test-legacy.internal
```

### Exercise 3 — Stub zone for on-prem

```bash
# Add a stub zone to forward .corp.internal to a specific DNS
# (Use 8.8.8.8 as a stand-in if you don't have an internal DNS).
# This apply replaces coredns-custom, so it keeps the key from Exercise 2.
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: coredns-custom
  namespace: kube-system
data:
  internal.server: |
    internal:53 {
        errors
        hosts {
          192.168.1.99  test-legacy.internal
        }
    }
  corp.server: |
    corp.internal:53 {
        errors
        cache 30
        forward . 8.8.8.8
    }
EOF

kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system

# Test
kubectl run -it --rm dns-stub --image=registry.k8s.io/e2e-test-images/agnhost:2.67.0 --restart=Never --command -- \
  nslookup anything.corp.internal
# Should get NXDOMAIN or a result — but confirm it's hitting the stub zone
```

### Clean up

Remove the custom CoreDNS configuration the lab created (this also drops any `coredns-custom` keys you added in the sections above):

```bash
kubectl delete configmap coredns-custom -n kube-system --ignore-not-found
kubectl -n kube-system rollout restart deployment coredns
kubectl -n kube-system rollout status deployment coredns --timeout=120s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [CoreDNS Documentation](https://coredns.io/manual/toc/)
- [Kubernetes DNS Docs](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/)
- [CoreDNS Plugins Reference](https://coredns.io/plugins/)
- [ndots deep dive](https://pracucci.com/kubernetes-dns-resolution-ndots-options-and-why-kubernetes-clusters-need-to-resolve-external-names.html)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

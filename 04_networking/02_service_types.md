# Service Types

> Module 04 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Service Overview](#service-overview)
- [ClusterIP — Deep Dive](#clusterip--deep-dive)
  - [How iptables implements ClusterIP](#how-iptables-implements-clusterip)
- [NodePort — Deep Dive](#nodeport--deep-dive)
  - [NodePort traffic flow](#nodeport-traffic-flow)
- [LoadBalancer & Klipper — Deep Dive](#loadbalancer--klipper--deep-dive)
  - [How Klipper works](#how-klipper-works)
- [MetalLB: Production Load Balancing](#metallb-production-load-balancing)
  - [L2 mode (simpler, most common)](#l2-mode-simpler-most-common)
  - [BGP mode (advanced, data-centre)](#bgp-mode-advanced-data-centre)
- [ExternalName](#externalname)
- [Headless Services](#headless-services)
- [Service Discovery](#service-discovery)
- [Endpoints & EndpointSlices](#endpoints--endpointslices)
- [Session Affinity](#session-affinity)
- [Multi-Port Services](#multi-port-services)
- [Common Pitfalls](#common-pitfalls)
- [Lab](#lab)
  - [Exercise 1 — Compare all Service types](#exercise-1--compare-all-service-types)
  - [Exercise 2 — Headless service + DNS](#exercise-2--headless-service--dns)
  - [Clean up](#clean-up)
- [Further Reading](#further-reading)

---

## Service Overview

Services solve the fundamental Kubernetes problem: pods are ephemeral and their IP addresses change every time they restart. A Service is a durable abstraction — a stable virtual IP and DNS name — that always routes to healthy pods regardless of how many times those pods have been rescheduled.

```mermaid
flowchart TD
    EXT["External Client"] --> NP["NodePort :3xxxx"]
    EXT --> LB["LoadBalancer<br/>(Klipper IP)"]
    INT["Internal Pod"] --> CIP["ClusterIP<br/>virtual IP"]
    NP --> CIP
    LB --> CIP
    CIP --> EP["Endpoints<br/>(Pod IPs)"]
    EP --> P1["Pod 1"] & P2["Pod 2"] & P3["Pod 3"]

    style CIP fill:#6366f1,color:#fff
    style LB fill:#22c55e,color:#fff
    style NP fill:#f59e0b,color:#fff
```

Every Service gets:
- A stable **ClusterIP** (virtual IP, routes via iptables/nftables)
- A stable **DNS name**: `<service>.<namespace>.svc.cluster.local`
- An **Endpoints** object listing the pod IPs it routes to

The four Service types form a hierarchy — each builds on the one below:

```mermaid
graph TD
    CIP2["ClusterIP<br/>(base: internal virtual IP)"]
    NP2["NodePort<br/>(adds: node IP port binding)"]
    LB2["LoadBalancer<br/>(adds: external IP via Klipper/MetalLB)"]
    EN["ExternalName<br/>(special: DNS alias only)"]
    HL["Headless<br/>(ClusterIP: None)"]

    CIP2 --> NP2 --> LB2
    CIP2 -.-> HL
    CIP2 -.-> EN
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ClusterIP — Deep Dive

The default Service type. Only reachable from inside the cluster. Every other Service type also creates a ClusterIP — it is the foundation of all Service routing.

```yaml
apiVersion: v1
kind: Service
metadata:
  name: demo-clusterip
  namespace: default
spec:
  selector:
    app: demo
  ports:
    - name: http
      port: 80          # Port on the Service (ClusterIP)
      targetPort: 80    # Port on the Pod (can differ, e.g. 8080)
      protocol: TCP
  type: ClusterIP       # default — can be omitted
```

The lab file `labs/clusterip-service.yaml` contains this Service plus the `demo` Deployment it selects (nginx on port 80).

```bash
# Run from the course repo clone (see Module 02.4)
cd ~/course_k3s/04_networking
kubectl apply -f labs/clusterip-service.yaml
kubectl get svc demo-clusterip
# NAME             TYPE        CLUSTER-IP    EXTERNAL-IP   PORT(S)   AGE
# demo-clusterip   ClusterIP   10.43.0.55    <none>        80/TCP    5s

# Access from another pod (four equivalent forms), in a throwaway curl pod
CIP=$(kubectl get svc demo-clusterip -o jsonpath='{.spec.clusterIP}')
kubectl run curl-test --rm --attach --restart=Never --image=curlimages/curl:8.23.0 --command -- sh -c "
  curl -s -o /dev/null -w 'short name: %{http_code}\n' http://demo-clusterip
  curl -s -o /dev/null -w 'namespace-qualified: %{http_code}\n' http://demo-clusterip.default
  curl -s -o /dev/null -w 'FQDN: %{http_code}\n' http://demo-clusterip.default.svc.cluster.local
  curl -s -o /dev/null -w 'ClusterIP: %{http_code}\n' http://$CIP"
```

### How iptables implements ClusterIP

When you create a ClusterIP service, kube-proxy on every node watches EndpointSlices and creates iptables rules:

```mermaid
sequenceDiagram
    participant KP as "kube-proxy"
    participant API as "API server<br/>(EndpointSlices)"
    participant POD as "Source Pod"
    participant KERN as "Linux kernel<br/>(iptables rules)"
    participant DEST as "Backend Pod<br/>10.42.0.6:8080"

    KP->>API: Watch Services + EndpointSlices
    KP->>KERN: Program DNAT rules in advance<br/>(10.43.0.55:80 to 10.42.0.5 / 10.42.0.6)
    POD->>KERN: TCP SYN to 10.43.0.55:80
    Note over KERN: Random pick from the rules, no API call
    KERN->>DEST: DNAT: rewrite dst to 10.42.0.6:8080
    DEST-->>KERN: TCP SYN-ACK
    KERN-->>POD: Reverse DNAT: rewrite src to 10.43.0.55:80
```

The ClusterIP `10.43.0.55` is never assigned to any network interface — it exists only as an iptables DNAT rule. kube-proxy watches Services and EndpointSlices and programs those rules in advance; the kernel then does all load balancing without asking the API server, before any packet leaves the node.

> **iptables vs nftables vs IPVS:** k3s defaults to iptables. Larger clusters can switch kube-proxy to **nftables** mode (`--kube-proxy-arg=proxy-mode=nftables`), which uses map lookups instead of linear iptables chain traversal and scales to thousands of services. IPVS mode is deprecated upstream since Kubernetes 1.35; don't choose it for new clusters.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## NodePort — Deep Dive

NodePort extends ClusterIP by binding a port on **every node** in the cluster (in the range 30000–32767). External clients can reach the service by connecting to any node's IP at the NodePort.

```yaml
apiVersion: v1
kind: Service
metadata:
  name: demo-nodeport
spec:
  selector:
    app: demo
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30080   # optional: omit to auto-assign from range
  type: NodePort
```

This is the lab file `labs/nodeport-service.yaml`. It selects the `demo` Deployment from `labs/clusterip-service.yaml`, so apply that first:

```bash
kubectl apply -f labs/nodeport-service.yaml
kubectl get svc demo-nodeport
# NAME            TYPE       CLUSTER-IP     EXTERNAL-IP   PORT(S)        AGE
# demo-nodeport   NodePort   10.43.0.88     <none>        80:30080/TCP   5s

# Access from outside the cluster — any node's IP works
NODE_IP=$(hostname -I | awk '{print $1}')   # run on the node; any node's IP works
curl "http://${NODE_IP}:30080"
```

### NodePort traffic flow

```mermaid
flowchart LR
    EXT["External client"] -->|"TCP :30080"| NODE1["Node 1<br/>192.168.1.10:30080"]
    EXT -->|"TCP :30080"| NODE2["Node 2<br/>192.168.1.11:30080"]
    NODE1 -->|"iptables DNAT<br/>to any pod"| P1["Pod on node 1"]
    NODE1 -->|"iptables DNAT<br/>cross-node"| P2["Pod on node 2"]
    NODE2 -->|"iptables DNAT"| P1
    NODE2 -->|"iptables DNAT"| P2
```

Notice that a request arriving at Node 1 may be forwarded to a pod on Node 2. This adds one extra network hop. To avoid this, set `externalTrafficPolicy: Local`:

```yaml
spec:
  type: NodePort
  externalTrafficPolicy: Local   # only routes to pods on the receiving node
  # CAUTION: if no pods are on a node, that node will drop the connection
```

`externalTrafficPolicy: Local` also **preserves the client source IP** (normally SNAT hides it), which is useful for logging real client IPs or implementing IP-based rate limiting.

> **When to use NodePort:** Development, testing, or simple setups where you have a single server and no cloud load balancer. For production multi-node clusters, prefer LoadBalancer or Ingress.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## LoadBalancer & Klipper — Deep Dive

LoadBalancer is the standard Kubernetes mechanism for provisioning an external IP from the underlying infrastructure. In cloud environments (AWS, GCP, Azure), it provisions a cloud load balancer. On bare metal, k3s ships with **Klipper** to fill this role.

```bash
# Write the Service manifest, then apply it (cleaned up at the end of this lesson)
cat > my-app-lb.yaml <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: my-app-lb
spec:
  selector:
    app: demo          # the demo Deployment from labs/clusterip-service.yaml
  ports:
    - port: 8080       # not 80: Traefik's LoadBalancer already holds 80 and 443
      targetPort: 80
  type: LoadBalancer
EOF
kubectl apply -f my-app-lb.yaml
kubectl get svc my-app-lb
# NAME        TYPE           CLUSTER-IP    EXTERNAL-IP     PORT(S)          AGE
# my-app-lb   LoadBalancer   10.43.0.99    192.168.1.10    8080:31234/TCP   10s
# EXTERNAL-IP lists the IP of every node that runs an svclb pod
# (on a single node, that's the node's own IP)

# Access directly on port 8080 (the first EXTERNAL-IP; wait a few seconds if it is still <pending>)
kubectl wait --for=jsonpath='{.status.loadBalancer.ingress}' svc/my-app-lb --timeout=60s
EXT_IP=$(kubectl get svc my-app-lb -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
curl "http://$EXT_IP:8080"
```

### How Klipper works

```mermaid
flowchart LR
    EXT["External Client<br/>http://192.168.1.10:8080"] --> HOST["Node network interface<br/>192.168.1.10"]
    HOST -->|"hostPort :8080"| KLIPPER["svclb pod<br/>(DaemonSet in kube-system)"]
    KLIPPER -->|"iptables DNAT"| SVC["ClusterIP Service<br/>10.43.0.99:8080"]
    SVC -->|"iptables DNAT"| P1["Pod 1"]
    SVC -->|"iptables DNAT"| P2["Pod 2"]
```

When you create a `LoadBalancer` service, the ServiceLB controller (Klipper) creates a DaemonSet named `svclb-<service>-<hash>` in `kube-system`. Each svclb pod claims the service port on its node with a **hostPort** (not `hostNetwork`) and uses iptables rules to forward the traffic to the Service's ClusterIP. The Service status then lists the IPs of **all** nodes that run an svclb pod as `EXTERNAL-IP`.

**Klipper limitations:**

- On a single-node cluster: the node's IP — works perfectly
- On multi-node: every node's IP is listed; clients (or DNS) must pick one and handle node failure themselves
- No floating VIP, no ARP announcements and no BGP — Klipper only opens host ports
- One port per node: a second LoadBalancer Service on the same port leaves its svclb pods `Pending` (for example, ports 80 and 443 are taken by Traefik)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## MetalLB: Production Load Balancing

For production multi-node clusters, **MetalLB** replaces Klipper and provides proper L2 ARP or BGP-based load balancing with floating IPs.

### L2 mode (simpler, most common)

MetalLB responds to ARP requests for the external IP. Any node in the cluster can answer. On failure of the announcing node, another node takes over via gratuitous ARP.

```mermaid
flowchart LR
    CLIENT["External Client"] -->|"ARP: who has 192.168.1.200?"| MNODE["MetalLB speaker<br/>(announcing node)"]
    MNODE -->|"ARP reply: MAC=aa:bb:cc..."| CLIENT
    CLIENT -->|"TCP to 192.168.1.200:80"| MNODE
    MNODE --> SVC["ClusterIP Service"]
    SVC --> P1["Pod 1"] & P2["Pod 2"]
```

> **Optional: read, do not run on your course cluster.** The course labs use Klipper (the built-in ServiceLB); Exercise 1 below expects it. Try MetalLB only on a **throwaway VM**, and be careful with the address pool: MetalLB answers ARP for every address in it, so an address that another device already uses (or that your DHCP server hands out) is taken over and breaks that device. Ask whoever runs the network for a free range **outside the DHCP pool**.

**Step 1: disable Klipper.** On a fresh VM, at install time:

```bash
( [ ! -e /usr/local/bin/k3s ] || { echo "k3s is already installed: add 'disable: servicelb' to /etc/rancher/k3s/config.yaml and restart k3s instead"; exit 1; }
  curl -sfL https://get.k3s.io | sh -s - --disable servicelb )
```

On a VM where k3s already runs, do not rerun the installer with only this flag (it drops the flags you installed with). Add `disable: servicelb` to `/etc/rancher/k3s/config.yaml` and run `sudo systemctl restart k3s`.

```bash
# Step 2: Install MetalLB (refuses while ServiceLB is active, as on the course node)
(
if kubectl get pods -n kube-system -o name | grep -q svclb-; then
  echo "STOP: ServiceLB is active (the course node). Fresh VM or --disable=servicelb only."
  exit 1
fi
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml

# Wait for MetalLB to be ready (its webhook must be up before Step 3)
kubectl wait -n metallb-system pod --all --for=condition=Ready --timeout=90s
)
```

**Step 3: configure an IP pool (L2 mode).** Fill in a free range first:

```bash
POOL="REPLACE_ME"   # e.g. 192.168.1.200-192.168.1.210: unused, outside the DHCP range
if [ "$POOL" = REPLACE_ME ]; then
  echo "Set POOL to a free address range first"
else
kubectl apply -f - <<EOF
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: first-pool
  namespace: metallb-system
spec:
  addresses:
    - ${POOL}
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: default
  namespace: metallb-system
EOF
fi
```

### BGP mode (advanced, data-centre)

BGP mode advertises the service IPs as routes to upstream routers. Provides true ECMP load balancing and no single point of failure. Requires a BGP-capable router.

```yaml
apiVersion: metallb.io/v1beta2
kind: BGPPeer
metadata:
  name: router
  namespace: metallb-system
spec:
  myASN: 64512
  peerASN: 64512
  peerAddress: 192.168.1.1
---
apiVersion: metallb.io/v1beta1
kind: BGPAdvertisement
metadata:
  name: default
  namespace: metallb-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ExternalName

ExternalName is a special Service type that creates a DNS `CNAME` record pointing to an external hostname. It has no ClusterIP and does no actual proxying — it just rewrites DNS.

```yaml
apiVersion: v1
kind: Service
metadata:
  name: external-db
  namespace: default
spec:
  type: ExternalName
  externalName: database.prod.example.com
```

```bash
# Pods can now reference the database by in-cluster name
# external-db.default.svc.cluster.local
# resolves to CNAME: database.prod.example.com
# which then resolves normally via upstream DNS

# From any pod (example form; the course doesn't create external-db):
#   kubectl exec -it some-pod -- nslookup external-db
# Server:    10.43.0.10
# Name:      external-db.default.svc.cluster.local
# Address 1: 203.0.113.5 database.prod.example.com
```

**Use cases:**
- Abstract a managed cloud database (RDS, Cloud SQL) behind an in-cluster name so you can change the endpoint without updating app configs
- Provide an alias for an external SaaS API that your cluster consumes
- Support migration: start with ExternalName pointing to legacy, later replace with a real in-cluster Service

> **Limitation:** ExternalName only works at the DNS level. It does not support TLS certificate verification (the returned hostname is the original), and it does not provide health checking, load balancing, or connection pooling.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Headless Services

A headless Service has `clusterIP: None`. Instead of creating a virtual IP, DNS returns the individual pod IP addresses directly. This enables clients to connect directly to specific pod instances — essential for StatefulSets.

```yaml
apiVersion: v1
kind: Service
metadata:
  name: my-headless
spec:
  selector:
    app: my-app
  clusterIP: None    # ← this makes it headless
  ports:
    - port: 80
      targetPort: 80
```

```mermaid
graph LR
    subgraph "Regular ClusterIP Service"
        C1["DNS my-svc"] -->|"returns 10.43.0.55"| CIP["Virtual IP<br/>10.43.0.55"]
        CIP --> PP1["Pod 1"]
        CIP --> PP2["Pod 2"]
    end
    subgraph "Headless Service"
        C2["DNS my-headless"] -->|"returns multiple A records"| A1["10.42.0.5 (Pod 1)"]
        C2 --> A2["10.42.0.6 (Pod 2)"]
    end
```

```bash
# DNS for headless service returns all pod IPs (multiple A records)
# From any pod (example form; the course doesn't create my-headless):
#   kubectl exec -it some-pod -- nslookup my-headless
# Server:    10.43.0.10
# Name:      my-headless.default.svc.cluster.local
# Address 1: 10.42.0.5 10-42-0-5.my-headless.default.svc.cluster.local
# Address 2: 10.42.0.6 10-42-0-6.my-headless.default.svc.cluster.local
# (Deployment pods get IP-based names; only StatefulSet pods get stable names, see below)
```

**StatefulSet + headless service:** When a StatefulSet named `mysql` uses a headless service named `mysql`, each pod gets a stable DNS name:

- `mysql-0.mysql.default.svc.cluster.local` → Pod 0
- `mysql-1.mysql.default.svc.cluster.local` → Pod 1

This allows a MySQL Galera or Redis Sentinel member to always find its peers by a predictable name, regardless of IP changes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Service Discovery

k3s CoreDNS handles service discovery automatically. Every pod's `/etc/resolv.conf` points to CoreDNS, and CoreDNS watches the Kubernetes API for Service changes.

```mermaid
sequenceDiagram
    participant POD as "Pod (app container)"
    participant DNS as "CoreDNS (10.43.0.10)"
    participant SVC as "Service ClusterIP"

    POD->>DNS: DNS query: my-service.default.svc.cluster.local
    DNS-->>POD: A record: 10.43.0.55 (ClusterIP)
    POD->>SVC: TCP connect to 10.43.0.55:80
    SVC->>SVC: iptables DNAT to pod IP
    SVC-->>POD: Response
```

```text
# DNS name formats
my-service                                    # same namespace (short)
my-service.other-namespace                    # cross-namespace
my-service.other-namespace.svc                # explicit svc subdomain
my-service.other-namespace.svc.cluster.local  # fully qualified (FQDN)

# Test DNS from pod
kubectl run --rm --attach dns-test --image=registry.k8s.io/e2e-test-images/agnhost:2.67.0 --restart=Never --command -- nslookup kubernetes
# Server:		10.43.0.10
# Address:	10.43.0.10#53
#
# Name:	kubernetes.default.svc.cluster.local
# Address: 10.43.0.1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Endpoints & EndpointSlices

The **Endpoints** object is the live list of pod IPs backing a Service. It's updated automatically by the Endpoints controller whenever pods are added, removed, or change health.

```bash
# View endpoints (pod IPs behind a service)
# The Endpoints API is deprecated since Kubernetes 1.33: this still works but prints a warning
kubectl get endpoints my-service
# NAME         ENDPOINTS                         AGE
# my-service   10.42.0.5:80,10.42.0.6:80         5m

# If endpoints shows <none>, the selector doesn't match any pods
# Compare these two:
kubectl describe svc my-service | grep Selector
kubectl get pods --show-labels

# Full endpoint details
kubectl get endpoints my-service -o yaml

# EndpointSlices (newer API, auto-created, better scalability)
kubectl get endpointslices -l kubernetes.io/service-name=my-service
```

**EndpointSlices** were introduced to solve scalability problems with the original Endpoints object. A single Endpoints object for a 1000-replica service was enormous and caused performance issues — every update required retransmitting the entire object. EndpointSlices shard this into 100-endpoint chunks.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Session Affinity

By default, Services load-balance each connection independently. Session affinity ensures a client always hits the same pod — useful for applications that store session state in memory.

```yaml
spec:
  sessionAffinity: ClientIP
  sessionAffinityConfig:
    clientIP:
      timeoutSeconds: 3600   # 1 hour
```

Session affinity works by looking at the source IP in the iptables rule — connections from the same client IP are always forwarded to the same pod.

> **Important caveat:** Session affinity uses client IP, which may not work correctly behind NAT or cloud load balancers where multiple clients share the same external IP. It also breaks when pods restart (the pod IP changes). For robust session handling, use application-level solutions: JWT tokens, database-backed sessions, or Redis session stores.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Multi-Port Services

A single Service can expose multiple ports. Port names are required when multiple ports are defined:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: my-app-multiport
spec:
  selector:
    app: my-app
  ports:
    - name: http       # name required for multi-port services
      port: 80
      targetPort: 8080
    - name: https
      port: 443
      targetPort: 8443
    - name: metrics    # Prometheus scraping
      port: 9090
      targetPort: 9090
  type: ClusterIP
```

Named ports offer an additional benefit: you can reference the port name in ProbeActions and readiness checks, and if the pod changes its port number, you only need to update the port definition in the pod spec — Services and Ingresses using the port by name automatically pick up the change.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Selector mismatch | EndpointSlice ENDPOINTS shows `<unset>` | `kubectl get endpointslices` + compare selector vs pod labels |
| `port` vs `targetPort` confusion | Connection refused | `port` = service port; `targetPort` = container port |
| NodePort range violation | Validation error on create | NodePort must be 30000–32767 |
| Klipper on multi-node | EXTERNAL-IP lists every node's IP; no single VIP and no failover | Disable Klipper (`--disable servicelb`), use MetalLB for a floating VIP |
| ClusterIP from outside cluster | Connection timeout | ClusterIP is internal-only; use NodePort, LoadBalancer, or Ingress |
| DNS short name fails cross-namespace | `Name or service not known` | Use full FQDN: `svc.namespace.svc.cluster.local` |
| `externalTrafficPolicy: Local` with zero local pods | Connections dropped silently | Ensure at least one pod runs on nodes receiving external traffic, or use `Cluster` mode |
| Session affinity with NAT | All traffic hits same pod | Multiple clients behind NAT share one IP; use application-level sessions |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Exercise 1 — Compare all Service types

```bash
# 1. Create a test deployment. http-echo needs "-text=..." as an argument;
#    "kubectl create deployment ... -- <args>" would set the container command
#    instead, so use a manifest with args:
kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: echo
  labels:
    app: echo
spec:
  replicas: 3
  selector:
    matchLabels:
      app: echo
  template:
    metadata:
      labels:
        app: echo
    spec:
      containers:
        - name: echo
          image: hashicorp/http-echo:1.0
          args: ["-text=hello from echo"]
          ports:
            - containerPort: 5678
EOF
kubectl rollout status deployment/echo

# 2. ClusterIP (internal)
kubectl expose deployment echo --port=5678 --name=echo-clusterip
kubectl get svc echo-clusterip
# Test from inside the cluster
kubectl run --rm --attach test --image=busybox:1.38 --restart=Never -- \
  wget -qO- http://echo-clusterip:5678

# 3. NodePort (external)
kubectl expose deployment echo --port=5678 --type=NodePort --name=echo-nodeport
kubectl get svc echo-nodeport
# Note the auto-assigned NodePort
NODE_PORT=$(kubectl get svc echo-nodeport -o jsonpath='{.spec.ports[0].nodePort}')
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[0].address}')
curl http://$NODE_IP:$NODE_PORT

# 4. LoadBalancer (Klipper)
kubectl expose deployment echo --port=5678 --type=LoadBalancer --name=echo-lb
kubectl get svc echo-lb
# Wait (up to 60 s) for the EXTERNAL-IP to appear
kubectl wait --for=jsonpath='{.status.loadBalancer.ingress}' svc/echo-lb --timeout=60s
EXT_IP=$(kubectl get svc echo-lb -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
curl http://$EXT_IP:5678
```

### Exercise 2 — Headless service + DNS

```bash
# 1. Create a headless service
kubectl expose deployment echo --port=5678 --name=echo-headless \
  --cluster-ip=None

# 2. Compare DNS resolution
# agnhost has a full nslookup (busybox's can mislead):
#   echo-clusterip → single A record (ClusterIP)
#   echo-headless  → multiple A records (one per pod)
kubectl run --rm --attach dnstest --image=registry.k8s.io/e2e-test-images/agnhost:2.67.0 --restart=Never --command -- \
  sh -c 'nslookup echo-clusterip; nslookup echo-headless'
```

### Clean up

```bash
kubectl delete deployment echo --ignore-not-found
kubectl delete svc echo-clusterip echo-nodeport echo-lb echo-headless --ignore-not-found

# Also remove the services and the demo Deployment applied from labs/ earlier in this lesson.
# This frees NodePort 30080, which the Argo CD install in Module 11 needs.
kubectl delete svc demo-clusterip demo-nodeport my-app-lb --ignore-not-found
kubectl delete deployment demo --ignore-not-found
rm -f my-app-lb.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes Services Docs](https://kubernetes.io/docs/concepts/services-networking/service/)
- [Klipper LB](https://github.com/k3s-io/klipper-lb)
- [MetalLB](https://metallb.universe.tf/)
- [Networking Cheatsheet](../cheatsheets/networking-cheatsheet.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Network Policies
> Module 09 · Lesson 02 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Default Allow-All Behaviour](#default-allow-all-behaviour)
- [How NetworkPolicy Works Under the Hood](#how-networkpolicy-works-under-the-hood)
  - [Enforcement Mechanisms by CNI](#enforcement-mechanisms-by-cni)
- [NetworkPolicy Enforcement on k3s](#networkpolicy-enforcement-on-k3s)
  - [How to check if NetworkPolicy is enforced](#how-to-check-if-networkpolicy-is-enforced)
  - [If enforcement is disabled or you need an advanced dataplane](#if-enforcement-is-disabled-or-you-need-an-advanced-dataplane)
- [NetworkPolicy Spec Anatomy](#networkpolicy-spec-anatomy)
  - [Key semantics](#key-semantics)
  - [AND vs OR for combined selectors](#and-vs-or-for-combined-selectors)
- [The Default-Deny Pattern](#the-default-deny-pattern)
  - [Why start with deny-all?](#why-start-with-deny-all)
- [Ingress Policies](#ingress-policies)
  - [Pattern 1 — Allow from same namespace](#pattern-1--allow-from-same-namespace)
  - [Pattern 2 — Allow from specific namespace](#pattern-2--allow-from-specific-namespace)
  - [Pattern 3 — Allow from ingress controller](#pattern-3--allow-from-ingress-controller)
  - [Pattern 4 — Allow from specific pod label (cross-namespace)](#pattern-4--allow-from-specific-pod-label-cross-namespace)
- [Egress Policies](#egress-policies)
  - [Pattern 1 — Allow DNS (critical — always add this first)](#pattern-1--allow-dns-critical--always-add-this-first)
  - [Pattern 2 — Allow egress to a specific service](#pattern-2--allow-egress-to-a-specific-service)
  - [Pattern 3 — Allow egress to an external IP range](#pattern-3--allow-egress-to-an-external-ip-range)
  - [Pattern 4 — Block all egress except DNS](#pattern-4--block-all-egress-except-dns)
- [Namespace Selector vs Pod Selector](#namespace-selector-vs-pod-selector)
  - [When to use `namespaceSelector`](#when-to-use-namespaceselector)
  - [When to use `podSelector`](#when-to-use-podselector)
  - [AND vs OR — the critical distinction](#and-vs-or--the-critical-distinction)
  - [Common Mistakes](#common-mistakes)
- [CNI Compatibility — When to Replace Flannel](#cni-compatibility--when-to-replace-flannel)
  - [Switching to Canal (for Calico's richer policy model)](#switching-to-canal-for-calicos-richer-policy-model)
  - [Switching to Calico (for advanced policy or eBPF)](#switching-to-calico-for-advanced-policy-or-ebpf)
- [Allow Specific Ingress](#allow-specific-ingress)
- [Allow Specific Egress](#allow-specific-egress)
- [Namespace Isolation](#namespace-isolation)
- [Pod Selector Rules](#pod-selector-rules)
- [Practical Patterns](#practical-patterns)
  - [Allow Frontend → Backend](#allow-frontend--backend)
  - [Block Egress to Internet](#block-egress-to-internet)
  - [Allow DNS](#allow-dns)
- [Testing NetworkPolicy](#testing-networkpolicy)
  - [Deploy a test pod](#deploy-a-test-pod)
  - [Testing ingress with curl](#testing-ingress-with-curl)
  - [Testing with netcat](#testing-with-netcat)
  - [Using tcpdump to observe drops](#using-tcpdump-to-observe-drops)
  - [Systematic verification checklist](#systematic-verification-checklist)
- [NetworkPolicy Limitations](#networkpolicy-limitations)
  - [What NetworkPolicy cannot do](#what-networkpolicy-cannot-do)
  - [The service mesh gap](#the-service-mesh-gap)
- [Writing a NetworkPolicy — Decision Tree](#writing-a-networkpolicy--decision-tree)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

NetworkPolicies are the Kubernetes firewall abstraction. They let you express which pods can talk to which other pods (and external endpoints) using label selectors and CIDR blocks. Without NetworkPolicies, every pod in your cluster can reach every other pod — a significant lateral movement risk.

In production, a compromised container with unrestricted network access can pivot to databases, internal APIs, and metadata services. NetworkPolicies provide the network segmentation layer that limits blast radius when a container is compromised.

Key facts:
- NetworkPolicies are **namespace-scoped** resources
- They are **additive** — multiple policies selecting the same pod are OR'd together
- They require a **CNI that enforces them** — k3s enables this **by default** via its built-in NetworkPolicy controller (standalone Flannel outside k3s does not enforce policy)
- They operate at **Layer 3/4** (IP + port); for Layer 7 rules you need a service mesh

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Default Allow-All Behaviour

By default, Kubernetes applies **no network restrictions**. All pods can:
- Accept connections from any source (unrestricted ingress)
- Connect to any destination (unrestricted egress)

```mermaid
graph LR
    subgraph "Before NetworkPolicy (flat network)"
        FE["frontend pod"] <-->|"allowed"| BE["backend pod"]
        FE <-->|"allowed"| DB["database pod"]
        BE <-->|"allowed"| DB
        FE <-->|"allowed"| EXT["internet / external"]
        DB <-->|"allowed"| EXT
        ATTK["attacker pod"] <-->|"allowed"| DB
        ATTK <-->|"allowed"| BE
    end
```

```mermaid
graph LR
    subgraph "After NetworkPolicy (enforced paths)"
        FE2["frontend pod"] -->|"TCP :8080 allowed"| BE2["backend pod"]
        BE2 -->|"TCP :5432 allowed"| DB2["database pod"]
        FE2 --->|"blocked"| DB2
        EXT2["internet"] --->|"blocked"| BE2
        EXT2 --->|"blocked"| DB2
        ATTK2["attacker pod"] --->|"blocked"| DB2
        ATTK2 --->|"blocked"| BE2
    end
```

This "flat network" model is convenient but dangerous in production:
- A compromised `frontend` pod can directly query the `database` pod
- Any pod can exfiltrate data to the internet
- A misconfigured service can be reached from anywhere
- A rogue pod can scan internal services undetected

NetworkPolicies change the default — and on stock k3s they are **enforced out of the box** by the built-in policy controller.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## How NetworkPolicy Works Under the Hood

Understanding enforcement mechanics helps you debug policy issues and choose the right CNI.

When you create a NetworkPolicy object in the Kubernetes API, the CNI plugin's policy controller watches for it and translates it into kernel-level enforcement rules. The exact mechanism depends on the CNI:

```mermaid
sequenceDiagram
    participant Pod as "Pod A (sender)"
    participant K as "Linux Kernel"
    participant CNI as "CNI Policy Controller"
    participant KAPI as "kube-apiserver"
    participant PodB as "Pod B (receiver)"

    KAPI-->>CNI: NetworkPolicy created/updated
    CNI->>K: Translate policy to iptables rules or eBPF programs

    Pod->>K: send packet to Pod B IP:port
    K->>K: evaluate iptables chains or eBPF hook
    alt Policy allows traffic
        K->>PodB: forward packet
        PodB-->>Pod: response
    else Policy blocks traffic
        K->>Pod: drop or reject packet
        Note over Pod: connection times out (drop) or fails fast (reject)
    end
```

### Enforcement Mechanisms by CNI

| CNI | Enforcement Method | Performance |
|---|---|---|
| k3s (Flannel + built-in controller) | iptables/ipset (kube-router-based) | Good |
| Standalone Flannel (non-k3s) | None — no policy enforcement | N/A |
| Canal (Flannel + Calico) | iptables rules per-pod | Good |
| Calico | iptables or eBPF | Good to excellent |
| Cilium | eBPF programs (kernel bypass) | Excellent |
| Weave Net | iptables | Good |

**iptables mode:** The CNI controller inserts `ACCEPT`/`DROP` rules into custom iptables chains. Each pod gets its own chain. Rules are re-evaluated on every packet.

**eBPF mode (Cilium/Calico):** Programs are attached directly to network interfaces at the kernel level using BPF hooks. Faster than iptables for large rule sets and enables L7 awareness.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## NetworkPolicy Enforcement on k3s

> **The most important k3s-specific fact in this lesson: k3s enforces NetworkPolicy *by default*.** Unlike standalone Flannel — which has no policy engine — k3s ships a built-in NetworkPolicy controller (based on kube-router) that programs iptables/ipset rules for every `NetworkPolicy` you apply, even with the default Flannel backend.

This means a deny-all policy on a stock k3s cluster **is enforced** — you do **not** need Calico or Cilium just to get basic NetworkPolicy support. (You would only swap CNIs for advanced features like eBPF dataplanes, L7/global policies, or richer observability — see the section below.)

The built-in controller can be turned off with `--disable-network-policy` at install time. If you disable it (or replace Flannel without a policy engine), applied policies are accepted by the API server but **not enforced** at the network level — so always verify enforcement after changing CNI settings.

### How to check if NetworkPolicy is enforced

```bash
# Check which CNI is running. k3s's Flannel is built into the k3s binary,
# so it has no pods; only a pod-based CNI (canal, calico, cilium) shows here.
kubectl get pods -n kube-system -o wide | grep -E 'canal|calico|cilium|weave' \
  || echo "No CNI pods: the embedded Flannel is in use"

# Check the CNI config on a node (k3s keeps it under its own data dir)
sudo sh -c 'cat /var/lib/rancher/k3s/agent/etc/cni/net.d/*.conflist' | grep -i type

# Quick test: apply a deny-all policy and verify it is enforced
kubectl create namespace netpol-test --dry-run=client -o yaml | kubectl apply -f -
# --expose also creates a Service named "server", so http://server resolves
# a deny-all left from an earlier run would make the "before" test fail
kubectl delete networkpolicy deny-all -n netpol-test --ignore-not-found
kubectl get pod server -n netpol-test >/dev/null 2>&1 || kubectl run server --image=nginx:1.30-alpine -n netpol-test --expose --port=80
kubectl get pod client -n netpol-test >/dev/null 2>&1 || kubectl run client --image=busybox:1.38 -n netpol-test -- sleep 3600
kubectl wait --for=condition=ready pod/server pod/client -n netpol-test --timeout=120s

# Before policy: should succeed
kubectl exec -n netpol-test client -- wget -q -O- --timeout=3 http://server 2>&1 | head -1

# Apply deny-all
kubectl apply -n netpol-test -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
  namespace: netpol-test
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
EOF

# After policy: should fail if CNI enforces policies
kubectl exec -n netpol-test client -- wget -q -O- --timeout=3 http://server 2>&1

# On a stock k3s cluster the second request FAILS (the built-in controller enforces deny-all).
# If it SUCCEEDS, enforcement is off — k3s was installed with --disable-network-policy,
# or Flannel was replaced by a CNI without a policy engine.
# Clean up
kubectl delete namespace netpol-test
```

### If enforcement is disabled or you need an advanced dataplane

If you installed k3s with `--disable-network-policy` and want policy back, reinstall without that flag. If you need an advanced dataplane (eBPF, L7 rules, global/cluster-wide policies), replace Flannel with Calico or Cilium:

> **Separate throwaway VM only, not your course cluster.** Re-running the installer with `--flannel-backend=none` on an existing node removes its pod network: running pods lose connectivity and the cluster stays broken until a new CNI is fully set up. Use a fresh VM where k3s is not installed yet.

**Canal (choose ONE CNI).** The sections [Switching to Canal](#switching-to-canal-for-calicos-richer-policy-model) and [Switching to Calico](#switching-to-calico-for-advanced-policy-or-ebpf) below show the same choice in more detail.

```bash
# Refuses to run where k3s is already installed (your course node): fresh VM only.
# If a step after the installer failed on the fresh VM, re-run only the steps after it.
( if command -v k3s >/dev/null 2>&1; then echo "STOP: k3s is installed here. Use a fresh VM."; exit 1; fi
# Install k3s WITHOUT the default Flannel CNI and its policy controller
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -s - \
  --flannel-backend=none \
  --disable-network-policy

# Install Canal (Flannel networking + Calico policy engine).
# canal.yaml defaults to the 10.244.0.0/16 pod network; k3s uses 10.42.0.0/16.
curl -fsSLo canal.yaml https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/canal.yaml
sed -i 's#10.244.0.0/16#10.42.0.0/16#' canal.yaml
kubectl apply -f canal.yaml

# Verify Canal is running
kubectl get pods -n kube-system -l k8s-app=canal )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## NetworkPolicy Spec Anatomy

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: example-policy
  namespace: my-app          # policies are namespaced
spec:
  podSelector:               # which pods this policy applies TO
    matchLabels:
      app: backend
  policyTypes:               # declare which directions this policy controls
    - Ingress
    - Egress
  ingress:                   # rules for incoming traffic
    - from:                  # list of allowed sources (OR'd together)
        - podSelector:
            matchLabels:
              app: frontend
      ports:
        - protocol: TCP
          port: 8080
  egress:                    # rules for outgoing traffic
    - to:                    # list of allowed destinations (OR'd together)
        - podSelector:
            matchLabels:
              app: database
      ports:
        - protocol: TCP
          port: 5432
```

### Key semantics

| Concept | Behaviour |
|---|---|
| Empty `podSelector: {}` | Matches **all** pods in the namespace |
| `policyTypes: [Ingress]` only | Policy controls ingress; egress is unrestricted |
| `policyTypes: [Egress]` only | Policy controls egress; ingress is unrestricted |
| Multiple `from` / `to` entries | OR logic — traffic is allowed if it matches **any** entry |
| Multiple `ports` entries | OR logic — traffic is allowed if it matches **any** port |
| `from` with both `podSelector` and `namespaceSelector` in same entry | AND logic — must match both |
| `from` with `podSelector` and `namespaceSelector` as separate entries | OR logic |

### AND vs OR for combined selectors

```yaml
# AND — pod must be in namespace AND have label (one list entry, two fields)
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: frontend-ns
      podSelector:
        matchLabels:
          app: frontend

# OR — pod is in the namespace OR has the label (two separate list entries)
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: frontend-ns
    - podSelector:
        matchLabels:
          app: frontend
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The Default-Deny Pattern

The most secure starting point for any namespace is a **deny-all** policy that blocks all ingress and egress. Then you add explicit allow rules for every traffic path that your application actually needs.

This approach is called **allowlist** or **least-privilege** networking. It is the opposite of the default Kubernetes behaviour.

```mermaid
graph TB
    subgraph "Default-Deny Pattern"
        DA["deny-all policy<br/>(podSelector: {})"] -->|"blocks by default"| ALL["all pods in namespace"]

        ALL -->|"explicit allow"| DNS_RULE["allow-dns<br/>egress UDP/TCP :53 → kube-dns"]
        ALL -->|"explicit allow"| FE_BE["allow-frontend-to-backend<br/>ingress TCP :8080 from app=frontend"]
        ALL -->|"explicit allow"| BE_DB["allow-backend-to-db<br/>egress TCP :5432 to app=database"]
        ALL -->|"explicit allow"| PROM["allow-prometheus<br/>ingress TCP :9090 from monitoring ns"]
    end
```

### Why start with deny-all?

1. **Unknown unknowns:** Without deny-all, any new pod is automatically reachable from everything. You may not realise a debug pod is exposing a database until it is exploited.
2. **Blast radius reduction:** If a pod is compromised, it cannot reach other services unless explicitly allowed.
3. **Auditability:** With deny-all, every traffic path is documented as a policy object. You can review what is allowed by listing NetworkPolicies.
4. **Compliance:** PCI-DSS, SOC 2, and HIPAA frameworks require network segmentation. Deny-all with explicit allows is the standard approach.

```yaml
# Step 1: Deny ALL ingress and egress for every pod in the namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
  namespace: my-app
spec:
  podSelector: {}       # matches all pods
  policyTypes:
    - Ingress
    - Egress
  # No ingress or egress rules = deny everything
```

After applying this policy:
- No pod can receive traffic from anywhere
- No pod can send traffic anywhere (including DNS — see [Allow DNS](#allow-dns) below)

> **Common mistake:** Forgetting to allow DNS after applying deny-all egress. Pods will fail to resolve service names. Always add the DNS allow rule immediately after the deny-all.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Ingress Policies

Four common ingress patterns you will use in almost every application:

### Pattern 1 — Allow from same namespace

```yaml
# Allow all pods in the same namespace to send traffic to this pod
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector: {}   # empty = all pods in the SAME namespace only
      ports:
        - protocol: TCP
          port: 8080
```

Note: `podSelector: {}` (empty) matches all pods **in the same namespace as the NetworkPolicy**. It does not match pods from other namespaces.

### Pattern 2 — Allow from specific namespace

```yaml
# Allow ingress from the monitoring namespace (e.g., Prometheus scraping)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-from-monitoring
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: monitoring
          podSelector:
            matchLabels:
              app.kubernetes.io/name: prometheus
      ports:
        - protocol: TCP
          port: 9090
```

### Pattern 3 — Allow from ingress controller

```yaml
# Allow the Traefik ingress controller to reach application pods
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-ingress-controller
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: frontend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
      ports:
        - protocol: TCP
          port: 3000
```

### Pattern 4 — Allow from specific pod label (cross-namespace)

```yaml
# Allow any pod with app=api-client label in any namespace
# Use with caution — namespaceSelector: {} matches ALL namespaces
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-api-clients
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector: {}       # any namespace
          podSelector:
            matchLabels:
              role: api-client        # but only pods with this label
      ports:
        - protocol: TCP
          port: 8080
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Egress Policies

Egress policies are equally important — they prevent compromised pods from exfiltrating data or reaching command-and-control servers.

### Pattern 1 — Allow DNS (critical — always add this first)

```yaml
# ALWAYS add this rule to any namespace with egress restrictions
# Without DNS, pods cannot resolve service names at all
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: my-app
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

### Pattern 2 — Allow egress to a specific service

```yaml
# Allow backend pods to reach only the database service
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-backend-to-db
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Egress
  egress:
    - to:
        - podSelector:
            matchLabels:
              app: database
      ports:
        - protocol: TCP
          port: 5432
```

### Pattern 3 — Allow egress to an external IP range

```yaml
# Allow backend to reach an on-premises API endpoint
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-onprem-api
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Egress
  egress:
    - to:
        - ipBlock:
            cidr: 10.20.0.0/24       # on-prem CIDR
            except:
              - 10.20.0.1/32         # exclude gateway IP if needed
      ports:
        - protocol: TCP
          port: 443
```

### Pattern 4 — Block all egress except DNS

```yaml
# Lock down a namespace so pods can only resolve names, nothing else
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: egress-dns-only
  namespace: my-app
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    # No other egress rules = everything else is blocked
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Namespace Selector vs Pod Selector

One of the most common sources of NetworkPolicy bugs is using the wrong selector type or confusing AND vs OR logic.

### When to use `namespaceSelector`

Use `namespaceSelector` when you want to allow traffic from/to **all pods in a namespace**, or when you need to combine namespace identity with pod identity (AND logic).

```yaml
# Allow from the entire "staging" namespace
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: staging
```

### When to use `podSelector`

Use `podSelector` alone when the source pods are in the **same namespace** as the NetworkPolicy.

```yaml
# Allow from frontend pods in the SAME namespace
- from:
    - podSelector:
        matchLabels:
          app: frontend
```

### AND vs OR — the critical distinction

```yaml
# AND — must be a prometheus pod IN the monitoring namespace
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: monitoring
      podSelector:             # same list item = AND
        matchLabels:
          app: prometheus

# OR — any pod in monitoring namespace OR any pod with app=prometheus anywhere
- from:
    - namespaceSelector:       # separate list items = OR
        matchLabels:
          kubernetes.io/metadata.name: monitoring
    - podSelector:
        matchLabels:
          app: prometheus
```

The OR form is almost always a mistake when you intend AND. The AND form is the safe default.

### Common Mistakes

| Mistake | Symptom | Fix |
|---|---|---|
| `podSelector` alone for cross-namespace traffic | Traffic from other namespaces is unexpectedly allowed or blocked | Add `namespaceSelector` in the same list entry |
| Two separate list entries instead of one (OR instead of AND) | Too much traffic allowed | Combine into single list entry |
| Forgetting `kubernetes.io/metadata.name` label on namespace | Selector never matches | Label the namespace or use `matchExpressions` |
| Using `namespaceSelector: {}` unintentionally | Opens up traffic from all namespaces | Add namespace labels and be explicit |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CNI Compatibility — When to Replace Flannel

> **k3s-specific note:** The default CNI is **Flannel**, and k3s's **built-in NetworkPolicy controller enforces standard `NetworkPolicy` objects out of the box.** You only need to replace Flannel when you want an advanced dataplane — eBPF, Layer-7 rules, cluster-wide/global policies, or richer flow observability.

```mermaid
flowchart TD
    subgraph "k3s default"
        FL["Flannel VXLAN + built-in policy controller"]
        FL -->|"NetworkPolicy objects"| ENFORCED0["✓ Policies enforced<br/>iptables/ipset (kube-router)"]
    end

    subgraph "Advanced-dataplane CNIs"
        CA["Canal<br/>(Flannel + Calico policy engine)"]
        CALC["Calico<br/>(eBPF or iptables)"]
        CIL["Cilium<br/>(eBPF-native, L7)"]
        CA --> ENFORCED1["✓ Policies enforced<br/>iptables rules"]
        CALC --> ENFORCED2["✓ Policies enforced<br/>iptables or eBPF"]
        CIL --> ENFORCED3["✓ Policies + L7/global<br/>eBPF programs"]
    end
```

### Switching to Canal (for Calico's richer policy model)

Canal combines Flannel's networking with Calico's policy engine. Note this is **not** required for basic NetworkPolicy on k3s — only choose it for Calico-specific features (e.g. `GlobalNetworkPolicy`).

> **Separate throwaway VM only, not your course cluster.** Re-running the installer with `--flannel-backend=none` on an existing node removes its pod network: running pods lose connectivity and the cluster stays broken until a new CNI is fully set up. Use a fresh VM where k3s is not installed yet.

**Canal (choose ONE CNI: Canal or Calico, not both).**

```bash
# Refuses to run where k3s is already installed (your course node): fresh VM only.
# If a step after the installer failed on the fresh VM, re-run only the steps after it.
( if command -v k3s >/dev/null 2>&1; then echo "STOP: k3s is installed here. Use a fresh VM."; exit 1; fi
# Install k3s WITHOUT the default Flannel CNI
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -s - \
  --flannel-backend=none \
  --disable-network-policy

# Install Canal.
# canal.yaml defaults to the 10.244.0.0/16 pod network; k3s uses 10.42.0.0/16.
curl -fsSLo canal.yaml https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/canal.yaml
sed -i 's#10.244.0.0/16#10.42.0.0/16#' canal.yaml
kubectl apply -f canal.yaml

# Verify Canal is running
kubectl get pods -n kube-system -l k8s-app=canal )
```

### Switching to Calico (for advanced policy or eBPF)

> **Separate throwaway VM only, not your course cluster.** Re-running the installer with `--flannel-backend=none` on an existing node removes its pod network: running pods lose connectivity and the cluster stays broken until a new CNI is fully set up. Use a fresh VM where k3s is not installed yet.

**Calico (choose ONE CNI: Canal or Calico, not both).**

```bash
# Refuses to run where k3s is already installed (your course node): fresh VM only.
# If a step after the installer failed on the fresh VM, re-run only the steps after it.
( if command -v k3s >/dev/null 2>&1; then echo "STOP: k3s is installed here. Use a fresh VM."; exit 1; fi
# Install k3s without Flannel
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -s - \
  --flannel-backend=none \
  --disable-network-policy

# Install the Calico operator CRDs, then the operator
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/operator-crds.yaml
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml

# Apply installation config
kubectl apply -f - <<EOF
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    containerIPForwarding: Enabled   # required on k3s (Calico's k3s guide)
    ipPools:
      - name: default-ipv4-ippool
        cidr: 10.42.0.0/16           # match k3s default pod CIDR
        encapsulation: VXLAN
        natOutgoing: Enabled
        nodeSelector: all()
EOF

# Wait for the operator to roll out Calico
sleep 30
kubectl wait --for=condition=Available tigerastatus --all --timeout=600s
kubectl get tigerastatus )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Allow Specific Ingress

Once deny-all is in place, add targeted allow rules:

```yaml
# Allow ingress to the backend from the frontend only, on port 8080
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-to-backend
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: frontend
      ports:
        - protocol: TCP
          port: 8080
```

```yaml
# Allow ingress from a monitoring namespace (e.g., Prometheus scraping)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-prometheus-scrape
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: monitoring
          podSelector:
            matchLabels:
              app.kubernetes.io/name: prometheus
      ports:
        - protocol: TCP
          port: 9090
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Allow Specific Egress

```yaml
# Allow backend pods to reach the database only
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-backend-to-db
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Egress
  egress:
    - to:
        - podSelector:
            matchLabels:
              app: database
      ports:
        - protocol: TCP
          port: 5432
```

```yaml
# Allow egress to a specific external CIDR (e.g., an on-prem API)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-onprem-api
  namespace: my-app
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Egress
  egress:
    - to:
        - ipBlock:
            cidr: 10.20.0.0/24    # on-prem CIDR
      ports:
        - protocol: TCP
          port: 443
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Namespace Isolation

Isolating namespaces from each other is a common multi-tenant requirement:

```yaml
# Allow pods to communicate within the same namespace only
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: namespace-isolation
  namespace: team-alpha
spec:
  podSelector: {}
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector: {}   # any pod in the SAME namespace
```

```yaml
# Allow ingress from another namespace (e.g., shared ingress controller)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-ingress-controller
  namespace: team-alpha
spec:
  podSelector: {}
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              app.kubernetes.io/name: traefik
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pod Selector Rules

Pod selectors use the same `matchLabels` / `matchExpressions` syntax as Deployments:

```yaml
# Select pods by multiple labels (AND logic within matchLabels)
podSelector:
  matchLabels:
    app: backend
    tier: api

# Select pods using expressions
podSelector:
  matchExpressions:
    - key: app
      operator: In
      values: ["backend", "worker"]
    - key: environment
      operator: NotIn
      values: ["dev"]

# Select ALL pods (empty selector)
podSelector: {}
```

> **Important:** NetworkPolicies are **additive (OR'd)** — when multiple policies select the same pod, traffic is allowed if **any** matching policy allows it. (Within a *single* policy, the `from`/`to` rules are also OR'd; selectors *inside one rule entry* — e.g. `namespaceSelector` + `podSelector` in the same list item — are AND'd.)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Practical Patterns

### Allow Frontend → Backend

```mermaid
graph LR
    subgraph "namespace: my-app"
        FE["frontend<br/>app: frontend"] -->|"TCP :8080 allowed"| BE["backend<br/>app: backend"]
        FE --->|"TCP :5432 blocked"| DB[("database<br/>app: database")]
        BE -->|"TCP :5432 allowed"| DB
        EXT(["internet"]) --->|"any blocked"| BE
        EXT --->|"any blocked"| DB
    end
```

This is a three-tier pattern with explicit paths:
- Frontend can reach backend on 8080
- Backend can reach database on 5432
- No pod can reach the internet (egress to external IPs blocked)
- No direct frontend → database traffic

### Block Egress to Internet

```yaml
# Deny all egress except to pods within the cluster
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: block-internet-egress
  namespace: my-app
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    # Allow traffic to pods in this namespace
    # (a podSelector without a namespaceSelector means the same namespace only)
    - to:
        - podSelector: {}
    # Allow DNS (required for name resolution)
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
    # Block everything else (no rule = deny)
```

### Allow DNS

Every namespace with a deny-all policy needs a DNS egress rule, or pods cannot resolve service names:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: my-app
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Testing NetworkPolicy

Applying a NetworkPolicy is not enough — you must verify it actually works. Use a debugging pod like `netshoot` (a container with network tools pre-installed).

**Explanation only:** the blocks in this section show the method for your own application (namespace `my-app` with `backend-svc` and `database-svc`, which the course does not create). The `curl`, `nslookup` and `nc` lines run **inside** the netshoot shell, not on the node. The [Lab](#lab) below runs the same kind of tests against real pods.

### Deploy a test pod

```text
# Deploy netshoot as a debug pod
kubectl run netshoot \
  --image=nicolaka/netshoot:v0.17 \
  --namespace=my-app \
  --rm -it \
  -- bash
```

### Testing ingress with curl

```text
# From inside netshoot, test connectivity to the backend service
curl -v --max-time 5 http://backend-svc:8080/health

# Test that direct database access is blocked (should timeout)
curl -v --max-time 5 http://database-svc:5432

# Test DNS resolution is working
nslookup backend-svc.my-app.svc.cluster.local
```

### Testing with netcat

```text
# Test if a port is open (nc exits immediately if connection succeeds)
nc -zv backend-svc 8080 && echo "OPEN" || echo "BLOCKED"
nc -zv database-svc 5432 && echo "OPEN" || echo "BLOCKED"
```

### Using tcpdump to observe drops

```bash
# On a node, list the policy chains of k3s's built-in controller (kube-router).
# It blocks with REJECT, not DROP, so grep for its chains instead of "DROP".
# (requires root on the node)
sudo iptables -S | grep -E 'KUBE-ROUTER|KUBE-NWPLCY' | head -40

# Show the packet counters of the REJECT rules (run it again to see them change;
# `watch -n1 '...'` around it refreshes every second, Ctrl+C to stop)
sudo iptables -L -nv | grep -E "Chain KUBE-NWPLCY|REJECT"
```

### Systematic verification checklist

```bash
# 1. Verify the policy was accepted by the API server
kubectl get networkpolicy -n my-app

# 2. List all policies affecting a specific pod
kubectl get networkpolicy -n my-app -o yaml | grep -A5 podSelector

# 3. For Calico: use calicoctl to show computed policy (only with Calico installed)
# calicoctl get policy -n my-app

# 4. For Cilium: use cilium CLI (only with Cilium installed)
# cilium policy get

# 5. Test actual connectivity from a controlled source pod
#    (commented out: replace the example namespaces and service first)
# kubectl run test-client \
#   --image=busybox:1.38 \
#   --namespace=source-namespace \
#   --rm --attach --restart=Never \
#   -- wget -qO- --timeout=3 http://target-service.target-namespace:8080
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## NetworkPolicy Limitations

NetworkPolicy is a powerful tool but it has real limits you need to know before designing your security architecture.

### What NetworkPolicy cannot do

| Limitation | Why | Alternative |
|---|---|---|
| Layer 7 filtering (HTTP methods, paths, headers) | NetworkPolicy is L3/L4 only | Istio, Linkerd, or Cilium L7 policies |
| mTLS between pods | NetworkPolicy does not encrypt traffic | Service mesh (Istio, Linkerd) |
| Policy for node-to-pod traffic | Nodes bypass pod-level NetworkPolicy | NodeRestriction admission + firewall |
| Egress to `hostNetwork` pods | `hostNetwork` pods use the node IP | Host-level firewall (iptables, nftables) |
| Logging allowed/denied connections | NetworkPolicy has no audit log | Cilium Hubble, Calico flow logs |
| Rate limiting or connection limits | NetworkPolicy has no rate or connection-count fields | Service mesh sidecar or API gateway |
| TLS certificate validation | NetworkPolicy is transport-agnostic | cert-manager + service mesh |
| Policy between services in same pod | Containers in the same pod share a network namespace | Container isolation requires separate pods |

### The service mesh gap

For east-west traffic security beyond L4, a service mesh is the standard approach:

- **Istio** — full-featured service mesh with mTLS, L7 policies, traffic management
- **Linkerd** — lightweight, automatic mTLS, simpler than Istio
- **Cilium** — eBPF-based with L7 NetworkPolicy extensions (HTTP, gRPC, Kafka aware)

NetworkPolicy and a service mesh are **complementary**, not alternatives. NetworkPolicy handles L3/L4 segmentation; a service mesh adds L7 and mTLS.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Writing a NetworkPolicy — Decision Tree

Use this flowchart to decide which NetworkPolicy patterns you need for any given workload:

```mermaid
flowchart TD
    START(["What traffic does this workload need?"]) --> Q1{"Receives ingress<br/>from other pods?"}

    Q1 -->|"Yes"| Q2{"From same<br/>namespace?"}
    Q2 -->|"Yes"| P1["podSelector with<br/>matching labels"]
    Q2 -->|"No"| Q3{"From specific<br/>namespace?"}
    Q3 -->|"Yes"| P2["namespaceSelector AND<br/>podSelector (same entry)"]
    Q3 -->|"No - from internet"| P3["ipBlock CIDR rule<br/>or ingress controller policy"]

    Q1 -->|"No"| Q4{"Sends egress<br/>to other services?"}

    Q4 -->|"Yes - needs DNS"| P4["allow-dns egress<br/>UDP/TCP :53 to kube-dns"]
    Q4 -->|"Yes - internal service"| P5["egress podSelector<br/>to target pod label"]
    Q4 -->|"Yes - external IP"| P6["egress ipBlock CIDR<br/>to external range"]
    Q4 -->|"No egress needed"| P7["deny-all egress<br/>except DNS"]

    P1 --> FINAL["Combine all rules<br/>with deny-all baseline"]
    P2 --> FINAL
    P3 --> FINAL
    P4 --> FINAL
    P5 --> FINAL
    P6 --> FINAL
    P7 --> FINAL
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
# Prerequisites: a NetworkPolicy-enforcing cluster.
# Stock k3s qualifies (built-in controller). Only fails if installed
# with --disable-network-policy or a CNI lacking a policy engine.

# Apply all demo resources. The manifest creates nginx (unprivileged, port 8080),
# a busybox client, and the policies deny-all, allow-dns, allow-internal
# (ingress to nginx) and allow-client-egress (egress from the client).
cd ~/course_k3s/09_security
kubectl apply -f labs/network-policy-deny-all.yaml

# Wait until both deployments are ready (the images may still be pulling)
kubectl wait --for=condition=Available deploy --all -n netpol-demo --timeout=120s
kubectl get pods -n netpol-demo

# Test 1: DNS works (allow-dns is active)
kubectl exec -n netpol-demo deploy/client -- nslookup nginx-svc

# Test 2: client can reach nginx (allow-client-egress + allow-internal)
kubectl exec -n netpol-demo deploy/client -- \
  wget -qO- --timeout=3 http://nginx-svc   # should return the nginx welcome page

# Test 3: client cannot reach the internet (deny-all blocks other egress)
kubectl exec -n netpol-demo deploy/client -- \
  wget -qO- --timeout=3 http://example.com   # should time out

# Test 4: remove the egress allow rule and watch Test 2 fail
# (both ends of a new connection need a matching rule)
kubectl delete networkpolicy allow-client-egress -n netpol-demo
kubectl exec -n netpol-demo deploy/client -- \
  wget -qO- --timeout=3 http://nginx-svc   # should time out

# Re-apply to restore access
kubectl apply -f labs/network-policy-deny-all.yaml
kubectl exec -n netpol-demo deploy/client -- \
  wget -qO- --timeout=3 http://nginx-svc   # works again

# List all policies in effect
kubectl get networkpolicy -n netpol-demo

# Clean up
kubectl delete namespace netpol-demo --ignore-not-found
```

See [`labs/network-policy-deny-all.yaml`](labs/network-policy-deny-all.yaml) for the full manifest.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes — Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [k3s — Networking Services (built-in NetworkPolicy controller)](https://docs.k3s.io/networking/networking-services)
- [Network Policy Recipes](https://github.com/ahmetb/kubernetes-network-policy-recipes)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

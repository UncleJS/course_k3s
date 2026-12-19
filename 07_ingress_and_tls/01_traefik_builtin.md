# Traefik — The Built-in Ingress Controller
> Module 07 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What is an Ingress Controller?](#what-is-an-ingress-controller)
- [Traefik in k3s](#traefik-in-k3s)
- [Traefik Architecture](#traefik-architecture)
- [Traefik Request Routing Flow](#traefik-request-routing-flow)
- [TLS Termination Sequence](#tls-termination-sequence)
- [Verifying Traefik is Running](#verifying-traefik-is-running)
- [The Traefik Dashboard](#the-traefik-dashboard)
  - [Expose via Port-Forward (quick access)](#expose-via-port-forward-quick-access)
  - [Expose via IngressRoute (persistent)](#expose-via-ingressroute-persistent)
- [Traefik Configuration in k3s](#traefik-configuration-in-k3s)
- [Disabling Traefik](#disabling-traefik)
- [Replacing Traefik: Gateway API and Other Controllers](#replacing-traefik-gateway-api-and-other-controllers)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

k3s ships with **Traefik** as its built-in Ingress controller — a modern, cloud-native reverse proxy that handles HTTP/HTTPS routing, TLS termination, middleware (rate limiting, auth, redirects), and more. This lesson covers how Traefik works in k3s, how to configure it, and when you might replace it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What is an Ingress Controller?

An Ingress Controller is a reverse proxy deployed inside the cluster that watches `Ingress` (and `IngressRoute`) resources and automatically configures routing rules.

```mermaid
graph LR
    Internet -->|":80 / :443"| LB["LoadBalancer / NodePort"]
    LB --> TC[Traefik Controller kube-system namespace]
    TC -->|"Route: /api"| SVC1["backend-service :8080"]
    TC -->|"Route: /"| SVC2["frontend-service :3000"]
    TC -->|"Host: admin.example.com"| SVC3["admin-service :9000"]
```

Without an Ingress controller, you'd need a separate `LoadBalancer` or `NodePort` service for every application.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Traefik in k3s

k3s bundles **Traefik v3** (the default since k3s v1.32, bundled as v3.7.x in k3s v1.37; k3s v1.31 and older shipped Traefik v2) as a **HelmChart** resource. This means:
- Traefik is installed and managed by a built-in Helm controller
- Configuration is done via the `HelmChartConfig` CRD
- It runs in the `kube-system` namespace
- It automatically gets a `LoadBalancer` service (or `NodePort` in some environments)

```bash
kubectl get pods -n kube-system | grep traefik
# traefik-xxxx-yyyy   1/1   Running   0   5m

kubectl get svc -n kube-system traefik
# NAME      TYPE           CLUSTER-IP   EXTERNAL-IP   PORT(S)
# traefik   LoadBalancer   10.43.x.x    <node-ip>     80:xxxxx/TCP,443:xxxxx/TCP
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Traefik Architecture

```mermaid
graph TD
    subgraph Traefik v3
        EP["EntryPoints :80 web :443 websecure"]
        R["Routers Host / PathPrefix rules"]
        M["Middlewares Redirect, Auth, RateLimit"]
        SVC[Services Load balance to pods]
    end
    EP --> R --> M --> SVC
```

Key concepts:

| Concept | Description |
|---------|-------------|
| **EntryPoint** | Listens on a port (`:80`, `:443`) |
| **Router** | Matches incoming requests by host/path |
| **Middleware** | Transforms requests (redirects, headers, auth) |
| **Service** | Forwards traffic to backend pods |
| **IngressRoute** | Traefik-native CRD for full feature access |
| **Ingress** | Standard Kubernetes Ingress (limited features) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Traefik Request Routing Flow

Understanding the exact path a request takes through Traefik helps you configure routers and troubleshoot routing failures:

```mermaid
flowchart LR
    CLIENT["Client<br/>(browser / API caller)"]

    subgraph "Traefik (kube-system)"
        EP80["EntryPoint<br/>:80 web"]
        EP443["EntryPoint<br/>:443 websecure"]
        RTR["Router<br/>(matches Host header<br/>and PathPrefix rules)"]
        MW["Middleware<br/>(optional:<br/>redirect, auth,<br/>rate-limit, headers)"]
        SVC["Traefik Service<br/>(load-balances<br/>across pod IPs)"]
    end

    subgraph "Backend Pods"
        POD1["Pod 1"]
        POD2["Pod 2"]
        POD3["Pod 3"]
    end

    CLIENT -->|"HTTP :80"| EP80
    CLIENT -->|"HTTPS :443"| EP443
    EP80 --> RTR
    EP443 --> RTR
    RTR -->|"rule matched"| MW
    RTR -.->|"no rule match<br/>404"| CLIENT
    MW --> SVC
    SVC --> POD1 & POD2 & POD3
```

Traefik evaluates routers in **priority order** — higher-priority routers are checked first. When using standard `Ingress` resources, Traefik auto-generates routers from the `spec.rules`. When using `IngressRoute` CRDs, you define routers directly with full access to all Traefik features (match expressions, middleware chains, priority settings).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## TLS Termination Sequence

Traefik handles TLS termination at the EntryPoint level, meaning your backend pods only ever receive plain HTTP connections. Here is the full sequence for an HTTPS request:

```mermaid
sequenceDiagram
    participant C as "Client"
    participant T as "Traefik (:443)"
    participant MW as "Middleware (optional)"
    participant POD as "Backend Pod (:8080)"

    C->>T: TLS ClientHello (SNI: myapp.example.com)
    T->>T: Lookup TLS secret for myapp.example.com
    T-->>C: TLS ServerHello + certificate
    Note over C,T: TLS handshake complete<br/>Encrypted tunnel established
    C->>T: HTTP GET /api/data (inside TLS tunnel)
    T->>T: Router matches Host(myapp.example.com)
    T->>MW: Apply middleware (e.g., add headers)
    MW->>POD: Plain HTTP GET /api/data
    POD-->>MW: HTTP 200 response
    MW-->>T: Response (headers modified)
    T-->>C: HTTP 200 (re-encrypted inside TLS tunnel)
```

For **TLS passthrough** (when you want the pod to handle TLS itself), use an `IngressRouteTCP` with a `HostSNI` match and `tls.passthrough: true`. The plain HTTP `IngressRoute` has no passthrough field. In this mode, Traefik routes on the SNI name and forwards the raw TCP bytes without decryption — the pod receives the TLS handshake directly. This is required for mutual TLS (mTLS) scenarios where the pod needs to inspect the client certificate.

```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRouteTCP
metadata:
  name: myapp-passthrough
  namespace: default
spec:
  entryPoints:
  - websecure
  routes:
  - match: HostSNI(`myapp.example.com`)
    services:
    - name: myapp          # the pod terminates TLS on this port
      port: 8443
  tls:
    passthrough: true
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Verifying Traefik is Running

```bash
# Check Traefik pod
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik

# Check the service (note external IP — this is your cluster's ingress IP)
kubectl get svc -n kube-system traefik

# Check Traefik logs
kubectl logs -n kube-system -l app.kubernetes.io/name=traefik --tail=50

# Check the HelmChart object that manages Traefik
kubectl get helmchart -n kube-system traefik
kubectl get helmchartconfig -n kube-system traefik   # if customised
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## The Traefik Dashboard

Traefik has a web dashboard showing all routers, services, and middleware.

### Expose via Port-Forward (quick access)

The dashboard is served on Traefik's internal `traefik` entrypoint (port **8080** in the Traefik v3 chart). The chart only creates the dashboard route when `ingressRoute.dashboard.enabled: true` is set (see the `HelmChartConfig` below); without it, `/dashboard/` returns 404.

```bash
# Port-forward in the background, check the dashboard, then stop the forward.
# 404 until the HelmChartConfig in "Traefik Configuration in k3s" below is applied.
kubectl port-forward -n kube-system deploy/traefik 8080:8080 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
curl -s -o /dev/null -w "dashboard: HTTP %{http_code}\n" http://localhost:8080/dashboard/
kill "$PF_PID"

# To browse it from your workstation, keep a forward running on the node and
# tunnel to it: ssh -L 8080:localhost:8080 <user>@<node>, then open
# http://localhost:8080/dashboard/
```

### Expose via IngressRoute (persistent)
```yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: traefik-dashboard
  namespace: kube-system
spec:
  entryPoints:
  - web
  routes:
  - match: Host(`traefik.example.com`) && (PathPrefix(`/dashboard`) || PathPrefix(`/api`))
    kind: Rule
    services:
    - name: api@internal
      kind: TraefikService
```

> ⚠️ Protect the dashboard with authentication middleware in production — it exposes sensitive routing information.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Traefik Configuration in k3s

Customise Traefik without uninstalling it by creating a `HelmChartConfig`. The block writes it to k3s's auto-deploy folder on the server node:

```bash
sudo tee /var/lib/rancher/k3s/server/manifests/traefik-config.yaml >/dev/null <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    # Enable access logs
    logs:
      access:
        enabled: true

    # Create the dashboard IngressRoute (on the internal "traefik" entrypoint)
    ingressRoute:
      dashboard:
        enabled: true

    # Optional: force an HTTP→HTTPS redirect on the web entrypoint.
    # Left commented out: with it on, every plain-HTTP test in the labs
    # (and in later modules) gets a 301 with an empty body instead of the app.
    # Turn it on only after you have working certificates.
    # ports:
    #   web:
    #     http:
    #       redirections:
    #         entryPoint:
    #           to: websecure
    #           scheme: https
    #           permanent: true

    # Set resource limits
    resources:
      requests:
        cpu: 100m
        memory: 50Mi
      limits:
        cpu: 300m
        memory: 150Mi
EOF

# k3s runs the helm-install-traefik Job for the new file; wait for it, then for the rollout
sleep 5
kubectl wait --for=condition=complete job/helm-install-traefik -n kube-system --timeout=180s
kubectl rollout status deploy/traefik -n kube-system --timeout=180s
```

> Drop any YAML file in `/var/lib/rancher/k3s/server/manifests/` and k3s auto-applies it at startup (and watches for changes).

> **One HelmChartConfig for Traefik:** there is only one `traefik` HelmChartConfig, so every Traefik setting you want (dashboard, access logs, Gateway API provider, …) goes into this one file. Writing a second, smaller version of the file replaces the first and silently drops its settings.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Disabling Traefik

If you want to use a different Ingress controller (NGINX, Istio, Contour), disable Traefik at install time.

> **Explanation only: don't run this on the course node.** The lab below and the rest of this module need Traefik. Re-running the installer also upgrades k3s to whatever version it serves today, unless you pin `INSTALL_K3S_VERSION`.

```bash
# On a NEW node only, pinned to the course version. Refuses to run where k3s is installed.
( if command -v k3s >/dev/null 2>&1; then echo "STOP: k3s is installed here. Use a fresh VM."; exit 1; fi
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.3+k3s1" sh -s - --disable=traefik )
```

Or add to `/etc/rancher/k3s/config.yaml`:
```yaml
disable:
  - traefik
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Replacing Traefik: Gateway API and Other Controllers

> **ingress-nginx is retired.** The `kubernetes/ingress-nginx` project was archived in 2026 and gets no further releases or security fixes. Do not install it on a new cluster. This lesson used to show it as the replacement; it no longer does.

In most cases you do not need to replace Traefik at all. If you want the newer **Gateway API** (`Gateway`, `HTTPRoute`) instead of `Ingress`, the bundled Traefik can serve it. k3s already ships the standard Gateway API CRDs, so you only enable the provider; [Lesson 04](04_gateway_api.md) does this step by step and builds routes, TLS and a canary split on it. Add the `providers:` lines below to the **same** `traefik-config.yaml` from [Traefik Configuration in k3s](#traefik-configuration-in-k3s), next to the settings already there; the snippet shows only the new key:

```yaml
# /var/lib/rancher/k3s/server/manifests/traefik-config.yaml
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    providers:
      kubernetesGateway:
        enabled: true
```

If you really want a different controller (for example another Gateway API implementation), disable Traefik first and install the replacement separately:

> **The rest of this module assumes Traefik is in use (the k3s default).** The block below removes Traefik from a running node, so the lab and the later lessons would fail. It only runs if you set `DISABLE_TRAEFIK=yes`; skip it on the course node.

```bash
( DISABLE_TRAEFIK=REPLACE_ME   # set to yes only on a node that will not run this module's labs
  [ "$DISABLE_TRAEFIK" = yes ] || { echo "Skipped: Traefik stays enabled"; exit 0; }
  # A drop-in file avoids a duplicate "disable:" key in config.yaml.
  # "disable+:" appends to any disable list you already set elsewhere.
  sudo mkdir -p /etc/rancher/k3s/config.yaml.d
  echo "disable+: [traefik]" | sudo tee /etc/rancher/k3s/config.yaml.d/50-disable-traefik.yaml
  sudo systemctl restart k3s )
```

To turn Traefik back on later: `sudo rm /etc/rancher/k3s/config.yaml.d/50-disable-traefik.yaml && sudo systemctl restart k3s`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

The lab for this module is in `labs/ingress-basic.yaml` — it deploys a demo app and exposes it via both standard `Ingress` and Traefik's `IngressRoute`.

```bash
# Apply, and wait for the demo app
cd ~/course_k3s/07_ingress_and_tls
kubectl apply -f labs/ingress-basic.yaml
kubectl -n ingress-demo rollout status deployment/echo-server --timeout=120s

# Check
kubectl get ingress -n ingress-demo
kubectl get ingressroute -n ingress-demo   # Traefik CRD

# Test against the node's IP
NODE_IP=$(hostname -I | awk '{print $1}')   # on the node; from a workstation, set it by hand
curl -H "Host: demo.example.com" "http://${NODE_IP}/"          # Ingress
curl -H "Host: route.example.com" "http://${NODE_IP}/"         # IngressRoute
```

Leave `ingress-demo` in place: the [Lesson 02](02_custom_ingress_rules.md) lab uses it again and deletes it at the end.

> **From another machine:** Traefik's ports 80 and 443 are DNAT'd by k3s's ServiceLB, which firewalld usually lets through without a rule (see [Module 09, Lesson 05](../09_security/05_hardening_guide.md)). If `curl` from your workstation times out while it works on the node, open them: `sudo firewall-cmd --permanent --add-service=http --add-service=https && sudo firewall-cmd --reload`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — Networking (Traefik Ingress)](https://docs.k3s.io/networking/networking-services#traefik-ingress-controller)
- [Traefik Proxy Documentation](https://doc.traefik.io/traefik/)
- [k3s — Customizing Packaged Components (HelmChartConfig)](https://docs.k3s.io/helm#customizing-packaged-components-with-helmchartconfig)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

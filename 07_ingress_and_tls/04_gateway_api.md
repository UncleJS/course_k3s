# Gateway API with the Bundled Traefik
> Module 07 · Lesson 04 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Why Gateway API](#why-gateway-api)
  - [Ingress to Gateway API](#ingress-to-gateway-api)
- [What k3s Already Ships](#what-k3s-already-ships)
- [Enabling the Traefik Gateway Provider](#enabling-the-traefik-gateway-provider)
- [Listener Ports: 8000 and 8443, not 80 and 443](#listener-ports-8000-and-8443-not-80-and-443)
- [HTTPRoute: Paths, Headers, Weights and Redirects](#httproute-paths-headers-weights-and-redirects)
- [TLS with cert-manager](#tls-with-cert-manager)
  - [Turning on cert-manager's Gateway API Support](#turning-on-cert-managers-gateway-api-support)
- [Crossing Namespaces: allowedRoutes and ReferenceGrant](#crossing-namespaces-allowedroutes-and-referencegrant)
- [Lab](#lab)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## Overview

The **Gateway API** (`gateway.networking.k8s.io`) is the successor to `Ingress`. It splits routing into separate resources for the platform team and the app teams, and puts features that `Ingress` only offered through controller-specific annotations (header matching, weighted splits, redirects) into the standard spec.

k3s v1.37 already ships the Gateway API CRDs, and its bundled Traefik (v3.7.x, chart v42.4.x) can serve them. You only switch on Traefik's `kubernetesGateway` provider. This lesson does that, routes the same kind of traffic as [Lesson 02](02_custom_ingress_rules.md) with `HTTPRoute`, and has cert-manager issue the certificate from the `lab-ca` issuer of [Lesson 03](03_cert_manager_lets_encrypt.md#private-ca-for-lab-clusters-no-public-domain).

> **Why now:** ingress-nginx, the most common `Ingress` controller, was retired in March 2026. The Kubernetes project points new work at the Gateway API.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Why Gateway API

`Ingress` is one resource that mixes the parts owned by the platform (ports, certificates, which controller) with the parts owned by the app team (hosts, paths, backends). Gateway API splits them into three roles:

```mermaid
flowchart TD
    subgraph INFRA["Infrastructure provider"]
        GC["GatewayClass traefik<br/>(which controller)"]
    end
    subgraph OPS["Cluster operator"]
        GW["Gateway<br/>(listeners: ports, hostnames,<br/>TLS, which namespaces may attach)"]
    end
    subgraph DEV["App developer"]
        R1["HTTPRoute app<br/>(hosts, paths, headers, weights)"]
        R2["HTTPRoute redirect-to-https"]
    end
    SVC1["Service app-v1"]
    SVC2["Service app-v2"]

    GW -->|"gatewayClassName"| GC
    R1 -->|"parentRefs"| GW
    R2 -->|"parentRefs"| GW
    R1 -->|"backendRefs"| SVC1
    R1 -->|"backendRefs"| SVC2
```

Each arrow is a reference written by the role below it. An app team can change its `HTTPRoute` without being allowed to touch the `Gateway`, and the `Gateway` decides which namespaces may attach routes at all.

### Ingress to Gateway API

| Ingress world | Gateway API | Notes |
|---------------|-------------|-------|
| `IngressClass` | `GatewayClass` | Names the controller. k3s's Traefik chart creates `traefik` |
| The controller's entrypoints / Service | `Gateway` listeners | Port, protocol, hostname, TLS per listener |
| `spec.rules[].host` / `paths` | `HTTPRoute` `hostnames` / `matches.path` | `PathPrefix` is segment-aware (`/v1` does not match `/v1x`) |
| Header routing via annotations or `IngressRoute` | `HTTPRoute` `matches.headers` | Standard field |
| Canary via annotations or `TraefikService` | `backendRefs[].weight` | Standard field |
| Redirect middleware | `RequestRedirect` filter | Standard field |
| `spec.tls[].secretName` | Listener `tls.certificateRefs` | On the Gateway, not the route |
| `cert-manager.io/cluster-issuer` on the Ingress | Same annotation on the **Gateway** | Needs cert-manager's Gateway API support |
| (none) | `allowedRoutes`, `ReferenceGrant` | Explicit cross-namespace rules |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What k3s Already Ships

- **CRDs:** k3s v1.37.3+k3s1 deploys the `gateway-api-crd` chart with the **standard channel** CRDs of Gateway API **v1.7.1** (`GatewayClass`, `Gateway`, `HTTPRoute`, `GRPCRoute`, `ReferenceGrant`, …). Do not `kubectl apply` another copy over them: k3s manages them. To manage them yourself instead, add `disable: [gateway-api-crd]` to the server config.
- **Traefik:** the provider is off by default. With `providers.kubernetesGateway.enabled: true`, the chart also creates a `GatewayClass` named **`traefik`** and a default `Gateway` named **`traefik-gateway`** in `kube-system` (one HTTP listener on port 8000, routes from `kube-system` only). This lesson leaves that default alone and creates its own `Gateway` in the app namespace.

Check the CRDs before you start:

```bash
kubectl get crd gateways.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version} {.metadata.annotations.gateway\.networking\.k8s\.io/channel}{"\n"}'
# v1.7.1 standard
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Enabling the Traefik Gateway Provider

There is only one `traefik` HelmChartConfig, in `/var/lib/rancher/k3s/server/manifests/traefik-config.yaml` ([Lesson 01](01_traefik_builtin.md#traefik-configuration-in-k3s)). The block below **adds** the provider to that file and keeps everything already in it. It stops if the file is missing (run Lesson 01's block first) or if the file already has a `providers:` key, because a second `providers:` key would make the values invalid; in that case add the two lines under the existing key by hand.

```bash
( TCFG=/var/lib/rancher/k3s/server/manifests/traefik-config.yaml
sudo test -f "$TCFG" || { echo "No $TCFG: run the block in Lesson 01 (Traefik Configuration in k3s) first"; exit 1; }
if sudo grep -q 'kubernetesGateway:' "$TCFG"; then echo "Gateway provider already set in $TCFG"; exit 0; fi
if sudo grep -q '^    providers:' "$TCFG"; then
  echo "$TCFG already has a providers: key: add 'kubernetesGateway: {enabled: true}' under it by hand"; exit 1
fi
# valuesContent is the last key in the file, so new values go at the end.
# Build the new file first, then replace the old one in one step.
sudo cat "$TCFG" | sed -e '$a\' > ~/traefik-config-07-04.yaml
cat >> ~/traefik-config-07-04.yaml <<'EOF'

    # Lesson 07/04: serve Gateway API resources (GatewayClass "traefik")
    providers:
      kubernetesGateway:
        enabled: true
EOF
sudo tee "$TCFG" < ~/traefik-config-07-04.yaml >/dev/null
rm -f ~/traefik-config-07-04.yaml )

# k3s re-runs the helm-install-traefik Job; wait for it, the rollout and the GatewayClass
sleep 5
kubectl wait --for=condition=complete job/helm-install-traefik -n kube-system --timeout=180s
kubectl rollout status deploy/traefik -n kube-system --timeout=180s
kubectl wait --for=create gatewayclass/traefik --timeout=120s
kubectl wait --for=condition=Accepted gatewayclass/traefik --timeout=120s
kubectl get gatewayclass
kubectl get gateway -n kube-system
```

> **Module 08 rewrites this file.** [Module 08, Lesson 02](../08_helm/02_helm_with_k3s.md) writes the whole `traefik-config.yaml` again. If you keep the Gateway provider, add the `providers:` lines to its heredoc before you run it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Listener Ports: 8000 and 8443, not 80 and 443

Traefik's rule: a Gateway listener port must equal an **entrypoint port inside the Traefik pod**. In the k3s chart those are `web` = **8000** and `websecure` = **8443**. The `traefik` LoadBalancer Service maps the outside ports 80 and 443 onto them.

```mermaid
flowchart LR
    C["Client"] -->|":80"| S["Service traefik<br/>(ServiceLB)"]
    C -->|":443"| S
    S -->|"8000"| WEB["entrypoint web"]
    S -->|"8443"| WS["entrypoint websecure"]
    WEB --> L1["Gateway listener http<br/>port: 8000"]
    WS --> L2["Gateway listener https<br/>port: 8443"]
    L1 --> R1["HTTPRoute redirect-to-https"]
    L2 --> R2["HTTPRoute app"]
```

A listener on `port: 80` matches no entrypoint: Traefik logs an error and the listener is not programmed. Clients keep using 80 and 443.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HTTPRoute: Paths, Headers, Weights and Redirects

The lab's routes, from [`labs/gateway-api-demo.yaml`](labs/gateway-api-demo.yaml). A route attaches to one listener with `parentRefs[].sectionName`, so the HTTP listener only redirects and the HTTPS listener serves the app:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: redirect-to-https
  namespace: gateway-demo
spec:
  parentRefs:
  - name: demo-gateway
    sectionName: http          # the HTTP listener only
  hostnames:
  - app.gw.example.com
  rules:
  - filters:
    - type: RequestRedirect
      requestRedirect:
        scheme: https          # port defaults to 443 for https
        statusCode: 301
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: app
  namespace: gateway-demo
spec:
  parentRefs:
  - name: demo-gateway
    sectionName: https
  hostnames:
  - app.gw.example.com
  rules:
  - matches:                   # path routing
    - path: {type: PathPrefix, value: /v1}
    backendRefs:
    - {name: app-v1, port: 80}
  - matches:
    - path: {type: PathPrefix, value: /v2}
    backendRefs:
    - {name: app-v2, port: 80}
  - matches:                   # header match: opt in to the canary
    - path: {type: PathPrefix, value: /}
      headers:
      - {name: X-Canary, value: always}
    backendRefs:
    - {name: app-v2, port: 80}
  - matches:                   # everyone else: 90/10 split
    - path: {type: PathPrefix, value: /}
    backendRefs:
    - {name: app-v1, port: 80, weight: 90}
    - {name: app-v2, port: 80, weight: 10}
```

Rule order in the file does not matter. The spec picks the most specific match: the longest path first, then the rule with more header matches. So `/v1` always goes to v1, even with `X-Canary: always`, and `/` with the header beats the plain `/` split.

To promote the canary, change the weights (for example 50/50, then 0/100) and re-apply. That is the Gateway API version of [Lesson 02's weighted splitting](02_custom_ingress_rules.md#weighted-traffic-splitting), without a `TraefikService`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## TLS with cert-manager

The HTTPS listener names its certificate in `tls.certificateRefs`. With the `cert-manager.io/cluster-issuer` annotation on the **Gateway**, cert-manager creates a `Certificate` for each HTTPS listener and fills that Secret:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: demo-gateway
  namespace: gateway-demo
  annotations:
    cert-manager.io/cluster-issuer: lab-ca     # Lesson 03's private CA
spec:
  gatewayClassName: traefik
  listeners:
  - name: http
    protocol: HTTP
    port: 8000
    hostname: app.gw.example.com
  - name: https
    protocol: HTTPS
    port: 8443
    hostname: app.gw.example.com             # becomes the certificate's DNS name
    tls:
      mode: Terminate                        # cert-manager ignores Passthrough
      certificateRefs:
      - kind: Secret
        name: app-gw-tls                     # same namespace as the Gateway
```

cert-manager's rules for a listener it handles: `hostname` set, `tls.mode: Terminate`, and a `certificateRefs` Secret in the Gateway's own namespace. With Let's Encrypt instead of `lab-ca`, the HTTP-01 solver needs a `gatewayHTTPRoute` solver in place of `ingress` (see the cert-manager link in [Further Reading](#further-reading)).

### Turning on cert-manager's Gateway API Support

cert-manager v1.21.3 ignores Gateways until its Gateway API support is enabled. Lesson 03 installed it with the static manifest (Method 1), so the block adds the controller flag `--enable-gateway-api`. The patch also restarts cert-manager, which matters because cert-manager checks for the Gateway API CRDs only at startup. For a Helm install (Method 2) the block prints the Helm command instead.

```bash
( CM_ARGS=$(kubectl -n cert-manager get deploy cert-manager \
    -o jsonpath='{.spec.template.spec.containers[0].args}') || { echo "cert-manager not found: install it (Lesson 03)"; exit 1; }
if printf '%s' "$CM_ARGS" | grep -qF '"--enable-gateway-api"'; then
  echo "Gateway API support already on"
elif [ -n "$(kubectl -n cert-manager get deploy cert-manager -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}')" ]; then
  echo "Helm install: run"
  echo "  helm upgrade cert-manager jetstack/cert-manager -n cert-manager --version v1.21.3 --reuse-values --set config.apiVersion=controller.config.cert-manager.io/v1alpha1 --set config.kind=ControllerConfiguration --set config.enableGatewayAPI=true"
  exit 1
else
  kubectl -n cert-manager patch deploy cert-manager --type=json \
    -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--enable-gateway-api"}]'
fi
kubectl -n cert-manager rollout status deploy/cert-manager --timeout=180s )
```

> Re-applying a newer `cert-manager.yaml` (an upgrade) can drop the flag again. Run the block again after every cert-manager upgrade.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Crossing Namespaces: allowedRoutes and ReferenceGrant

Gateway API never crosses a namespace by accident. There are two separate gates:

**1. Route → Gateway: `allowedRoutes` on the listener.** The default is `from: Same`, so only routes in the Gateway's namespace can attach. That is why the chart's `traefik-gateway` in `kube-system` is no use for app namespaces. A shared Gateway run by the platform team picks namespaces by label:

```yaml
# Explanation only: a shared Gateway that accepts routes from labelled namespaces
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: shared-gateway
  namespace: gateway-infra
spec:
  gatewayClassName: traefik
  listeners:
  - name: http
    protocol: HTTP
    port: 8000
    allowedRoutes:
      namespaces:
        from: Selector
        selector:
          matchLabels:
            shared-gateway-access: "true"
```

A route in a labelled namespace then sets `parentRefs: [{name: shared-gateway, namespace: gateway-infra}]`. From any other namespace, the route's status shows `Accepted: False` with reason `NotAllowedByListeners`.

**2. Reference → object in another namespace: `ReferenceGrant`.** A `backendRef` to a Service in another namespace, or a listener `certificateRefs` to a Secret in another namespace, only works if the **target** namespace grants it. The grant lives next to the object being referenced, so its owner decides:

```yaml
# Explanation only: lets HTTPRoutes in gateway-demo use Services in shared-svc
apiVersion: gateway.networking.k8s.io/v1
kind: ReferenceGrant
metadata:
  name: allow-gateway-demo-routes
  namespace: shared-svc          # the namespace being referenced
spec:
  from:
  - group: gateway.networking.k8s.io
    kind: HTTPRoute
    namespace: gateway-demo
  to:
  - group: ""
    kind: Service
```

Without it, the route reports `ResolvedRefs: False` with reason `RefNotPermitted`, and that backend gets no traffic. cert-manager does not support cross-namespace certificate Secrets, so keep cert-manager-managed Secrets next to the Gateway.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

The lab file [`labs/gateway-api-demo.yaml`](labs/gateway-api-demo.yaml) creates the `gateway-demo` namespace (Pod Security `baseline` enforced, `restricted` warnings) with two echo apps (`app-v1`, `app-v2`), the `demo-gateway` Gateway and the two HTTPRoutes shown above.

Before you start you need:
- the Traefik provider from [Enabling the Traefik Gateway Provider](#enabling-the-traefik-gateway-provider),
- cert-manager's flag from [Turning on cert-manager's Gateway API Support](#turning-on-cert-managers-gateway-api-support),
- the `lab-ca` ClusterIssuer from [Lesson 03](03_cert_manager_lets_encrypt.md#private-ca-for-lab-clusters-no-public-domain).

```bash
cd ~/course_k3s/07_ingress_and_tls
kubectl get clusterissuer lab-ca >/dev/null \
  || echo "lab-ca is missing: run the Private CA block in Lesson 03 first"

# Apply, and wait for the apps, the certificate and the Gateway
kubectl apply -f labs/gateway-api-demo.yaml
kubectl -n gateway-demo rollout status deploy/app-v1 --timeout=120s
kubectl -n gateway-demo rollout status deploy/app-v2 --timeout=120s
kubectl -n gateway-demo wait --for=create certificate/app-gw-tls --timeout=120s
kubectl -n gateway-demo wait --for=condition=Ready certificate/app-gw-tls --timeout=120s
kubectl -n gateway-demo wait --for=condition=Programmed gateway/demo-gateway --timeout=120s

# Status: PROGRAMMED True and the node IP as ADDRESS; both routes Accepted
kubectl -n gateway-demo get gateway,httproute
kubectl -n gateway-demo get httproute app \
  -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status} {end}{"\n"}'
# Accepted=True ResolvedRefs=True

# The CA certificate, so curl can verify the chain (no -k)
kubectl get secret lab-ca-secret -n cert-manager \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > lab-ca.crt

NODE_IP=$(hostname -I | awk '{print $1}')   # on the node; from a workstation, set it by hand
H=app.gw.example.com

# 1. HTTP is redirected to HTTPS
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' -H "Host: $H" "http://$NODE_IP/"
# 301 -> https://app.gw.example.com/

# 2. The certificate comes from the lab CA via the Gateway annotation
curl -sv --resolve "$H:443:$NODE_IP" --cacert lab-ca.crt "https://$H/" 2>&1 | grep -E "subject:|issuer:"
# issuer: CN=k3s-lab-ca

# 3. Path routing
curl -s --resolve "$H:443:$NODE_IP" --cacert lab-ca.crt "https://$H/v1"   # echo v1
curl -s --resolve "$H:443:$NODE_IP" --cacert lab-ca.crt "https://$H/v2"   # echo v2

# 4. Header match
curl -s --resolve "$H:443:$NODE_IP" --cacert lab-ca.crt -H "X-Canary: always" "https://$H/"   # echo v2

# 5. Weighted split: about 90 v1 and 10 v2 out of 100
for _ in $(seq 1 100); do
  curl -s --resolve "$H:443:$NODE_IP" --cacert lab-ca.crt "https://$H/"
done | sort | uniq -c
```

Cleanup:

```bash
cd ~/course_k3s/07_ingress_and_tls
kubectl delete -f labs/gateway-api-demo.yaml --ignore-not-found
rm -f lab-ca.crt
```

**Undo the provider change (optional).** Keeping the Gateway provider on is harmless, and the `lab-ca` issuer stays for later modules. To turn both changes off again, set `UNDO_GATEWAY=yes` in the first line. The block removes only the lines this lesson added; if you added the provider by hand, remove it by hand. Turning the provider off also removes the chart's `traefik` GatewayClass and `traefik-gateway`, so run the cleanup above first.

```bash
( UNDO_GATEWAY=REPLACE_ME   # set to yes to turn the Gateway provider and cert-manager's flag off
[ "$UNDO_GATEWAY" = yes ] || { echo "Skipped: set UNDO_GATEWAY=yes"; exit 0; }
TCFG=/var/lib/rancher/k3s/server/manifests/traefik-config.yaml
if sudo grep -q '# Lesson 07/04: serve Gateway API' "$TCFG" 2>/dev/null; then
  sudo sed '/# Lesson 07\/04: serve Gateway API/,/^        enabled: true$/d' "$TCFG" > ~/traefik-config-07-04.yaml
  sudo tee "$TCFG" < ~/traefik-config-07-04.yaml >/dev/null
  rm -f ~/traefik-config-07-04.yaml
  sleep 5
  kubectl wait --for=condition=complete job/helm-install-traefik -n kube-system --timeout=180s
  kubectl rollout status deploy/traefik -n kube-system --timeout=180s
else
  echo "No lines from this lesson in $TCFG: Traefik left as it is"
fi
# Remove cert-manager's --enable-gateway-api argument (JSON patch needs its index)
IDX=$(kubectl -n cert-manager get deploy cert-manager \
  -o jsonpath='{range .spec.template.spec.containers[0].args[*]}{@}{"\n"}{end}' \
  | grep -nx -- '--enable-gateway-api' | cut -d: -f1)
if [ -n "$IDX" ]; then
  kubectl -n cert-manager patch deploy cert-manager --type=json \
    -p "[{\"op\":\"remove\",\"path\":\"/spec/template/spec/containers/0/args/$((IDX - 1))\"}]"
  kubectl -n cert-manager rollout status deploy/cert-manager --timeout=180s
else
  echo "cert-manager has no --enable-gateway-api argument: left as it is"
fi )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Listener on port 80/443 | Gateway `Programmed: False`, Traefik logs a listener port error | Use the entrypoint ports `8000` (HTTP) and `8443` (HTTPS) |
| Route in another namespace than the Gateway | HTTPRoute `Accepted: False`, reason `NotAllowedByListeners`, requests get 404 | Put the route next to the Gateway, or set `allowedRoutes.namespaces.from: Selector` (or `All`) on the listener |
| Using the chart's `traefik-gateway` from an app namespace | Same as above | It only accepts routes from `kube-system`; create your own Gateway |
| Route hostname does not match the listener hostname | Route not attached, 404 | `hostnames` on the route must overlap the listener's `hostname` |
| Backend Service in another namespace | `ResolvedRefs: False`, reason `RefNotPermitted`, requests fail | Add a `ReferenceGrant` in the Service's namespace |
| cert-manager ignores the Gateway | No `Certificate` appears, HTTPS listener `ResolvedRefs: False` | Enable `--enable-gateway-api` (Helm: `config.enableGatewayAPI=true` in a `ControllerConfiguration`) and restart cert-manager; check the listener has `hostname` and `mode: Terminate` |
| Gateway provider vanished after Module 08 or an edit | `kubectl get gatewayclass` is empty | A rewrite of `traefik-config.yaml` dropped the `providers:` lines; add them back |
| Applying upstream Gateway API CRDs over k3s's | Two owners fight over the same CRDs; versions change on upgrades | Leave the CRDs to k3s, or set `disable: [gateway-api-crd]` and manage them yourself |
| Same host in an Ingress and an HTTPRoute | Requests go to either one | Serve each host from one API only |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes Gateway API documentation](https://gateway-api.sigs.k8s.io/)
- [k3s — Networking Services (Traefik and Gateway API)](https://docs.k3s.io/networking/networking-services)
- [Traefik — Kubernetes Gateway provider](https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-gateway/)
- [Traefik — Gateway API routing](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/gateway-api/)
- [cert-manager — Annotated Gateway resource](https://cert-manager.io/docs/usage/gateway/)
- [ingress2gateway — convert Ingress resources to Gateway API](https://github.com/kubernetes-sigs/ingress2gateway)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

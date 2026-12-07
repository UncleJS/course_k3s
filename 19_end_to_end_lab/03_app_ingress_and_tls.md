# App, Ingress and TLS
> Module 19 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Step 1 — Make Your Copy of the App](#step-1--make-your-copy-of-the-app)
- [Step 2 — Read the Manifests](#step-2--read-the-manifests)
  - [The Deployment is built for "restricted"](#the-deployment-is-built-for-restricted)
  - [Named ports tie the pieces together](#named-ports-tie-the-pieces-together)
  - [Two Ingresses, not one](#two-ingresses-not-one)
- [Step 3 — Apply by Hand](#step-3--apply-by-hand)
- [Step 4 — Test HTTPS](#step-4--test-https)
- [Step 5 — Test Pod Security](#step-5--test-pod-security)
- [Step 6 — Test the NetworkPolicy](#step-6--test-the-networkpolicy)
- [Step 7 — Remove It Again](#step-7--remove-it-again)
- [Checkpoint](#checkpoint)

---

## Overview

Before handing the app to Flux, apply it once by hand. When something is wrong, `kubectl apply` shows the error right away. Through GitOps the same error only appears later, in a controller's status, after a commit, a push and a reconcile.

In this lesson you deploy `app/`, prove that every layer works, then delete it again so Flux can take over cleanly in Lesson 04.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1 — Make Your Copy of the App

Work on a copy outside the course checkout. This copy becomes your Git repository in Lesson 04.

Run this from the root of the course checkout. It saves that path as `COURSE`, because later lessons work in `~/k3s-e2e-lab` and need the course files (`flux-sync.yaml`, `verify.sh`, `platform-issuers.yaml`) from there. If you open a new terminal, set it again: `export COURSE=/full/path/to/course_k3s`.

```bash
test -d 19_end_to_end_lab/labs/app && export COURSE="$PWD" || echo "STOP: cd to the course checkout first"
echo "COURSE=$COURSE"
mkdir -p ~/k3s-e2e-lab
cp -r "$COURSE"/19_end_to_end_lab/labs/app ~/k3s-e2e-lab/
cd ~/k3s-e2e-lab
```

Set your hostname. The block reads your node's INTERNAL-IP from the cluster; check that it printed the IP you reach the node on from your workstation, and set `NODE_IP` by hand if not:

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
echo "NODE_IP=$NODE_IP"
HOST="podinfo.${NODE_IP}.sslip.io"
sed -i "s/podinfo\.192\.168\.1\.10\.sslip\.io/${HOST}/g" app/certificate.yaml app/ingress.yaml
grep -n 'podinfo\.' app/certificate.yaml app/ingress.yaml   # 6 lines: 4 with your IP, 2 comments with <your-node-ip>
```

Render the result without touching the cluster. This is exactly what Flux will apply:

```bash
kubectl kustomize app/ | head -60
kubectl kustomize app/ | grep -E '^kind:' | sort | uniq -c
```

```text
      1 kind: Certificate
      1 kind: ConfigMap
      1 kind: Deployment
      2 kind: Ingress
      1 kind: Middleware
      1 kind: Namespace
      4 kind: NetworkPolicy
      1 kind: PodDisruptionBudget
      1 kind: PrometheusRule
      1 kind: Service
      1 kind: ServiceMonitor
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2 — Read the Manifests

Open each file in `app/`. Every one has a header comment explaining it. Three design decisions are worth looking at closely.

### The Deployment is built for "restricted"

`namespace.yaml` labels the namespace `pod-security.kubernetes.io/enforce: restricted`. A pod is admitted only if it meets every rule of that profile ([Module 09, Lesson 03](../09_security/03_pod_security_standards.md)):

| Restricted rule | Where `deployment.yaml` meets it |
|---|---|
| Must not run as root | `runAsNonRoot: true`, `runAsUser: 100` (the image's `app` user) |
| No privilege escalation | `allowPrivilegeEscalation: false` |
| Drop all capabilities | `capabilities.drop: ["ALL"]` |
| Seccomp profile set | `seccompProfile.type: RuntimeDefault` |

Two more settings are not required by the profile but are good practice: `readOnlyRootFilesystem: true` (podinfo only writes to `/data`, an `emptyDir`) and `automountServiceAccountToken: false` (podinfo never calls the API server, so it gets no token to leak).

> **Why a numeric `runAsUser`?** The podinfo image sets `USER app`, a name. The kubelet cannot check that a *name* is non-root, so with `runAsNonRoot: true` alone the pod fails with `CreateContainerConfigError: container has runAsNonRoot and image has non-numeric user`. Giving the UID explicitly fixes it.

### Named ports tie the pieces together

```mermaid
flowchart LR
    D["Deployment<br/>containerPort 9898 name: http<br/>containerPort 9797 name: http-metrics"]
    S["Service<br/>port 80 → targetPort: http<br/>port 9797 → targetPort: http-metrics"]
    I["Ingress<br/>backend.service.port.name: http"]
    SM["ServiceMonitor<br/>endpoints.port: http-metrics"]
    NP["NetworkPolicy<br/>allows :9898 from Traefik<br/>allows :9797 from Prometheus"]
    I --> S
    SM --> S
    S --> D
    NP -.-> D
```

Because the Ingress and ServiceMonitor refer to ports by **name**, you can change a port number in one place. The NetworkPolicy is the exception: it matches the **container** port number (9898), not the Service port (80), because policies are enforced at the pod. Forgetting this is a classic mistake (Lesson 06, fault 3).

### Two Ingresses, not one

| Ingress | Entrypoint | Does |
|---|---|---|
| `podinfo` | `websecure` (443) | Serves the app with the `podinfo-tls` certificate |
| `podinfo-http-redirect` | `web` (80) | Runs the `redirect-https` Middleware, which answers with a permanent redirect |

With a single Ingress and no entrypoint annotation, Traefik serves the route on both ports, so the app answers on plain HTTP too. Splitting them makes "HTTPS only" explicit, and you can see it in `kubectl get ingress`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3 — Apply by Hand

```bash
kubectl apply -k app/
```

Wait for everything to come up:

```bash
kubectl -n podinfo wait --for=condition=Available deploy/podinfo --timeout=180s
kubectl -n podinfo wait --for=condition=Ready certificate/podinfo --timeout=180s
kubectl get pods,svc,ingress,certificate,networkpolicy,pdb -n podinfo
```

What to expect within about 30 seconds:

| Object | Ready when |
|---|---|
| Pods | 2 pods `1/1 Running` |
| Certificate `podinfo` | `READY True` |
| Secret `podinfo-tls` | exists (`kubectl get secret podinfo-tls -n podinfo`) |
| Ingress `podinfo` | `ADDRESS` shows your node IP |
| PodDisruptionBudget | `ALLOWED DISRUPTIONS 1` |

If the Certificate stays `False`, follow the chain from the top: `kubectl describe certificate podinfo -n podinfo`, then the `CertificateRequest` it names, then `kubectl describe clusterissuer e2e-lab-ca`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4 — Test HTTPS

`$CA` is the path to the CA file you exported in Lesson 02 (`export CA="$PWD/lab-ca.crt"`).

```bash
# 1. HTTPS with a trusted certificate: podinfo answers with JSON
curl --cacert "$CA" "https://${HOST}/"
# {
#   "hostname": "podinfo-6c9d8b7f9d-x2k4p",
#   "version": "6.17.0",
#   "message": "Deployed by Flux",
#   ...

# 2. Without the CA, curl refuses: proof that TLS is really checked
curl "https://${HOST}/"
# curl: (60) SSL certificate problem: unable to get local issuer certificate

# 3. HTTP redirects to HTTPS
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' "http://${HOST}/"
# 301 -> https://podinfo.192.168.1.10.sslip.io/

# 4. Inspect the certificate Traefik serves
openssl s_client -connect "${HOST}:443" -servername "${HOST}" </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -ext subjectAltName
# subject=        (empty: cert-manager puts the name only in the SAN)
# issuer=CN = k3s-course-lab-ca
# X509v3 Subject Alternative Name:
#     DNS:podinfo.192.168.1.10.sslip.io
```

Open `https://podinfo.<ip>.sslip.io/` in a browser. It warns about the certificate unless you import `lab-ca.crt` into the browser's certificate authorities. The podinfo UI shows the message "Deployed by Flux" (not true yet; Lesson 04 makes it true).

> **Getting `TRAEFIK DEFAULT CERT` instead?** Traefik could not find or read `podinfo-tls`, or the request's hostname does not match the Ingress `tls.hosts`. Check that the Secret exists in the **same namespace** as the Ingress, and that you used the hostname, not the IP.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5 — Test Pod Security

Try to start a pod that breaks the restricted profile:

```bash
kubectl run rootpod -n podinfo --image=busybox:1.38 --restart=Never -- sleep 3600
```

```text
Error from server (Forbidden): pods "rootpod" is forbidden: violates PodSecurity "restricted:latest":
allowPrivilegeEscalation != false (container "rootpod" must set securityContext.allowPrivilegeEscalation=false),
unrestricted capabilities (container "rootpod" must set securityContext.capabilities.drop=["ALL"]),
runAsNonRoot != true (pod or container "rootpod" must set securityContext.runAsNonRoot=true),
seccompProfile (pod or container "rootpod" must set securityContext.seccompProfile.type to "RuntimeDefault" or "Localhost")
```

The admission controller rejects it before it reaches a node. The podinfo Deployment got through because it sets all four fields.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 6 — Test the NetworkPolicy

From the `default` namespace (not on the allow list), podinfo must be unreachable:

```bash
kubectl run nettest -n default --rm -it --restart=Never --image=curlimages/curl:8.23.0 -- \
  curl -sS -m 5 http://podinfo.podinfo.svc.cluster.local/
# curl: (28) Connection timed out after 5001 milliseconds
# or, just as valid: curl: (7) Failed to connect ... Couldn't connect to server
```

Either result means the policy blocked you. Depending on the k3s version and rule, kube-router either drops the packet silently (a timeout, exit 28) or rejects it (an immediate connection failure, exit 7). What must **not** happen is an HTML response from podinfo. A DNS error (`curl: (6)`) means the test itself is broken.

Traffic through Traefik still works, because the `allow-traefik-to-app` policy lets Traefik's pods in:

```bash
curl -s --cacert "$CA" "https://${HOST}/healthz"
# {"status": "OK"}
```

Now check the egress side. podinfo may resolve DNS but open no other outbound connections:

```bash
POD=$(kubectl get pod -n podinfo -l app.kubernetes.io/name=podinfo -o name | head -1)
kubectl exec -n podinfo "$POD" -- nslookup kubernetes.default.svc.cluster.local   # works (DNS allowed)
kubectl exec -n podinfo "$POD" -- curl -sS -m 5 https://example.com                 # fails: timeout or "couldn't connect" (egress denied)
```

```mermaid
flowchart LR
    X["nettest pod<br/>default ns"] -- "blocked" --x P[podinfo pods]
    T["Traefik<br/>kube-system"] -- ":9898 allowed" --> P
    PR["Prometheus<br/>monitoring"] -- ":9797 allowed" --> P
    P -- ":53 allowed" --> DNS[CoreDNS]
    P -- "blocked" --x NET[(Internet)]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 7 — Remove It Again

Delete everything you applied, so that Flux creates and owns every object in Lesson 04:

```bash
kubectl delete -k app/
kubectl wait --for=delete namespace/podinfo --timeout=180s
kubectl get ns podinfo          # NotFound
```

Why not leave it running and let Flux adopt it? Flux would adopt it without complaint (server-side apply takes over the fields). But starting from an empty namespace proves that Git alone is enough to rebuild the app, which is the point of GitOps.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checkpoint

Before you deleted the app, all of these were true. If any was not, fix it before [Lesson 04](04_deliver_with_gitops.md): every failure here would only be harder to see through Flux.

- [ ] `curl --cacert "$CA" "https://${HOST}/"` returned podinfo JSON.
- [ ] `http://$HOST/` redirected to `https://`.
- [ ] The certificate issuer was `CN = k3s-course-lab-ca`.
- [ ] The `rootpod` was rejected by Pod Security.
- [ ] The `nettest` pod could not connect (timeout or connection failure); requests through Traefik worked.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

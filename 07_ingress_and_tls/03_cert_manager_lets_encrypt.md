# cert-manager and Let's Encrypt TLS
> Module 07 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What is cert-manager?](#what-is-cert-manager)
- [Installing cert-manager](#installing-cert-manager)
- [ClusterIssuers: Let's Encrypt Staging and Production](#clusterissuers-lets-encrypt-staging-and-production)
- [HTTP-01 Challenge](#http-01-challenge)
- [HTTP-01 Challenge Sequence](#http-01-challenge-sequence)
- [DNS-01 Challenge](#dns-01-challenge)
- [Requesting Certificates](#requesting-certificates)
  - [Explicit Certificate Resource](#explicit-certificate-resource)
- [Automatic Certificate via Ingress Annotation](#automatic-certificate-via-ingress-annotation)
- [Certificate Lifecycle](#certificate-lifecycle)
- [Automatic Certificate via IngressRoute](#automatic-certificate-via-ingressroute)
- [Certificate Renewal](#certificate-renewal)
- [Troubleshooting Certificates](#troubleshooting-certificates)
  - [Common Issues](#common-issues)
- [Private CA for Lab Clusters (No Public Domain)](#private-ca-for-lab-clusters-no-public-domain)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

cert-manager is the de facto certificate management solution for Kubernetes. It automates requesting, issuing, and renewing TLS certificates from Let's Encrypt (and other CAs). Combined with Traefik, you get automatic HTTPS for all your services.

```mermaid
sequenceDiagram
    participant T as Traefik
    participant CM as cert-manager
    participant LE as Let's Encrypt
    participant DNS as DNS Provider

    Note over CM: Watches Ingresses and sees one<br/>with the cert-manager annotation
    CM->>LE: Request certificate for domain.com
    LE->>CM: Challenge: prove you own domain.com
    CM->>DNS: Create TXT record _acme-challenge.domain.com (DNS-01)
    DNS-->>LE: TXT record verified
    LE-->>CM: Certificate issued
    CM->>T: TLS Secret created
    T-->>Internet: HTTPS with valid cert
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What is cert-manager?

cert-manager extends Kubernetes with certificate-related Custom Resource Definitions:

| CRD | Purpose |
|-----|---------|
| `ClusterIssuer` | Certificate authority config (cluster-wide) |
| `Issuer` | Certificate authority config (namespace-scoped) |
| `Certificate` | Request a specific certificate |
| `CertificateRequest` | Low-level certificate signing request |
| `Order` | ACME order lifecycle |
| `Challenge` | ACME challenge lifecycle |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing cert-manager

There are two install methods. **Choose ONE**; running both makes the second fail on resources the first already created.

**Method 1 (choose ONE): kubectl with the official manifests.** Use this in this module.

```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml   # newer releases: https://github.com/cert-manager/cert-manager/releases
```

**Method 2 (choose ONE): Helm (recommended for production).** Helm is installed in [Module 08](../08_helm/01_helm_basics.md), so skip this method for now unless you already have it.

```bash
( CERT_MANAGER_HELM=REPLACE_ME   # set to yes only on a cluster where you did NOT run Method 1
[ "$CERT_MANAGER_HELM" = yes ] || { echo "Skipped: set CERT_MANAGER_HELM=yes to install with Helm"; exit 0; }
helm repo add jetstack https://charts.jetstack.io --force-update

helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --version v1.21.3 \
  --set crds.enabled=true \
  --set global.leaderElection.namespace=cert-manager
)
```

Then, whichever method you used:

```bash
# Wait until all three deployments (incl. the webhook) are ready
kubectl wait --for=condition=Available deploy --all -n cert-manager --timeout=180s

# Verify installation
kubectl get pods -n cert-manager
# NAME                                      READY   STATUS
# cert-manager-xxxx                         1/1     Running
# cert-manager-cainjector-xxxx              1/1     Running
# cert-manager-webhook-xxxx                 1/1     Running
```

> Wait for all three pods to be `Running` before creating issuers; otherwise the apply fails with `failed calling webhook "webhook.cert-manager.io"`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ClusterIssuers: Let's Encrypt Staging and Production

> **Let's Encrypt needs a real, public domain.** HTTP-01 only works when the domain's DNS points to a public IP and Let's Encrypt can reach port 80 there from the internet. DNS-01 needs a real domain whose DNS you can edit through an API. A lab VM on a private `192.168.x.x` address with `myapp.example.com` meets neither, so its certificates stay `READY False` forever. Without a public domain, use the [private CA path](#private-ca-for-lab-clusters-no-public-domain) instead.

Always test with the **staging** issuer first — Let's Encrypt production has strict rate limits (50 certificates per registered domain per week, plus a separate limit of 5 duplicate certificates per week).

> **Email:** Let's Encrypt rejects `example.com` addresses (`invalidContact: contact email has forbidden domain`), and the ClusterIssuer then stays `Ready=False`. Use your own address, or delete the `email:` line (it is optional). Let's Encrypt no longer sends expiry reminder emails, so the address is only used for account contact.

```yaml
# Staging — use for testing, certificate is NOT trusted by browsers
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    email: you@example.com
    privateKeySecretRef:
      name: letsencrypt-staging-key
    solvers:
    - http01:
        ingress:
          ingressClassName: traefik
```

```yaml
# Production — use after staging works; certificates are browser-trusted
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: you@example.com
    privateKeySecretRef:
      name: letsencrypt-prod-key
    solvers:
    - http01:
        ingress:
          ingressClassName: traefik
```

```bash
# Create the issuers with your real email address
LE_EMAIL="REPLACE_ME"
if [ "$LE_EMAIL" = REPLACE_ME ]; then
  echo "set LE_EMAIL first"
else
  # The address goes into the applied copy only; the lab file stays unchanged
  sed "s|you@example\.com|$LE_EMAIL|g" ~/course_k3s/07_ingress_and_tls/labs/cert-manager-issuer.yaml | kubectl apply -f -
fi

# Verify
kubectl get clusterissuer
# NAME                   READY   AGE
# letsencrypt-staging    True    30s
# letsencrypt-prod       True    30s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HTTP-01 Challenge

The HTTP-01 challenge proves domain ownership by serving a token at:
`http://<domain>/.well-known/acme-challenge/<token>`

Requirements:
- Your domain's DNS A record must point to the cluster's public IP
- Port 80 must be publicly accessible
- Traefik must be able to create a temporary `Ingress` for the challenge

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HTTP-01 Challenge Sequence

The HTTP-01 flow involves tight cooperation between cert-manager, Traefik, and the Let's Encrypt ACME server. The entire process typically completes in 30–90 seconds:

```mermaid
sequenceDiagram
    participant Dev as "Developer"
    participant K8S as "Kubernetes API"
    participant CM as "cert-manager"
    participant T as "Traefik (:80)"
    participant LE as "Let's Encrypt ACME"

    Dev->>K8S: Apply Ingress with<br/>cert-manager.io/cluster-issuer annotation
    K8S->>CM: Ingress detected — Certificate needed
    CM->>LE: POST /acme/new-order (domain: myapp.example.com)
    LE-->>CM: Order created — HTTP-01 challenge token issued
    CM->>K8S: Create temporary Ingress for<br/>/.well-known/acme-challenge/TOKEN
    K8S->>T: New Ingress rule pushed to Traefik
    CM->>LE: POST /acme/challenge — "I'm ready"
    LE->>T: GET http://myapp.example.com/.well-known/acme-challenge/TOKEN
    T-->>LE: 200 OK + token value
    LE-->>CM: Challenge validated
    LE-->>CM: Certificate issued (PEM)
    CM->>K8S: Create Secret (tls.crt + tls.key)
    CM->>K8S: Delete temporary challenge Ingress
    Note over K8S: Certificate CR status → Ready<br/>Secret available for Traefik
    T->>K8S: Mount TLS secret on websecure entrypoint
```

If the challenge fails, check: (1) port 80 is open in your firewall, (2) DNS resolves to the correct IP, (3) the temporary Ingress was created (`kubectl get ingress -A` during the challenge). cert-manager retries automatically with exponential backoff.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DNS-01 Challenge

The DNS-01 challenge proves domain ownership by creating a DNS TXT record. It works even if port 80 is not publicly accessible, so it suits internal/private clusters, and it supports wildcard certificates. It still needs a real domain that you own and a DNS provider API token; it cannot issue for `example.com` or `.local` names.

```yaml
# Example: DNS-01 with Cloudflare
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod-dns
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: you@example.com
    privateKeySecretRef:
      name: letsencrypt-prod-dns-key
    solvers:
    - dns01:
        cloudflare:
          email: you@example.com
          apiTokenSecretRef:
            name: cloudflare-api-token
            key: api-token
```

```yaml
# Cloudflare API token secret
apiVersion: v1
kind: Secret
metadata:
  name: cloudflare-api-token
  namespace: cert-manager
type: Opaque
stringData:
  api-token: "<your-cloudflare-api-token>"
```

Supported DNS providers: Cloudflare, Route53, Google Cloud DNS, Azure DNS, DigitalOcean, and many more via [webhook solvers](https://cert-manager.io/docs/configuration/acme/dns01/).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Requesting Certificates

### Explicit Certificate Resource
```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: example-com-tls
  namespace: default
spec:
  secretName: example-com-tls    # Where the cert will be stored
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  dnsNames:
  - example.com
  - www.example.com
  - api.example.com
  # Wildcard requires DNS-01:
  # - "*.example.com"
  duration: 2160h       # 90 days (default for Let's Encrypt)
  renewBefore: 360h     # renew 15 days before expiry
```

**Explanation only:** these commands need the `example-com-tls` Certificate above, which needs a real domain. The [Lab](#lab) creates a certificate you can inspect the same way.

```text
# Watch certificate status
kubectl get certificate
kubectl describe certificate example-com-tls

# Check the resulting TLS secret
kubectl get secret example-com-tls -o yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Automatic Certificate via Ingress Annotation

The easiest method — annotate your `Ingress` and cert-manager does the rest:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: myapp
  annotations:
    cert-manager.io/cluster-issuer: "letsencrypt-prod"
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
spec:
  ingressClassName: traefik
  rules:
  - host: myapp.example.com
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: myapp
            port:
              number: 80
  tls:
  - hosts:
    - myapp.example.com
    secretName: myapp-tls   # cert-manager will populate this
```

cert-manager watches for Ingresses with this annotation and automatically creates a `Certificate` resource.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Certificate Lifecycle

Every `Certificate` resource in cert-manager goes through a predictable lifecycle of sub-resources. Understanding each stage helps you pinpoint exactly where a stuck certificate is failing:

```mermaid
flowchart TD
    CERT(["Certificate CR created<br/>(spec.dnsNames, issuerRef)"])
    CR["CertificateRequest created<br/>(contains CSR)"]
    ORD["Order created<br/>(ACME order for the domain)"]
    CHAL["Challenge created<br/>(HTTP-01 or DNS-01)"]
    VAL{"Challenge<br/>validated?"}
    FAIL(["Challenge failed<br/>retry with backoff"])
    ISSUE["Certificate issued by CA<br/>(PEM bytes returned)"]
    SEC["Secret created or updated<br/>(tls.crt + tls.key)"]
    READY(["Certificate: Ready = True<br/>NotBefore / NotAfter set"])
    RENEW{"Now > NotAfter<br/>minus renewBefore?"}
    RENEW_LOOP["New CertificateRequest<br/>created automatically"]

    CERT --> CR --> ORD --> CHAL --> VAL
    VAL -->|"No"| FAIL
    FAIL -.->|"retry"| CHAL
    VAL -->|"Yes"| ISSUE --> SEC --> READY
    READY --> RENEW
    RENEW -->|"Yes — renew now"| RENEW_LOOP
    RENEW_LOOP --> CR
    RENEW -->|"No — check again later"| READY

    style READY fill:#22c55e,color:#fff
    style FAIL fill:#fee2e2,color:#ef4444
    style RENEW_LOOP fill:#fef9c3,color:#854d0e
```

The default `renewBefore` is 30 days before expiry (Let's Encrypt certificates expire after 90 days, so renewal triggers at day 60). cert-manager continuously monitors all `Certificate` resources and schedules renewal jobs automatically — no cron jobs or external tooling needed.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Automatic Certificate via IngressRoute

For Traefik `IngressRoute`, use a `Certificate` resource and reference the secret:

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: myapp-cert
spec:
  secretName: myapp-tls
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  dnsNames: [myapp.example.com]
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: myapp-secure
spec:
  entryPoints: [websecure]
  routes:
  - match: Host(`myapp.example.com`)
    kind: Rule
    services:
    - name: myapp
      port: 80
  tls:
    secretName: myapp-tls   # references cert-manager-created secret
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Certificate Renewal

cert-manager automatically renews certificates before they expire. By default it renews when roughly one-third of the lifetime remains — about 30 days before expiry for a 90-day Let's Encrypt certificate (consistent with the `renewBefore` discussion above). No manual action required.

**Explanation only:** these commands work on the `myapp-cert` Certificate in `tls-demo` that the [Lab](#lab) creates; run them after the lab and before its cleanup. `cmctl` is a separate CLI that the course does not install.

```text
# Check certificate expiry
kubectl get certificate -A
# NAMESPACE   NAME        READY   SECRET      AGE
# tls-demo    myapp-cert  True    myapp-tls   10d

# See detailed status including expiry
kubectl describe certificate myapp-cert -n tls-demo | grep -A5 "Renewal Time"

# Force an immediate renewal with the cert-manager CLI (preferred)
cmctl renew myapp-cert -n tls-demo
# (install cmctl: https://cert-manager.io/docs/reference/cmctl/)

# Alternatively, delete the secret — cert-manager re-issues automatically
kubectl delete secret myapp-tls -n tls-demo
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Troubleshooting Certificates

**Explanation only:** use these when the `myapp-cert` Certificate from the [Lab](#lab) does not become ready. Orders and Challenges exist only for Let's Encrypt (Path B).

```text
# Step 1: Check certificate status
kubectl describe certificate myapp-cert -n tls-demo

# Step 2: Check ACME Orders (names are myapp-cert-<hash>)
kubectl get orders -n tls-demo
kubectl describe orders -n tls-demo

# Step 3: Check Challenges
kubectl get challenges -n tls-demo
kubectl describe challenges -n tls-demo

# Step 4: Check cert-manager logs
kubectl logs -n cert-manager deploy/cert-manager --tail=50 | grep -i error

# Step 5: Test HTTP-01 accessibility (from outside the cluster)
curl http://myapp.example.com/.well-known/acme-challenge/test
```

### Common Issues

| Problem | Cause | Fix |
|---------|-------|-----|
| `Certificate not ready` | Challenge failing | Check Order and Challenge events |
| `Connection refused` on challenge | Port 80 blocked | Open firewall port 80 |
| DNS doesn't resolve | DNS not propagated | Wait for DNS TTL, or check DNS record |
| `Rate limit exceeded` | Too many cert requests | Use staging issuer; wait 1 week |
| `ClusterIssuer not ready` | Wrong ACME credentials | Check email / API token |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Private CA for Lab Clusters (No Public Domain)

Let's Encrypt cannot issue certificates for a VM on a private network without a public domain. cert-manager can instead act as your own small certificate authority: a `selfSigned` issuer creates a CA certificate, and a `CA` ClusterIssuer signs your app certificates with it. Browsers and `curl` don't trust this CA by default, so you pass its certificate to `curl` with `--cacert`. That still checks the chain properly, unlike `-k`.

```bash
kubectl apply -f - <<'EOF'
# 1. Bootstrap issuer that can only self-sign
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: selfsigned
spec:
  selfSigned: {}
---
# 2. The lab CA certificate, signed by itself
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: lab-ca
  namespace: cert-manager      # ClusterIssuers read CA secrets from this namespace
spec:
  isCA: true
  commonName: k3s-lab-ca
  secretName: lab-ca-secret
  privateKey:
    algorithm: ECDSA
    size: 256
  issuerRef:
    name: selfsigned
    kind: ClusterIssuer
---
# 3. ClusterIssuer that signs app certificates with the lab CA
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: lab-ca
spec:
  ca:
    secretName: lab-ca-secret
EOF

kubectl wait --for=condition=Ready certificate/lab-ca -n cert-manager --timeout=120s
kubectl wait --for=condition=Ready clusterissuer/lab-ca --timeout=60s

# Save the CA certificate so curl can verify against it
kubectl get secret lab-ca-secret -n cert-manager \
  -o jsonpath='{.data.tls\.crt}' | base64 -d > lab-ca.crt
```

To use it, set `issuerRef.name: lab-ca` in a `Certificate` (or `cert-manager.io/cluster-issuer: lab-ca` on an Ingress). The lab below shows both paths.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

See [`labs/cert-manager-issuer.yaml`](labs/cert-manager-issuer.yaml) and [`labs/ingressroute-tls.yaml`](labs/ingressroute-tls.yaml).

```bash
# 1. Install cert-manager and wait for its webhook
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml   # newer releases: https://github.com/cert-manager/cert-manager/releases
kubectl wait --for=condition=Available deploy --all -n cert-manager --timeout=180s
```

Then **choose ONE** of the two paths.

**Path A (choose ONE): private CA, no public domain needed.** This works on a lab VM. Run it on the k3s node, after the [Private CA](#private-ca-for-lab-clusters-no-public-domain) block above.

```bash
NODE_IP=$(hostname -I | awk '{print $1}')

# Deploy the app; the Certificate is switched from Let's Encrypt to the lab CA
sed 's/name: letsencrypt-staging/name: lab-ca/' ~/course_k3s/07_ingress_and_tls/labs/ingressroute-tls.yaml | kubectl apply -f -

# Wait for the certificate (no -w watch, so the rest of the paste still runs)
kubectl wait --for=condition=Ready certificate/myapp-cert -n tls-demo --timeout=120s

# Verify TLS against the lab CA. --resolve maps the name to the node IP without
# editing /etc/hosts. No -k: if Traefik served its default cert, this would fail.
curl -v --resolve myapp.example.com:443:"$NODE_IP" --cacert lab-ca.crt \
  https://myapp.example.com/ 2>&1 | grep -E "SSL|subject|issuer|HTTP/"
```

**Path B (choose ONE): Let's Encrypt.** Only if you own a real domain whose DNS points at a public IP of this node, with port 80 reachable from the internet. Replace `myapp.example.com` in `labs/ingressroute-tls.yaml` with that domain first.

```bash
( LE_EMAIL="REPLACE_ME"   # set to your real email address to run Path B
[ "$LE_EMAIL" != REPLACE_ME ] || { echo "Skipped Path B: set LE_EMAIL first"; exit 0; }
cd ~/course_k3s/07_ingress_and_tls || exit 0

# Create the issuers with your real email address.
# The address goes into the applied copy only; the lab file stays unchanged
sed "s|you@example\.com|$LE_EMAIL|g" labs/cert-manager-issuer.yaml | kubectl apply -f -

# Deploy app with TLS IngressRoute
kubectl apply -f labs/ingressroute-tls.yaml

# Wait for issuance (HTTP-01 usually takes 30-90 seconds)
kubectl wait --for=condition=Ready certificate/myapp-cert -n tls-demo --timeout=300s

# Verify TLS. The staging root CA is not in your trust store, so -k is needed
# here; check that the issuer line names "(STAGING)", not "TRAEFIK DEFAULT CERT".
# With letsencrypt-prod, drop -k.
curl -kv https://myapp.example.com/ 2>&1 | grep -E "SSL|subject|issuer"
)
```

Cleanup (both paths):

```bash
kubectl delete namespace tls-demo
rm -f lab-ca.crt
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [cert-manager Documentation](https://cert-manager.io/docs/)
- [cert-manager — ACME / Let's Encrypt Issuers](https://cert-manager.io/docs/configuration/acme/)
- [Let's Encrypt — Rate Limits](https://letsencrypt.org/docs/rate-limits/)
- Next: [Gateway API](04_gateway_api.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

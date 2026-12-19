# Security Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [RBAC Commands](#rbac-commands)
  - [auth can-i](#auth-can-i)
- [Role & ClusterRole Templates](#role--clusterrole-templates)
- [ServiceAccount Operations](#serviceaccount-operations)
- [User Certificates (CSR API)](#user-certificates-csr-api)
- [Secrets](#secrets)
- [Pod Security Standards](#pod-security-standards)
- [SecurityContext Template](#securitycontext-template)
- [NetworkPolicy Templates](#networkpolicy-templates)
- [Sealed Secrets Workflow](#sealed-secrets-workflow)
- [Image Scanning (Trivy)](#image-scanning-trivy)
- [CIS Compliance (kube-bench)](#cis-compliance-kube-bench)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## RBAC Commands

```bash
# List roles and cluster roles
kubectl get roles -A
kubectl get clusterroles | grep -v system:

# Describe role/clusterrole
kubectl describe role NAME -n NS
kubectl describe clusterrole NAME

# List role bindings
kubectl get rolebindings -A
kubectl get clusterrolebindings

# Describe bindings
kubectl describe rolebinding NAME -n NS
kubectl describe clusterrolebinding NAME

# Who has access to a resource?
kubectl get rolebindings,clusterrolebindings -A -o jsonpath='{range .items[?(@.subjects)]}{.metadata.name}{"\t"}{range .subjects[*]}{.kind}/{.name}{" "}{end}{"\n"}{end}'
```

### auth can-i

```bash
# Can current user perform an action?
kubectl auth can-i create pods
kubectl auth can-i delete deployments -n production
kubectl auth can-i get secrets

# Can a specific user perform an action?
kubectl auth can-i list pods --as=jane
kubectl auth can-i create deployments --as=jane -n staging

# Can a ServiceAccount perform an action?
kubectl auth can-i get secrets --as=system:serviceaccount:default:mysa
kubectl auth can-i list pods --as=system:serviceaccount:kube-system:coredns

# List all permissions for current user
kubectl auth can-i --list
kubectl auth can-i --list -n production

# Who am I?
kubectl auth whoami
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Role & ClusterRole Templates

```yaml
# Role (namespace-scoped)
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: pod-reader
  namespace: default
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch"]
```

```yaml
# ClusterRole (cluster-wide)
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: namespace-viewer
rules:
  - apiGroups: [""]
    resources: ["namespaces", "nodes"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["pods", "services", "endpoints"]
    verbs: ["get", "list", "watch"]
```

```yaml
# RoleBinding — bind Role to User
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: jane-pod-reader
  namespace: default
subjects:
  - kind: User
    name: jane
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: Role
  name: pod-reader
  apiGroup: rbac.authorization.k8s.io
```

```yaml
# ClusterRoleBinding — bind ClusterRole to Group
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: ops-team-viewer
subjects:
  - kind: Group
    name: ops-team
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: namespace-viewer
  apiGroup: rbac.authorization.k8s.io
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## ServiceAccount Operations

```bash
# List service accounts
kubectl get sa
kubectl get sa -A

# Create service account
kubectl create sa my-service-account
kubectl create sa my-service-account -n production

# Describe (since Kubernetes 1.24 no token Secret is created automatically)
kubectl describe sa my-service-account

# Create pod using service account
kubectl run my-pod --image=nginx --overrides='{"spec":{"serviceAccountName":"my-service-account"}}'

# Create token for SA (short-lived, Kubernetes 1.22+)
kubectl create token my-service-account
kubectl create token my-service-account --duration=1h

# Create long-lived SA token secret (legacy, AVOID: it never expires; use
# kubectl create token instead. The annotation must be set at creation)
kubectl apply -n default -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: my-sa-token
  annotations:
    kubernetes.io/service-account.name: my-service-account
type: kubernetes.io/service-account-token
EOF

# Bind ClusterRole to ServiceAccount
kubectl create clusterrolebinding my-sa-binding \
  --clusterrole=view \
  --serviceaccount=default:my-service-account
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## User Certificates (CSR API)

Walk-through with a kubeconfig: [Module 09, Giving people access](../09_security/01_rbac.md#giving-people-access). Client certificates cannot be revoked: keep them short-lived, and remove access by deleting the user's bindings.

```bash
# Key + request: CN = username, O = group
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -keyout USER.key -out USER.csr -subj "/CN=USER/O=GROUP"

# Submit for 24 h, check the subject, approve, save the certificate
kubectl apply -f - <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: USER
spec:
  request: $(base64 -w0 < USER.csr)
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages: ["client auth"]
EOF
kubectl get csr USER -o jsonpath='{.spec.request}' | base64 -d | openssl req -noout -subject
kubectl certificate approve USER      # or: kubectl certificate deny USER
# Wait up to 30 s for the signed certificate
for _ in $(seq 30); do [ -n "$(kubectl get csr USER -o jsonpath='{.status.certificate}')" ] && break; sleep 1; done
kubectl get csr USER -o jsonpath='{.status.certificate}' | base64 -d > USER.crt
openssl x509 -in USER.crt -noout -subject -enddate

# Who does the API server think I am?
kubectl auth whoami
kubectl --kubeconfig USER.kubeconfig auth whoami
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Secrets

```bash
# Create secrets
kubectl create secret generic db-creds \
  --from-literal=username=admin \
  --from-literal=password=s3cr3t

kubectl create secret generic app-config \
  --from-file=config.yaml \
  --from-file=.env

kubectl create secret docker-registry regcred \
  --docker-server=registry.example.com \
  --docker-username=myuser \
  --docker-password=mypass \
  --docker-email=me@example.com

# TLS secret
kubectl create secret tls my-tls \
  --cert=tls.crt \
  --key=tls.key

# Get and decode
kubectl get secret db-creds -o yaml
kubectl get secret db-creds -o jsonpath='{.data.password}' | base64 -d
kubectl get secret db-creds -o jsonpath='{.data}' | python3 -c "import sys,json,base64; d=json.load(sys.stdin); print({k:base64.b64decode(v).decode() for k,v in d.items()})"

# Edit secret (re-encode before saving)
kubectl edit secret db-creds
# Values must be base64-encoded:
echo -n 'newsecret' | base64
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Pod Security Standards

Labels applied to **namespaces** to enforce security levels:

| Level | Description |
|-------|-------------|
| `privileged` | No restrictions |
| `baseline` | Prevents known privilege escalation |
| `restricted` | Strictly hardened (best practice) |

| Mode | Action |
|------|--------|
| `enforce` | Reject non-compliant pods |
| `audit` | Log violations, allow pods |
| `warn` | Warn user, allow pods |

```bash
# Label namespace with Pod Security Standard
kubectl label ns production \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/audit=restricted \
  pod-security.kubernetes.io/warn=restricted

# Check namespace labels
kubectl get ns production --show-labels

# Remove PSS label
kubectl label ns production pod-security.kubernetes.io/enforce-
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## SecurityContext Template

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: secure-pod
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 2000
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: app
      image: myapp:1.0.0
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop:
            - ALL
          add:
            - NET_BIND_SERVICE   # usually not needed on k3s: its containerd lets non-root pods bind ports below 1024
      volumeMounts:
        - name: tmp
          mountPath: /tmp
        - name: var-run
          mountPath: /var/run
  volumes:
    - name: tmp
      emptyDir: {}
    - name: var-run
      emptyDir: {}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## NetworkPolicy Templates

```yaml
# Deny all ingress to namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: production
spec:
  podSelector: {}
  policyTypes:
    - Ingress
```

```yaml
# Allow only from same namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: production
spec:
  podSelector: {}
  ingress:
    - from:
        - podSelector: {}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Sealed Secrets Workflow

```bash
# Install kubeseal CLI (pinned release tarball, checked against the release checksums)
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.41.2/kubeseal-0.41.2-linux-amd64.tar.gz &&
  curl -fsSLO https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.41.2/sealed-secrets_0.41.2_checksums.txt &&
  grep ' kubeseal-0.41.2-linux-amd64.tar.gz$' sealed-secrets_0.41.2_checksums.txt | sha256sum -c - &&
  tar xzf kubeseal-0.41.2-linux-amd64.tar.gz kubeseal &&
  sudo install -m 755 kubeseal /usr/local/bin/kubeseal )

# Install controller (Helm). The old bitnami-labs.github.io Helm repo is gone:
# install the chart from its GitHub release (the URL pins chart 2.22.0).
# fullnameOverride keeps the controller name kubeseal looks for by default
helm upgrade --install sealed-secrets -n kube-system \
  https://github.com/bitnami-labs/sealed-secrets/releases/download/helm-v2.22.0/sealed-secrets-2.22.0.tgz \
  --set fullnameOverride=sealed-secrets-controller

# Seal a secret
kubectl create secret generic db-creds \
  --from-literal=password=s3cr3t \
  --dry-run=client -o yaml \
  | kubeseal --format yaml > db-creds-sealed.yaml

# Seal for specific namespace (namespace-scoped by default)
kubectl create secret generic db-creds \
  --from-literal=password=s3cr3t -n production \
  --dry-run=client -o yaml \
  | kubeseal --namespace production --format yaml > db-creds-sealed.yaml

# Apply sealed secret
kubectl apply -f db-creds-sealed.yaml

# Verify (controller decrypts and creates actual Secret)
kubectl get secret db-creds
kubectl get sealedsecret db-creds

# Fetch public key (for offline sealing)
kubeseal --fetch-cert > pub-cert.pem
kubectl create secret generic db-creds --dry-run=client -o yaml \
  | kubeseal --cert pub-cert.pem --format yaml > db-creds-sealed.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Image Scanning (Trivy)

```bash
# Install Trivy (pinned release tarball, checked against the release checksums)
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_checksums.txt &&
  grep ' trivy_0.77.0_Linux-64bit.tar.gz$' trivy_0.77.0_checksums.txt | sha256sum -c - &&
  tar xzf trivy_0.77.0_Linux-64bit.tar.gz trivy &&
  sudo install -m 755 trivy /usr/local/bin/trivy )

# Scan image
trivy image nginx:1.30-alpine
trivy image --severity HIGH,CRITICAL nginx:1.30-alpine

# Scan with SBOM output
trivy image --format cyclonedx nginx:1.30-alpine

# Scan Kubernetes cluster
trivy k8s --report summary
trivy k8s --include-namespaces production --report all

# Scan manifest files
trivy config ./kubernetes/

# Scan running pod's image
IMAGE=$(kubectl get pod NAME -o jsonpath='{.spec.containers[0].image}')
trivy image $IMAGE

# CI pipeline scan (fail on HIGH+)
trivy image --exit-code 1 --severity HIGH,CRITICAL myapp:1.0.0
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## CIS Compliance (kube-bench)

```bash
# Run kube-bench as pod
kubectl apply -f https://raw.githubusercontent.com/aquasecurity/kube-bench/v0.17.0/job.yaml
kubectl wait --for=condition=complete job/kube-bench --timeout=300s
kubectl logs job/kube-bench
kubectl delete job kube-bench --ignore-not-found

# Run specific checks
kubectl apply -f https://raw.githubusercontent.com/aquasecurity/kube-bench/v0.17.0/job-master.yaml
kubectl wait --for=condition=complete job/kube-bench-master --timeout=300s
kubectl logs job/kube-bench-master
kubectl delete job kube-bench-master --ignore-not-found

# Local runs (on a cluster node) use the release tarball extracted into
# ~/kube-bench, as in Module 09 Lesson 05: the binary plus its cfg/ directory
# (the 09/05 lab cleanup deletes ~/kube-bench: install it again first)
[ -x ~/kube-bench/kube-bench ] || echo "No ~/kube-bench/kube-bench: install it as in Module 09 Lesson 05"
kb() { sudo ~/kube-bench/kube-bench --config-dir ~/kube-bench/cfg --config ~/kube-bench/cfg/config.yaml "$@"; }

# k3s: use the native k3s benchmark
kb --benchmark k3s-cis-1.11

# Run one target at a time
kb run --benchmark k3s-cis-1.11 --targets node
kb run --benchmark k3s-cis-1.11 --targets master
# etcd checks apply only to an etcd datastore (not the SQLite course node)
if sudo test -d /var/lib/rancher/k3s/server/db/etcd; then kb run --benchmark k3s-cis-1.11 --targets etcd; fi

# Check specific CIS section
kb run --benchmark k3s-cis-1.11 --check 4.2.1

# Output as JSON
# needs jq on the host: sudo dnf install -y jq
kb run --benchmark k3s-cis-1.11 --json | jq '.Controls[].tests[].results[]|select(.status=="FAIL")'

# Remediation report only
kb run --benchmark k3s-cis-1.11 --targets master 2>&1 | grep -A3 '\[FAIL\]'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

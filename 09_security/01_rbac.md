# Role-Based Access Control (RBAC)
> Module 09 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What is RBAC?](#what-is-rbac)
- [RBAC Components](#rbac-components)
  - [Rule anatomy](#rule-anatomy)
- [Roles vs ClusterRoles](#roles-vs-clusterroles)
  - [Built-in ClusterRoles](#built-in-clusterroles)
- [RoleBindings vs ClusterRoleBindings](#rolebindings-vs-clusterrolebindings)
- [ServiceAccounts](#serviceaccounts)
  - [Creating and using a ServiceAccount](#creating-and-using-a-serviceaccount)
- [Practical Examples](#practical-examples)
  - [Read-Only User](#read-only-user)
  - [CI/CD Deployer](#cicd-deployer)
  - [Namespace Admin](#namespace-admin)
- [kubectl auth can-i](#kubectl-auth-can-i)
- [Giving people access](#giving-people-access)
  - [Client certificates through the CSR API](#client-certificates-through-the-csr-api)
  - [OIDC single sign-on](#oidc-single-sign-on)
  - [ServiceAccount tokens for automation](#serviceaccount-tokens-for-automation)
- [Auditing Permissions](#auditing-permissions)
  - [rakkess — access matrix](#rakkess--access-matrix)
  - [rbac-lookup](#rbac-lookup)
  - [kubectl get rolebindings / clusterrolebindings](#kubectl-get-rolebindings--clusterrolebindings)
- [Least-Privilege Patterns](#least-privilege-patterns)
  - [Wildcard anti-patterns to avoid](#wildcard-anti-patterns-to-avoid)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

RBAC is the primary access-control mechanism in Kubernetes. Every action taken against the API server — `kubectl get pods`, a controller reconciling a Deployment, a CI job pushing an image tag — is gated by RBAC rules. Getting RBAC right is the single highest-leverage security investment you can make in a k3s cluster.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What is RBAC?

Role-Based Access Control answers one question: **can subject S perform verb V on resource R (in namespace N)?**

RBAC was promoted to stable in Kubernetes 1.8 and is enabled by default in k3s. It replaces older attribute-based (ABAC) and webhook-only approaches.

```mermaid
flowchart LR
    subgraph Subjects
        U["User / Group"]
        SA[ServiceAccount]
    end

    subgraph Bindings
        RB[RoleBinding namespaced]
        CRB[ClusterRoleBinding cluster-wide]
    end

    subgraph Permissions
        R[Role namespaced]
        CR[ClusterRole cluster-wide]
    end

    U  --> RB
    SA --> RB
    U  --> CRB
    SA --> CRB

    RB  --> R
    RB  --> CR
    CRB --> CR

    R  -->|rules| API[API Server Authorization]
    CR -->|rules| API
```

Key properties:
- **Additive only** — there is no `deny` concept. If no rule allows an action, it is denied.
- **Namespace-scoped or cluster-scoped** — Roles live in a namespace; ClusterRoles are cluster-wide.
- **Subjects** are Users, Groups, or ServiceAccounts.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## RBAC Components

| Object | Scope | Purpose |
|---|---|---|
| `Role` | Namespace | Defines allowed verbs on resources within one namespace |
| `ClusterRole` | Cluster | Defines allowed verbs on resources cluster-wide (or non-namespaced resources) |
| `RoleBinding` | Namespace | Binds a Role **or** ClusterRole to subjects, scoped to one namespace |
| `ClusterRoleBinding` | Cluster | Binds a ClusterRole to subjects cluster-wide |
| `ServiceAccount` | Namespace | Pod identity — automatically gets a token mounted in the pod |

### Rule anatomy

Every Role/ClusterRole contains one or more rules:

```yaml
rules:
  - apiGroups: ["apps"]          # "" = core, "apps", "batch", etc.
    resources: ["deployments"]   # plural resource name
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
```

Common verbs:

| Verb | HTTP equivalent | Description |
|---|---|---|
| `get` | GET (single) | Retrieve a specific resource |
| `list` | GET (collection) | List resources |
| `watch` | GET + watch | Stream change events |
| `create` | POST | Create a resource |
| `update` | PUT | Replace a resource |
| `patch` | PATCH | Partial update |
| `delete` | DELETE | Delete a resource |
| `deletecollection` | DELETE (collection) | Delete many at once |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Roles vs ClusterRoles

```mermaid
graph TD
    subgraph "Namespace: production"
        R["Role deploy-manager can manage Deployments in 'production' only"]
    end

    subgraph "Cluster-wide"
        CR1[ClusterRole node-reader can read Nodes cluster-wide]
        CR2[ClusterRole cluster-admin full access everything]
    end

    note1["A ClusterRole can also be bound with a RoleBinding — restricting its effect to that namespace"]
```

**Use a Role when:** the permission is meaningful only within a namespace (e.g., manage Deployments in `staging`).

**Use a ClusterRole when:**
- The resource is non-namespaced (`nodes`, `persistentvolumes`, `namespaces`, `storageclasses`)
- You want to reuse the same permission set across many namespaces via individual RoleBindings
- You need cluster-wide access (rare — use sparingly)

### Built-in ClusterRoles

k3s ships with several useful built-in ClusterRoles:

| ClusterRole | Description |
|---|---|
| `cluster-admin` | Full access to everything. Equivalent to root. |
| `admin` | Full access within a namespace (via RoleBinding) |
| `edit` | Read/write most resources; cannot modify RBAC |
| `view` | Read-only access to most resources |
| `system:node` | Used by kubelet — do not bind manually |

```bash
# List all built-in ClusterRoles
kubectl get clusterroles

# Describe what a built-in role allows
kubectl describe clusterrole edit
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## RoleBindings vs ClusterRoleBindings

```mermaid
flowchart TD
    subgraph "Option A — namespace-scoped"
        SA1[ServiceAccount ci-bot] -->|"RoleBinding in 'production'"| R1["Role deploy-manager in 'production'"]
        R1 --> EFF1["Effect: ci-bot can manage Deployments in production ONLY"]
    end

    subgraph "Option B — cluster-scoped with ClusterRole"
        SA2[ServiceAccount ci-bot] -->|ClusterRoleBinding| CR1[ClusterRole deploy-manager]
        CR1 --> EFF2["Effect: ci-bot can manage Deployments in ALL namespaces"]
    end

    subgraph "Option C — reuse ClusterRole namespace-scoped"
        SA3[ServiceAccount ci-bot] -->|"RoleBinding in 'production'"| CR2[ClusterRole deploy-manager]
        CR2 --> EFF3["Effect: ci-bot can manage Deployments in production ONLY but role definition is reusable"]
    end
```

**Rules of thumb:**
- Prefer **Option C** — define permissions once as a ClusterRole, bind them per-namespace via RoleBindings. This avoids duplicating Role definitions.
- Use **ClusterRoleBinding** only for subjects that genuinely need cluster-wide access (monitoring agents, cluster-level operators).
- Never bind `cluster-admin` to application service accounts.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ServiceAccounts

Every pod runs as a ServiceAccount. If you don't specify one, it uses the `default` ServiceAccount in its namespace. In k3s, as in upstream Kubernetes, the `default` ServiceAccount gets no namespace permissions. Like every ServiceAccount it is in the `system:serviceaccounts` and `system:authenticated` groups, so it keeps the built-in discovery and self-review rights (`system:discovery`, `system:basic-user`, `system:public-info-viewer`) and nothing more.

```mermaid
sequenceDiagram
    participant Pod
    participant API as API Server
    participant RBAC

    Pod->>API: Request with Bearer token (mounted at /var/run/secrets/kubernetes.io/serviceaccount/token)
    API->>RBAC: Can ServiceAccount X perform verb V on resource R?
    RBAC-->>API: Allow / Deny
    API-->>Pod: 200 OK / 403 Forbidden
```

### Creating and using a ServiceAccount

```bash
# Create a ServiceAccount. --dry-run=client only prints it, because the example
# namespace my-namespace does not exist; drop it to create one in a real namespace
kubectl create serviceaccount my-app -n my-namespace --dry-run=client -o yaml

# Reference it in a Pod/Deployment
# spec:
#   serviceAccountName: my-app
```

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: my-app
  namespace: my-namespace
automountServiceAccountToken: false  # disable if the pod doesn't need API access
```

> **Best practice:** Set `automountServiceAccountToken: false` on any ServiceAccount whose pods do not need to call the Kubernetes API. This prevents the token from being available inside the pod even if it is compromised.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Practical Examples

### Read-Only User

A human user who can view all resources in the `staging` namespace but cannot modify anything.

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: staging-viewer
  namespace: staging
subjects:
  - kind: User
    name: alice          # matches the CN in the client certificate
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: view             # built-in read-only ClusterRole
  apiGroup: rbac.authorization.k8s.io
```

> **User identity in k3s:** Kubernetes has no user objects. A user is whatever name an authenticator hands to RBAC: with a client certificate, the `CN` field becomes the username and each `O` field a group. [Giving people access](#giving-people-access) shows how alice gets such a certificate, and the alternatives.

### CI/CD Deployer

A CI system that needs to deploy to the `production` namespace — it can call the API only for Deployments, Services, and ConfigMaps. Because the Pods it deploys can mount any Secret in `production`, this does not hide that namespace's Secrets from it; see the note in the [Lab](#lab).

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: deployer
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ci-deployer
  namespace: production
subjects:
  - kind: ServiceAccount
    name: ci-bot
    namespace: production
roleRef:
  kind: ClusterRole
  name: deployer
  apiGroup: rbac.authorization.k8s.io
```

### Namespace Admin

A team lead who has full control over the `team-alpha` namespace, but cannot touch other namespaces or cluster resources.

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: team-alpha-admin
  namespace: team-alpha
subjects:
  - kind: User
    name: bob
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: admin            # built-in full-namespace ClusterRole
  apiGroup: rbac.authorization.k8s.io
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl auth can-i

`kubectl auth can-i` is your primary tool for verifying RBAC permissions — both your own and (as an admin) any other subject's.

```bash
# Can I list pods in the current namespace?
kubectl auth can-i list pods

# Can I create deployments in 'production'?
kubectl auth can-i create deployments -n production

# Can I delete nodes? (cluster-scoped)
kubectl auth can-i delete nodes

# Check as another user (requires admin)
kubectl auth can-i list pods --as alice -n staging

# Check as a ServiceAccount
kubectl auth can-i list secrets \
  --as system:serviceaccount:production:ci-bot \
  -n production

# List ALL actions the current user can perform in a namespace
kubectl auth can-i --list -n production

# List ALL actions a ServiceAccount can perform
kubectl auth can-i --list \
  --as system:serviceaccount:production:ci-bot \
  -n production
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Giving people access

RBAC only decides what a name may do. Something else has to prove that a request comes from `alice`: the **authenticator**. The admin kubeconfig k3s writes to `/etc/rancher/k3s/k3s.yaml` is a `cluster-admin` client certificate. Never hand it out: everyone who has a copy is the same all-powerful user, and you cannot take it back from one of them.

| Method | Use it for | Revoking one person |
|---|---|---|
| Client certificate (CSR API) | Small teams, break-glass access, no IdP available | Not possible: delete their bindings and let the cert expire |
| OIDC (your IdP) | Teams with an identity provider (Keycloak, Entra ID, Google, Dex) | Disable the account in the IdP; its current token lasts until it expires (usually minutes) |
| ServiceAccount token | CI jobs, scripts, other automation | Delete the ServiceAccount, or wait for the token to expire |

### Client certificates through the CSR API

The `kubernetes.io/kube-apiserver-client` signer in the controller manager signs client certificates with the cluster's client CA. On k3s that CA is `/var/lib/rancher/k3s/server/tls/client-ca.crt`, with its key `client-ca.key` next to it. Whoever holds that key can mint a certificate for any user or group, `system:masters` included, so it never leaves the server nodes. Through the CSR API you never touch it: you submit a request, an admin approves it, and the controller manager signs it.

The block below runs on the server node as your admin user. It creates a key and a request for `alice` in the group `dev-team`, gets it signed for 24 hours, builds a kubeconfig for alice and tests it in a throwaway `access-demo` namespace. The files go to `~/access-demo`.

```bash
mkdir -p ~/access-demo && cd ~/access-demo

# 1. alice's key and certificate request: CN = username, O = group (one O per group).
#    In real use alice runs this on her own machine and sends you only alice.csr,
#    so her private key never leaves it.
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -keyout alice.key -out alice.csr -subj "/CN=alice/O=dev-team"
chmod 600 alice.key

# 2. Submit it. expirationSeconds asks for a 24 h certificate (minimum 600;
#    the signer caps it at its own maximum, 1 year by default).
kubectl delete csr alice-access-demo --ignore-not-found
cat > alice-csr.yaml <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: alice-access-demo
spec:
  request: $(base64 -w0 < alice.csr)
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages: ["client auth"]
EOF
kubectl apply -f alice-csr.yaml

# 3. Check what you are about to sign, then approve it. Never approve a request
#    whose subject contains O=system:masters: that group bypasses RBAC.
kubectl get csr alice-access-demo -o jsonpath='{.spec.request}' | base64 -d \
  | openssl req -noout -subject
kubectl certificate approve alice-access-demo

# 4. Wait (up to 60 s) for the signed certificate and save it
for i in $(seq 30); do
  [ -n "$(kubectl get csr alice-access-demo -o jsonpath='{.status.certificate}')" ] && break
  sleep 2
done
kubectl get csr alice-access-demo -o jsonpath='{.status.certificate}' | base64 -d > alice.crt
openssl x509 -in alice.crt -noout -subject -enddate

# 5. Build alice's kubeconfig. The cluster CA and the server URL come from your
#    admin kubeconfig. k3s.yaml points at https://127.0.0.1:6443: before you hand
#    the file to someone, set SERVER to an address or name that is in the API
#    server certificate (the node IP, or a tls-san name).
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl config view --raw --minify \
  -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > cluster-ca.crt
KCFG=~/access-demo/alice.kubeconfig
rm -f "$KCFG"
kubectl --kubeconfig "$KCFG" config set-cluster k3s --server "$SERVER" \
  --certificate-authority cluster-ca.crt --embed-certs=true
kubectl --kubeconfig "$KCFG" config set-credentials alice \
  --client-certificate alice.crt --client-key alice.key --embed-certs=true
kubectl --kubeconfig "$KCFG" config set-context alice@k3s \
  --cluster k3s --user alice --namespace access-demo
kubectl --kubeconfig "$KCFG" config use-context alice@k3s
chmod 600 "$KCFG"

# 6. Who does the API server think alice is?  -> alice, groups dev-team, system:authenticated
kubectl --kubeconfig "$KCFG" auth whoami

# 7. Authenticated is not authorized: no binding yet               -> no
kubectl create namespace access-demo --dry-run=client -o yaml | kubectl apply -f -
kubectl --kubeconfig "$KCFG" auth can-i list pods

# 8. Bind the built-in view ClusterRole to the USER alice in access-demo
kubectl create rolebinding alice-view -n access-demo \
  --clusterrole=view --user=alice --dry-run=client -o yaml | kubectl apply -f -
kubectl --kubeconfig "$KCFG" auth can-i list pods                  # -> yes
kubectl --kubeconfig "$KCFG" auth can-i create deployments         # -> no
kubectl --kubeconfig "$KCFG" auth can-i list pods -n default       # -> no

# 9. Remove access: delete the binding. The certificate stays valid, but it
#    now grants nothing.                                             -> no
kubectl delete rolebinding alice-view -n access-demo
kubectl --kubeconfig "$KCFG" auth can-i list pods
```

> **Client certificates cannot be revoked.** Kubernetes has no revocation list: a signed certificate is accepted until it expires. The only way to invalidate *all* of them early is to rotate the client CA (`k3s certificate rotate-ca`), which also replaces every component's certificate and means a planned, cluster-wide change. So:
> - **Keep them short-lived** (`expirationSeconds` of hours or days, not the 1-year default) and re-issue them when they run out.
> - **Removing someone = deleting their bindings.** That works for bindings to the *user* (`--user=alice`).
> - **Be careful with group bindings.** The `O=dev-team` in alice's certificate stays there until it expires. If you bind `dev-team` to a role and alice leaves the team, there is nothing to delete that affects only her: you can remove the group binding for everyone, or wait for her certificate to expire. Bind certificate users by name, and use groups from an IdP (OIDC) where membership changes take effect at the next login.

Clean up:

```bash
kubectl delete namespace access-demo --ignore-not-found
kubectl delete csr alice-access-demo --ignore-not-found
cd ~ && rm -rf ~/access-demo
```

### OIDC single sign-on

For more than a handful of people, let your identity provider authenticate them. The user logs in through the browser, the IdP issues a short-lived signed ID token (a JWT), `kubectl` sends it as a bearer token, and the API server checks its signature against the IdP's published keys. The username and groups come from claims in the token, so leaving the company or a team is handled in the IdP, not in the cluster.

**Explanation only:** this needs an IdP with a client registered for the cluster (for example Keycloak or Dex), which the course does not install. The issuer must serve HTTPS with a certificate the API server trusts.

Kubernetes has two ways to configure this. Since Kubernetes 1.34 the **structured authentication configuration** file is GA, and it is the one to use: it supports several issuers, CEL validation rules, and the API server reloads it when the file changes, with no restart. The older `--oidc-issuer-url`, `--oidc-client-id`, `--oidc-username-claim`, `--oidc-groups-claim`, `--oidc-username-prefix` and `--oidc-groups-prefix` flags still work for a single issuer, but you cannot combine the two: with both set, the API server exits at startup.

The authentication config file on every server node, for example `/etc/rancher/k3s/authentication-config.yaml`:

```yaml
apiVersion: apiserver.config.k8s.io/v1
kind: AuthenticationConfiguration
jwt:
  - issuer:
      url: https://idp.example.com/realms/k3s   # must match the token's "iss" exactly
      audiences:
        - k3s-cluster                           # the client ID registered in the IdP
      # certificateAuthority: |                 # only if the IdP uses a private CA
      #   -----BEGIN CERTIFICATE-----
    claimMappings:
      username:
        claim: email
        prefix: "oidc:"     # users become oidc:alice@example.com
      groups:
        claim: groups
        prefix: "oidc:"     # groups become oidc:platform-team
```

The prefixes keep IdP identities apart from certificate users and built-in names: an IdP group called `system:masters` becomes the harmless `oidc:system:masters`. With `claim: email` the API server also rejects tokens whose `email_verified` claim is `false`.

Point the k3s API server at it with a drop-in, as other lessons do (`+` appends to any `kube-apiserver-arg` list you already have), then restart k3s on each server node:

```yaml
# /etc/rancher/k3s/config.yaml.d/50-oidc.yaml
kube-apiserver-arg+:
  - "authentication-config=/etc/rancher/k3s/authentication-config.yaml"
```

Grant access to IdP groups, never to individual IdP users, so that access follows group membership:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: oidc-platform-team-view
subjects:
  - kind: Group
    name: "oidc:platform-team"       # prefix + the IdP group name
    apiGroup: rbac.authorization.k8s.io
roleRef:
  kind: ClusterRole
  name: view
  apiGroup: rbac.authorization.k8s.io
```

On the client side, `kubectl` gets the token through a credential plugin. The common one is [kubelogin](https://github.com/int128/kubelogin) (`kubectl oidc-login`): it opens the browser for the login, caches the token and refreshes it. The user's kubeconfig then has no secret in it at all:

```yaml
users:
  - name: oidc
    user:
      exec:
        apiVersion: client.authentication.k8s.io/v1
        command: kubectl
        args:
          - oidc-login
          - get-token
          - --oidc-issuer-url=https://idp.example.com/realms/k3s
          - --oidc-client-id=k3s-cluster
        interactiveMode: IfAvailable
```

### ServiceAccount tokens for automation

Automation should not use a person's identity. Give each job its own ServiceAccount, bind only what it needs (see [CI/CD Deployer](#cicd-deployer)), and give it a **short-lived token** from the TokenRequest API:

```bash
# Demo SA in the access-demo namespace
kubectl create namespace access-demo --dry-run=client -o yaml | kubectl apply -f -
kubectl create serviceaccount ci-bot -n access-demo --dry-run=client -o yaml | kubectl apply -f -

# A token valid for 1 hour (the API server may shorten long durations)
TOKEN=$(kubectl create token ci-bot -n access-demo --duration=1h)

# Use it without your admin kubeconfig: that one holds a client certificate,
# which the API server would check first, so you would still be admin.
# -> system:serviceaccount:access-demo:ci-bot
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
CA_FILE=$(mktemp)
kubectl config view --raw --minify \
  -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$CA_FILE"
kubectl --kubeconfig /dev/null --server "$SERVER" --certificate-authority "$CA_FILE" \
  --token "$TOKEN" auth whoami

# Clean up
rm -f "$CA_FILE"; unset TOKEN CA_FILE
kubectl delete namespace access-demo
```

Avoid the old pattern of a `kubernetes.io/service-account-token` Secret. Kubernetes stopped creating them automatically in 1.24, but you can still create one by hand, and that token **never expires**: anyone who copies it from a CI variable or a backup keeps access until someone deletes the Secret. Tokens from `kubectl create token` expire on their own. Pods need neither: the kubelet mounts a short-lived, auto-rotated token for the pod's ServiceAccount. For CI that runs outside the cluster, request a fresh token per pipeline run, or use your CI system's OIDC workload identity with the structured authentication configuration above.

Neither kind can be revoked one by one. To cut off a ServiceAccount immediately, delete its RoleBindings, or delete and recreate the ServiceAccount: that invalidates every token issued for it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Auditing Permissions

Beyond `can-i`, several tools help you audit the full permission surface of your cluster.

**Explanation only:** the plugins below install through [krew](https://krew.sigs.k8s.io/), the kubectl plugin manager, which the course does not install. The examples also use a `production` namespace and a `ci-bot` ServiceAccount from your own cluster.

### rakkess — access matrix

```text
# Install
kubectl krew install access-matrix

# Show what YOU can do across all namespaces
kubectl access-matrix

# Show what a ServiceAccount can do
kubectl access-matrix \
  --as system:serviceaccount:production:ci-bot \
  -n production
```

### rbac-lookup

```text
# Install
kubectl krew install rbac-lookup

# Find all bindings for a subject
kubectl rbac-lookup alice
kubectl rbac-lookup system:serviceaccount:production:ci-bot

# Show only ServiceAccount subjects (-k filters by subject kind, not resource)
kubectl rbac-lookup -k serviceaccount

# Find who can read secrets: rbac-lookup cannot search by resource,
# so use the who-can plugin (kubectl krew install who-can)
kubectl who-can get secrets -n production
```

### kubectl get rolebindings / clusterrolebindings

```bash
# Find all RoleBindings in a namespace
kubectl get rolebindings -n production -o wide

# Find all ClusterRoleBindings
kubectl get clusterrolebindings -o wide

# Find bindings that reference cluster-admin (needs jq)
sudo dnf install -y jq
kubectl get clusterrolebindings -o json | \
  jq '.items[] | select(.roleRef.name=="cluster-admin") | .metadata.name'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Least-Privilege Patterns

```mermaid
flowchart TD
    START([Design an access policy]) --> Q1{"Does the subject need cluster-wide access?"}
    Q1 -->|No| Q2{"Does it need write access?"}
    Q1 -->|Yes| Q3{"To non-namespaced resources only?"}
    Q2 -->|No| USE_VIEW["Use built-in ClusterRole: view bound with RoleBinding"]
    Q2 -->|Yes| Q4{"Full namespace control?"}
    Q4 -->|Yes| USE_ADMIN["Use built-in ClusterRole: admin bound with RoleBinding"]
    Q4 -->|No| CUSTOM[Write a custom ClusterRole with minimal verbs]
    Q3 -->|Yes| CRB_NODE["ClusterRoleBinding to custom ClusterRole for nodes/PVs only"]
    Q3 -->|No| DANGER["⚠ Review carefully — cluster-admin is almost never appropriate"]
    CUSTOM --> BIND[RoleBinding in target namespace]
```

**Checklist for any new RBAC policy:**

- [ ] Does the subject really need `delete` and `deletecollection`? Usually not.
- [ ] Does it need access to `secrets`? Grant only if explicitly required.
- [ ] Is `*` (wildcard) used on resources or verbs? Replace with explicit lists.
- [ ] Is the binding cluster-wide when namespace-scoped would suffice?
- [ ] Has `automountServiceAccountToken: false` been set for pods that don't call the API?
- [ ] Are permissions verified with `kubectl auth can-i --list`?
- [ ] Is the ServiceAccount named descriptively (not `default`)?

### Wildcard anti-patterns to avoid

```yaml
# AVOID — gives access to every verb on every resource
rules:
  - apiGroups: ["*"]
    resources: ["*"]
    verbs: ["*"]

# AVOID — secrets contain credentials; be explicit
rules:
  - apiGroups: [""]
    resources: ["*"]    # this includes secrets
    verbs: ["get", "list"]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

Apply the RBAC demo manifests and verify permissions. Each `kubectl auth can-i` check prints `yes` or `no`; the expected answer is in the comment above it.

```bash
# Apply all RBAC resources
kubectl apply -f labs/rbac-role.yaml

SA=system:serviceaccount:rbac-demo:ci-deployer

# ci-deployer CAN manage deployments                      -> yes
kubectl auth can-i create deployments --as "$SA" -n rbac-demo

# ci-deployer CANNOT delete them (no delete verb)          -> no
kubectl auth can-i delete deployments --as "$SA" -n rbac-demo

# ci-deployer has no DIRECT access to Secrets via the API  -> no
kubectl auth can-i get secrets --as "$SA" -n rbac-demo

# ci-deployer cannot create bare Pods either               -> no
kubectl auth can-i create pods --as "$SA" -n rbac-demo

# ...and has no rights outside rbac-demo                   -> no
kubectl auth can-i create deployments --as "$SA" -n default

# The developers group can read pods                       -> yes
kubectl auth can-i list pods --as alice --as-group developers -n rbac-demo

# ...but not Secrets, and cannot change anything           -> no, no
kubectl auth can-i get secrets --as alice --as-group developers -n rbac-demo
kubectl auth can-i patch deployments --as alice --as-group developers -n rbac-demo

# The cluster-reader can list nodes but not Secrets        -> yes, no
kubectl auth can-i list nodes --as cluster-reader-user
kubectl auth can-i list secrets --as cluster-reader-user -A

# List all permissions for the ci-deployer
kubectl auth can-i --list --as "$SA" -n rbac-demo
```

> **What "no access to Secrets" really means.** RBAC controls API calls, not what a workload does once it runs. `ci-deployer` may create Deployments, and the Deployment controller creates their Pods with the controller's own rights. So `ci-deployer` can deploy a Pod that mounts any Secret in `rbac-demo` (as a volume or `envFrom`), or that runs as any ServiceAccount in the namespace, and print the values to its log. "Create workloads in a namespace" is effectively "read every Secret in that namespace". In practice:
> - Keep only the Secrets that the deployed app itself needs in the namespace the CI identity can deploy to.
> - If a deployer must not reach certain Secrets, put them in another namespace, or add an admission policy (Kyverno or ValidatingAdmissionPolicy) that limits which Secrets and ServiceAccounts Pods may reference.

Clean up when you are done:

```bash
kubectl delete namespace rbac-demo
kubectl delete clusterrole cluster-reader
kubectl delete clusterrolebinding cluster-reader-binding
```

See [`labs/rbac-role.yaml`](labs/rbac-role.yaml) for the full manifest.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes — RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Kubernetes — Authorization Overview](https://kubernetes.io/docs/reference/access-authn-authz/authorization/)
- [Kubernetes — Authenticating (X.509, OIDC, structured authentication configuration)](https://kubernetes.io/docs/reference/access-authn-authz/authentication/)
- [Kubernetes — Issue a certificate for an API client with a CSR](https://kubernetes.io/docs/tasks/tls/certificate-issue-client-csr/)
- [k3s — certificate management](https://docs.k3s.io/cli/certificate)
- [Security Cheatsheet](../cheatsheets/security-cheatsheet.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

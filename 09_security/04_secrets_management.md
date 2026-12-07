# Secrets Management
> Module 09 · Lesson 04 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Kubernetes Secrets Basics](#kubernetes-secrets-basics)
- [Base64 Encoding is Not Encryption](#base64-encoding-is-not-encryption)
- [Secret Types](#secret-types)
- [Consuming Secrets](#consuming-secrets)
  - [As Environment Variables](#as-environment-variables)
  - [As Volume Mounts](#as-volume-mounts)
- [Encrypting Secrets at Rest in k3s](#encrypting-secrets-at-rest-in-k3s)
  - [Enable encryption in k3s (built-in, recommended)](#enable-encryption-in-k3s-built-in-recommended)
  - [Hand-rolled alternative: `encryption-provider-config`](#hand-rolled-alternative-encryption-provider-config)
- [Sealed Secrets — Bitnami](#sealed-secrets--bitnami)
  - [Installing the controller](#installing-the-controller)
  - [Installing kubeseal CLI](#installing-kubeseal-cli)
  - [Sealing a secret](#sealing-a-secret)
  - [Backing up the sealing key](#backing-up-the-sealing-key)
- [External Secrets Operator](#external-secrets-operator)
  - [Quick example with Vault](#quick-example-with-vault)
- [Best Practices](#best-practices)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Secrets management is one of the most commonly mishandled areas in Kubernetes. The built-in `Secret` object is a starting point, not a solution — by default Secrets are stored base64-encoded (not encrypted) in etcd. This lesson covers the full spectrum: from understanding the baseline behaviour to production-grade solutions using encryption at rest and external secret stores.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Kubernetes Secrets Basics

A `Secret` is a Kubernetes object for holding small amounts of sensitive data: passwords, tokens, TLS certificates, SSH keys.

```mermaid
flowchart LR
    subgraph "Secret Lifecycle"
        CREATE["kubectl create secret<br/>or apply YAML"]
        ETCD[("etcd<br/>(base64 or AES-256)")]
        POD["Pod"]
        KUBELET["kubelet<br/>image pull"]

        CREATE --> ETCD
        ETCD -->|"mounted as volume"| POD
        ETCD -->|"env var injection"| POD
        ETCD -->|"imagePullSecret"| KUBELET
    end
```

Creating a generic Secret imperatively:

```bash
# From literal values (dry-run + apply: safe to run again)
kubectl create secret generic db-credentials \
  --from-literal=username=admin \
  --from-literal=password='S3cur3P@ss!' \
  --dry-run=client -o yaml | kubectl apply -f -

# From files (shown commented out: needs your own server.crt and server.key)
# kubectl create secret generic tls-config \
#   --from-file=tls.crt=./server.crt \
#   --from-file=tls.key=./server.key

# From an env file (shown commented out: needs your own .env.prod)
# kubectl create secret generic app-config \
#   --from-env-file=.env.prod

# Inspect (decoded for readability)
kubectl get secret db-credentials -o jsonpath='{.data.password}' | base64 -d
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Base64 Encoding is Not Encryption

This is the most important fact about Kubernetes Secrets: the `.data` field is **base64-encoded**, not encrypted. Anyone with `kubectl get secret` permission can read the plaintext value instantly.

```bash
# This is ALL it takes to read a secret
echo "UzNjdXIzUEBzcyE=" | base64 -d
# Output: S3cur3P@ss!
```

```mermaid
flowchart TD
    SECRET["Secret YAML<br/>data: password: UzNjdXIzUEBzcyE="]
    DECODE["base64 -d → S3cur3P@ss!"]
    NOTE["Anyone who can run<br/>kubectl get secret<br/>has the plaintext value"]

    SECRET --> DECODE --> NOTE
    style NOTE fill:#ff6b6b,color:#fff
```

The real risks:

| Risk | Scenario |
|---|---|
| **etcd access** | If etcd is not encrypted at rest, reading the etcd data file gives all secrets in plaintext |
| **RBAC misconfiguration** | `list secrets` on a namespace exposes every secret there |
| **Git history** | Committing a Secret YAML to Git permanently exposes it — even after deletion |
| **kubectl get secret -o yaml** | One command returns the full base64-encoded secret |
| **Backup exposure** | etcd backups contain all secrets; protect them accordingly |

**Mitigations covered in this lesson:**
1. Encrypt Secrets at rest in etcd (reduces etcd-access risk)
2. Use Sealed Secrets (safe to commit to Git)
3. Use External Secrets (never stored in Kubernetes at all)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Secret Types

Kubernetes has several built-in Secret types:

| Type | Usage |
|---|---|
| `Opaque` | Default — arbitrary key/value data |
| `kubernetes.io/service-account-token` | ServiceAccount tokens (auto-created) |
| `kubernetes.io/dockerconfigjson` | Docker registry authentication |
| `kubernetes.io/tls` | TLS certificates (must have `tls.crt` and `tls.key`) |
| `kubernetes.io/ssh-auth` | SSH credentials (must have `ssh-privatekey`) |
| `kubernetes.io/basic-auth` | Basic authentication (must have `username` and `password`) |
| `bootstrap.kubernetes.io/token` | Node bootstrap tokens |

```yaml
# TLS Secret (used by Ingress for HTTPS)
apiVersion: v1
kind: Secret
metadata:
  name: my-tls-cert
  namespace: my-app
type: kubernetes.io/tls
data:
  tls.crt: <base64-encoded-certificate>
  tls.key: <base64-encoded-private-key>
```

```yaml
# Docker registry Secret
apiVersion: v1
kind: Secret
metadata:
  name: registry-credentials
  namespace: my-app
type: kubernetes.io/dockerconfigjson
data:
  .dockerconfigjson: <base64-encoded-docker-config>
```

```bash
# Create a registry pull secret imperatively (preferred for credentials).
# Example values, in the default namespace; the Lab cleanup deletes it
kubectl create secret docker-registry registry-credentials \
  --docker-server=registry.example.com \
  --docker-username=my-user \
  --docker-password='my-password' \
  --docker-email=me@example.com \
  --dry-run=client -o yaml | kubectl apply -f -
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Consuming Secrets

### As Environment Variables

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
spec:
  template:
    spec:
      containers:
        - name: app
          image: myapp:1.0.0
          env:
            # Inject a single key from a Secret
            - name: DB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: password
                  optional: false   # fail if secret/key is missing
            # Inject all keys from a Secret as env vars
          envFrom:
            - secretRef:
                name: app-config
                optional: false
```

**Drawbacks of environment variables:**
- The pod spec names the Secret and key they come from, so anyone with pod-read access learns where to look; env vars set from literals appear in `kubectl describe pod` in plain text
- Can be leaked via `/proc/<pid>/environ`, crash dumps, logging frameworks that print all env vars
- Cannot be rotated without restarting the pod

### As Volume Mounts

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
spec:
  template:
    spec:
      containers:
        - name: app
          image: myapp:1.0.0
          volumeMounts:
            - name: db-secret
              mountPath: /etc/secrets/db
              readOnly: true
      volumes:
        - name: db-secret
          secret:
            secretName: db-credentials
            defaultMode: 0400    # owner read-only; the files are owned by root, so a
                                 # non-root pod needs fsGroup + 0440 instead (see the lab)
            items:               # optional: mount specific keys only
              - key: password
                path: db-password  # file will be at /etc/secrets/db/db-password
```

**Advantages of volume mounts:**
- Files are updated automatically when the Secret changes (within ~1 minute — eventual consistency)
- Less likely to be inadvertently logged
- Can set strict file permissions (`defaultMode: 0400`)
- `kubectl describe pod` shows only the volume and Secret name, never the value

```mermaid
flowchart LR
    S["Secret db-credentials"]
    V["Volume<br/>/etc/secrets/db/"]
    F1["/etc/secrets/db/db-password<br/>(only the key listed in items)"]
    APP["Container Process"]

    S --> V
    V --> F1
    APP -->|"reads"| F1
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Encrypting Secrets at Rest in k3s

k3s uses SQLite (single-node default), embedded etcd (HA) or an external datastore as its backing store. Secrets can be encrypted at rest using the Kubernetes `EncryptionConfiguration` feature, which k3s wraps in a single `secrets-encryption: true` setting.

```mermaid
sequenceDiagram
    participant K as "kubectl apply"
    participant API as "kube-apiserver"
    participant ENC as "Encryption Provider<br/>(AES-CBC key1)"
    participant DB as "etcd / SQLite"

    K->>API: "Create Secret (plaintext)"
    API->>ENC: "Encrypt with key1"
    ENC-->>API: "Ciphertext"
    API->>DB: "Store ciphertext"
    Note over DB: "Raw DB contains only<br/>encrypted bytes"

    K->>API: "Get Secret"
    API->>DB: "Fetch ciphertext"
    DB-->>API: "Ciphertext"
    API->>ENC: "Decrypt with key1"
    ENC-->>API: "Plaintext"
    API-->>K: "Secret value"
```

### Enable encryption in k3s (built-in, recommended)

k3s has first-class support for secrets encryption at rest. It generates the AES-CBC key and the `EncryptionConfiguration` for you, stores them under `/var/lib/rancher/k3s/server/cred/`, and gives you a CLI for status and key rotation. This is the preferred approach: no hand-written config file and no extra API server flags.

`k3s` lives in `/usr/local/bin`, which is not in sudo's `secure_path` on Rocky/RHEL, so the commands use the full path (see [Module 02](../02_installation/01_single_node_quickstart.md)).

There are two procedures. **Choose ONE**, depending on whether the server has already started without encryption.

**Existing cluster (choose ONE): this is your case if you followed the course so far.** Adding the flag and restarting is not enough: Secrets that are already stored would stay in plain text. The k3s procedure "Enable Secrets Encryption on an Existing Cluster" needs k3s v1.33.10+, v1.34.6+ or v1.35.3+. Run it on the server node:

```bash
# 1. Should say "Encryption Status: Disabled, no configuration file found"
sudo /usr/local/bin/k3s secrets-encrypt status

# 2. Prepare encryption, add the flag as a config drop-in, restart
sudo /usr/local/bin/k3s secrets-encrypt enable
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'secrets-encryption: true' | sudo tee /etc/rancher/k3s/config.yaml.d/50-secrets-encryption.yaml
sudo systemctl restart k3s

# 3. Rotate keys, which re-encrypts every existing Secret, then restart again
sudo /usr/local/bin/k3s secrets-encrypt status
sudo /usr/local/bin/k3s secrets-encrypt rotate-keys
sudo systemctl restart k3s

# 4. Wait for "Encryption Status: Enabled" and "Current Rotation Stage: reencrypt_finished"
#    (k3s re-encrypts about 5 Secrets per second)
sudo /usr/local/bin/k3s secrets-encrypt status
```

**New server (choose ONE): only before the server's first start.** Write the drop-in before you install or first start k3s:

```bash
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'secrets-encryption: true' | sudo tee /etc/rancher/k3s/config.yaml.d/50-secrets-encryption.yaml
# ...then install/start k3s, and check:
sudo /usr/local/bin/k3s secrets-encrypt status
```

Expected output (abbreviated):

```text
Encryption Status: Enabled
Current Rotation Stage: start
Server Encryption Hashes: All hashes match

Active  Key Type  Name
------  --------  ----
 *      AES-CBC   aescbckey
```

> **Back up the key.** From now on the Secrets in the datastore can only be read with the key in `/var/lib/rancher/k3s/server/cred/`. A datastore backup without it can't be restored on a new node, and after a key rotation an older backup needs the older key. The backup steps in [Module 13, Lesson 01](../13_backup_and_dr/01_etcd_snapshots.md#sqlite-backup-for-single-node-clusters) copy this directory; take a fresh copy after every rotation.

Later, to rotate the key (not needed right after enabling it above):

```bash
# Rotate the encryption key (k3s handles the staged rotation and re-encryption),
# then restart k3s
sudo /usr/local/bin/k3s secrets-encrypt rotate-keys
sudo systemctl restart k3s

# Wait until the stage returns to "reencrypt_finished"
sudo /usr/local/bin/k3s secrets-encrypt status
```

On a multi-server (HA) cluster, rotation must be coordinated across all servers; follow the staged `prepare`, `rotate` and `reencrypt` subcommands described in the k3s docs, or use `rotate-keys` and restart the servers in turn. `k3s secrets-encrypt disable` turns encryption off again.

### Hand-rolled alternative: `encryption-provider-config`

The raw Kubernetes flag still exists, and is useful if you need a provider k3s does not manage (for example `kms`). For `aescbc` or `secretbox`, prefer the built-in option above: k3s supports both through `secrets-encryption-provider`. Do not combine the two.

> **Explanation only: don't run this block if you used the built-in option above.** It writes a second, separate encryption config with a new key. Adding it on top of `secrets-encryption: true` gives the API server two competing encryption setups, and Secrets that were encrypted with one key may become unreadable. Try it only on a throwaway cluster that never had `secrets-encryption` turned on. The block is shown as text so that pasting the lesson in order can't run it.

```text
# Create the encryption configuration file
sudo mkdir -p /etc/k3s
sudo tee /etc/k3s/encryption-config.yaml <<EOF
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources:
      - secrets
    providers:
      - aescbc:              # AES-CBC with PKCS#7 padding
          keys:
            - name: key1
              secret: $(head -c 32 /dev/urandom | base64)
      - identity: {}         # Fallback: read unencrypted secrets (for migration)
EOF

# Restrict file permissions
sudo chmod 600 /etc/k3s/encryption-config.yaml

# Add it as a config drop-in, then restart k3s. The "+" appends to any
# kube-apiserver-arg list already in config.yaml instead of replacing it.
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/60-encryption-config.yaml <<EOF
kube-apiserver-arg+:
  - "encryption-provider-config=/etc/k3s/encryption-config.yaml"
EOF
sudo systemctl restart k3s

# Re-encrypt all existing secrets
kubectl get secrets --all-namespaces -o json | \
  kubectl replace -f -
```

> **Key rotation (hand-rolled config only):** To rotate the encryption key, add the new key at the **top** of the keys list, restart k3s, then re-encrypt all secrets. Only after re-encryption is complete should the old key be removed.

```yaml
# During key rotation — new key is active (first), old key can still decrypt
providers:
  - aescbc:
      keys:
        - name: key2          # new key — used for new writes
          secret: <new-key>
        - name: key1          # old key — used to read existing data
          secret: <old-key>
  - identity: {}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Sealed Secrets — Bitnami

> **Bitnami note:** Sealed Secrets lives in the `bitnami-labs` GitHub organisation (VMware/Broadcom) and is still maintained; its Helm chart is now published as a GitHub release asset (the old `bitnami-labs.github.io/sealed-secrets` Helm repo is gone). This is separate from the Bitnami application catalog, which moved its free versioned images to `docker.io/bitnamilegacy` (no updates) and its charts behind "Bitnami Secure Images" in 2025. Do not use `charts.bitnami.com` for new work.

Sealed Secrets solve the GitOps problem: how do you store Secret manifests in Git safely? A `SealedSecret` is encrypted with a cluster-public key and can only be decrypted by the Sealed Secrets controller running in your cluster.

```mermaid
flowchart LR
    subgraph "Developer Workstation"
        RAW["plaintext Secret YAML<br/>(NEVER commit to Git)"]
        KUBESEAL["kubeseal CLI<br/>+ cluster public key"]
        SEALED["SealedSecret YAML<br/>Safe to commit to Git"]
        RAW --> KUBESEAL --> SEALED
    end

    subgraph "Git Repository"
        GITSEALED["SealedSecret in Git<br/>(encrypted ciphertext)"]
        SEALED --> GITSEALED
    end

    subgraph "Kubernetes Cluster"
        CONTROLLER["sealed-secrets-controller<br/>(holds private key)"]
        DECRYPTED["Regular Secret<br/>(auto-created by controller)"]
        GITSEALED -->|"kubectl apply"| CONTROLLER
        CONTROLLER -->|"decrypts and creates"| DECRYPTED
    end
```

### Installing the controller

The old Helm repo (`bitnami-labs.github.io/sealed-secrets`) is gone, so install the chart straight from its GitHub release; the URL pins chart 2.22.0 (controller v0.41.2):

```bash
# Install via Helm (upgrade --install: safe to run again)
helm upgrade --install sealed-secrets \
  https://github.com/bitnami-labs/sealed-secrets/releases/download/helm-v2.22.0/sealed-secrets-2.22.0.tgz \
  --namespace kube-system \
  --set fullnameOverride=sealed-secrets-controller \
  --wait --timeout 180s

# Verify
kubectl get pods -n kube-system -l app.kubernetes.io/name=sealed-secrets
```

### Installing kubeseal CLI

```bash
# Linux (amd64): release tarball, pinned and checked against the release
# checksums (newer releases: https://github.com/bitnami-labs/sealed-secrets/releases)
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.41.2/kubeseal-0.41.2-linux-amd64.tar.gz &&
  curl -fsSLO https://github.com/bitnami-labs/sealed-secrets/releases/download/v0.41.2/sealed-secrets_0.41.2_checksums.txt &&
  grep ' kubeseal-0.41.2-linux-amd64.tar.gz$' sealed-secrets_0.41.2_checksums.txt | sha256sum -c - &&
  tar xzf kubeseal-0.41.2-linux-amd64.tar.gz kubeseal &&
  sudo install -m 755 kubeseal /usr/local/bin/kubeseal )
kubeseal --version
```

### Sealing a secret

```bash
# Option A: seal from a kubectl-generated secret (never save the plain YAML)
kubectl create secret generic db-credentials \
  --from-literal=password='S3cur3P@ss!' \
  --dry-run=client -o yaml | \
  kubeseal \
    --controller-namespace kube-system \
    --controller-name sealed-secrets-controller \
    --format yaml > sealed-db-credentials.yaml

# Option B: seal from an existing file (shown commented out: needs your own
# plain-secret.yaml, which must never be committed)
# kubeseal --format yaml < plain-secret.yaml > sealed-secret.yaml

(
[ -s sealed-db-credentials.yaml ] || { echo "kubeseal wrote nothing (is the controller running?): db-credentials kept"; exit 1; }
# The plain db-credentials Secret from the start of this lesson is in the way:
# the controller never overwrites a Secret it does not own, so delete it first
kubectl delete secret db-credentials --ignore-not-found

# Apply to the cluster
kubectl apply -f sealed-db-credentials.yaml

# The controller automatically creates the plain Secret
kubectl wait --for=create secret/db-credentials --timeout=60s
kubectl get secret db-credentials
)
```

See [`labs/sealed-secret-example.yaml`](labs/sealed-secret-example.yaml) for a complete annotated example.

### Backing up the sealing key

The controller's private key is the only thing that can decrypt your SealedSecrets. If the cluster is rebuilt without it, every SealedSecret in Git is useless and must be re-created from the original values. Back it up right after installing the controller, and again after each key renewal (every 30 days by default).

The backup **is the plain private key**. Never write it into a git checkout (a later `git add .` would publish it). The block writes it to `~/k3s-backups/` with owner-only permissions; copy it from there into a password manager or another encrypted store off the node, then delete the local copy.

```bash
mkdir -p -m 700 ~/k3s-backups
BACKUP_FILE=~/k3s-backups/sealed-secrets-keys-$(date -u +%Y%m%d-%H%M%S).yaml
(umask 077; kubectl get secret -n kube-system \
  -l sealedsecrets.bitnami.com/sealed-secrets-key \
  -o yaml > "$BACKUP_FILE")
grep -c 'tls.key' "$BACKUP_FILE"    # number of keys saved; must be 1 or more
ls -l "$BACKUP_FILE"
```

To restore on a rebuilt cluster, apply the file **before** installing the controller (or restart the controller afterwards with `kubectl -n kube-system rollout restart deploy/sealed-secrets-controller`), so it picks up the old keys:

```bash
BACKUP_FILE=$(ls -t ~/k3s-backups/sealed-secrets-keys-*.yaml | head -1)
kubectl apply -f "$BACKUP_FILE"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## External Secrets Operator

For production environments with an existing secret store (HashiCorp Vault, AWS Secrets Manager, Azure Key Vault, GCP Secret Manager), the External Secrets Operator (ESO) synchronises secrets from the external store into Kubernetes `Secret` objects automatically.

```mermaid
flowchart LR
    subgraph "External Store"
        VAULT["HashiCorp Vault<br/>AWS Secrets Manager<br/>Azure Key Vault<br/>GCP Secret Manager<br/>1Password..."]
    end

    subgraph "Kubernetes"
        ESO["External Secrets Operator"]
        ES["ExternalSecret CR<br/>(defines what to fetch)"]
        SS["SecretStore CR<br/>(defines how to connect)"]
        SECRET["Secret<br/>(auto-synced)"]

        ES --> ESO
        SS --> ESO
        ESO --> SECRET
    end

    VAULT -->|"periodic sync"| ESO
```

### Quick example with Vault

ESO is optional here: the example needs a real Vault, and the course node has no spare memory for it. The block only runs if you set `INSTALL_ESO=yes`.

```bash
( INSTALL_ESO=REPLACE_ME   # set to yes to install ESO (needs Helm, Module 08)
[ "$INSTALL_ESO" = yes ] || { echo "Skipped: set INSTALL_ESO=yes"; exit 0; }
helm repo add external-secrets https://charts.external-secrets.io --force-update
helm upgrade --install external-secrets external-secrets/external-secrets \
  --version 2.15.0 \
  --namespace external-secrets \
  --create-namespace \
  --wait --timeout 300s
)
```

To remove it again: `helm uninstall external-secrets -n external-secrets --ignore-not-found; kubectl delete namespace external-secrets --ignore-not-found`.

```yaml
# SecretStore — how to authenticate to Vault
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault-backend
  namespace: my-app
spec:
  provider:
    vault:
      server: "https://vault.example.com"
      path: "secret"
      version: "v2"
      auth:
        kubernetes:
          mountPath: "kubernetes"
          role: "my-app-role"
---
# ExternalSecret — what to sync
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-credentials
  namespace: my-app
spec:
  refreshInterval: 1h             # re-sync every hour
  secretStoreRef:
    name: vault-backend
    kind: SecretStore
  target:
    name: db-credentials          # name of the resulting Secret
    creationPolicy: Owner
  data:
    - secretKey: password         # key in the resulting Secret
      remoteRef:
        key: my-app/db            # path in Vault
        property: password        # field in Vault secret
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Best Practices

```mermaid
flowchart TD
    Q1{"Where are<br/>secrets stored?"}
    BAD1["Never commit plain Secret YAMLs to Git<br/>Use Sealed Secrets or ESO"]
    ENCRYPT["Enable encryption at rest"]
    ESO_GOOD["External Secrets Operator<br/>best for production"]
    RBAC["Restrict RBAC:<br/>only needed SAs can read secrets"]
    MOUNT["Prefer volume mounts over env vars"]
    ROTATE["Plan for key/secret rotation"]
    AUDIT["Audit secret access<br/>with audit logging"]

    Q1 -->|"In Git"| BAD1
    Q1 -->|"In k3s/etcd"| ENCRYPT
    Q1 -->|"External store"| ESO_GOOD

    ENCRYPT --> RBAC
    RBAC --> MOUNT
    MOUNT --> ROTATE
    ROTATE --> AUDIT
```

**Summary checklist:**

- [ ] Never commit plain Secret YAMLs to Git — use Sealed Secrets or an external secret store
- [ ] Enable encryption at rest in k3s for etcd/SQLite
- [ ] Restrict RBAC — only grant `get secret` where genuinely required
- [ ] Use volume mounts instead of environment variables for sensitive values
- [ ] Set `defaultMode: 0400` on secret volume mounts (for non-root pods: `fsGroup` + `0440`)
- [ ] Set `automountServiceAccountToken: false` for pods that don't need API access
- [ ] Rotate secrets and encryption keys on a schedule or after any suspected exposure
- [ ] Protect etcd backups with the same care as the secrets themselves
- [ ] Enable audit logging to detect unexpected secret reads
- [ ] Scan for accidentally committed secrets using tools like `git-secrets` or `truffleHog`

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
# Create a test namespace
kubectl create namespace secrets-demo --dry-run=client -o yaml | kubectl apply -f -

# Create a secret
kubectl create secret generic app-secret \
  --from-literal=api-key='abc123' \
  --from-literal=db-password='hunter2' \
  -n secrets-demo --dry-run=client -o yaml | kubectl apply -f -

# Deploy a pod that consumes the secret via volume mount
kubectl apply -n secrets-demo -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: secret-consumer
spec:
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    fsGroup: 1000          # the Secret files get group 1000, so UID 1000 can read them
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: app
      image: busybox:1.38
      command: ["sh", "-c", "cat /etc/secrets/db-password && sleep 3600"]
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: [ALL]
      volumeMounts:
        - name: app-secret
          mountPath: /etc/secrets
          readOnly: true
  volumes:
    - name: app-secret
      secret:
        secretName: app-secret
        defaultMode: 0440    # owner + group read; 0400 would be root-only here
EOF
kubectl wait --for=condition=ready pod/secret-consumer -n secrets-demo --timeout=120s

# Read the secret from within the pod
kubectl exec -n secrets-demo secret-consumer -- cat /etc/secrets/db-password

# Demonstrate base64 encoding (NOT encryption)
kubectl get secret app-secret -n secrets-demo -o jsonpath='{.data.db-password}' | base64 -d
echo

# Check audit logs for secret access (if enabled)
# sudo grep '"resource":"secrets"' /var/lib/rancher/k3s/server/logs/audit.log

# Sealed Secrets lab: needs the controller and kubeseal from the sections above.
# Seal real values for YOUR cluster into a file (the encryptedData values in
# labs/sealed-secret-example.yaml are only placeholders), then apply it
kubectl create namespace sealed-demo --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic app-credentials \
  --namespace sealed-demo \
  --from-literal=api-key='demo-api-key' \
  --from-literal=db-password='demo-password' \
  --dry-run=client -o yaml \
| kubeseal --controller-namespace kube-system \
    --controller-name sealed-secrets-controller --format yaml > sealed-app-credentials.yaml
kubectl apply -f sealed-app-credentials.yaml

# The controller decrypts it and creates the plain Secret
kubectl wait --for=create secret/app-credentials -n sealed-demo --timeout=60s
kubectl get secret app-credentials -n sealed-demo -o jsonpath='{.data.api-key}' | base64 -d
echo

# Clean up (the sealed-secrets controller stays installed: Module 16 uses it)
kubectl delete namespace secrets-demo --ignore-not-found
kubectl delete namespace sealed-demo --ignore-not-found
rm -f sealed-app-credentials.yaml
# The examples from earlier in the lesson, in the default namespace
kubectl delete sealedsecret db-credentials --ignore-not-found
kubectl delete secret db-credentials registry-credentials --ignore-not-found
rm -f sealed-db-credentials.yaml
```

See [`labs/sealed-secret-example.yaml`](labs/sealed-secret-example.yaml) for the Sealed Secrets workflow.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Kubernetes — Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Kubernetes — Encrypting Secret Data at Rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/)
- [Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets) · [External Secrets Operator](https://external-secrets.io/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

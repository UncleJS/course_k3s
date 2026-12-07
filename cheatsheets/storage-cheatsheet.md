# Storage Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [StorageClass Operations](#storageclass-operations)
- [PV / PVC Lifecycle](#pv--pvc-lifecycle)
  - [PV States](#pv-states)
  - [Reclaim Policies](#reclaim-policies)
  - [PV / PVC Commands](#pv--pvc-commands)
- [Dynamic Provisioning Templates](#dynamic-provisioning-templates)
  - [local-path PVC (k3s built-in)](#local-path-pvc-k3s-built-in)
  - [Longhorn PVC](#longhorn-pvc)
  - [ReadWriteMany PVC (Longhorn RWX)](#readwritemany-pvc-longhorn-rwx)
  - [Static PV + PVC (manual bind)](#static-pv--pvc-manual-bind)
- [PVC Resize Procedure](#pvc-resize-procedure)
- [Volume Debug Commands](#volume-debug-commands)
- [Longhorn Quick Reference](#longhorn-quick-reference)
  - [Install](#install)
  - [Access UI](#access-ui)
  - [Longhorn Operations](#longhorn-operations)
- [Common PVC Issues](#common-pvc-issues)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## StorageClass Operations

```bash
# List storage classes
kubectl get storageclass
kubectl get sc

# Describe storage class
kubectl describe sc NAME

# Get default storage class
kubectl get sc -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}'

# Set a storage class as default
kubectl patch sc NAME -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

# Remove default annotation
kubectl patch sc NAME -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'

# Delete storage class
kubectl delete sc NAME
```

```yaml
# local-path StorageClass (k3s default)
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: local-path
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: rancher.io/local-path
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## PV / PVC Lifecycle

### PV States

| Phase | Description |
|-------|-------------|
| `Available` | Free, not bound to a claim |
| `Bound` | Bound to a PVC |
| `Released` | PVC deleted, not yet reclaimed |
| `Failed` | Reclamation failed |

### Reclaim Policies

| Policy | Behaviour on PVC delete |
|--------|------------------------|
| `Delete` | PV and underlying storage deleted |
| `Retain` | PV preserved, data intact, manual cleanup needed |
| `Recycle` | (Deprecated) `rm -rf` then Available again |

### PV / PVC Commands

```bash
# List PVs
kubectl get pv
kubectl get pv --sort-by=.spec.capacity.storage

# Describe PV
kubectl describe pv NAME

# List PVCs
kubectl get pvc
kubectl get pvc -A

# Describe PVC
kubectl describe pvc NAME

# Get PVC storage class and status
kubectl get pvc -o custom-columns='NAME:.metadata.name,STATUS:.status.phase,VOLUME:.spec.volumeName,CAPACITY:.status.capacity.storage,SC:.spec.storageClassName'

# Find which PV is bound to a PVC
kubectl get pv -o jsonpath='{range .items[?(@.spec.claimRef.name=="PVC_NAME")]}{.metadata.name}{"\n"}{end}'

# Delete PVC
kubectl delete pvc NAME

# Force delete stuck PVC (remove finalizer). Only when no Pod uses it any more:
# removing pvc-protection while a Pod still mounts the volume is unsafe
kubectl patch pvc NAME --type=merge -p '{"metadata":{"finalizers":null}}'

# Delete PV
kubectl delete pv NAME

# Change PV reclaim policy
kubectl patch pv NAME -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Dynamic Provisioning Templates

### local-path PVC (k3s built-in)

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: my-data
  namespace: default
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: local-path
  resources:
    requests:
      storage: 5Gi
```

### Longhorn PVC

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: my-replicated-data
  namespace: default
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: longhorn
  resources:
    requests:
      storage: 20Gi
```

### ReadWriteMany PVC (Longhorn RWX)

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: shared-data
  namespace: default
spec:
  accessModes:
    - ReadWriteMany
  storageClassName: longhorn
  resources:
    requests:
      storage: 10Gi
```

### Static PV + PVC (manual bind)

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: local-pv
spec:
  capacity:
    storage: 10Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: manual
  local:
    path: /mnt/data
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - key: kubernetes.io/hostname
              operator: In
              values:
                - worker-node-1
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: local-pvc
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: manual
  resources:
    requests:
      storage: 10Gi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## PVC Resize Procedure

```bash
# 1. Check StorageClass allows expansion
kubectl get sc NAME -o jsonpath='{.allowVolumeExpansion}'

# 2. Patch PVC with new size (must be larger)
kubectl patch pvc NAME -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'

# 3. Check the resize (repeat until the new size shows; `kubectl get pvc NAME -w` watches until Ctrl-C)
kubectl get pvc NAME
kubectl describe pvc NAME | grep -A5 Conditions

# 4. For filesystem resize (may require pod restart)
kubectl rollout restart deploy/NAME

# Enable expansion on existing StorageClass
kubectl patch sc longhorn -p '{"allowVolumeExpansion": true}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Volume Debug Commands

```bash
# Check what node a PVC is on
kubectl get pv $(kubectl get pvc NAME -o jsonpath='{.spec.volumeName}') \
  -o jsonpath='{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}'

# Check PVC events
kubectl describe pvc NAME | tail -20

# Find pods using a PVC
# needs jq on the host: sudo dnf install -y jq
kubectl get pods -A -o json | jq -r '.items[] | select(.spec.volumes[]?.persistentVolumeClaim.claimName=="PVC_NAME") | "\(.metadata.namespace)/\(.metadata.name)"'

# Check volume mounts in pod
kubectl get pod NAME -o jsonpath='{range .spec.containers[*]}{.name}{"\n"}{range .volumeMounts[*]}  {.name} -> {.mountPath}{"\n"}{end}{end}'

# Exec into pod and check mount
kubectl exec -it POD -- df -h
kubectl exec -it POD -- ls -la /data

# Check node disk usage (SSH to node; the folder is root-only)
sudo df -h /var/lib/rancher/k3s/storage/

# Find all local-path volumes
sudo ls /var/lib/rancher/k3s/storage/

# Check if PV directory exists on node
sudo ls -la /var/lib/rancher/k3s/storage/pvc-UUID
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Longhorn Quick Reference

### Install

Longhorn needs iSCSI and NFS client tools on every node first:
`sudo dnf install -y iscsi-initiator-utils nfs-utils && sudo systemctl enable --now iscsid`.
Install (choose ONE):

```bash
# Option A: Helm
helm repo add longhorn https://charts.longhorn.io
helm repo update
helm install longhorn longhorn/longhorn --version 1.13.0 \
  --namespace longhorn-system \
  --create-namespace \
  --set-json 'defaultSettings.defaultReplicaCount="{\"v1\":\"2\",\"v2\":\"2\"}"'
# defaultReplicaCount is a JSON string, one value per data engine (v1, v2);
# --set-json passes it as one string (plain --set would split it at the comma)
```

```bash
# Option B: kubectl
kubectl apply -f https://raw.githubusercontent.com/longhorn/longhorn/v1.13.0/deploy/longhorn.yaml
```

```bash
# Check installation
kubectl wait --for=condition=Ready pod --all -n longhorn-system --timeout=600s
kubectl get storageclass
```

### Access UI

```bash
# Port-forward to Longhorn UI (run it on its own, in a second terminal):
# kubectl port-forward svc/longhorn-frontend 8000:80 -n longhorn-system

# Basic-auth secret for Traefik (htpasswd-format "users" key), with a generated password
LONGHORN_UI_PASS="$(openssl rand -hex 12)"
echo "Longhorn UI login: admin / $LONGHORN_UI_PASS"
kubectl -n longhorn-system create secret generic longhorn-basic-auth \
  --from-literal=users="admin:$(openssl passwd -apr1 "$LONGHORN_UI_PASS")" \
  --dry-run=client -o yaml | kubectl apply -f -

# Ingress for Longhorn UI, protected by a Traefik basicAuth Middleware
kubectl apply -f - <<'EOF'
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: longhorn-auth
  namespace: longhorn-system
spec:
  basicAuth:
    secret: longhorn-basic-auth
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: longhorn-ingress
  namespace: longhorn-system
  annotations:
    # NAMESPACE-<middleware name>@kubernetescrd
    traefik.ingress.kubernetes.io/router.middlewares: longhorn-system-longhorn-auth@kubernetescrd
spec:
  ingressClassName: traefik
  rules:
    - host: longhorn.example.com
      http:
        paths:
          - pathType: Prefix
            path: /
            backend:
              service:
                name: longhorn-frontend
                port:
                  number: 80
EOF
```

### Longhorn Operations

```bash
# Get node storage info
kubectl get nodes.longhorn.io -n longhorn-system

# Get volumes
kubectl get volumes.longhorn.io -n longhorn-system

# Get replicas
kubectl get replicas.longhorn.io -n longhorn-system

# Attach/detach volume
kubectl get volumes.longhorn.io NAME -n longhorn-system -o yaml

# Configure backup target (S3)
kubectl edit settings.longhorn.io backup-target -n longhorn-system
# Set: s3://mybucket@us-east-1/longhorn

# Create recurring backup job
kubectl apply -f - <<'EOF'
apiVersion: longhorn.io/v1beta2
kind: RecurringJob
metadata:
  name: daily-backup
  namespace: longhorn-system
spec:
  cron: "0 2 * * *"
  task: backup
  groups:
    - default
  retain: 7
  concurrency: 1
EOF

# Restore volume from backup (via UI or)
kubectl apply -f - <<'EOF'
apiVersion: longhorn.io/v1beta2
kind: Volume
metadata:
  name: restored-volume
  namespace: longhorn-system
spec:
  fromBackup: "s3://mybucket@us-east-1/longhorn?backup=backup-xxx&volume=pvc-yyy"
  numberOfReplicas: 2
  size: "10Gi"
EOF
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Common PVC Issues

| Symptom | Likely Cause | Fix |
|---------|-------------|-----|
| PVC stuck in `Pending` | No matching StorageClass | Check `kubectl get sc`, verify SC name in PVC |
| PVC stuck in `Pending` | `WaitForFirstConsumer` binding | SC waits for pod; create pod referencing PVC |
| PVC stuck in `Pending` | Insufficient disk space | Check node disk with `df -h` |
| PVC stuck in `Terminating` | Pod still using volume | Delete pod first, then PVC |
| PVC stuck in `Terminating` | Finalizer not removed | `kubectl patch pvc NAME --type=merge -p '{"metadata":{"finalizers":null}}'` (only if no Pod uses it) |
| Pod stuck in `ContainerCreating` | Volume not mounted | `kubectl describe pod` → check Events for mount errors |
| `FailedMount` error | PV on wrong node | Check nodeAffinity; delete PVC and let re-provision |
| Read-only filesystem | App writing to RO mount | Check `readOnlyRootFilesystem` in SecurityContext |
| `AccessModes` mismatch | RWX requested, RWO provided | Use Longhorn or NFS-based StorageClass |
| Data lost after pod restart | Using `emptyDir` not PVC | Use PersistentVolumeClaim for persistence |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

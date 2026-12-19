# Common Problems
> Module 15 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Pod State Decision Tree](#pod-state-decision-tree)
2. [ImagePullBackOff](#imagepullbackoff)
   - [Symptoms](#symptoms)
   - [Diagnosis](#diagnosis)
   - [Causes and Fixes](#causes-and-fixes)
3. [CrashLoopBackOff](#crashloopbackoff)
   - [Symptoms](#symptoms-1)
   - [Diagnosis](#diagnosis-1)
   - [Common Causes and Fixes](#common-causes-and-fixes)
4. [Pending Pods](#pending-pods)
   - [Symptoms](#symptoms-2)
   - [Diagnosis](#diagnosis-2)
   - [Cause: Insufficient Resources](#cause-insufficient-resources)
   - [Cause: Node Selector / Taint Mismatch](#cause-node-selector--taint-mismatch)
   - [Cause: PVC Unbound](#cause-pvc-unbound)
5. [OOMKilled](#oomkilled)
   - [Symptoms](#symptoms-3)
   - [Diagnosis](#diagnosis-3)
   - [Fix](#fix)
6. [Node NotReady](#node-notready)
   - [Symptoms](#symptoms-4)
   - [Diagnosis](#diagnosis-4)
   - [Common Causes and Fixes](#common-causes-and-fixes-1)
7. [Certificate Errors](#certificate-errors)
   - [Symptoms](#symptoms-5)
   - [Diagnosis](#diagnosis-5)
   - [Fix: Rotate k3s Certificates](#fix-rotate-k3s-certificates)
   - [Fix: Certificate Mismatch (node added with wrong IP/hostname)](#fix-certificate-mismatch-node-added-with-wrong-iphostname)
8. [DNS Failures](#dns-failures)
   - [Symptoms](#symptoms-6)
   - [Diagnosis](#diagnosis-6)
   - [Common Causes and Fixes](#common-causes-and-fixes-2)
9. [Persistent Volume Issues](#persistent-volume-issues)
   - [PVC Stuck in Pending](#pvc-stuck-in-pending)
   - [PV in Released or Failed State](#pv-in-released-or-failed-state)
   - [Volume Mount Failures](#volume-mount-failures)
10. [RBAC Permission Errors](#rbac-permission-errors)
   - [Symptoms](#symptoms-7)
   - [Diagnosis](#diagnosis-7)
   - [Fix](#fix-1)
11. [Further Reading](#further-reading)

---

## Pod State Decision Tree

```mermaid
flowchart TD
    Start([Pod not healthy]) --> GetStatus[kubectl get pod kubectl describe pod]

    GetStatus --> S1{"Pod Phase?"}

    S1 -->|Pending| P1{"Events show reason?"}
    P1 -->|"Insufficient CPU/Memory"| Fix_Resources[Increase node capacity or reduce requests]
    P1 -->|"No nodes match selector/taint"| Fix_Sched["Fix nodeSelector/ tolerations"]
    P1 -->|PVC not bound| Fix_PVC["Check PVC & StorageClass"]
    P1 -->|ImagePullBackOff in init| Fix_Image["See §ImagePullBackOff"]

    S1 -->|"Running, but not Ready"| P2{"Readiness probe failing?"}
    P2 -->|Yes| Fix_Probe["Fix probe path/port or app health endpoint"]
    P2 -->|No| Check_Logs["kubectl logs — check app errors"]

    S1 -->|CrashLoopBackOff| CL["See §CrashLoopBackOff"]

    S1 -->|"Error / OOMKilled"| OOM["See §OOMKilled"]

    S1 -->|ImagePullBackOff| IMG["See §ImagePullBackOff"]

    S1 -->|Terminating stuck| Term["kubectl delete pod --grace-period=0 --force"]

    style Fix_Resources fill:#fff3cd,stroke:#ffc107
    style Fix_Sched fill:#fff3cd,stroke:#ffc107
    style Fix_PVC fill:#fff3cd,stroke:#ffc107
    style Fix_Image fill:#f8d7da,stroke:#dc3545
    style Fix_Probe fill:#fff3cd,stroke:#ffc107
    style Check_Logs fill:#cce5ff,stroke:#004085
    style CL fill:#f8d7da,stroke:#dc3545
    style OOM fill:#f8d7da,stroke:#dc3545
    style IMG fill:#f8d7da,stroke:#dc3545
    style Term fill:#fff3cd,stroke:#ffc107
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ImagePullBackOff

### Symptoms

```
STATUS: ImagePullBackOff
STATUS: ErrImagePull
```

The container image could not be pulled from the registry.

### Diagnosis

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check the specific error message
kubectl describe pod "${POD}" | grep -A5 "Events:"
# Look for: Failed to pull image "...", reason: ...

# Common messages:
# "unauthorized: authentication required"
# "not found" or "manifest unknown"
# "connection refused" / "no route to host"
# "x509: certificate signed by unknown authority"
```

### Causes and Fixes

| Cause | Fix |
|---|---|
| Image tag does not exist | Verify the tag: `podman pull <image>:<tag>` or `sudo /usr/local/bin/k3s crictl pull <image>:<tag>` on the node |
| Private registry — no credentials | Create an `imagePullSecret` and reference it in the pod |
| Registry is unreachable from the cluster | Check DNS, firewall, proxy settings |
| Self-signed registry certificate | Configure containerd to trust the CA or use `insecure-registries` |

```bash
# Fix: Create an imagePullSecret for a private registry
kubectl create secret docker-registry regcred \
  --docker-server=registry.example.com \
  --docker-username=myuser \
  --docker-password=mypassword \
  --namespace=my-app

# Reference in pod spec:
# spec:
#   imagePullSecrets:
#     - name: regcred

# Fix: Configure k3s for an insecure registry
# /etc/rancher/k3s/registries.yaml (on every node):
# mirrors:
#   "registry.example.com":
#     endpoint:
#       - "http://registry.example.com"
# Then: sudo systemctl restart k3s (or k3s-agent)

# Test image pull manually
sudo /usr/local/bin/k3s crictl pull registry.example.com/myimage:tag
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CrashLoopBackOff

### Symptoms

```
STATUS: CrashLoopBackOff
RESTARTS: 5 (6m ago)
```

The container starts, crashes, Kubernetes restarts it, it crashes again. Kubernetes applies an
exponential back-off (10s → 20s → 40s → ... max 5 minutes) between restarts.

### Diagnosis

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Step 1: Check current logs (the RUNNING container)
kubectl logs "${POD}"

# Step 2: Check PREVIOUS container logs (the one that crashed)
kubectl logs "${POD}" -p
kubectl logs "${POD}" -p --tail=100

# Step 3: Check the exit code
kubectl describe pod "${POD}" | grep -A5 "Last State:"
# Last State:  Terminated
#   Reason:    Error
#   Exit Code: 1    ← application returned non-zero

# Step 4: Check events
kubectl describe pod "${POD}" | grep -A20 Events
```

### Common Causes and Fixes

| Exit Code | Meaning | Fix |
|---|---|---|
| 1 | Generic application error | Check app logs for startup errors |
| 2 | Bash/shell error | Check entrypoint script |
| 126 | Permission denied (cannot execute) | Fix file permissions in image |
| 127 | Command not found | Fix CMD/ENTRYPOINT in the Containerfile |
| 137 | OOMKilled (SIGKILL) | Increase memory limits |
| 139 | Segmentation fault | Application bug |
| 143 | Graceful SIGTERM | App didn't handle SIGTERM — may be normal |

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ]; then
  echo "set POD first"
else
  # Fix: run the container locally to reproduce the crash
  podman run --rm registry.example.com/myimage:tag

  # Fix: exec into the container before it crashes (add a sleep)
  # Temporarily override the command:
  kubectl patch deployment my-app -p '{"spec":{"template":{"spec":{"containers":[{"name":"app","command":["sleep","infinity"]}]}}}}'
  kubectl exec -it "${POD}" -- /bin/sh

  # Fix: check if a ConfigMap/Secret is missing
  kubectl describe pod "${POD}" | grep -i "envfrom\|secretkeyref\|configmapkeyref"
  # Error: couldn't find key X in Secret default/my-secret
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pending Pods

### Symptoms

```
STATUS: Pending
(pod stays Pending for more than a few seconds)
```

### Diagnosis

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

kubectl describe pod "${POD}"
# Look at the Events section:
# Warning  FailedScheduling  0/3 nodes are available: ...

# Common messages:
# "Insufficient cpu"
# "Insufficient memory"
# "node(s) had untolerated taint"
# "node(s) didn't match Pod's node affinity/selector"
# "pod has unbound immediate PersistentVolumeClaims"
```

### Cause: Insufficient Resources

```bash
# Check node capacity vs allocated
kubectl describe nodes | grep -A8 "Allocated resources:"

# Check top nodes
kubectl top nodes

# Fix: scale down other workloads, or add nodes
```

### Cause: Node Selector / Taint Mismatch

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check what taints nodes have
kubectl describe nodes | grep Taints

# Check what tolerations/selectors the pod has
kubectl get pod "${POD}" -o jsonpath='{.spec.tolerations}' | jq .
kubectl get pod "${POD}" -o jsonpath='{.spec.nodeSelector}' | jq .

# Fix: remove incorrect nodeSelector or add tolerations to the pod
```

### Cause: PVC Unbound

```bash
# Set these to your own values first (or export them once in your shell):
NS="${NS:-REPLACE_ME}"
PVC="${PVC:-REPLACE_ME}"
[ "$NS" != REPLACE_ME ] && [ "$PVC" != REPLACE_ME ] || echo "set NS PVC first"

# Check PVC status
kubectl get pvc -n "${NS}"
# STATUS: Pending ← the PVC itself cannot bind

# Check PVC events
kubectl describe pvc "${PVC}"
# "no persistent volumes available for this claim and no storage class is set"
# "storageclass.storage.k8s.io "local-path" not found"

# Fix: ensure default StorageClass exists
kubectl get storageclass
# k3s bundles local-path-provisioner. Do not apply the upstream manifest on top
# of it. If "local-path" is missing, check whether it was disabled:
kubectl -n kube-system get deploy local-path-provisioner
sudo grep -rn 'local-storage' /etc/rancher/k3s/ /etc/systemd/system/k3s.service
# If "--disable local-storage" (or "disable: [local-storage]") is set, remove it
# and run: sudo systemctl restart k3s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## OOMKilled

### Symptoms

```
STATUS: OOMKilled
Exit Code: 137
RESTARTS: N
```

The container exceeded its memory `limit` and was killed by the Linux OOM killer.

### Diagnosis

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check the container's last state
kubectl describe pod "${POD}"
# Last State: Terminated
#   Reason:   OOMKilled
#   Exit Code: 137

# Check memory usage before it was killed
kubectl top pod "${POD}" --containers

# Check historical memory usage (requires metrics-server)
kubectl top pods -A --sort-by=memory
```

### Fix

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
POD="${POD:-REPLACE_ME}"
if [ "$NAME" = REPLACE_ME ] || [ "$POD" = REPLACE_ME ]; then
  echo "set NAME POD first"
else
  # Option 1: Increase memory limit
  kubectl patch deployment "${NAME}" -p \
    '{"spec":{"template":{"spec":{"containers":[{"name":"app","resources":{"limits":{"memory":"512Mi"}}}]}}}}'

  # Option 2: Investigate memory leak in the application
  # Enable Go pprof or Java heap dumps

  # Option 3: Check if the limit is unreasonably low
  kubectl get pod "${POD}" -o jsonpath='{.spec.containers[0].resources}'
fi
```

> **Tip:** A container is never killed for exceeding its CPU `limit` — it is only throttled.
> Only exceeding the memory `limit` causes an OOMKill.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node NotReady

### Symptoms

```bash
kubectl get nodes
# NAME       STATUS     ROLES    AGE
# worker-2   NotReady   <none>   5d
```

### Diagnosis

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Step 1: Check node conditions
kubectl describe node "${NODE}"
# Look for: Conditions section
# KubeletReady       False  kubelet stopped posting node status
# DiskPressure       True   disk is nearly full
# MemoryPressure     True   node is low on memory
# PIDPressure        True   too many processes

# Step 2: Check kubelet (k3s-agent) on the node
sudo journalctl -u k3s-agent -n 100 --no-pager
# OR on server nodes:
sudo journalctl -u k3s -n 100 --no-pager

# Step 3: Check node resource usage
df -h          # disk
free -h        # memory
top -bn1 | head -20   # CPU + processes (one snapshot)
```

### Common Causes and Fixes

| Condition | Cause | Fix |
|---|---|---|
| `KubeletReady=False` | k3s-agent stopped | `sudo systemctl restart k3s-agent` |
| `DiskPressure=True` | Disk full | Clean up images: `sudo /usr/local/bin/k3s crictl rmi --prune`; clean logs |
| `MemoryPressure=True` | RAM exhausted | Reduce pod density; add swap (not recommended for prod) |
| `NetworkUnavailable=True` | flannel not configured | Flannel is embedded in k3s (no pod): check `sudo journalctl -u k3s-agent \| grep -i flannel` and `/run/flannel/subnet.env` on the node |
| Network partition | Node cannot reach API server | Check firewall, VPN, MTU |

```bash
# Quick fix: restart k3s-agent (agent nodes only; a server runs the kubelet in k3s)
if systemctl cat k3s-agent >/dev/null 2>&1; then
  sudo systemctl restart k3s-agent
  sleep 30
else
  echo "no k3s-agent on this host: run this on agent nodes only"
fi
kubectl get nodes

# Clean up unused images (frees disk space).
# Warning: this also removes images imported for air-gapped use and any image
# not used by a running container; they must be pulled or imported again.
( PRUNE_IMAGES=REPLACE_ME   # set to yes to delete every unused image
  [ "$PRUNE_IMAGES" = yes ] || { echo "Skipped: set PRUNE_IMAGES=yes"; exit 0; }
  sudo /usr/local/bin/k3s crictl rmi --prune )

# Clean up exited containers (this also removes the logs that
# `kubectl logs --previous` would show for them)
EXITED=$(sudo /usr/local/bin/k3s crictl ps -a -q --state Exited)
[ -n "$EXITED" ] && sudo /usr/local/bin/k3s crictl rm $EXITED
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Certificate Errors

### Symptoms

```
x509: certificate signed by unknown authority
x509: certificate has expired or is not yet valid
tls: failed to verify certificate
```

### Diagnosis

```bash
# List all k3s certificates with their expiry dates
sudo /usr/local/bin/k3s certificate check --output table

# Or inspect a single certificate with openssl
sudo openssl x509 -in /var/lib/rancher/k3s/server/tls/server-ca.crt \
  -noout -dates

# Check the API server serving certificate (on a server node)
sudo openssl x509 -in /var/lib/rancher/k3s/server/tls/serving-kube-apiserver.crt \
  -noout -dates

# Check the kubelet certificates (on every node, servers and agents)
sudo openssl x509 -in /var/lib/rancher/k3s/agent/serving-kubelet.crt -noout -dates
sudo openssl x509 -in /var/lib/rancher/k3s/agent/client-kubelet.crt -noout -dates

# Check if the clock is in sync (common cause of cert errors)
timedatectl status
chronyc tracking
```

### Fix: Rotate k3s Certificates

```bash
# k3s certificates expire after 1 year (auto-renewed if k3s restarts before expiry)
# Force rotation of the LEAF certificates (rotation requires the service stopped):
# sudo needs the full path: secure_path leaves out /usr/local/bin (Module 02)
# It stops k3s, so the block does nothing until you set ROTATE_CERTS=yes:
( ROTATE_CERTS=REPLACE_ME   # set to yes to stop k3s and rotate the leaf certs
[ "$ROTATE_CERTS" = yes ] || { echo "Skipped: set ROTATE_CERTS=yes"; exit 0; }
sudo systemctl stop k3s
sudo /usr/local/bin/k3s certificate rotate || echo "ROTATE FAILED: read the error above"
sudo systemctl start k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s 2>/dev/null || true
# The rotation also renews the admin client cert in /etc/rancher/k3s/k3s.yaml.
# Copy it again, or kubectl keeps using the old cert from ~/.kube/config:
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
kubectl get nodes
)
```

### Fix: Certificate Mismatch (node added with wrong IP/hostname)

A hostname/IP change usually just means the serving cert is missing a SAN. Add the new name as a
`tls-san` and rotate the leaf certs — **do not** delete the files under `server/tls/`:

```bash
# 1. Add the new name/IP to /etc/rancher/k3s/config.yaml under tls-san:
#    tls-san:
#      - new-name-or-ip
# 2. Rotate leaf certificates (service stopped):
# sudo needs the full path: secure_path leaves out /usr/local/bin (Module 02)
# It stops k3s, so the block does nothing until you set ROTATE_CERTS=yes:
( ROTATE_CERTS=REPLACE_ME   # set to yes to stop k3s and rotate the leaf certs
[ "$ROTATE_CERTS" = yes ] || { echo "Skipped: set ROTATE_CERTS=yes"; exit 0; }
sudo systemctl stop k3s
sudo /usr/local/bin/k3s certificate rotate || echo "ROTATE FAILED: read the error above"
sudo systemctl start k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s 2>/dev/null || true
# The rotation also renews the admin client cert in /etc/rancher/k3s/k3s.yaml.
# Copy it again, or kubectl keeps using the old cert from ~/.kube/config:
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
kubectl get nodes
)
```

> ⚠ **Do not** `rm` the CA files (`server-ca.*`, `client-ca.*`, etc.) under
> `/var/lib/rancher/k3s/server/tls/`. Deleting a CA makes k3s generate a **new** CA on startup,
> which invalidates every existing node, agent token, and kubeconfig and breaks a multi-node
> cluster. Only `k3s certificate rotate` (leaf certs) or `k3s certificate rotate-ca` (a deliberate,
> documented CA rotation) are safe.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DNS Failures

### Symptoms

- Pods cannot resolve service names (e.g., `postgres.default.svc.cluster.local`)
- `nslookup` returns `NXDOMAIN` or times out inside a pod
- Applications log `dial tcp: lookup my-service: no such host`

### Diagnosis

```bash
# Step 1: Check CoreDNS pods are running
kubectl get pods -n kube-system -l k8s-app=kube-dns

# Step 2: Run DNS test from a pod
kubectl run dns-test --image=busybox:1.38 --rm -it --restart=Never -- \
  nslookup kubernetes.default.svc.cluster.local

# Step 3: Check CoreDNS logs
kubectl logs -n kube-system -l k8s-app=kube-dns --tail=50

# Step 4: Verify DNS ConfigMap
kubectl get configmap coredns -n kube-system -o yaml
```

### Common Causes and Fixes

Check first (read-only):

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"

# DNS ConfigMap
kubectl get configmap coredns -n kube-system -o yaml

# Pod's /etc/resolv.conf (check inside the pod)
# Should contain: nameserver 10.43.0.10 (or your cluster DNS IP)
if [ "$POD" = REPLACE_ME ]; then
  echo "set POD first"
else
  kubectl exec "${POD}" -- cat /etc/resolv.conf
fi

# Cluster DNS service IP
kubectl get svc -n kube-system kube-dns
```

Then choose ONE fix that matches what you found.

Fix 1: CoreDNS pods are crashing, or you changed the `coredns-custom` ConfigMap. k3s owns the
`coredns` ConfigMap and rewrites it from `/var/lib/rancher/k3s/server/manifests/coredns.yaml`
when k3s restarts, so edits to it are lost. Put custom settings in the `coredns-custom` ConfigMap
instead (keys ending in `.server` or `.override`), then restart CoreDNS:

```bash
kubectl -n kube-system rollout restart deployment/coredns
kubectl -n kube-system rollout status deployment/coredns --timeout=120s
```

Fix 2: CoreDNS is overloaded. Add replicas (multi-node clusters; on the single 4 GB course node
every extra replica costs memory):

```bash
kubectl scale deployment coredns --replicas=3 -n kube-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Persistent Volume Issues

### PVC Stuck in Pending

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
[ "$NAME" != REPLACE_ME ] && [ "$NS" != REPLACE_ME ] || echo "set NAME NS first"

kubectl describe pvc "${NAME}" -n "${NS}"
# "waiting for first consumer to be created before binding"
# → StorageClass has volumeBindingMode: WaitForFirstConsumer (expected)
# → PVC will bind when a pod is scheduled

# OR:
# "no persistent volumes available for this claim"
# → No matching PV exists and no dynamic provisioner is configured
kubectl get storageclass
kubectl get pv
```

### PV in Released or Failed State

```bash
# Set these to your own values first (or export them once in your shell):
PV="${PV:-REPLACE_ME}"
if [ "$PV" = REPLACE_ME ]; then
  echo "set PV first"
else
  # A PV in Released state was bound to a deleted PVC
  # It will NOT rebind automatically (for data safety)
  kubectl get pv

  # Fix: patch the PV to remove the claimRef (allows rebinding)
  kubectl patch pv "${PV}" -p '{"spec":{"claimRef": null}}'
fi
```

### Volume Mount Failures

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
PVC="${PVC:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$PVC" != REPLACE_ME ] || echo "set POD PVC first"

kubectl describe pod "${POD}"
# Events:
# Warning  FailedMount  Unable to attach or mount volumes:
#   MountVolume.SetUp failed: ...

# Fix: check if another pod is holding the ReadWriteOnce volume
kubectl get pvc "${PVC}"
# ACCESSMODE: RWO (ReadWriteOnce) — only one pod can mount at a time

# Find which pod has the volume mounted
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.volumes[*].persistentVolumeClaim.claimName}{"\n"}{end}' \
  | grep "${PVC}"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## RBAC Permission Errors

### Symptoms

```
Error from server (Forbidden): pods is forbidden:
User "system:serviceaccount:my-app:my-sa" cannot list resource "pods"
in API group "" in the namespace "my-app"
```

### Diagnosis

```bash
# Set these to your own values first (or export them once in your shell):
ROLE_NAME="${ROLE_NAME:-REPLACE_ME}"
CLUSTERROLE_NAME="${CLUSTERROLE_NAME:-REPLACE_ME}"
[ "$ROLE_NAME" != REPLACE_ME ] && [ "$CLUSTERROLE_NAME" != REPLACE_ME ] || echo "set ROLE_NAME CLUSTERROLE_NAME first"

# Check what permissions a service account has
kubectl auth can-i list pods \
  --namespace my-app \
  --as system:serviceaccount:my-app:my-sa

# List all RBAC bindings in a namespace
kubectl get rolebindings,clusterrolebindings -n my-app -o wide

# Describe the role to see its rules
kubectl describe role "${ROLE_NAME}" -n my-app
kubectl describe clusterrole "${CLUSTERROLE_NAME}"

# Check if the service account exists
kubectl get serviceaccount -n my-app
```

### Fix

```bash
# Create a Role with the necessary permissions
kubectl create role pod-reader \
  --verb=get,list,watch \
  --resource=pods \
  -n my-app --dry-run=client -o yaml | kubectl apply -f -

# Bind the Role to the service account
kubectl create rolebinding pod-reader-binding \
  --role=pod-reader \
  --serviceaccount=my-app:my-sa \
  -n my-app --dry-run=client -o yaml | kubectl apply -f -

# Or, only if the account really needs read access to every namespace,
# use a ClusterRole for cluster-wide access (not needed for this example):
#   kubectl create clusterrolebinding pod-reader-global \
#     --clusterrole=view \
#     --serviceaccount=my-app:my-sa

# Verify
kubectl auth can-i list pods \
  --namespace my-app \
  --as system:serviceaccount:my-app:my-sa
# yes
```

Remove the example Role and RoleBinding when you are done (and the cluster-wide binding, if you created it):

```bash
kubectl delete rolebinding pod-reader-binding -n my-app --ignore-not-found
kubectl delete role pod-reader -n my-app --ignore-not-found
kubectl delete clusterrolebinding pod-reader-global --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [k3s — Known Issues](https://docs.k3s.io/known-issues)
- [k3s — FAQ](https://docs.k3s.io/faq)
- [Kubernetes — Debug Running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/)
- [Kubernetes — Debug Services](https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

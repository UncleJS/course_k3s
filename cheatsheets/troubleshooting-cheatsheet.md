# Troubleshooting Cheatsheet

> Mastering k3s Course | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Pod States Decision Table](#pod-states-decision-table)
- [Quick Diagnosis Commands](#quick-diagnosis-commands)
  - [Describe (always first)](#describe-always-first)
  - [Logs](#logs)
  - [Events](#events)
  - [Exec for Live Debugging](#exec-for-live-debugging)
- [Node Troubleshooting](#node-troubleshooting)
- [Network Debugging One-liners](#network-debugging-one-liners)
- [Common Error Patterns & Fixes](#common-error-patterns--fixes)
- [Debug Pod Snippets](#debug-pod-snippets)
- [DNS Testing](#dns-testing)
- [Certificate Debugging](#certificate-debugging)
- [Performance Quick Checks](#performance-quick-checks)

---

> Placeholders are in UPPERCASE (for example `POD`, `NAME`, `NAMESPACE`): replace them with real values before you run a command.

## Pod States Decision Table

| Status | Meaning | First Action |
|--------|---------|-------------|
| `Pending` | Not scheduled | `kubectl describe pod` → check Events |
| `ContainerCreating` | Pulling image or mounting volumes | `kubectl describe pod` → check Events |
| `Running` | At least one container running | Check logs if app misbehaving |
| `CrashLoopBackOff` | Container crashing repeatedly | `kubectl logs POD --previous` |
| `ImagePullBackOff` | Cannot pull container image | Check image name, tag, registry access |
| `ErrImagePull` | Image pull failed once | Same as above |
| `OOMKilled` | Killed by out-of-memory | Increase memory limit or fix memory leak |
| `Error` | Container exited with non-zero | `kubectl logs POD --previous` |
| `Completed` | Container ran and exited 0 | Normal for Jobs; not for long-running pods |
| `Terminating` | Graceful shutdown in progress | Stuck? Check finalizers or force delete |
| `Unknown` | Node unreachable | Check node status |
| `Evicted` | Evicted due to resource pressure | Check node disk/memory pressure |
| `CreateContainerConfigError` | Bad env var or volume ref | `kubectl describe pod` → check config |
| `InvalidImageName` | Malformed image reference | Fix image name in spec |
| `Init:X/Y` | X of Y init containers complete | `kubectl logs POD -c INIT_CONTAINER` |
| `Init:CrashLoopBackOff` | Init container crashing | `kubectl logs POD -c INIT_CONTAINER_NAME` |
| `PodInitializing` | All init containers done, starting main | Normal transient state |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Quick Diagnosis Commands

### Describe (always first)

```bash
# Pod
kubectl describe pod NAME
kubectl describe pod NAME -n NAMESPACE

# Check Events section at the bottom of describe
kubectl describe pod NAME | tail -30

# Deployment
kubectl describe deploy NAME

# Node
kubectl describe node NAME

# Service (check selector matches pod labels!)
kubectl describe svc NAME

# Check service selector vs pod labels
kubectl get svc NAME -o jsonpath='{.spec.selector}'
kubectl get pods -l KEY=VALUE
```

### Logs

```bash
# Current logs
kubectl logs POD
kubectl logs POD -c CONTAINER

# Previous (crashed) container
kubectl logs POD --previous
kubectl logs POD -c CONTAINER --previous

# Follow
kubectl logs POD -f --tail=100

# Multiple pods via label
kubectl logs -l app=myapp --all-containers --prefix

# Since timestamp / duration
kubectl logs POD --since=30m
kubectl logs POD --since-time=2026-01-15T10:00:00Z
```

### Events

```bash
# All events in namespace, sorted by time
kubectl get events --sort-by=.lastTimestamp

# All namespaces
kubectl get events -A --sort-by=.lastTimestamp

# Warnings only
kubectl get events --field-selector=type=Warning

# Events for a specific pod
kubectl get events --field-selector=involvedObject.name=POD

# Watch events in real time: run `kubectl get events -w` on its own (Ctrl-C to stop)

# Formatted event list
kubectl get events -o custom-columns='TIME:.lastTimestamp,TYPE:.type,REASON:.reason,OBJECT:.involvedObject.name,MESSAGE:.message' --sort-by=.lastTimestamp
```

### Exec for Live Debugging

```bash
# Shell into running pod
kubectl exec -it POD -- bash
kubectl exec -it POD -- sh           # Alpine/BusyBox

# Run one-off command
kubectl exec POD -- env
kubectl exec POD -- cat /etc/config/app.conf
kubectl exec POD -- wget -qO- localhost:8080/healthz
kubectl exec POD -- curl -s localhost:8080/metrics | head -20

# Check process list
kubectl exec POD -- ps aux

# Check network in pod
kubectl exec POD -- ss -tlnp
kubectl exec POD -- cat /etc/resolv.conf
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Node Troubleshooting

```bash
# Node status overview
kubectl get nodes -o wide
kubectl get nodes -o custom-columns='NAME:.metadata.name,STATUS:.status.conditions[-1].type,REASON:.status.conditions[-1].reason,MEMORY:.status.allocatable.memory,CPU:.status.allocatable.cpu'

# Node conditions
kubectl get node NAME -o jsonpath='{range .status.conditions[*]}{.type}: {.status} ({.reason}){"\n"}{end}'

# Node resource usage
kubectl top node
kubectl top node --sort-by=cpu
kubectl top node --sort-by=memory

# Pods on specific node
kubectl get pods -A --field-selector=spec.nodeName=NODE

# Check node pressure conditions
kubectl describe node NAME | grep -A5 Conditions

# k3s logs (on the node itself; use -f on its own to follow, Ctrl-C to stop)
sudo journalctl -u k3s-agent -n 100 --no-pager   # agent nodes
sudo journalctl -u k3s -n 100 --no-pager         # server nodes

# Node disk usage
df -h
sudo du -sh /var/lib/rancher/k3s/

# Check kubelet status on node
systemctl status k3s --no-pager         # server nodes
systemctl status k3s-agent --no-pager   # agent nodes

# Check system resources on node
free -h
vmstat 1 5
iostat -x 1 5
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Network Debugging One-liners

```bash
# Launch netshoot debug pod
kubectl run netshoot --image=nicolaka/netshoot:v0.17 -it --rm -- bash

# Test connectivity to service
kubectl run curl-test --image=curlimages/curl -it --rm -- curl -v http://SERVICE.NS.svc.cluster.local

# Test DNS resolution
kubectl run dns-test --image=busybox:1.38 -it --rm -- nslookup SERVICE.NAMESPACE

# Test NodePort from outside
curl http://NODE_IP:NODEPORT

# Test connectivity between pods
kubectl exec -it POD_A -- wget -qO- http://POD_B_IP:8080

# Check if service has endpoints
kubectl get endpoints SERVICE_NAME
# Empty subsets = no matching pods!

# Trace network policy issues
kubectl run netshoot -it --rm --image=nicolaka/netshoot:v0.17 -- \
  nmap -p 8080 SERVICE_CLUSTER_IP

# Check kube-proxy / flannel: both are embedded in the k3s process (no pods)
sudo journalctl -u k3s --since "-1h" | grep -iE "flannel|proxy"

# Check CoreDNS
kubectl get pods -n kube-system -l k8s-app=kube-dns
kubectl logs -n kube-system -l k8s-app=kube-dns

# iptables NAT rules for service
sudo iptables -t nat -L KUBE-SERVICES -n | grep CLUSTER_IP
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Common Error Patterns & Fixes

| Error | Cause | Fix |
|-------|-------|-----|
| `ImagePullBackOff` | Wrong image name/tag | Fix `image:` field; check with `podman pull` locally or `sudo /usr/local/bin/k3s crictl pull` on the node |
| `ImagePullBackOff` | Private registry, no credentials | Add `imagePullSecrets` + create docker-registry secret |
| `CrashLoopBackOff` | App exits immediately | Check `kubectl logs --previous`; fix app or entrypoint |
| `CrashLoopBackOff` | Missing env var / secret | `kubectl describe pod` → check `CreateContainerConfigError` |
| `OOMKilled` | Memory limit too low | Increase `resources.limits.memory`; profile app |
| `Pending` forever | No nodes match affinity | `kubectl describe pod` → check `NodeAffinity` events |
| `Pending` forever | Insufficient CPU/memory | `kubectl describe pod` → `Insufficient cpu/memory`; scale nodes |
| `Pending` forever | PVC not bound | Check PVC status; check StorageClass |
| `Terminating` forever | Finalizer blocking deletion | `kubectl patch RESOURCE NAME --type=merge -p '{"metadata":{"finalizers":null}}'` (last resort: it skips the cleanup the finalizer does) |
| `Error from server: etcdserver: request timeout` | Embedded etcd overloaded (not seen with SQLite) | Check etcd disk I/O; use SSD |
| `connection refused` on service | No endpoints / selector mismatch | `kubectl get ep SVC`; check pod labels vs service selector |
| `no such host` DNS error | CoreDNS not running / wrong namespace | Check CoreDNS pods; verify FQDN |
| `x509: certificate` error | TLS cert mismatch / expired | Check cert SANs; `sudo /usr/local/bin/k3s certificate rotate` (stop k3s first, then re-copy the kubeconfig) |
| `cannot list resource "pods"` | Missing RBAC permissions | Add Role/ClusterRole with correct rules |
| `resource quota exceeded` | Namespace quota hit | `kubectl describe quota -n NS`; increase or clean up |
| `pod disruption budget` blocks drain | PDB minAvailable not met | Temporarily delete PDB or scale up first |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Debug Pod Snippets

```bash
# General purpose debug (netshoot)
kubectl run debug --image=nicolaka/netshoot:v0.17 \
  --restart=Never -it --rm

# BusyBox minimal debug
kubectl run debug --image=busybox:1.38 \
  --restart=Never -it --rm -- sh

# Debug in same namespace as app
kubectl run debug -n production \
  --image=nicolaka/netshoot:v0.17 \
  --restart=Never -it --rm

# Debug with same SA as app (for RBAC testing)
kubectl run debug --image=curlimages/curl \
  --overrides='{"spec":{"serviceAccountName":"my-app-sa"}}' \
  --restart=Never -it --rm

# Ephemeral debug container (kubectl 1.23+)
kubectl debug -it POD --image=nicolaka/netshoot:v0.17 --target=CONTAINER
kubectl debug -it POD --image=busybox --copy-to=debug-pod

# Debug node (runs privileged pod on node)
kubectl debug node/NODE_NAME -it --image=ubuntu
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## DNS Testing

```bash
# Basic nslookup
kubectl run dns-test --image=busybox:1.38 --restart=Never -it --rm -- \
  nslookup kubernetes.default.svc.cluster.local

# Dig with full output
kubectl run dns-test --image=nicolaka/netshoot:v0.17 --restart=Never -it --rm -- \
  dig +search kubernetes.default

# Test service DNS patterns
kubectl exec -it ANY_POD -- nslookup SERVICE            # same ns
kubectl exec -it ANY_POD -- nslookup SERVICE.NS       # cross-ns
kubectl exec -it ANY_POD -- nslookup SERVICE.NS.svc   # explicit svc
kubectl exec -it ANY_POD -- nslookup SERVICE.NS.svc.cluster.local  # FQDN

# Check /etc/resolv.conf
kubectl exec -it POD -- cat /etc/resolv.conf
# Expected: search NS.svc.cluster.local svc.cluster.local cluster.local

# CoreDNS config
kubectl get cm coredns -n kube-system -o yaml

# Restart CoreDNS
kubectl rollout restart deploy/coredns -n kube-system
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Certificate Debugging

```bash
# Check TLS cert on endpoint
openssl s_client -connect HOSTNAME:443 -servername HOSTNAME 2>/dev/null | \
  openssl x509 -noout -text | grep -E 'Subject:|Issuer:|Not Before:|Not After:|DNS:'

# Check cert expiry
openssl s_client -connect HOST:443 2>/dev/null | \
  openssl x509 -noout -dates

# Check k3s server certificates
sudo openssl x509 -noout -text -in /var/lib/rancher/k3s/server/tls/server-ca.crt | \
  grep -E 'Not (Before|After)'

# List all k3s TLS certs and expiry
# The tls directory is root-only, so run the whole loop as root
sudo bash -c 'for cert in /var/lib/rancher/k3s/server/tls/*.crt; do
  echo "=== $cert ==="
  openssl x509 -noout -dates -in "$cert" 2>/dev/null
done'

# Rotate k3s certificates (k3s must be stopped while rotating). Full path: sudo's
# secure_path on RHEL leaves out /usr/local/bin. The admin client cert changes too,
# so re-copy the kubeconfig afterwards or kubectl gets x509 errors.
# It stops k3s, so it does nothing until you set ROTATE_CERTS=yes.
( ROTATE_CERTS=REPLACE_ME   # set to yes to stop k3s and rotate the leaf certs
[ "$ROTATE_CERTS" = yes ] || { echo "Skipped: set ROTATE_CERTS=yes"; exit 0; }
sudo systemctl stop k3s && \
sudo /usr/local/bin/k3s certificate rotate
sudo systemctl start k3s && \
sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
)

# Check cert-manager certificates
kubectl get certificates -A
kubectl describe certificate NAME -n NS
kubectl get certificaterequest -A
kubectl get order -A            # ACME orders
kubectl get challenge -A        # ACME challenges

# Check cert-manager logs
kubectl logs -n cert-manager deploy/cert-manager
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

## Performance Quick Checks

```bash
# Cluster-wide resource usage
kubectl top nodes
kubectl top pods -A --sort-by=cpu | head -20
kubectl top pods -A --sort-by=memory | head -20

# Identify resource hogs
# needs jq on the host: sudo dnf install -y jq
kubectl get pods -A -o json | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name): cpu=\(.spec.containers[0].resources.limits.cpu // "none") mem=\(.spec.containers[0].resources.limits.memory // "none")"' | sort

# Check etcd performance
k3s etcd-snapshot list
# Check etcd latency via metrics (requires port-forward)
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
# Query: histogram_quantile(0.99, rate(etcd_disk_wal_fsync_duration_seconds_bucket[5m]))

# API server latency
kubectl get --raw /metrics | grep apiserver_request_duration

# Node conditions (pressure indicators)
kubectl get nodes -o json | jq -r '.items[] | "\(.metadata.name): \(.status.conditions[] | select(.status=="True") | .type)"'

# Disk pressure on nodes
kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{": "}{range .status.conditions[?(@.type=="DiskPressure")]}{.status}{end}{"\n"}{end}'

# Check for resource quota usage
kubectl get resourcequota -A
kubectl describe resourcequota -A

# Check LimitRanges
kubectl get limitrange -A
kubectl describe limitrange -A
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---
*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Resource Management
> Module 14 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Resource Requests vs Limits](#resource-requests-vs-limits)
   - [CPU Units](#cpu-units)
   - [Memory Units](#memory-units)
2. [LimitRanges — Per-Namespace Defaults](#limitranges--per-namespace-defaults)
   - [LimitRange Fields](#limitrange-fields)
   - [Example LimitRange](#example-limitrange)
3. [ResourceQuotas — Per-Namespace Totals](#resourcequotas--per-namespace-totals)
   - [Checking Quota Usage](#checking-quota-usage)
   - [Quota Scopes](#quota-scopes)
4. [Namespace Resource Isolation](#namespace-resource-isolation)
   - [Template for Team Namespace Setup](#template-for-team-namespace-setup)
5. [Horizontal Pod Autoscaler (HPA)](#horizontal-pod-autoscaler-hpa)
6. [Vertical Pod Autoscaler (VPA)](#vertical-pod-autoscaler-vpa)
7. [Priority Classes](#priority-classes)
   - [Using Priority Classes](#using-priority-classes)
   - [Built-in System Priority Classes](#built-in-system-priority-classes)
8. [Quality of Service Classes](#quality-of-service-classes)
   - [Guaranteed QoS Example](#guaranteed-qos-example)
   - [Checking a Pod's QoS Class](#checking-a-pods-qos-class)
9. [k3s-Specific Resource Considerations](#k3s-specific-resource-considerations)
   - [Server Node Overhead](#server-node-overhead)
   - [Preventing Workloads from Running on Server Nodes](#preventing-workloads-from-running-on-server-nodes)
   - [SQLite Performance Limits](#sqlite-performance-limits)
   - [k3s Memory Optimisation Flags](#k3s-memory-optimisation-flags)
10. [Further Reading](#further-reading)

---

## Resource Requests vs Limits

Every container in a pod can declare resource requirements.

| Field | Meaning | Effect |
|---|---|---|
| `requests.cpu` | Guaranteed CPU allocation | Used by scheduler to find a node with enough headroom |
| `requests.memory` | Guaranteed memory allocation | Used by scheduler; Linux OOM killer respects this |
| `limits.cpu` | Maximum CPU usage | CPU is **throttled** (cgroups) — never killed for CPU |
| `limits.memory` | Maximum memory usage | Container is **OOM-killed** if it exceeds this |

```yaml
resources:
  requests:
    cpu: "100m"       # 0.1 CPU core
    memory: "128Mi"   # 128 mebibytes
  limits:
    cpu: "500m"       # 0.5 CPU core (throttled beyond this)
    memory: "256Mi"   # 256 MiB (OOM-killed beyond this)
```

### CPU Units

| Notation | Meaning |
|---|---|
| `1` | 1 full CPU core (1000 millicores) |
| `500m` | Half a CPU core (500 millicores) |
| `100m` | 0.1 CPU core |
| `10m` | 10 millicores (the smallest unit you can set is `1m`) |

### Memory Units

| Notation | Meaning |
|---|---|
| `128Mi` | 128 mebibytes (134,217,728 bytes) — **preferred** |
| `128M` | 128 megabytes (128,000,000 bytes) |
| `1Gi` | 1 gibibyte |
| `1G` | 1 gigabyte |

> Always use `Mi`/`Gi` (binary) notation to avoid confusion with SI prefixes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## LimitRanges — Per-Namespace Defaults

A `LimitRange` sets default resource values for containers that don't specify their own. It also
enforces minimum and maximum bounds.

```mermaid
graph LR
    LR[LimitRange in namespace] -->|injects defaults| C1[Container no resources set]
    LR -->|validates| C2[Container with resources]
    C2 -->|"rejected if outside min/max bounds"| API[API Server]
    C1 -->|defaults applied| API
```

### LimitRange Fields

| Field | Scope | Description |
|---|---|---|
| `default` | Container | Default `limits` if container doesn't set them |
| `defaultRequest` | Container | Default `requests` if container doesn't set them |
| `max` | Container / Pod | Maximum allowed value |
| `min` | Container / Pod | Minimum allowed value |
| `maxLimitRequestRatio` | Container | Max ratio of `limits` to `requests` |

### Example LimitRange

```bash
# Writes the LimitRange to default-limits.yaml (applied in the next block)
cat > default-limits.yaml <<'EOF'
apiVersion: v1
kind: LimitRange
metadata:
  name: default-limits
  namespace: my-app
spec:
  limits:
    # --- Container-level limits ---
    - type: Container
      # These defaults are applied to containers that don't specify resources
      default:
        cpu: "500m"
        memory: "256Mi"
      defaultRequest:
        cpu: "100m"
        memory: "128Mi"
      # Hard maximums — the LimitRanger admission plugin rejects anything higher
      max:
        cpu: "2"
        memory: "2Gi"
      # Hard minimums
      min:
        cpu: "10m"
        memory: "16Mi"

    # --- Pod-level limits (sum of all containers in the pod) ---
    - type: Pod
      max:
        cpu: "4"
        memory: "4Gi"
EOF
```

```bash
# jq formats the JSON output below (sudo dnf install -y jq if missing)
command -v jq >/dev/null || sudo dnf install -y jq

# Create the namespace (idempotent), then apply
kubectl create namespace my-app --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f default-limits.yaml   # written by the block above

# View effective limits
kubectl describe limitrange default-limits -n my-app

# Test: create a pod without resource spec — it will get the defaults
kubectl run test-defaults \
  --image=nginx:1.30-alpine \
  -n my-app \
  --restart=Never \
  -- sleep infinity

kubectl get pod test-defaults -n my-app \
  -o jsonpath='{.spec.containers[0].resources}' | jq .

# Clean up: the LimitRange would otherwise cap every later pod in my-app
kubectl delete pod test-defaults -n my-app --ignore-not-found
kubectl delete limitrange default-limits -n my-app --ignore-not-found
rm -f default-limits.yaml
```

> The lab file `labs/limit-range.yaml` is a separate, longer example in its own namespace `limits-demo`; its header lists its own commands.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ResourceQuotas — Per-Namespace Totals

A `ResourceQuota` caps the **total** resource consumption across all objects in a namespace.

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-quota
  namespace: team-a
spec:
  hard:
    # --- Compute resources ---
    requests.cpu: "2"          # Total CPU requests across all pods
    limits.cpu: "4"            # Total CPU limits across all pods
    requests.memory: "2Gi"     # Total memory requests
    limits.memory: "4Gi"       # Total memory limits

    # --- Object counts ---
    pods: "10"                 # Max number of pods
    services: "5"
    persistentvolumeclaims: "3"
    configmaps: "10"
    secrets: "20"
    services.loadbalancers: "1"
    services.nodeports: "0"    # Disallow NodePort services
```

> **k3s note:** a `LoadBalancer` Service also allocates node ports (ServiceLB uses them), so `services.nodeports: "0"` blocks LoadBalancer Services too. Raise the node port quota if the team needs the one LoadBalancer allowed above, or set `allocateLoadBalancerNodePorts: false` on Services whose load balancer does not need node ports (ServiceLB does).

### Checking Quota Usage

```bash
kubectl get resourcequota -n team-a
kubectl describe resourcequota team-quota -n team-a

# Example output:
# Name:                   team-quota
# Namespace:              team-a
# Resource                Used    Hard
# --------                ----    ----
# limits.cpu              1200m   4
# limits.memory           768Mi   4Gi
# pods                    3       10
# requests.cpu            300m    2
# requests.memory         384Mi   2Gi
```

### Quota Scopes

Quotas can be scoped to match only certain types of pods:

```yaml
spec:
  hard:
    pods: "5"
  # Only apply this quota to non-terminating pods
  # (Terminating/NotTerminating scopes accept only Exists or DoesNotExist)
  scopeSelector:
    matchExpressions:
      - operator: Exists
        scopeName: NotTerminating
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Namespace Resource Isolation

Combining LimitRange and ResourceQuota provides complete isolation between teams/applications.

```mermaid
graph TD
    subgraph "Cluster"
        subgraph "namespace: team-a"
            Q1["ResourceQuota CPU: 4 cores Memory: 8Gi Pods: 20"]
            L1["LimitRange Default: 100m/128Mi Max: 2/2Gi"]
        end
        subgraph "namespace: team-b"
            Q2["ResourceQuota CPU: 2 cores Memory: 4Gi Pods: 10"]
            L2["LimitRange Default: 50m/64Mi Max: 1/1Gi"]
        end
        subgraph "namespace: kube-system"
            NoQuota(["No quota — System pods need flexibility"])
        end
    end
```

### Template for Team Namespace Setup

```bash
# Create a namespace with quota and limits in one go
NS=team-a
kubectl create namespace "${NS}" --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace "${NS}" team="${NS}" environment=production --overwrite
kubectl apply -f - <<EOF
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-quota
  namespace: ${NS}
spec:
  hard:
    requests.cpu: "2"
    limits.cpu: "4"
    requests.memory: 2Gi
    limits.memory: 4Gi
    pods: "10"
---
apiVersion: v1
kind: LimitRange
metadata:
  name: default-limits
  namespace: ${NS}
spec:
  limits:
    - type: Container
      default: { cpu: 500m, memory: 256Mi }
      defaultRequest: { cpu: 100m, memory: 128Mi }
      max: { cpu: "2", memory: 2Gi }
      min: { cpu: 10m, memory: 16Mi }
EOF
kubectl describe resourcequota team-quota -n "${NS}"
```

When you are done, remove the example namespace with its quota and limits:

```bash
kubectl delete namespace team-a --ignore-not-found
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Horizontal Pod Autoscaler (HPA)

HPA automatically adjusts the number of pod replicas based on observed metrics. The example targets the `my-api` demo Deployment from [Module 13](../13_backup_and_dr/02_velero_backup.md#create-a-demo-workload).

```bash
cat > my-api-hpa.yaml <<'EOF'
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: my-api-hpa
  namespace: my-app
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: my-api
  minReplicas: 2
  maxReplicas: 10
  metrics:
    # Scale based on CPU utilization
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70    # Target 70% of requests.cpu
    # Scale based on memory utilization
    - type: Resource
      resource:
        name: memory
        target:
          type: Utilization
          averageUtilization: 80
  behavior:
    scaleUp:
      stabilizationWindowSeconds: 0    # Scale up immediately
      policies:
        - type: Pods
          value: 2
          periodSeconds: 60
    scaleDown:
      stabilizationWindowSeconds: 300  # Wait 5 min before scaling down
EOF
```

```bash
# HPA requires the Metrics Server (included in k3s)
if kubectl get deploy my-api -n my-app >/dev/null 2>&1; then
  kubectl apply -f my-api-hpa.yaml
  kubectl top pods -n my-app

  # Check HPA status (the targets show <unknown> for the first minute)
  kubectl get hpa -n my-app
  kubectl describe hpa my-api-hpa -n my-app
else
  echo "deployment my-api not found in my-app: create the Module 13 demo workload first"
fi
```

The HPA keeps at least two `my-api` replicas. Remove it when you are done, and scale the demo back to one replica:

```bash
kubectl delete hpa my-api-hpa -n my-app --ignore-not-found
kubectl scale deploy my-api -n my-app --replicas=1 2>/dev/null || true
rm -f my-api-hpa.yaml
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Vertical Pod Autoscaler (VPA)

VPA automatically adjusts pod `requests` and `limits` based on actual usage history. Unlike HPA,
VPA changes the pod size rather than the replica count.

> VPA is **not** bundled with k3s and must be installed separately.

```bash
# Install VPA, pinned to a release tag (needs git and openssl: sudo dnf install -y git openssl).
# The subshell keeps your shell in the current directory.
VPA_TAG=vertical-pod-autoscaler-1.8.1
[ -d ~/autoscaler ] || git clone --depth 1 --branch "$VPA_TAG" https://github.com/kubernetes/autoscaler.git ~/autoscaler
( cd ~/autoscaler/vertical-pod-autoscaler && ./hack/vpa-up.sh )
kubectl get pods -n kube-system | grep vpa
```

Then write and apply a VPA object for the `my-api` demo Deployment:

```bash
cat > my-api-vpa.yaml <<'EOF'
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: my-api-vpa
  namespace: my-app
spec:
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: my-api
  updatePolicy:
    updateMode: "Off"    # "Off" = recommend only (no auto-apply)
    # "Recreate" = apply recommendations by evicting pods
    # ("Auto" is deprecated; newer VPA also has "InPlaceOrRecreate")
    # "Initial" = apply at pod creation only
EOF
```

```bash
if kubectl get crd verticalpodautoscalers.autoscaling.k8s.io >/dev/null 2>&1 \
   && kubectl get deploy my-api -n my-app >/dev/null 2>&1; then
  kubectl apply -f my-api-vpa.yaml
  # View VPA recommendations (they appear after a few minutes of usage data)
  kubectl describe vpa my-api-vpa -n my-app
  # Look for the "Recommendation" section
else
  echo "needs VPA installed (block above) and the my-api demo Deployment"
fi
```

When you are done, remove the VPA object and VPA itself (it runs three pods, which a 4 GB node notices):

```bash
kubectl delete -f my-api-vpa.yaml --ignore-not-found 2>/dev/null; rm -f my-api-vpa.yaml
[ -d ~/autoscaler ] && ( cd ~/autoscaler/vertical-pod-autoscaler && ./hack/vpa-down.sh ) && rm -rf ~/autoscaler
```

> **HPA + VPA conflict:** Do not use both HPA (CPU-based) and VPA (Auto) on the same deployment.
> They will fight each other. Use HPA for scaling replicas and VPA in "Off" mode for sizing guidance.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Priority Classes

Priority classes determine which pods are scheduled first and which are evicted when resources are
scarce.

```yaml
# High-priority class for production workloads
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: high-priority
value: 1000
globalDefault: false
description: "Production workloads — preempts best-effort pods"

---
# Default class for standard workloads
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: standard
value: 500
globalDefault: true
description: "Default priority for regular workloads"

---
# Low-priority for batch / background jobs
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: low-priority
value: 100
description: "Background batch jobs — first to be evicted"
preemptionPolicy: Never   # Won't preempt other pods to get scheduled
```

### Using Priority Classes

```yaml
spec:
  priorityClassName: high-priority
  containers:
    - name: app
      image: my-app:1.0.0
```

### Built-in System Priority Classes

| Name | Value | Description |
|---|---|---|
| `system-cluster-critical` | 2000000000 | Reserved for critical cluster components |
| `system-node-critical` | 2000001000 | Reserved for critical node components |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Quality of Service Classes

Kubernetes automatically assigns a Quality of Service (QoS) class to every pod based on its resource
configuration. QoS determines eviction order under memory pressure.

| QoS Class | Criteria | Eviction Order |
|---|---|---|
| `Guaranteed` | Every container has equal `requests` = `limits` for both CPU and memory | Last |
| `Burstable` | At least one container has requests or limits, but not Guaranteed | Middle |
| `BestEffort` | No container has any requests or limits | First |

```mermaid
graph TD
    P([Pod]) --> Q1{"All containers have requests = limits for CPU AND memory?"}
    Q1 -->|Yes| Guaranteed["QoS: Guaranteed Evicted last"]
    Q1 -->|No| Q2{"At least one container has any requests or limits?"}
    Q2 -->|Yes| Burstable["QoS: Burstable Evicted second"]
    Q2 -->|No| BestEffort["QoS: BestEffort Evicted first"]

    style Guaranteed fill:#d4edda,stroke:#28a745
    style Burstable fill:#fff3cd,stroke:#ffc107
    style BestEffort fill:#f8d7da,stroke:#dc3545
```

### Guaranteed QoS Example

```yaml
resources:
  requests:
    cpu: "500m"
    memory: "256Mi"
  limits:
    cpu: "500m"     # exactly equal to requests
    memory: "256Mi" # exactly equal to requests
```

### Checking a Pod's QoS Class

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

kubectl get pod "${POD}" -o jsonpath='{.status.qosClass}'
# Guaranteed | Burstable | BestEffort
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## k3s-Specific Resource Considerations

### Server Node Overhead

In k3s, the server node runs both the Kubernetes control plane components and, by default, can also
schedule workloads. The k3s server process itself consumes resources that must be accounted for.

**Typical k3s server overhead (single-node):**

| Component | CPU | Memory |
|---|---|---|
| k3s server (API, controller, scheduler) | 100–300m | 256–512Mi |
| containerd | 50–100m | 64–128Mi |
| flannel / CoreDNS | 50–100m | 64–128Mi |
| **Total overhead** | **~300–500m** | **~400–768Mi** |

**Recommendation:** Reserve at least **1 CPU core** and **1 Gi memory** for the k3s server process
on dedicated server nodes.

### Preventing Workloads from Running on Server Nodes

> **Multi-node clusters only.** On the single-node course cluster this taint leaves every new pod
> without the toleration `Pending`, including later lab workloads. The block below needs `NODE`
> set to a server node name and refuses to run on a one-node cluster. To undo it, run
> `kubectl taint nodes "$NODE" node-role.kubernetes.io/control-plane:NoSchedule-`.

```bash
NODE="REPLACE_ME"   # a SERVER node name, from `kubectl get nodes`
if [ "$NODE" = REPLACE_ME ]; then
  echo "set NODE first"
elif [ "$(kubectl get nodes --no-headers | wc -l)" -le 1 ]; then
  echo "single-node cluster: the taint would leave new pods Pending; skipped"
else
  # Taint server nodes to prevent user workloads
  kubectl taint nodes "${NODE}" \
    node-role.kubernetes.io/control-plane:NoSchedule
fi

# Or add the taint via k3s config (applied at startup):
# /etc/rancher/k3s/config.yaml
# node-taint:
#   - "node-role.kubernetes.io/control-plane:NoSchedule"
```

### SQLite Performance Limits

Single-node k3s with SQLite can become a bottleneck at scale:

| Scenario | SQLite | Embedded etcd |
|---|---|---|
| < 100 nodes, < 1000 pods | Suitable | Suitable |
| 100–500 nodes | Degraded | Suitable |
| > 500 nodes | Not recommended | Suitable |

If you hit SQLite performance limits, migrate to embedded etcd. k3s converts an existing SQLite datastore in place when you restart the server with `--cluster-init`:

> **Warning — one-way change.** After the migration the server runs embedded etcd and cannot go back to SQLite without restoring a backup. On a 4 GB course node etcd also uses more RAM and disk I/O. The block backs up the SQLite datastore first.

**Own VM only, not the course node.** The rest of the course (the Lesson 01 rollback, the Module 13 SQLite backups) expects SQLite. The block runs only if you set `MIGRATE=yes`.

```bash
( MIGRATE=REPLACE_ME   # set to yes only on a node you can rebuild
  [ "$MIGRATE" = yes ] || { echo "Skipped: the course node stays on SQLite"; exit 0; }
  # 1. Back up the SQLite datastore (Module 13, Lesson 01)
  sudo systemctl stop k3s
  if sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-etcd-$(date +%Y%m%d-%H%M%S)" &&
     sudo cp /var/lib/rancher/k3s/server/token /root/k3s-token-pre-etcd; then
    # 2. Turn on embedded etcd (only once the backup succeeded)
    sudo mkdir -p /etc/rancher/k3s/config.yaml.d
    echo 'cluster-init: true' | sudo tee /etc/rancher/k3s/config.yaml.d/50-cluster-init.yaml
  else
    echo "BACKUP FAILED: not migrating, starting k3s unchanged"
  fi
  sudo systemctl start k3s
  # k3s migrates the SQLite data into embedded etcd on startup
  kubectl wait --for=condition=Ready nodes --all --timeout=300s )
```

### k3s Memory Optimisation Flags

```yaml
# /etc/rancher/k3s/config.yaml.d/60-watch-cache.yaml
# ⚠ ADVANCED / LAST RESORT: disabling the watch cache lowers apiserver RAM but shifts
# read load onto the datastore (kine/etcd) and usually makes a small node SLOWER.
# Prefer reducing object count or moving to embedded etcd before reaching for this.
# The "+" appends to kube-apiserver-arg from config.yaml and earlier drop-ins.
# Without it this file REPLACES the list and drops flags such as Module 09's
# encryption-provider-config (encrypted Secrets become unreadable).
kube-apiserver-arg+:
  - "watch-cache=false"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Kubernetes — Resource Management for Pods](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [Kubernetes — Quality of Service Classes](https://kubernetes.io/docs/concepts/workloads/pods/pod-qos/)
- [Kubernetes — Horizontal Pod Autoscaling](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

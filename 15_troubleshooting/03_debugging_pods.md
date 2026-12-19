# Debugging Pods
> Module 15 · Lesson 03 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Pod Debug Decision Tree](#pod-debug-decision-tree)
2. [Pod Lifecycle](#pod-lifecycle)
   - [Phase Transitions](#phase-transitions)
3. [What kubectl describe pod Reveals](#what-kubectl-describe-pod-reveals)
   - [Key Fields to Check](#key-fields-to-check)
4. [Pod Status Cheat Sheet](#pod-status-cheat-sheet)
5. [Pending Pods — Diagnosis](#pending-pods--diagnosis)
   - [1. Insufficient Resources](#1-insufficient-resources)
   - [2. Node Selector or Affinity Mismatch](#2-node-selector-or-affinity-mismatch)
   - [3. PVC Not Bound](#3-pvc-not-bound)
   - [4. Taint / Toleration Mismatch](#4-taint--toleration-mismatch)
6. [CrashLoopBackOff — Diagnosis](#crashloopbackoff--diagnosis)
   - [Reading Exit Codes](#reading-exit-codes)
   - [Diagnosing with Logs](#diagnosing-with-logs)
   - [Debugging a Crash-Looping Container](#debugging-a-crash-looping-container)
   - [Init Container Failures](#init-container-failures)
7. [ImagePullBackOff — Diagnosis](#imagepullbackoff--diagnosis)
   - [Cause 1: Registry Unreachable](#cause-1-registry-unreachable)
   - [Cause 2: Wrong Image Name or Tag](#cause-2-wrong-image-name-or-tag)
   - [Cause 3: Missing imagePullSecret](#cause-3-missing-imagepullsecret)
   - [Cause 4: Docker Hub Rate Limits](#cause-4-docker-hub-rate-limits)
8. [OOMKilled — Diagnosis](#oomkilled--diagnosis)
   - [Reading the OOM Event](#reading-the-oom-event)
   - [Checking dmesg for OOM Messages](#checking-dmesg-for-oom-messages)
   - [Profiling Memory Usage](#profiling-memory-usage)
   - [Setting Memory Requests and Limits](#setting-memory-requests-and-limits)
   - [Common OOMKilled Causes](#common-oomkilled-causes)
9. [Stuck Terminating Pods](#stuck-terminating-pods)
   - [Why Pods Get Stuck Terminating](#why-pods-get-stuck-terminating)
   - [Force Deleting a Stuck Pod](#force-deleting-a-stuck-pod)
   - [Diagnosing Volume-Related Stuck Termination](#diagnosing-volume-related-stuck-termination)
10. [Resource Contention](#resource-contention)
   - [CPU Throttling](#cpu-throttling)
   - [Memory Pressure and Eviction](#memory-pressure-and-eviction)
   - [QoS Classes](#qos-classes)
   - [kubectl top — Live Resource Usage](#kubectl-top--live-resource-usage)
11. [kubectl exec — Running Commands in a Container](#kubectl-exec--running-commands-in-a-container)
   - [When exec Fails](#when-exec-fails)
12. [Debugging with Ephemeral Containers](#debugging-with-ephemeral-containers)
   - [Debug a Running Pod (No Shell Required)](#debug-a-running-pod-no-shell-required)
   - [netshoot as Debug Sidecar](#netshoot-as-debug-sidecar)
   - [Debug a Crashed Pod (CrashLoopBackOff)](#debug-a-crashed-pod-crashloopbackoff)
   - [Debug a Node via a Privileged Pod](#debug-a-node-via-a-privileged-pod)
13. [kubectl cp — Copying Files](#kubectl-cp--copying-files)
14. [kubectl port-forward — Direct Port Access](#kubectl-port-forward--direct-port-access)
   - [Examples](#examples)
15. [kubectl run — Temporary Debug Pods](#kubectl-run--temporary-debug-pods)
16. [Inspecting Running Processes](#inspecting-running-processes)
   - [From Inside the Container](#from-inside-the-container)
   - [From the Node (via crictl)](#from-the-node-via-crictl)
17. [Accessing the Node Filesystem from a Pod](#accessing-the-node-filesystem-from-a-pod)
18. [Kubernetes Debug Profiles](#kubernetes-debug-profiles)
   - [Step-by-Step Debug Workflow Example](#step-by-step-debug-workflow-example)
19. [Further Reading](#further-reading)

---

## Pod Debug Decision Tree

Start here. Routing yourself to the correct diagnosis path immediately saves significant time during
incidents.

```mermaid
flowchart TD
    START(["Pod is not working as expected"])
    S1["kubectl describe pod<br/>read Events section"]
    S2{"What is the<br/>pod status?"}

    P1["PENDING<br/>Scheduling issue"]
    P2["CrashLoopBackOff<br/>Application crash"]
    P3["OOMKilled<br/>Memory limit exceeded"]
    P4["ImagePullBackOff<br/>Registry / image issue"]
    P5["Terminating<br/>(stuck)"]
    P6["Running but<br/>app not responding"]

    D1["Check: resources insufficient<br/>node selector / affinity<br/>PVC not bound<br/>taint / toleration"]
    D2["Check: exit code<br/>kubectl logs --previous<br/>init container failures"]
    D3["Check: memory limits<br/>dmesg OOM messages<br/>container metrics"]
    D4["Check: image name / tag<br/>registry reachability<br/>imagePullSecret"]
    D5["Check: finalizers<br/>force delete if safe"]
    D6["kubectl exec or debug<br/>port-forward + curl<br/>readiness probe"]

    START --> S1 --> S2
    S2 -->|"Pending"| P1 --> D1
    S2 -->|"CrashLoopBackOff"| P2 --> D2
    S2 -->|"OOMKilled"| P3 --> D3
    S2 -->|"ImagePullBackOff<br/>ErrImagePull"| P4 --> D4
    S2 -->|"Terminating"| P5 --> D5
    S2 -->|"Running"| P6 --> D6
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pod Lifecycle

Understanding the normal pod lifecycle helps you distinguish expected state transitions from genuine
failures.

```mermaid
sequenceDiagram
    participant User as "User / Controller"
    participant API as "API Server"
    participant Sched as "Scheduler"
    participant Kubelet as "Kubelet (node)"
    participant CRI as "containerd"

    User->>API: create Pod (or Deployment creates ReplicaSet)
    API->>API: validate + persist to etcd
    API-->>Sched: pod pending (unbound)
    Sched->>Sched: evaluate node affinity,<br/>resources, taints
    Sched->>API: bind pod to node-1
    API->>Kubelet: pod assigned to node-1
    Kubelet->>CRI: pull image
    CRI-->>Kubelet: image ready
    Kubelet->>CRI: create + start container
    CRI-->>Kubelet: container running
    Kubelet->>API: update pod phase = Running
    Note over Kubelet: probe loop begins
    Kubelet->>CRI: readiness probe (HTTP / exec / TCP)
    CRI-->>Kubelet: probe result
    Note over Kubelet: pod marked Ready when probe passes
    Kubelet->>API: pod Ready = true
    Note over API,Kubelet: ... pod runs normally ...
    User->>API: delete Pod
    API->>Kubelet: graceful termination (SIGTERM)
    Kubelet->>CRI: stop container (terminationGracePeriodSeconds)
    CRI-->>Kubelet: container stopped
    Kubelet->>API: pod phase = Succeeded / Failed
    API->>API: GC pod after TTL
```

### Phase Transitions

| Phase | Meaning |
|---|---|
| `Pending` | Created but not yet scheduled or containers not started |
| `Running` | At least one container is running |
| `Succeeded` | All containers exited with code 0 (Jobs) |
| `Failed` | All containers exited, at least one non-zero |
| `Unknown` | Node communication lost — pod state unknown |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What kubectl describe pod Reveals

`kubectl describe pod` is your single richest source of pod diagnostic data. It combines the pod
spec, status, conditions, and events into one view.

```mermaid
graph LR
    DESC["kubectl describe pod"]

    subgraph "Status Section"
        PH["Phase<br/>(Pending / Running / Failed)"]
        CO["Conditions<br/>(Scheduled / Initialized / Ready)"]
        CS["containerStatuses<br/>(state, restartCount, imageID)"]
        LS["lastState<br/>(previous container termination)"]
    end

    subgraph "Events Section"
        EV1["Scheduled<br/>(which node)"]
        EV2["Pulling / Pulled<br/>(image events)"]
        EV3["Created / Started<br/>(container lifecycle)"]
        EV4["BackOff / Failed<br/>(errors)"]
        EV5["Unhealthy<br/>(probe failures)"]
        EV6["FailedMount<br/>(volume issues)"]
    end

    DESC --> PH
    DESC --> CO
    DESC --> CS
    DESC --> LS
    DESC --> EV1
    DESC --> EV2
    DESC --> EV3
    DESC --> EV4
    DESC --> EV5
    DESC --> EV6
```

### Key Fields to Check

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$NS" != REPLACE_ME ] || echo "set POD NS first"

kubectl describe pod "${POD}" -n "${NS}"

# What to look for in the output:
#
# Status:          Running / Pending / Terminating
# Conditions:
#   Type               Status
#   Initialized        True
#   Ready              False    <- pod not ready
#   ContainersReady    False
#   PodScheduled       True
#
# Containers:
#   my-container:
#     State:          Waiting
#       Reason:       CrashLoopBackOff
#     Last State:     Terminated
#       Reason:       Error
#       Exit Code:    1         <- non-zero = application error
#     Restart Count:  5
#
# Events:
#   Warning  BackOff         2m    kubelet  Back-off restarting failed container
#   Warning  FailedMount     5m    kubelet  MountVolume.SetUp failed for volume "data"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pod Status Cheat Sheet

| Status / Condition | Meaning | First Diagnostic Step |
|---|---|---|
| `Pending` | Pod created but not running | `kubectl describe pod` — check Events |
| `ContainerCreating` | Image pulling or volume mounting | `kubectl describe pod` — check FailedMount events |
| `Running` | Container(s) running | Check readiness, liveness probes |
| `CrashLoopBackOff` | Container keeps crashing | `kubectl logs --previous` |
| `OOMKilled` | Container killed — memory limit exceeded | `kubectl describe pod` — check Exit Code 137 |
| `Error` | Container exited with non-zero code | `kubectl logs` for application error |
| `Completed` | Container exited with code 0 (Job/init container) | Normal — check if expected |
| `ImagePullBackOff` | Image pull failing with backoff | `kubectl describe pod` — check image name + Events |
| `ErrImagePull` | Image pull failed (first attempt) | `kubectl describe pod` — check registry |
| `Terminating` | Pod being deleted | Check for stuck finalizers |
| `Unknown` | kubelet can't report status | Check node health |
| `Init:0/1` | Init container running / waiting | `kubectl logs -c <init-container>` |
| `Init:CrashLoopBackOff` | Init container crash-looping | `kubectl logs -c <init-container> -p` |
| `PodInitializing` | Init containers done, main starting | Usually transient — wait |
| `Unschedulable` | Scheduler can't place pod | `kubectl describe pod` — check FailedScheduling |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Pending Pods — Diagnosis

A pod stuck in `Pending` means the scheduler could not place it on a node. There are four common
causes.

### 1. Insufficient Resources

The pod's resource requests exceed what any node has available.

```bash
command -v jq >/dev/null || sudo dnf install -y jq   # jq is used below
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check the event message
kubectl describe pod "${POD}" | grep -A5 "Events:"
# Warning  FailedScheduling  ...  0/3 nodes are available:
#   1 Insufficient cpu, 2 Insufficient memory

# Check what each node has available
kubectl describe nodes | grep -A5 "Allocated resources:"

# Check the pod's requests
kubectl get pod "${POD}" -o json | jq \
  '.spec.containers[].resources'

# Fix: either reduce requests, add nodes, or free up resources
```

### 2. Node Selector or Affinity Mismatch

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
REQUIRED_LABEL="${REQUIRED_LABEL:-REPLACE_ME}"
KEY="${KEY:-REPLACE_ME}"
VALUE="${VALUE:-REPLACE_ME}"
DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ] || [ "$REQUIRED_LABEL" = REPLACE_ME ] || [ "$KEY" = REPLACE_ME ] || [ "$VALUE" = REPLACE_ME ] || [ "$DEPLOYMENT_NAME" = REPLACE_ME ]; then
  echo "set POD REQUIRED_LABEL KEY VALUE DEPLOYMENT_NAME first"
else
  # Check if a nodeSelector is set
  kubectl get pod "${POD}" -o json | jq '.spec.nodeSelector'

  # Check if nodes have the required label
  kubectl get nodes --show-labels | grep "${REQUIRED_LABEL}"

  # Fix: add the label to a node
  kubectl label node "${NODE}" "${KEY}"="${VALUE}"

  # Or remove the nodeSelector if it was set incorrectly
  kubectl patch deployment "${DEPLOYMENT_NAME}" \
    --type=json \
    -p='[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
fi
```

### 3. PVC Not Bound

A pod requiring a PVC will stay Pending until the PVC is bound to a PV.

```bash
# Set these to your own values first (or export them once in your shell):
NS="${NS:-REPLACE_ME}"
[ "$NS" != REPLACE_ME ] || echo "set NS first"

# Check PVC status
kubectl get pvc -n "${NS}"
# NAME      STATUS    VOLUME   CAPACITY   ACCESS MODES
# my-data   Pending   <none>   <none>                   <- Pending means no PV found

# Why is the PVC pending?
kubectl describe pvc my-data -n "${NS}"
# Events:
#   Warning  ProvisioningFailed  ...  storageclass.storage.k8s.io "my-sc" not found

# Fix: check StorageClass exists
kubectl get storageclass

# Check if a default StorageClass is set
kubectl get storageclass -o json | jq '.items[] | select(.metadata.annotations."storageclass.kubernetes.io/is-default-class" == "true") | .metadata.name'
```

### 4. Taint / Toleration Mismatch

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
KEY="${KEY:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ] || [ "$KEY" = REPLACE_ME ]; then
  echo "set POD KEY first"
else
  # Check node taints
  kubectl describe node "${NODE}" | grep -A5 "Taints:"
  # Taints: node-role.kubernetes.io/control-plane:NoSchedule

  # Check pod tolerations
  kubectl get pod "${POD}" -o json | jq '.spec.tolerations'

  # Fix: add a toleration to the pod spec
  # (or remove the taint from the node if appropriate)
  kubectl taint nodes "${NODE}" "${KEY}"-    # remove a taint
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CrashLoopBackOff — Diagnosis

`CrashLoopBackOff` means the container keeps crashing and Kubernetes is applying exponential backoff
before each restart attempt. The backoff doubles from 10s up to 5 minutes.

### Reading Exit Codes

The exit code is the most important clue. Check it in `kubectl describe pod`:

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

kubectl describe pod "${POD}" | grep "Exit Code"
# Exit Code: 137
```

| Exit Code | Meaning | Common Cause |
|---|---|---|
| `0` | Clean exit | Container completed successfully (not a crash) |
| `1` | Generic application error | Check application logs |
| `2` | Misuse of shell builtin | Check entrypoint / command |
| `126` | Permission denied (can't execute) | File not executable |
| `127` | Command not found | Wrong image or path |
| `128` | Invalid argument to exit | Check entrypoint |
| `137` | SIGKILL (128+9) | OOM killed or manually killed |
| `143` | SIGTERM (128+15) | Graceful shutdown — may be readiness / liveness probe timeout |

### Diagnosing with Logs

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
INIT_CONTAINER="${INIT_CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] && [ "$INIT_CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER INIT_CONTAINER first"

# Get logs from the current container run
kubectl logs "${POD}"

# Get logs from the PREVIOUS (crashed) container run
kubectl logs "${POD}" --previous
kubectl logs "${POD}" -p --tail=100

# Get previous logs for a specific container
kubectl logs "${POD}" -c "${CONTAINER}" --previous

# Get previous logs for an init container
kubectl logs "${POD}" -c "${INIT_CONTAINER}" --previous
```

### Debugging a Crash-Looping Container

If the container exits too fast to exec into, create a debug copy with the command overridden:

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$NAME" != REPLACE_ME ] && [ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set NAME POD CONTAINER first"

# Create a debug copy with 'sleep infinity' as the command
# --container=$NAME replaces that container's command in the copy.
# Without it, kubectl debug ADDS a new container, and the exec below
# lands in the original (still crashing) container.
kubectl debug "${POD}" \
  --copy-to=debug-copy \
  --container="${CONTAINER}" \
  -- sleep infinity

# Exec into the debug copy
kubectl exec -it debug-copy -- /bin/sh

# Manually run the original entrypoint to see the error
/app/entrypoint.sh   # or whatever the original command was

# Clean up
kubectl delete pod debug-copy
```

### Init Container Failures

Init containers run sequentially before main containers start. If one fails, the pod stays in
`Init:CrashLoopBackOff`.

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
INIT_CONTAINER="${INIT_CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$INIT_CONTAINER" != REPLACE_ME ] || echo "set POD INIT_CONTAINER first"

# List all init containers
kubectl describe pod "${POD}" | grep -A3 "Init Containers:"

# Get logs from the failing init container
kubectl logs "${POD}" -c "${INIT_CONTAINER}"
kubectl logs "${POD}" -c "${INIT_CONTAINER}" --previous

# Common init container failures:
# - Database migration job fails
# - Config file not found (missing ConfigMap/Secret mount)
# - Network connectivity check fails (wait-for script times out)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ImagePullBackOff — Diagnosis

`ImagePullBackOff` (and `ErrImagePull` for the first attempt) means containerd could not pull the
container image. Like `CrashLoopBackOff`, exponential backoff applies between retry attempts.

### Cause 1: Registry Unreachable

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check the event message for details
kubectl describe pod "${POD}" | grep -A10 "Events:"
# Failed to pull image "registry.example.com/my-app:1.0": rpc error:
# code = Unknown desc = failed to pull and unpack image:
# dial tcp: lookup registry.example.com: no such host

# Test registry connectivity from a node
kubectl run net-test --rm -it --restart=Never --image=busybox:1.38 -- \
  wget -qO- https://registry.example.com/v2/

# Check DNS resolution for the registry
kubectl run dns-test --rm -it --restart=Never --image=busybox:1.38 -- \
  nslookup registry.example.com
```

### Cause 2: Wrong Image Name or Tag

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
IMAGE="${IMAGE:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$IMAGE" != REPLACE_ME ] || echo "set POD IMAGE first"

# Check the exact image specified
kubectl get pod "${POD}" -o json | jq '.spec.containers[].image'

# Common mistakes:
# - registry.example.com/my-app:lates  (typo in tag name)
# - my-app:v2.0 (tag doesn't exist in registry)
# - nginx:alpine-3.18 (non-existent variant)

# Verify the image exists (test from node with crictl)
sudo /usr/local/bin/k3s crictl pull "${IMAGE}"
```

### Cause 3: Missing imagePullSecret

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
NS="${NS:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ] || [ "$NS" = REPLACE_ME ]; then
  echo "set POD NS first"
else
  # Check if the pod specifies an imagePullSecret
  kubectl get pod "${POD}" -o json | jq '.spec.imagePullSecrets'
  # null  <- no secret specified

  # Check if the ServiceAccount has an imagePullSecret
  kubectl get serviceaccount default -n "${NS}" -o json | jq '.imagePullSecrets'

  # Create the pull secret
  kubectl create secret docker-registry my-registry-secret \
    --docker-server=registry.example.com \
    --docker-username=my-user \
    --docker-password=my-password \
    --namespace="${NS}"

  # Add to the pod spec (or patch the ServiceAccount for all pods in the namespace)
  kubectl patch serviceaccount default -n "${NS}" \
    -p '{"imagePullSecrets": [{"name": "my-registry-secret"}]}'
fi
```

### Cause 4: Docker Hub Rate Limits

Docker Hub imposes pull rate limits on unauthenticated and free accounts. This is a common
cause of `ImagePullBackOff` in CI/CD and multi-node clusters.

```bash
# Set these to your own values first (or export them once in your shell):
YOUR_DOCKERHUB_USERNAME="${YOUR_DOCKERHUB_USERNAME:-REPLACE_ME}"
YOUR_DOCKERHUB_PASSWORD="${YOUR_DOCKERHUB_PASSWORD:-REPLACE_ME}"
if [ "$YOUR_DOCKERHUB_USERNAME" = REPLACE_ME ] || [ "$YOUR_DOCKERHUB_PASSWORD" = REPLACE_ME ]; then
  echo "set YOUR_DOCKERHUB_USERNAME YOUR_DOCKERHUB_PASSWORD first"
else
  # Symptom in events:
  # toomanyrequests: You have reached your pull rate limit.

  # Fix: authenticate to Docker Hub
  kubectl create secret docker-registry dockerhub-creds \
    --docker-server=https://index.docker.io/v1/ \
    --docker-username="${YOUR_DOCKERHUB_USERNAME}" \
    --docker-password="${YOUR_DOCKERHUB_PASSWORD}"

  # Or use a registry mirror / cache (configured at containerd level):
  # /etc/rancher/k3s/registries.yaml
  # mirrors:
  #   docker.io:
  #     endpoint:
  #       - "https://my-registry-mirror.example.com"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## OOMKilled — Diagnosis

`OOMKilled` means the Linux OOM (Out-of-Memory) killer terminated the container because it exceeded
its memory limit. The exit code is always `137` (SIGKILL = signal 9, 128+9).

### Reading the OOM Event

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check exit code and reason
kubectl describe pod "${POD}" | grep -B2 -A5 "Last State"
# Last State:     Terminated
#   Reason:       OOMKilled
#   Exit Code:    137
#   Started:      Mon, 25 Mar 2026 10:00:00 +0000
#   Finished:     Mon, 25 Mar 2026 10:01:30 +0000

# Check the memory limit configured
kubectl get pod "${POD}" -o json | jq \
  '.spec.containers[] | {name: .name, limits: .resources.limits, requests: .resources.requests}'
```

### Checking dmesg for OOM Messages

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# On the node where the pod ran:
dmesg -T | grep -i "oom\|out of memory\|killed process"
# [Mon Mar 25 10:01:30 2026] Out of memory: Kill process 12345 (node) score 900 or sacrifice child
# [Mon Mar 25 10:01:30 2026] Killed process 12345 (node) total-vm:2048000kB, anon-rss:1536000kB

# Check which node the pod ran on
kubectl get pod "${POD}" -o wide
# NAME       READY   STATUS      RESTARTS   AGE   IP          NODE
# my-app-0   0/1     OOMKilled   3          10m   10.0.0.5    worker-1
```

### Profiling Memory Usage

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check actual memory usage (requires metrics-server)
kubectl top pod "${POD}"
kubectl top pod "${POD}" --containers

# Check memory usage over time (if Prometheus is installed)
# PromQL: container_memory_working_set_bytes{pod="my-app-0"}

# From inside the container (if still running):
kubectl exec "${POD}" -- cat /proc/meminfo
kubectl exec "${POD}" -- cat /sys/fs/cgroup/memory.max
kubectl exec "${POD}" -- cat /sys/fs/cgroup/memory.current
```

### Setting Memory Requests and Limits

```yaml
# Correct resource configuration
resources:
  requests:
    memory: "256Mi"    # Scheduler uses this for placement
    cpu: "100m"
  limits:
    memory: "512Mi"    # OOM killer triggers at this threshold
    cpu: "500m"

# Rules of thumb:
# - Set requests to the normal working set memory
# - Set limits to 1.5x–2x the requests (headroom for spikes)
# - Start without limits if unsure, profile, then set them
# - Never set memory limits lower than requests
```

### Common OOMKilled Causes

| Cause | Diagnosis | Fix |
|---|---|---|
| Memory leak | Gradual increase in usage over time | Fix the leak; increase limit temporarily |
| Insufficient limit | Usage spikes exceed limit | Increase `resources.limits.memory` |
| JVM heap not bounded | Java apps default to 25% of physical RAM | Set `-Xmx` via env var |
| Memory-intensive operation | Bulk processing, large file loads | Increase limit or batch smaller chunks |
| Shared node memory pressure | Other pods consuming memory | Tune `requests` so scheduler spreads pods |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Stuck Terminating Pods

A pod stuck in `Terminating` is usually caused by a finalizer that has not been cleared, or a
volume that failed to unmount.

### Why Pods Get Stuck Terminating

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check if the pod has finalizers
kubectl get pod "${POD}" -o json | jq '.metadata.finalizers'
# ["foregroundDeletion", "my-custom-controller/cleanup"]

# Check the deletion timestamp (non-null means it's being deleted)
kubectl get pod "${POD}" -o json | jq '.metadata.deletionTimestamp'
# "2026-03-25T10:00:00Z"   <- pod has been requested to delete

# Check Events for volume unmount failures
kubectl describe pod "${POD}" | grep -A20 "Events:"
# Warning  FailedUnmount  ...  error unmounting: ...
```

### Force Deleting a Stuck Pod

> **Warning:** Force deletion bypasses the graceful shutdown sequence and may leave orphaned
> resources. Only use this after confirming the pod's workload is not running.

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ]; then
  echo "set POD first"
else
  # Force delete (sets gracePeriod to 0 and removes finalizers via --force)
  kubectl delete pod "${POD}" --force --grace-period=0

  # If the pod still appears after force delete, remove the finalizer manually
  kubectl patch pod "${POD}" \
    -p '{"metadata":{"finalizers":[]}}' \
    --type=merge
fi
```

### Diagnosing Volume-Related Stuck Termination

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
POD_UID="${POD_UID:-REPLACE_ME}"
PVC="${PVC:-REPLACE_ME}"
if [ "$POD" = REPLACE_ME ] || [ "$POD_UID" = REPLACE_ME ] || [ "$PVC" = REPLACE_ME ]; then
  echo "set POD POD_UID PVC first"
else
  # Common cause: NFS/CSI volume stuck in unmounting state
  kubectl describe pod "${POD}" | grep -i "unmount\|detach\|volume"

  # On the node, check for stuck mount processes
  sudo lsof /var/lib/kubelet/pods/"${POD_UID}"/volumes/

  # If an NFS mount is stuck, unmount it manually (only after pod is safe to remove)
  sudo umount -lf /var/lib/kubelet/pods/"${POD_UID}"/volumes/kubernetes.io~nfs/"${PVC}"
fi
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Resource Contention

Resource contention manifests as degraded application performance, throttled CPU, or evicted pods
rather than outright crashes.

### CPU Throttling

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check CPU throttling (requires metrics-server for top, Prometheus for throttle ratio)
kubectl top pod "${POD}" --containers

# Prometheus query for CPU throttle ratio:
# rate(container_cpu_throttled_seconds_total{pod="my-app-0"}[5m])
# / rate(container_cpu_usage_seconds_total{pod="my-app-0"}[5m])

# Check CPU limits
kubectl get pod "${POD}" -o json | jq \
  '.spec.containers[] | {name: .name, cpuLimit: .resources.limits.cpu, cpuRequest: .resources.requests.cpu}'

# CPU throttling fix:
# - Increase CPU limits
# - Or remove CPU limits entirely (no throttle but no isolation)
# - Profile the application for CPU hotspots
```

### Memory Pressure and Eviction

When a node is under memory pressure, the kubelet starts evicting pods in priority order (BestEffort
first, then Burstable, then Guaranteed).

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check for node memory pressure
kubectl describe node "${NODE}" | grep "MemoryPressure"

# Check eviction events
kubectl get events -A --field-selector reason=Evicted

# Check if a pod was evicted
kubectl describe pod "${POD}" | grep -i evict

# Prevent critical pods from being evicted
# Set PriorityClass and ensure Guaranteed QoS (requests == limits)
```

### QoS Classes

Kubernetes assigns a QoS class to every pod based on resource configuration:

| QoS Class | Criteria | Eviction Priority |
|---|---|---|
| `Guaranteed` | All containers have requests == limits | Evicted last |
| `Burstable` | Some containers have requests set | Evicted second |
| `BestEffort` | No containers have requests or limits | Evicted first |

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

# Check a pod's QoS class
kubectl get pod "${POD}" -o json | jq '.status.qosClass'
# "Burstable"

# To make a pod Guaranteed QoS:
resources:
  requests:
    cpu: "500m"
    memory: "512Mi"
  limits:
    cpu: "500m"       # limits must equal requests for Guaranteed
    memory: "512Mi"
```

### kubectl top — Live Resource Usage

```bash
# Node-level resource usage
kubectl top nodes

# Pod-level resource usage (all namespaces)
kubectl top pods -A

# Container-level breakdown
kubectl top pods -A --containers

# Sort by memory
kubectl top pods -A --sort-by=memory

# Sort by CPU
kubectl top pods -A --sort-by=cpu
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl exec — Running Commands in a Container

`kubectl exec` runs a command inside a running container. Use it to inspect the container's
filesystem, environment, and process state.

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Open an interactive shell
kubectl exec -it "${POD}" -- /bin/sh
kubectl exec -it "${POD}" -- /bin/bash

# Exec into a specific container in a multi-container pod
kubectl exec -it "${POD}" -c "${CONTAINER}" -- /bin/sh

# Run a one-off command (non-interactive)
kubectl exec "${POD}" -- env
kubectl exec "${POD}" -- cat /etc/config/app.yaml
kubectl exec "${POD}" -- ps aux
kubectl exec "${POD}" -- ls -la /app

# Check network configuration inside the container
kubectl exec "${POD}" -- ip addr
kubectl exec "${POD}" -- netstat -tlpn
kubectl exec "${POD}" -- ss -tlpn

# Test connectivity to a service from inside the container
kubectl exec "${POD}" -- wget -qO- http://my-service.my-namespace.svc.cluster.local/
```

### When exec Fails

If the container has no shell (distroless or scratch-based images), `exec` will fail:

```
OCI runtime exec failed: exec failed: unable to start container process:
exec: "/bin/sh": stat /bin/sh: no such file or directory
```

In this case, use `kubectl debug` with an ephemeral container (see next section).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Debugging with Ephemeral Containers

Ephemeral containers are temporary containers added to a **running** pod for debugging purposes.
They share the pod's network namespace and can optionally share the process namespace.

> Requires Kubernetes 1.23+ (enabled by default). k3s includes this from v1.23+.

### Debug a Running Pod (No Shell Required)

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Add a busybox debug container sharing the target container's namespace
kubectl debug -it "${POD}" \
  --image=busybox:1.38 \
  --target="${CONTAINER}"

# Use netshoot for rich network debugging (curl, tcpdump, nslookup, etc.)
kubectl debug -it "${POD}" \
  --image=nicolaka/netshoot:v0.17 \
  --target="${CONTAINER}"

# The --target flag shares the target container's process namespace
# Inside the debug container, run:
# ps aux     <- you can see the target container's processes
# ls -la /proc/1/root/   <- browse target container's filesystem
# curl -v http://localhost:8080/healthz  <- test local port
```

### netshoot as Debug Sidecar

`nicolaka/netshoot:v0.17` is a Docker image purpose-built for network debugging. It includes:
- `curl`, `wget` — HTTP testing
- `tcpdump` — packet capture
- `nslookup`, `dig` — DNS debugging
- `netstat`, `ss`, `ip` — network state
- `traceroute`, `mtr` — path tracing
- `nmap` — port scanning

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Debug network connectivity from inside the pod's network namespace
kubectl debug -it "${POD}" \
  --image=nicolaka/netshoot:v0.17 \
  --target="${CONTAINER}"

# Inside netshoot:
# Test DNS
nslookup postgres.my-app.svc.cluster.local

# Test HTTP
curl -v http://my-service.my-app.svc.cluster.local/healthz

# Capture packets
tcpdump -i eth0 -n port 5432

# Check routing table
ip route show
```

### Debug a Crashed Pod (CrashLoopBackOff)

When a pod is crash-looping, you can copy it with a modified command:

```bash
# Set these to your own values first (or export them once in your shell):
NAME="${NAME:-REPLACE_ME}"
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$NAME" != REPLACE_ME ] && [ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set NAME POD CONTAINER first"

# Create a copy of the pod with the command overridden to 'sleep infinity'
# --container=$NAME overrides that container's command in the copy
# (without it, kubectl debug adds a new container instead)
kubectl debug "${POD}" \
  --copy-to=debug-copy \
  --container="${CONTAINER}" \
  -- sleep infinity

# Exec into the debug copy
kubectl exec -it debug-copy -- /bin/sh

# Manually run the original entrypoint to reproduce the failure
# Example: /app/start.sh
# This lets you see the exact error without the CrashLoopBackOff delay

# When done, delete the copy
kubectl delete pod debug-copy
```

### Debug a Node via a Privileged Pod

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself

# Create a debug pod on a specific node. The node's filesystem is mounted at /host.
# --profile=sysadmin makes it privileged; without a profile the pod is not, and
# chroot /host + journalctl fail (for example under SELinux enforcing).
kubectl debug node/"${NODE}" \
  -it \
  --image=ubuntu:26.04 \
  --profile=sysadmin

# Type these inside the debug pod (the node's filesystem is at /host), then exit:
#   chroot /host
#   journalctl -u k3s -n 50
#   ls /var/lib/rancher/k3s/
#   dmesg -T | tail -20
```

`kubectl debug node/` leaves a finished `node-debugger-*` pod behind. Back on the node, delete it:

```bash
kubectl get pods -o name | grep '^pod/node-debugger-' | xargs -r kubectl delete
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl cp — Copying Files

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Copy a file FROM a container TO your local machine
kubectl cp "${POD}":/path/to/remote/file /local/destination

# Copy with a specific container name
kubectl cp "${POD}":/app/logs/error.log ./error.log -c "${CONTAINER}"

# Copy a file FROM your local machine TO a container
kubectl cp /local/config.yaml "${POD}":/app/config.yaml

# Copy a directory
kubectl cp "${POD}":/app/data/ ./data-backup/

# Cross-namespace
kubectl cp my-namespace/"${POD}":/app/file.txt ./file.txt
```

> `kubectl cp` uses `tar` under the hood and requires `tar` to be present in the container.
> For distroless containers, use `kubectl debug` to add a sidecar with `tar`, then copy.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl port-forward — Direct Port Access

`port-forward` creates a tunnel between your local machine and a port on a pod or service. It is
useful for accessing services that are not exposed externally.

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
SERVICE_NAME="${SERVICE_NAME:-REPLACE_ME}"
DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$SERVICE_NAME" != REPLACE_ME ] && [ "$DEPLOYMENT_NAME" != REPLACE_ME ] || echo "set POD SERVICE_NAME DEPLOYMENT_NAME first"

# Reference list: run ONE of these at a time. Each port-forward runs in the
# foreground until you press Ctrl-C, so the lines after it do not run.

# Forward local port 8080 to container port 80
kubectl port-forward pod/"${POD}" 8080:80

# Forward to a Service (uses the service's target port)
kubectl port-forward svc/"${SERVICE_NAME}" 8080:80

# Forward to a Deployment (picks any ready pod)
kubectl port-forward deployment/"${DEPLOYMENT_NAME}" 8080:80

# Forward multiple ports
kubectl port-forward pod/"${POD}" 8080:80 5432:5432

# Bind to a specific local address (default: 127.0.0.1)
kubectl port-forward pod/"${POD}" 8080:80 --address 0.0.0.0

# In a different namespace
kubectl port-forward -n my-app svc/my-api 8080:80
```

### Examples

```bash
# Debug a web app (replace my-api-xxxx with a real pod name)
kubectl port-forward pod/my-api-xxxx 8080:8080 >/dev/null & PF_PID=$!
sleep 3
curl http://localhost:8080/healthz
kill "$PF_PID"

# Debug a database (needs a psql client, which the course node does not have):
#   kubectl port-forward pod/postgres-0 5432:5432 -n my-app &
#   psql -h localhost -U postgres
#   kill %1

# Access Prometheus (kube-prometheus-stack from Module 10). It runs in the
# foreground until Ctrl+C, so run it on its own, then open http://localhost:9090:
#   kubectl port-forward svc/kube-prometheus-stack-prometheus -n monitoring 9090:9090
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl run — Temporary Debug Pods

Use `kubectl run` to launch a one-off pod for testing connectivity, DNS, or other in-cluster
behaviour.

```bash
# Interactive shell with busybox
kubectl run debug-shell --rm -it --restart=Never \
  --image=busybox:1.38 \
  -- /bin/sh

# DNS test (nslookup)
kubectl run dns-test --rm -it --restart=Never \
  --image=busybox:1.38 \
  -- nslookup kubernetes.default.svc.cluster.local

# HTTP connectivity test
kubectl run http-test --rm -it --restart=Never \
  --image=curlimages/curl:8.23.0 \
  -- curl -v http://my-service.my-namespace.svc.cluster.local/healthz

# Run in a specific namespace
kubectl run debug-shell -n my-app --rm -it --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- /bin/bash

# Run on a specific node (set NODE to one from `kubectl get nodes`)
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}
kubectl run debug-shell --rm -it --restart=Never \
  --image=busybox:1.38 \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"'"$NODE"'"}}}' \
  -- /bin/sh
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Inspecting Running Processes

### From Inside the Container

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] || echo "set POD first"

kubectl exec "${POD}" -- ps aux

# If ps is not available, read /proc directly
kubectl exec "${POD}" -- ls /proc
kubectl exec "${POD}" -- cat /proc/1/cmdline | tr '\0' ' '

# Check open file descriptors (if lsof is available)
kubectl exec "${POD}" -- lsof -p 1

# Check listening ports (ss or netstat)
kubectl exec "${POD}" -- ss -tlpn
kubectl exec "${POD}" -- netstat -tlpn 2>/dev/null || \
  kubectl exec "${POD}" -- ss -tlpn
```

### From the Node (via crictl)

```bash
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER_ID="${CONTAINER_ID:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER_ID" != REPLACE_ME ] || echo "set POD CONTAINER_ID first"

# On the node, find the container ID
sudo /usr/local/bin/k3s crictl ps | grep "${POD}"

# Inspect the container
sudo /usr/local/bin/k3s crictl inspect "${CONTAINER_ID}"

# Get the container's PID on the host
CONTAINER_ID=$(sudo /usr/local/bin/k3s crictl ps | grep "${POD}" | awk '{print $1}')
PID=$(sudo /usr/local/bin/k3s crictl inspect ${CONTAINER_ID} | jq '.info.pid')

# Read the process's environment
sudo cat /proc/${PID}/environ | tr '\0' '\n'

# Read the process's open files
sudo ls -la /proc/${PID}/fd/
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Accessing the Node Filesystem from a Pod

To inspect the host node's files from a privileged pod. If you raised the Pod Security default in Module 09, the `default` namespace rejects privileged pods, so the block uses a separate `node-debug` namespace labelled `privileged`. Delete it when you are done.

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
kubectl create namespace node-debug --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace node-debug pod-security.kubernetes.io/enforce=privileged --overwrite

# Launch a privileged pod with the node's filesystem mounted at /host
kubectl run node-inspector -n node-debug --rm -it --restart=Never \
  --image=ubuntu:26.04 \
  --overrides='{
    "spec": {
      "hostPID": true,
      "hostNetwork": true,
      "tolerations": [{"operator":"Exists"}],
      "nodeSelector": {"kubernetes.io/hostname": "'"$NODE"'"},
      "containers": [{
        "name": "node-inspector",
        "image": "ubuntu:26.04",
        "command": ["/bin/bash"],
        "stdin": true,
        "tty": true,
        "securityContext": {"privileged": true},
        "volumeMounts": [{
          "name": "host-root",
          "mountPath": "/host"
        }]
      }],
      "volumes": [{
        "name": "host-root",
        "hostPath": {"path": "/"}
      }]
    }
  }'

# Inside the pod:
#   chroot /host bash
#   # You are now in a shell on the node
#   journalctl -u k3s -n 50
#   ls /var/lib/rancher/k3s/server/db/
# After you exit the pod:
kubectl delete namespace node-debug
```

> **Security note:** Privileged pods with host filesystem access are extremely powerful.
> Remove them immediately after debugging. Never leave privileged debug pods running.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Kubernetes Debug Profiles

`kubectl debug` supports built-in profiles that preconfigure security contexts and volume mounts.

| Profile | Description | Use Case |
|---|---|---|
| `general` (default) | Non-privileged ephemeral container | Basic app debugging |
| `baseline` | Restricted capabilities, no host access | Security-conscious debugging |
| `restricted` | Most restrictive (Pod Security Standards) | Hardened environments |
| `sysadmin` | Privileged, host PID/IPC/Network | Node-level debugging |
| `netadmin` | `NET_ADMIN` + `NET_RAW` caps | Network packet inspection |

```bash
NODE=${NODE:-$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')}   # or set NODE yourself
# Set these to your own values first (or export them once in your shell):
POD="${POD:-REPLACE_ME}"
CONTAINER="${CONTAINER:-REPLACE_ME}"
[ "$POD" != REPLACE_ME ] && [ "$CONTAINER" != REPLACE_ME ] || echo "set POD CONTAINER first"

# Default (general) profile — most common
kubectl debug -it "${POD}" \
  --image=busybox:1.38 \
  --profile=general

# Network admin profile — for packet capture
kubectl debug -it "${POD}" \
  --image=nicolaka/netshoot:v0.17 \
  --profile=netadmin \
  --target="${CONTAINER}"

# Sysadmin profile for node debugging
kubectl debug node/"${NODE}" \
  -it \
  --image=ubuntu:26.04 \
  --profile=sysadmin
```

Back on the node, delete the finished `node-debugger-*` pods:

```bash
kubectl get pods -o name | grep '^pod/node-debugger-' | xargs -r kubectl delete
```

### Step-by-Step Debug Workflow Example

```bash
# Scenario: my-api pod is running but returning 500 errors

# Step 1: Check recent logs
kubectl logs my-api-xxxx --tail=50

# Step 2: Check events
kubectl describe pod my-api-xxxx | tail -20

# Step 3: Exec in and test connectivity
kubectl exec -it my-api-xxxx -- /bin/sh
# Inside: curl -v http://postgres.my-app:5432
# Inside: nslookup postgres.my-app.svc.cluster.local
# Inside: env | grep DATABASE

# Step 4: If no shell, add an ephemeral container
kubectl debug -it my-api-xxxx \
  --image=nicolaka/netshoot:v0.17 \
  --target=api

# Step 5: Port-forward and test locally
kubectl port-forward pod/my-api-xxxx 8080:8080 >/dev/null & PF_PID=$!
sleep 3
curl -v http://localhost:8080/api/v1/health
kill "$PF_PID"

# Step 6: Copy config/log files for analysis
kubectl cp my-api-xxxx:/app/logs/app.log ./app.log

# Step 7: If crashed, create a debug copy
kubectl debug my-api-xxxx \
  --copy-to=my-api-debug \
  --container=api \
  -- sleep infinity
kubectl exec -it my-api-debug -c api -- /bin/sh
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Kubernetes — Debug Running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/)
- [Kubernetes — Ephemeral Containers](https://kubernetes.io/docs/concepts/workloads/pods/ephemeral-containers/)
- [Kubernetes — Pod Lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Workload Controllers: StatefulSets, DaemonSets, Jobs & CronJobs

> Module 03 · Lesson 04 | [↑ Course Index](../README.md)

[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Choosing a Workload Controller](#choosing-a-workload-controller)
- [StatefulSets](#statefulsets)
  - [Stable identity and the headless Service](#stable-identity-and-the-headless-service)
  - [volumeClaimTemplates on k3s local-path](#volumeclaimtemplates-on-k3s-local-path)
  - [Ordered rollout and partitioned updates](#ordered-rollout-and-partitioned-updates)
  - [PVCs outlive the StatefulSet](#pvcs-outlive-the-statefulset)
- [DaemonSets](#daemonsets)
  - [k3s's own DaemonSet: svclb](#k3ss-own-daemonset-svclb)
  - [Tolerations for tainted nodes](#tolerations-for-tainted-nodes)
  - [Rolling updates](#rolling-updates)
- [Jobs](#jobs)
  - [Completions, parallelism and limits](#completions-parallelism-and-limits)
  - [Pod failure policy](#pod-failure-policy)
  - [Reading the logs of a finished Job](#reading-the-logs-of-a-finished-job)
- [CronJobs](#cronjobs)
  - [Schedule and time zone](#schedule-and-time-zone)
  - [Concurrency, missed runs and history](#concurrency-missed-runs-and-history)
  - [Running a CronJob now](#running-a-cronjob-now)
- [Common Pitfalls](#common-pitfalls)
- [Lab](#lab)
  - [Prerequisites](#prerequisites)
  - [Exercise 1 — Namespace](#exercise-1--namespace)
  - [Exercise 2 — StatefulSet identity and storage](#exercise-2--statefulset-identity-and-storage)
  - [Exercise 3 — Partitioned update](#exercise-3--partitioned-update)
  - [Exercise 4 — DaemonSet](#exercise-4--daemonset)
  - [Exercise 5 — Jobs and a CronJob](#exercise-5--jobs-and-a-cronjob)
  - [Clean up](#clean-up)
- [Further Reading](#further-reading)

---

## Choosing a Workload Controller

[Lesson 03](03_pods_deployments_services.md) used **Deployments**, which fit stateless pods that are interchangeable and run forever. Four other built-in controllers cover the remaining cases:

```mermaid
flowchart TD
    START["New workload"] --> Q1{"Does it run to completion<br/>and then stop?"}
    Q1 -->|"yes"| Q2{"On a schedule?"}
    Q2 -->|"yes"| CJ["CronJob"]
    Q2 -->|"no, once or on demand"| JOB["Job"]
    Q1 -->|"no, it runs forever"| Q3{"Exactly one pod<br/>on every node?"}
    Q3 -->|"yes"| DS["DaemonSet"]
    Q3 -->|"no"| Q4{"Does each pod need its own<br/>name, DNS record or volume?"}
    Q4 -->|"yes"| STS["StatefulSet"]
    Q4 -->|"no"| DEP["Deployment"]
```

| Controller | Pods are | Typical use | Scaled by |
|------------|----------|-------------|-----------|
| Deployment | Interchangeable, random names | Web apps, APIs, workers | `replicas` |
| StatefulSet | Numbered `name-0`, `name-1`, each with its own PVC | Databases, queues, clustered apps (etcd, Kafka) | `replicas`, in order |
| DaemonSet | One per matching node | Log and metrics agents, CNI and storage plugins | Number of nodes |
| Job | Run until a number of them succeed | Migrations, batch work, backups | `completions` / `parallelism` |
| CronJob | A Job created on a schedule | Reports, cleanup, scheduled backups | One Job per schedule tick |

> **A StatefulSet does not make an app clustered.** It gives each pod a stable name and its own volume. Replication, leader election and failover are still the app's job (or an operator's, such as CloudNativePG for PostgreSQL). For a single database pod, a StatefulSet with `replicas: 1` is still the right choice: it never runs two copies at once during a rollout.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## StatefulSets

### Stable identity and the headless Service

A StatefulSet named `web` with three replicas creates the pods `web-0`, `web-1` and `web-2`. When `web-1` is deleted, the replacement is called `web-1` again and mounts the same volume.

Each pod also gets a DNS record through a **headless Service** (`clusterIP: None`), which the StatefulSet names in `spec.serviceName`. A headless Service has no virtual IP: DNS returns the pod IPs, and every pod gets `<pod>.<service>.<namespace>.svc.cluster.local`.

```mermaid
flowchart LR
    C["Client pod"] -->|"web-0.web.workloads-lab.svc.cluster.local"| P0["web-0"]
    C -->|"web-1.web..."| P1["web-1"]
    C -->|"web-2.web..."| P2["web-2"]
    P0 --- V0[("PVC data-web-0")]
    P1 --- V1[("PVC data-web-1")]
    P2 --- V2[("PVC data-web-2")]
    SVC["Service web<br/>clusterIP: None"] -.->|"DNS records"| P0
    SVC -.-> P1
    SVC -.-> P2
```

Clustered apps use these names in their configuration (`--peers=web-0.web,web-1.web,web-2.web`), which is why the names must not change.

### volumeClaimTemplates on k3s local-path

`volumeClaimTemplates` creates one PVC per pod, named `<template>-<statefulset>-<ordinal>`:

```yaml
spec:
  volumeClaimTemplates:
    - metadata:
        name: data                     # PVCs: data-web-0, data-web-1, ...
      spec:
        accessModes: ["ReadWriteOnce"]
        storageClassName: local-path   # k3s default StorageClass
        resources:
          requests:
            storage: 64Mi
```

On k3s these PVCs are served by the [Local Path Provisioner](../05_storage/01_local_path_provisioner.md): a folder under `/var/lib/rancher/k3s/storage` on the node where the pod was first scheduled. Two things follow:

- **The volume is pinned to that node.** The PV carries a node affinity, so `web-0` can only ever run there again. On a multi-node cluster, if that node is down, `web-0` stays `Pending` until it returns. The size in the request is not enforced either.
- **Replicated storage removes the pin.** For data that must survive a node loss, use a StorageClass such as [Longhorn](../05_storage/03_longhorn_setup.md), which keeps copies on several nodes.

### Ordered rollout and partitioned updates

With the default `podManagementPolicy: OrderedReady`, pods are created one at a time in order (`web-0`, then `web-1` once `web-0` is Ready) and removed in reverse order. `Parallel` starts and stops them all at once, which suits apps that don't need the order; it only affects scaling, not updates.

`updateStrategy: RollingUpdate` replaces pods from the highest ordinal down, one at a time, each waiting for the previous one to be Ready. A **partition** limits the update to ordinals at or above that number, which gives a canary:

```yaml
spec:
  updateStrategy:
    type: RollingUpdate
    rollingUpdate:
      partition: 2        # only web-2 (and higher) gets the new template
      # maxUnavailable: 1 # newer field (MaxUnavailableStatefulSet gate): several pods at a time
```

Lower the partition step by step (`2`, `1`, `0`) to roll the change out to the rest. The other strategy, `OnDelete`, changes nothing until you delete each pod yourself.

### PVCs outlive the StatefulSet

Deleting a StatefulSet, or scaling it down, **does not delete its PVCs**. That is on purpose: the data of `web-2` is still there when you scale back up. It also means storage piles up unless you clean it.

`persistentVolumeClaimRetentionPolicy` (GA since Kubernetes 1.32) makes this explicit:

```yaml
spec:
  persistentVolumeClaimRetentionPolicy:
    whenDeleted: Retain   # or Delete: remove the PVCs together with the StatefulSet
    whenScaled: Retain    # or Delete: remove the PVC of each ordinal that is scaled away
```

Both default to `Retain`. With `Delete`, the PVC goes, and with the `local-path` reclaim policy (`Delete`) so does the data on the node. Keep `Retain` for databases and back them up ([Module 13](../13_backup_and_dr/)).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## DaemonSets

A **DaemonSet** runs one copy of a pod on every node, or on every node that matches its `nodeSelector` / affinity. When a node joins, it gets the pod; when a node leaves, the pod is removed. There is no `replicas` field.

```mermaid
flowchart TD
    DS["DaemonSet node-agent"] --> N1["server-1<br/>node-agent-x7k2p"]
    DS --> N2["agent-1<br/>node-agent-9fq4m"]
    DS --> N3["agent-2<br/>node-agent-c2w8d"]
    NEW["agent-3 joins"] -.->|"pod created automatically"| DS
```

### k3s's own DaemonSet: svclb

k3s bundles few DaemonSets, because flannel, kube-proxy and the kubelet run inside the k3s binary. The one you will see is **ServiceLB** (Klipper): for every `LoadBalancer` Service it creates a DaemonSet named `svclb-<service>-<id>` in `kube-system`, whose pods forward the Service ports from each node's IP using `hostPort`. Traefik's Service creates the first one:

```bash
kubectl get daemonsets -n kube-system
kubectl get pods -n kube-system -l svccontroller.k3s.cattle.io/svcname=traefik -o wide
```

### Tolerations for tainted nodes

A k3s server has **no taint by default**, so DaemonSet pods run on it as on any node. Clusters that keep workloads off the servers (`--node-taint CriticalAddonsOnly=true:NoExecute`, see [Module 06](../06_multi_node_cluster/)) or use the upstream `node-role.kubernetes.io/control-plane:NoSchedule` taint need tolerations for node agents that must run everywhere:

```yaml
spec:
  template:
    spec:
      tolerations:
        - key: node-role.kubernetes.io/control-plane
          operator: Exists
          effect: NoSchedule
        - key: CriticalAddonsOnly
          operator: Exists        # no effect given: tolerates NoSchedule and NoExecute
```

The DaemonSet controller adds tolerations for `not-ready`, `unreachable`, disk/memory pressure and `unschedulable` itself, so its pods also run on cordoned nodes and are not evicted from them.

### Rolling updates

```yaml
spec:
  updateStrategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 1   # nodes without a running pod during the update; may be "10%"
      maxSurge: 0         # >0 starts the new pod before the old one stops (not with hostPort)
```

`OnDelete` is the alternative: the new template only applies when you delete a node's pod, which helps when every node must be checked by hand (storage or network plugins).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Jobs

A **Job** runs pods until a given number of them succeed, then stops. Its pods use `restartPolicy: Never` (a failed pod is replaced by a new one) or `OnFailure` (the container is restarted in the same pod).

### Completions, parallelism and limits

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: squares
spec:
  completionMode: Indexed       # pods get JOB_COMPLETION_INDEX 0, 1, 2
  completions: 3                # done after 3 successful pods
  parallelism: 2                # at most 2 at a time
  backoffLimit: 2               # give up after 2 retries
  activeDeadlineSeconds: 120    # give up after 2 minutes, whatever is left
  ttlSecondsAfterFinished: 600  # delete the Job and its pods 10 minutes after it ends
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: worker
          image: busybox:1.38
          command: ["sh", "-c", "echo index=$JOB_COMPLETION_INDEX"]
```

| Field | Default | Note |
|-------|---------|------|
| `completions` | 1 | Unset with `parallelism` > 1: a work queue: once one pod succeeds no new pods start, and the Job completes when the running pods have all exited |
| `parallelism` | 1 | Pods running at the same time |
| `backoffLimit` | 6 | Retries with exponential delay (10 s, 20 s, 40 s … up to 6 min) |
| `activeDeadlineSeconds` | none | Wins over `backoffLimit`; the Job fails with `DeadlineExceeded` |
| `ttlSecondsAfterFinished` | none | Without it, finished Jobs and their pods stay until deleted |

### Pod failure policy

By default every failure counts against `backoffLimit`, whether the code has a bug or a node was drained. `podFailurePolicy` (requires `restartPolicy: Never`) decides per cause:

```yaml
spec:
  podFailurePolicy:
    rules:
      - action: FailJob            # bad input: retrying will not help
        onExitCodes:
          containerName: worker
          operator: In
          values: [42]
      - action: Ignore             # drain or preemption: retry, don't count it
        onPodConditions:
          - type: DisruptionTarget
```

The other actions are `Count` (the default behaviour) and `FailIndex` (Indexed Jobs with `backoffLimitPerIndex`).

### Reading the logs of a finished Job

Completed pods stay (status `Completed`) until the Job is deleted or its TTL runs out, so their logs are readable:

```bash
kubectl logs job/squares                     # one pod of the Job
kubectl logs -l batch.kubernetes.io/job-name=squares --prefix   # all of its pods
kubectl get job squares -o jsonpath='{.status.conditions[*].type}{"\n"}'   # Complete / Failed
```

Ship logs to a central store ([Module 10](../10_monitoring/)) if you need them after the TTL.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CronJobs

A **CronJob** creates a Job from its `jobTemplate` on a cron schedule.

```mermaid
sequenceDiagram
    participant CJ as "CronJob report"
    participant J as "Job report-29871234"
    participant P as "Pod"
    Note over CJ: 03:00 in spec.timeZone
    CJ->>J: create from jobTemplate
    J->>P: create pod
    P-->>J: exit 0
    J-->>CJ: Complete (kept up to successfulJobsHistoryLimit)
```

### Schedule and time zone

```yaml
spec:
  schedule: "0 3 * * *"        # minute hour day-of-month month day-of-week
  timeZone: "Europe/Berlin"    # IANA name; daylight saving time is handled
```

Without `timeZone`, the schedule follows the time zone of the kube-controller-manager, which inside k3s is the server's local zone. Set it explicitly (`Etc/UTC` or an IANA name such as `Europe/Berlin`); `CRON_TZ=` or `TZ=` prefixes in `schedule` are rejected. Shortcuts such as `@hourly` and `@daily` also work.

### Concurrency, missed runs and history

| Field | Values | Effect |
|-------|--------|--------|
| `concurrencyPolicy` | `Allow` (default), `Forbid`, `Replace` | What happens when a run is due while the previous Job is still running: run both, skip the new one, or stop the old one |
| `startingDeadlineSeconds` | seconds | A run that could not start within this time (controller down, `Forbid` blocking) is skipped instead of started late |
| `successfulJobsHistoryLimit` | default 3 | Finished Jobs kept for inspection |
| `failedJobsHistoryLimit` | default 1 | Failed Jobs kept for inspection |
| `suspend` | `true` / `false` | Pause the schedule without deleting the CronJob |

> **Backups and reports should use `Forbid`.** With the default `Allow`, a run that takes longer than the interval overlaps the next one, and both write to the same target.

### Running a CronJob now

Waiting for the schedule is no way to test a CronJob. Create a Job from its template:

```bash
kubectl create job report-manual --from=cronjob/report
kubectl wait --for=condition=Complete job/report-manual --timeout=120s
kubectl logs job/report-manual
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Detail | Fix |
|---------|--------|-----|
| StatefulSet without its headless Service | `spec.serviceName` points at a Service that does not exist → pods start, but `web-0.web` does not resolve | Create the `clusterIP: None` Service with the same selector |
| Expecting PVCs to go away | Deleting or scaling down a StatefulSet keeps `data-web-N`; local-path data stays on the node's disk | `kubectl delete pvc -l app=web`, or set `persistentVolumeClaimRetentionPolicy` |
| StatefulSet pod stuck `Pending` after a node loss | local-path PVs are bound to the node that created them | Bring the node back, or use replicated storage (Longhorn) |
| Rollout of a broken StatefulSet hangs | `OrderedReady` waits forever for a pod that never gets Ready; fixing the template does not replace that pod | Fix the template, then delete the stuck pod |
| DaemonSet missing on some nodes | Node taints not tolerated, or a `nodeSelector` that does not match | `kubectl describe node` (Taints) vs the DaemonSet's tolerations |
| Job retries forever on a bug | `backoffLimit` 6 with growing delays takes ~10 minutes to fail | Set `backoffLimit`, `activeDeadlineSeconds` and a `podFailurePolicy` |
| Finished Jobs pile up | No `ttlSecondsAfterFinished` on plain Jobs | Set a TTL; CronJobs use the history limits instead |
| CronJob runs at the wrong hour | No `timeZone`, so the server's zone applies | Set `timeZone` to an IANA name |
| CronJob runs overlap | `concurrencyPolicy: Allow` (default) | `Forbid` or `Replace` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

### Prerequisites

- k3s running, kubectl configured, the course repo cloned to `~/course_k3s` ([Module 02.4](../02_installation/04_uninstall_and_cleanup.md) or the [course README](../README.md))
- [Lesson 03](03_pods_deployments_services.md) completed
- The manifests are in [`labs/workloads/`](labs/workloads/). They set no namespace, so `-n` decides where they go. They are kept in a subfolder so that `kubectl apply -f labs/` in Lesson 03 does not pick them up.

### Exercise 1 — Namespace

Every pod in the lab meets the **restricted** Pod Security Standard (non-root, no privilege escalation, all capabilities dropped, `RuntimeDefault` seccomp), so the namespace enforces it:

```bash
kubectl create namespace workloads-lab --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace workloads-lab --overwrite \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/enforce-version=latest
```

### Exercise 2 — StatefulSet identity and storage

```bash
cd ~/course_k3s/03_first_steps
kubectl apply -f labs/workloads/statefulset.yaml -n workloads-lab

# Pods start one at a time: web-0, then web-1, then web-2
kubectl rollout status statefulset/web -n workloads-lab --timeout=300s
kubectl get pods -n workloads-lab -l app=web -o wide
kubectl get pvc -n workloads-lab              # data-web-0..2, Bound, one per pod

# Each pod is reachable under its own DNS name (busybox wget from inside web-1)
for i in 0 1 2; do
  kubectl exec -n workloads-lab web-1 -- wget -qO- -T 5 "http://web-$i.web:8080"
done
```

Each line shows the pod name and the time (`yyyy-MM-dd HH:mm:ss`, UTC) its volume was first used. Now delete a pod, then the whole StatefulSet, and check that the identity and the data come back:

```bash
kubectl delete pod web-0 -n workloads-lab      # returns once the old pod is gone
kubectl wait --for=create pod/web-0 -n workloads-lab --timeout=60s
kubectl wait --for=condition=Ready pod/web-0 -n workloads-lab --timeout=120s
kubectl exec -n workloads-lab web-1 -- wget -qO- -T 5 http://web-0.web:8080   # same created= time

# --cascade=foreground: the command returns only after the pods are gone too
kubectl delete statefulset web -n workloads-lab --cascade=foreground --wait=true
kubectl get pods -n workloads-lab -l app=web   # No resources found
kubectl get pvc -n workloads-lab               # still Bound: Retain

kubectl apply -f labs/workloads/statefulset.yaml -n workloads-lab
kubectl rollout status statefulset/web -n workloads-lab --timeout=300s
kubectl exec -n workloads-lab web-1 -- wget -qO- -T 5 http://web-2.web:8080   # data survived
```

Scale down and back up; the PVC of `web-2` waits for its pod:

```bash
kubectl scale statefulset web -n workloads-lab --replicas=2
kubectl wait --for=delete pod/web-2 -n workloads-lab --timeout=120s
kubectl get pvc data-web-2 -n workloads-lab    # still there
kubectl scale statefulset web -n workloads-lab --replicas=3
kubectl rollout status statefulset/web -n workloads-lab --timeout=300s
```

### Exercise 3 — Partitioned update

```bash
# Only ordinals >= 2 take the new template
kubectl patch statefulset web -n workloads-lab --type merge \
  -p '{"spec":{"updateStrategy":{"rollingUpdate":{"partition":2}}}}'
kubectl patch statefulset web -n workloads-lab --type merge \
  -p '{"spec":{"template":{"metadata":{"annotations":{"course.example/revision":"2"}}}}}'
kubectl rollout status statefulset/web -n workloads-lab --timeout=300s

# web-2 has a new controller-revision-hash, web-0 and web-1 still the old one
kubectl get pods -n workloads-lab -l app=web -L controller-revision-hash

# Roll out to the rest
kubectl patch statefulset web -n workloads-lab --type merge \
  -p '{"spec":{"updateStrategy":{"rollingUpdate":{"partition":0}}}}'
kubectl rollout status statefulset/web -n workloads-lab --timeout=300s
kubectl get pods -n workloads-lab -l app=web -L controller-revision-hash
```

### Exercise 4 — DaemonSet

```bash
kubectl apply -f labs/workloads/daemonset.yaml -n workloads-lab
kubectl rollout status daemonset/node-agent -n workloads-lab --timeout=180s

# DESIRED = number of nodes; one pod on each
kubectl get daemonset node-agent -n workloads-lab
kubectl get pods -n workloads-lab -l app=node-agent -o wide
kubectl logs -n workloads-lab -l app=node-agent --prefix

# Compare with k3s's own svclb DaemonSet and the node taints
kubectl get daemonsets -n kube-system
kubectl get nodes -o custom-columns='NAME:.metadata.name,TAINTS:.spec.taints[*].key'
```

On a multi-node cluster, cordon a node and notice that its `node-agent` pod keeps running: the DaemonSet tolerates `unschedulable`.

### Exercise 5 — Jobs and a CronJob

```bash
kubectl apply -f labs/workloads/job.yaml -n workloads-lab

# squares: 3 indexed pods, 2 at a time
kubectl wait --for=condition=Complete job/squares -n workloads-lab --timeout=180s
kubectl get pods -n workloads-lab -l batch.kubernetes.io/job-name=squares
kubectl logs -n workloads-lab -l batch.kubernetes.io/job-name=squares --prefix

# fail-fast: exit code 42 fails the Job at once, without the 6 retries
kubectl wait --for=condition=Failed job/fail-fast -n workloads-lab --timeout=120s
kubectl get job fail-fast -n workloads-lab \
  -o jsonpath='{.status.conditions[?(@.type=="Failed")].reason}{"\n"}'   # PodFailurePolicy
kubectl logs -n workloads-lab job/fail-fast

# CronJob: scheduled daily at 03:00 UTC; run it now instead of waiting
kubectl apply -f labs/workloads/cronjob.yaml -n workloads-lab
kubectl get cronjob report -n workloads-lab
kubectl create job report-manual --from=cronjob/report -n workloads-lab
kubectl wait --for=condition=Complete job/report-manual -n workloads-lab --timeout=120s
kubectl logs -n workloads-lab job/report-manual   # report run at yyyy-MM-dd HH:mm:ss UTC
```

### Clean up

The StatefulSet's PVCs are kept on purpose, so delete them explicitly. Deleting the PVCs makes local-path delete the PVs and the folders on the node.

```bash
PVS="$(kubectl get pvc -n workloads-lab -l app=web -o jsonpath='{.items[*].spec.volumeName}' 2>/dev/null)"
kubectl delete statefulset,service -n workloads-lab -l app=web --ignore-not-found --wait=true
kubectl delete pvc -n workloads-lab -l app=web --ignore-not-found --wait=true
for pv in $PVS; do
  kubectl wait --for=delete "pv/$pv" --timeout=120s 2>/dev/null || true
done
[ -z "$PVS" ] || kubectl get pv $PVS --ignore-not-found   # prints nothing once they are gone
kubectl delete namespace workloads-lab --ignore-not-found --timeout=180s
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [StatefulSets](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [DaemonSet](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/)
- [Jobs](https://kubernetes.io/docs/concepts/workloads/controllers/job/)
- [Handling retriable and non-retriable pod failures with Pod failure policy](https://kubernetes.io/docs/tasks/job/pod-failure-policy/)
- [CronJob](https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/)
- [k3s ServiceLB](https://docs.k3s.io/networking/networking-services#service-load-balancer)
- Next: [Module 04 — Networking](../04_networking/01_flannel_and_cni.md); storage for StatefulSets in depth: [Module 05](../05_storage/01_local_path_provisioner.md)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

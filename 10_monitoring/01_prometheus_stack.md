# Prometheus Stack
> Module 10 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Prometheus Architecture](#prometheus-architecture)
  - [How scraping works](#how-scraping-works)
- [kube-prometheus-stack Helm Chart](#kube-prometheus-stack-helm-chart)
  - [Why use this chart vs plain Prometheus?](#why-use-this-chart-vs-plain-prometheus)
- [Installing on k3s](#installing-on-k3s)
  - [Prerequisites](#prerequisites)
  - [Step 1 — Add the Helm repo](#step-1--add-the-helm-repo)
  - [Step 2 — Create a namespace](#step-2--create-a-namespace)
  - [Step 3 — Create the Grafana admin Secret and install](#step-3--create-the-grafana-admin-secret-and-install)
  - [Step 4 — Verify the installation](#step-4--verify-the-installation)
  - [Step 5 — Quick access (port-forward)](#step-5--quick-access-port-forward)
  - [Upgrading](#upgrading)
- [What Gets Deployed](#what-gets-deployed)
  - [Pods](#pods)
  - [CRDs installed](#crds-installed)
  - [node-exporter — what it measures](#node-exporter--what-it-measures)
  - [kube-state-metrics — what it measures](#kube-state-metrics--what-it-measures)
- [ServiceMonitor and PodMonitor CRDs](#servicemonitor-and-podmonitor-crds)
  - [ServiceMonitor](#servicemonitor)
  - [PodMonitor](#podmonitor)
  - [Label matching](#label-matching)
- [PromQL Basics](#promql-basics)
  - [Core concepts](#core-concepts)
  - [Essential functions](#essential-functions)
  - [5 useful example queries](#5-useful-example-queries)
  - [Recording rules](#recording-rules)
- [Persistent Storage for Prometheus](#persistent-storage-for-prometheus)
  - [Configure via Helm values](#configure-via-helm-values)
  - [Sizing guidance](#sizing-guidance)
  - [Retention tuning](#retention-tuning)
- [Resource Considerations for k3s](#resource-considerations-for-k3s)
  - [Recommended requests for small clusters](#recommended-requests-for-small-clusters)
  - [Reducing scrape load](#reducing-scrape-load)
  - [Disabling components you don't need](#disabling-components-you-dont-need)
  - [Fitting Modules 10-13 on one 4 GB node](#fitting-modules-10-13-on-one-4-gb-node)
- [Monitoring the k3s control plane](#monitoring-the-k3s-control-plane)
  - [Step 1 — Expose the metrics endpoints](#step-1--expose-the-metrics-endpoints)
  - [Step 2 — Allow the scrapes through firewalld](#step-2--allow-the-scrapes-through-firewalld)
  - [Step 3 — Enable the scrape jobs](#step-3--enable-the-scrape-jobs)
  - [Step 4 — Verify and undo](#step-4--verify-and-undo)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Prometheus is the de facto standard for metrics-based monitoring in Kubernetes. It uses a **pull (scrape) model**: Prometheus periodically fetches metrics from HTTP endpoints exposed by your workloads and the cluster itself. The scraped data is stored in a local time-series database (TSDB) and queryable via PromQL.

The `kube-prometheus-stack` Helm chart bundles everything you need — Prometheus, Alertmanager, Grafana, node-exporter, and kube-state-metrics — into a single, production-ready installation.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Prometheus Architecture

```mermaid
flowchart TD
    subgraph Cluster["k3s Cluster"]
        direction TB

        subgraph Targets["Scrape Targets"]
            NE[node-exporter per node]
            KSM[kube-state-metrics]
            API["kube-apiserver :6443/metrics"]
            APP["Your App /metrics"]
            CM["controller-manager /metrics"]
        end

        subgraph Stack["kube-prometheus-stack"]
            PROM["Prometheus TSDB + Scrape Engine"]
            AM[Alertmanager]
            GF[Grafana]
        end

        subgraph Config["Discovery Config"]
            SM[ServiceMonitor CRD]
            PM[PodMonitor CRD]
            PR[PrometheusRule CRD]
        end

        Targets -->|"HTTP /metrics"| PROM
        SM -->|configures scrape| PROM
        PM -->|configures scrape| PROM
        PR -->|alert rules| PROM
        PROM -->|fires alerts| AM
        PROM -->|datasource| GF
    end

    subgraph External["External"]
        SLACK[Slack]
        EMAIL["Email / PagerDuty"]
        USER[Ops Team browser]
    end

    AM --> SLACK
    AM --> EMAIL
    GF -->|dashboards| USER
```

### How scraping works

1. Prometheus reads its configuration (generated from ServiceMonitor/PodMonitor CRDs).
2. Every `scrapeInterval` (default 30 s) it sends an HTTP GET to each target's `/metrics` endpoint.
3. The response is a text-based exposition format: `metric_name{label="value"} numeric_value timestamp`.
4. Prometheus stores the samples in its on-disk TSDB with configurable retention (the Prometheus default is 15 days; the chart sets `10d`).
5. Alert rules are evaluated every `evaluationInterval` (default 30 s, separate from the scrape interval); firing alerts are forwarded to Alertmanager.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kube-prometheus-stack Helm Chart

The `kube-prometheus-stack` chart (formerly `prometheus-operator`) is maintained by the Prometheus community at `prometheus-community/kube-prometheus-stack`.

| Component | Chart sub-chart | Purpose |
|---|---|---|
| Prometheus Operator | built-in | Watches CRDs and generates Prometheus config |
| Prometheus | built-in | Metrics collection and storage |
| Alertmanager | built-in | Alert routing and deduplication |
| Grafana | `grafana/grafana` | Visualization |
| node-exporter | `prometheus-node-exporter` | Per-node OS/hardware metrics |
| kube-state-metrics | `kube-state-metrics` | Kubernetes object state metrics |

### Why use this chart vs plain Prometheus?

- The **Prometheus Operator** watches `ServiceMonitor` and `PrometheusRule` CRDs and dynamically updates Prometheus configuration — no manual config file edits.
- Pre-built **recording rules** reduce query overhead for dashboards.
- Pre-built **alert rules** cover the most common Kubernetes failure scenarios out of the box.
- `kube-state-metrics` provides object-level metrics (pod phase, deployment replicas, etc.) that are absent from the node-level metrics.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Installing on k3s

### Prerequisites

- Helm 4 installed (`helm version`; Helm 3.22.x also works)
- A running k3s cluster (Module 02)
- At least 2 GB RAM available across nodes (see [Resource Considerations](#resource-considerations-for-k3s))

### Step 1 — Add the Helm repo

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
```

### Step 2 — Create a namespace

The steps below are the same ones the [Lab](#lab) runs. They are written so that running both is safe: the namespace and Secret are only created if missing, and `helm upgrade --install` installs once and upgrades after that. Run them from the `10_monitoring` folder of the course repo, because the values file path is relative.

```bash
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
```

### Step 3 — Create the Grafana admin Secret and install

The lab values file reads the Grafana admin credentials from an existing Secret (`grafana.admin.existingSecret`), so no password is stored in Git or in the values file. Create the Secret first:

```bash
kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 || \
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24)"
```

Then install the chart:

```bash
helm upgrade --install kube-prometheus-stack \
  prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --values labs/prometheus-values.yaml \
  --version 94.5.0   # pin to a known good version (Prometheus Operator v0.95.2)
```

> **k3s-specific note:** the chart expects the control plane as separate pods. k3s runs the API server, controller manager, scheduler and (embedded) etcd inside its own process, binds their metrics ports to `127.0.0.1`, and by default uses **SQLite (kine)**, so there is no etcd at all. The lab values file therefore turns etcd, controller-manager and scheduler scraping off; with them on, Prometheus shows targets that are always down and the matching alerts fire forever. To monitor them, expose the endpoints first: see [Monitoring the k3s control plane](#monitoring-the-k3s-control-plane).

### Step 4 — Verify the installation

```bash
# All pods should be Running or Completed
kubectl get pods -n monitoring

# Check that Prometheus is ready
kubectl get prometheus -n monitoring

# Check ServiceMonitors
kubectl get servicemonitors -n monitoring
```

### Step 5 — Quick access (port-forward)

`kubectl port-forward` runs in the foreground until you press Ctrl+C, so run each one on its own, one at a time or in two terminals.

`localhost` here means the machine running `kubectl`. The course node has no browser: forward the ports from your workstation over SSH first, then open the URLs on the workstation. In a second terminal on your workstation (replace the user and node address):

```bash
ssh -L 9090:localhost:9090 -L 3000:localhost:3000 REPLACE_ME_USER@REPLACE_ME_NODE_IP
```

On the node:

```bash
# Prometheus UI on http://localhost:9090 (Ctrl+C to stop)
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090
```

```bash
# Grafana UI on http://localhost:3000 (Ctrl+C to stop)
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
```

### Upgrading

```bash
helm upgrade kube-prometheus-stack \
  prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --values labs/prometheus-values.yaml \
  --version 94.5.0
```

> **Warning — CRD upgrades are manual.** Helm installs the Prometheus Operator CRDs on the first `helm install` but never upgrades them. Before upgrading to a new chart version, apply that version's CRDs yourself (the chart README has the exact `kubectl apply --server-side` commands for each release), and read the chart's upgrade notes: major chart versions regularly bump the operator and change CRD schemas. Prefer re-passing your values file over `--reuse-values`, which keeps stale defaults from the old chart version.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What Gets Deployed

After installation you will find the following key resources in the `monitoring` namespace:

### Pods

| Pod | Purpose |
|---|---|
| `prometheus-kube-prometheus-stack-prometheus-0` | Main Prometheus server (StatefulSet) |
| `alertmanager-kube-prometheus-stack-alertmanager-0` | Alertmanager (StatefulSet) |
| `kube-prometheus-stack-grafana-*` | Grafana (Deployment) |
| `kube-prometheus-stack-prometheus-node-exporter-*` | DaemonSet — one pod per node |
| `kube-prometheus-stack-kube-state-metrics-*` | Kubernetes object state metrics |
| `kube-prometheus-stack-operator-*` | Prometheus Operator controller |

### CRDs installed

```bash
kubectl get crds | grep monitoring.coreos.com
```

```
alertmanagerconfigs.monitoring.coreos.com
alertmanagers.monitoring.coreos.com
podmonitors.monitoring.coreos.com
probes.monitoring.coreos.com
prometheusagents.monitoring.coreos.com
prometheuses.monitoring.coreos.com
prometheusrules.monitoring.coreos.com
scrapeconfigs.monitoring.coreos.com
servicemonitors.monitoring.coreos.com
thanosrulers.monitoring.coreos.com
```

### node-exporter — what it measures

node-exporter runs as a DaemonSet with `hostNetwork: true` and `hostPID: true`, giving it access to host-level metrics:

- CPU usage per core and mode (`node_cpu_seconds_total`)
- Memory: available, buffers, cache (`node_memory_*`)
- Disk I/O (`node_disk_*`)
- Filesystem usage (`node_filesystem_*`)
- Network: bytes, errors, dropped (`node_network_*`)
- System load average (`node_load1`, `node_load5`, `node_load15`)

### kube-state-metrics — what it measures

kube-state-metrics watches the Kubernetes API and exposes object state:

- `kube_pod_status_phase` — pod phase (Running, Pending, Failed…)
- `kube_deployment_status_replicas_ready` — ready replica count
- `kube_node_status_condition` — node Ready/NotReady
- `kube_persistentvolumeclaim_status_phase` — PVC bound status
- `kube_job_status_failed` — failed job count

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## ServiceMonitor and PodMonitor CRDs

The Prometheus Operator introduces a declarative way to configure scraping. Instead of editing a static `prometheus.yml`, you create CRD objects that the operator translates into scrape configurations.

### ServiceMonitor

Targets **Services** — Prometheus discovers pods through the Service's label selector.

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: my-app-monitor
  namespace: monitoring
  labels:
    release: kube-prometheus-stack   # must match Prometheus' serviceMonitorSelector
spec:
  selector:
    matchLabels:
      app: my-app                    # selects Services with this label
  namespaceSelector:
    matchNames:
      - default
  endpoints:
    - port: http-metrics             # the port name in the Service spec
      path: /metrics
      interval: 30s
      scrapeTimeout: 10s
```

### PodMonitor

Targets **Pods directly** — useful when a Service is not available (e.g., batch jobs, DaemonSets without Services).

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: my-batch-job-monitor
  namespace: monitoring
  labels:
    release: kube-prometheus-stack
spec:
  selector:
    matchLabels:
      app: batch-processor
  podMetricsEndpoints:
    - port: metrics
      path: /metrics
      interval: 60s
```

### Label matching

The `Prometheus` custom resource has a `serviceMonitorSelector` field. A ServiceMonitor is only picked up if its labels match this selector. With the chart defaults the selector is the Helm release label:

```yaml
serviceMonitorSelector:
  matchLabels:
    release: kube-prometheus-stack
```

so with default values you must add `release: kube-prometheus-stack` to your ServiceMonitor, PodMonitor and PrometheusRule labels (the examples above do). The lab values file instead sets `serviceMonitorSelectorNilUsesHelmValues: false` (and the matching `podMonitor`, `probe` and `rule` options), which makes Prometheus select **all** such objects in the cluster regardless of labels; the label is then harmless but no longer required.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PromQL Basics

PromQL (Prometheus Query Language) is a functional query language for time-series data. All queries in Grafana dashboards and alert rules are written in PromQL.

### Core concepts

| Concept | Description | Example |
|---|---|---|
| Instant vector | Set of time series at a single point in time | `node_cpu_seconds_total` |
| Range vector | Set of time series over a time window | `node_cpu_seconds_total[5m]` |
| Scalar | Single numeric value | `42` |
| Label filter | Narrow results by label | `{namespace="default"}` |

### Essential functions

| Function | Purpose |
|---|---|
| `rate(v[d])` | Per-second average rate of increase over duration `d` |
| `irate(v[d])` | Instantaneous rate (last two samples) — more responsive |
| `increase(v[d])` | Total increase over duration `d` |
| `sum(v)` | Aggregate by summing |
| `avg(v)` | Aggregate by averaging |
| `by (label)` | Group aggregation by label |
| `without (label)` | Group aggregation excluding label |
| `topk(n, v)` | Top N time series by value |
| `histogram_quantile(φ, v)` | Compute φ quantile from histogram |

### 5 useful example queries

**1. Node CPU usage percentage (excluding idle)**

```promql
100 - (
  avg by (instance) (
    rate(node_cpu_seconds_total{mode="idle"}[5m])
  ) * 100
)
```

**2. Node memory available as percentage**

```promql
100 * (
  node_memory_MemAvailable_bytes /
  node_memory_MemTotal_bytes
)
```

**3. Pods not in Running state per namespace**

```promql
count by (namespace) (
  kube_pod_status_phase{phase!="Running", phase!="Succeeded"}
)
```

**4. Top 5 containers by CPU usage**

```promql
topk(5,
  sum by (namespace, pod, container) (
    rate(container_cpu_usage_seconds_total{container!=""}[5m])
  )
)
```

**5. HTTP request rate per service (requires app instrumentation)**

```promql
sum by (service) (
  rate(http_requests_total{namespace="default"}[2m])
)
```

### Recording rules

For expensive queries run frequently by dashboards, use **recording rules** to pre-compute and store results:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: my-recording-rules
  namespace: monitoring
  labels:
    release: kube-prometheus-stack
spec:
  groups:
    - name: node.rules
      interval: 1m
      rules:
        - record: instance:node_cpu_utilisation:rate5m
          expr: |
            1 - avg without (cpu, mode) (
              rate(node_cpu_seconds_total{mode="idle"}[5m])
            )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Persistent Storage for Prometheus

By default, Prometheus stores data in an `emptyDir` — data is **lost when the pod restarts**. For production use, always configure a PersistentVolumeClaim.

### Configure via Helm values

```yaml
prometheus:
  prometheusSpec:
    retention: 30d          # keep 30 days of data
    retentionSize: "8GiB"   # or cap by size
    storageSpec:
      volumeClaimTemplate:
        spec:
          storageClassName: local-path   # k3s built-in
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 10Gi
```

### Sizing guidance

| Metric count | Scrape interval | Approx storage per day |
|---|---|---|
| 10,000 | 30s | ~100 MB |
| 50,000 | 30s | ~500 MB |
| 200,000 | 30s | ~2 GB |

A typical small k3s cluster (3 nodes, ~20 workloads) generates around 30,000–60,000 active time series. **10 Gi is sufficient for 30 days** at this scale.

### Retention tuning

```yaml
prometheus:
  prometheusSpec:
    retention: 15d         # time-based retention
    retentionSize: "8GiB"  # size-based (whichever limit is hit first applies)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Resource Considerations for k3s

kube-prometheus-stack is resource-hungry by default (designed for large clusters). On a small k3s cluster you must tune the resource requests and limits.

### Recommended requests for small clusters

The chart sets no resource requests by default, so the pods are best-effort until you set them. Suggested starting requests for a small k3s cluster:

| Component | k3s small cluster |
|---|---|
| Prometheus | 100m CPU / 512Mi RAM |
| Alertmanager | 50m CPU / 128Mi RAM |
| Grafana | 50m CPU / 256Mi RAM |
| node-exporter | 50m CPU / 30Mi RAM |
| kube-state-metrics | 50m CPU / 128Mi RAM |
| Operator | 50m CPU / 64Mi RAM |

**Total minimum:** ~400m CPU / ~1.1 Gi RAM across the monitoring namespace.

### Reducing scrape load

```yaml
prometheus:
  prometheusSpec:
    scrapeInterval: "60s"      # default 30s — reduce on small clusters
    evaluationInterval: "60s"  # default 30s
    scrapeTimeout: "30s"
```

### Disabling components you don't need

```yaml
# Off by default on k3s: the default SQLite datastore has no etcd, and embedded
# etcd only serves metrics after etcd-expose-metrics is set
kubeEtcd:
  enabled: false

# Off by default on k3s: both listen on 127.0.0.1 only, so Prometheus cannot reach them
kubeControllerManager:
  enabled: false
kubeScheduler:
  enabled: false
```

To turn them on properly, see [Monitoring the k3s control plane](#monitoring-the-k3s-control-plane).

### Fitting Modules 10-13 on one 4 GB node

The course VM has 4 GB of RAM and a 20 GB disk. k3s itself (server, Traefik, CoreDNS, metrics-server, local-path) already uses about 0.7-0.9 GB, and the OS needs a few hundred MB more. The stacks in Modules 10-13 do **not** all fit at the same time: run them one module at a time and remove the previous one before you start the next. Symptoms of running out are pods stuck in `Pending` (`Insufficient memory` in `kubectl describe pod`) or containers restarting with `OOMKilled`.

Rough memory use with the course's values files (approximate; check yours with `kubectl top pods -A` and `free -m`):

| Stack (module) | Memory, approx. | Disk requested | Remove it with |
|---|---|---|---|
| kube-prometheus-stack (10) | 1.0-1.5 GB | 3Gi + 1Gi + 1Gi | `helm uninstall kube-prometheus-stack -n monitoring` |
| Flux (11, lesson 02) | 0.3-0.4 GB | none | `flux uninstall --silent` |
| Argo CD (11, lesson 03, values file) | 0.6-1.0 GB | none | `helm uninstall argocd -n argocd` |
| Gitea + act_runner (12) | 0.3-0.6 GB | a few Gi | see the cleanup in [Module 12](../12_cicd/03_gitea_act_runner_onprem.md) |
| Kyverno (09) | 0.3-0.5 GB | none | `kubectl delete -f https://github.com/kyverno/kyverno/releases/download/v1.20.0/install.yaml` (delete your policies first) |
| Velero + SeaweedFS (13) | 0.3-0.6 GB | 5Gi | `velero uninstall --force`, then `kubectl delete namespace seaweedfs` |

Rules of thumb for the course node:

- **One heavy stack at a time.** Monitoring, Argo CD and Gitea are the big three; never run two of them together on 4 GB.
- **Flux or Argo CD, not both.** Module 11 teaches both; uninstall Flux before you install Argo CD.
- **Check before each module:** `free -m` should show at least 1.5 GB available, and `df -h /var/lib/rancher` at least 5 GB free.
- **Uninstalling a Helm release keeps its PVCs and CRDs.** Delete the namespace too (`kubectl delete namespace monitoring`) to free the disk, once you no longer need its data. CRDs left behind are harmless.
- Want monitoring while you work through later modules? Keep it, but then skip the optional parts (for example Argo CD's HA settings) and watch `free -m`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Monitoring the k3s control plane

On a production cluster you want to know when the scheduler or controller manager stops working, and, with embedded etcd, when etcd is slow, leaderless or running out of space. kube-prometheus-stack has dashboards and alerts for all of that, but the lab turns them off, for k3s-specific reasons:

| Component | Metrics port | Why it is off by default on k3s |
|---|---|---|
| kube-controller-manager | 10257 (HTTPS) | k3s binds it to `127.0.0.1`, so Prometheus (a pod) cannot reach it |
| kube-scheduler | 10259 (HTTPS) | Same: bound to `127.0.0.1` |
| etcd | 2381 (plain HTTP) | The default SQLite datastore has no etcd at all. Embedded etcd (`cluster-init`, HA) serves metrics on `127.0.0.1:2381` only, until you set `etcd-expose-metrics: true` |

The API server and the kubelet need no change: the chart already scrapes them on ports 6443 and 10250. There is one more k3s detail: all components run in one process and share one metrics registry, so **every endpoint returns the metrics of every component**. k3s' own docs recommend scraping a single endpoint for that reason. The chart's dashboards and alerts select on the `job` label (`kube-scheduler`, `kube-controller-manager`, `kube-etcd`), so the overlay below keeps one job per component and drops the large duplicate metric families (`apiserver_*`, `kubelet_*`) from those jobs.

The whole section is **optional and opt-in**. It restarts k3s and opens ports, so its blocks do nothing until you set the variable in their first line. On the single-node course VM, Steps 1, 3 and 4 work as written (the controller manager and scheduler only, no etcd). Remember that every later `helm upgrade` must pass the same overlay and `--set` flags, or it turns the scraping off again.

```mermaid
flowchart LR
    P[Prometheus pod] -->|"https :10257 (token)"| CM["kube-controller-manager<br/>(inside k3s)"]
    P -->|"https :10259 (token)"| S["kube-scheduler<br/>(inside k3s)"]
    P -->|"http :2381"| E["embedded etcd<br/>(HA only)"]
    P -->|"https :6443"| API["API server + k3s supervisor"]
```

### Step 1 — Expose the metrics endpoints

Run this on **every server node**, one at a time (on an HA cluster, wait until the node is `Ready` before you move on). It writes a drop-in instead of editing `config.yaml`; the `+` suffix appends to any `kube-controller-manager-arg` or `kube-scheduler-arg` lists set elsewhere instead of replacing them. It adds `etcd-expose-metrics` only where embedded etcd exists.

```bash
( ENABLE_CP_METRICS=REPLACE_ME   # set to yes: writes a k3s drop-in and restarts k3s on THIS server
[ "$ENABLE_CP_METRICS" = yes ] || { echo "Skipped: set ENABLE_CP_METRICS=yes"; exit 0; }
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/50-control-plane-metrics.yaml >/dev/null <<'EOF'
kube-controller-manager-arg+:
  - "bind-address=0.0.0.0"
kube-scheduler-arg+:
  - "bind-address=0.0.0.0"
EOF
# Embedded etcd only: also serve etcd metrics on the node IP (port 2381)
if sudo test -d /var/lib/rancher/k3s/server/db/etcd; then
  echo "etcd-expose-metrics: true" \
    | sudo tee -a /etc/rancher/k3s/config.yaml.d/50-control-plane-metrics.yaml >/dev/null
fi
sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
# expect 0.0.0.0:10257 and 0.0.0.0:10259 (or *:), plus <node-ip>:2381 with etcd
sudo ss -tlnp | grep -E ':(2381|10257|10259) '
)
```

> **Security trade-off.** Ports 10257 and 10259 check every request: Prometheus authenticates with its ServiceAccount token, and RBAC must allow `get` on `/metrics` (the chart grants it). Port 2381 is plain HTTP with no authentication: anyone who can reach it can read etcd's metrics (not its data). The CIS benchmark ([Module 09, Lesson 05](../09_security/05_hardening_guide.md)) expects `bind-address=127.0.0.1` for both components, so kube-bench now reports those two checks as failed: record it as an accepted exception, together with the firewall rules below.

### Step 2 — Allow the scrapes through firewalld

**Single-node cluster:** nothing to do. The Prometheus pod scrapes its own node, and its traffic comes from the pod network (`10.42.0.0/16`), which the course put in firewalld's `trusted` zone in Module 02.

**Multi-node cluster:** Prometheus runs on one node and scrapes the others. Flannel masquerades that traffic, so the other servers see it coming from a **node IP**. Open the three ports to the node network only, never to `public`. Run on every server node:

```bash
( NODE_NET=REPLACE_ME   # the network your nodes are on, e.g. 192.168.10.0/24
case "$NODE_NET" in REPLACE_ME|"") echo "Skipped: set NODE_NET"; exit 0 ;; esac
for port in 2381 10257 10259; do
  sudo firewall-cmd --permanent \
    --add-rich-rule="rule family=\"ipv4\" source address=\"$NODE_NET\" port port=\"$port\" protocol=\"tcp\" accept"
done
sudo firewall-cmd --reload
sudo firewall-cmd --list-rich-rules
)
```

### Step 3 — Enable the scrape jobs

The overlay [`labs/control-plane-prometheus-values.yaml`](labs/control-plane-prometheus-values.yaml) turns the three components and their default rules back on, with the k3s ports and schemes. The k3s servers are not pods, so the chart needs their IPs (`endpoints`); the block reads them from the nodes labelled `control-plane`, and turns on etcd scraping only if nodes carry the `etcd` role. Run it from the `10_monitoring` folder:

```bash
( ENABLE_CP_SCRAPE=REPLACE_ME   # set to yes after Step 1 on every server
[ "$ENABLE_CP_SCRAPE" = yes ] || { echo "Skipped: set ENABLE_CP_SCRAPE=yes"; exit 0; }
SERVER_IPS=$(kubectl get nodes -l node-role.kubernetes.io/control-plane=true \
  -o jsonpath='{range .items[*]}{.status.addresses[?(@.type=="InternalIP")].address}{","}{end}')
SERVER_IPS=${SERVER_IPS%,}
[ -n "$SERVER_IPS" ] || { echo "No control-plane nodes found"; exit 1; }
echo "Server IPs: $SERVER_IPS"
ETCD_ARGS=()
if [ -n "$(kubectl get nodes -l node-role.kubernetes.io/etcd=true -o name)" ]; then
  echo "Embedded etcd found: enabling etcd scraping and the etcd rules"
  ETCD_ARGS=(--set kubeEtcd.enabled=true --set defaultRules.rules.etcd=true
             --set "kubeEtcd.endpoints={$SERVER_IPS}")
fi
helm upgrade kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --version 94.5.0 \
  --namespace monitoring \
  --values labs/prometheus-values.yaml \
  --values labs/control-plane-prometheus-values.yaml \
  --set "kubeControllerManager.endpoints={$SERVER_IPS}" \
  --set "kubeScheduler.endpoints={$SERVER_IPS}" \
  "${ETCD_ARGS[@]}" \
  --wait --timeout 10m
)
```

[Lesson 03](03_alerting.md#alerts-for-the-k3s-control-plane) lists the alerts this turns on and adds a few k3s-specific ones.

### Step 4 — Verify and undo

Check that every new target is up (`1`). The scrape interval is 60 s, so give it a minute or two after the upgrade:

```bash
command -v jq >/dev/null || sudo dnf install -y jq
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090 >/dev/null & PF=$!
sleep 3
curl -s http://localhost:9090/api/v1/query \
  --data-urlencode 'query=up{job=~"kube-controller-manager|kube-scheduler|kube-etcd"}' \
  | jq -r '.data.result[] | "\(.metric.job)  \(.metric.instance)  up=\(.value[1])"'
kill "$PF"
```

A target with `up=0` shows the reason on the Prometheus **Status → Targets** page: `connection refused` means Step 1 is missing on that node, a timeout means firewalld (Step 2), and `401`/`403` means the Prometheus token was rejected.

To undo, put the chart back on the lab values, then remove the drop-in on every server node (and the firewall rules, if you added them). The block does nothing until you set `DISABLE_CP_METRICS=yes`; run it from the `10_monitoring` folder:

```bash
( DISABLE_CP_METRICS=REPLACE_ME   # set to yes: re-runs helm upgrade and restarts k3s on THIS server
NODE_NET=REPLACE_ME               # only if you ran Step 2: the same network as there
[ "$DISABLE_CP_METRICS" = yes ] || { echo "Skipped: set DISABLE_CP_METRICS=yes"; exit 0; }
helm upgrade kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --version 94.5.0 --namespace monitoring \
  --values labs/prometheus-values.yaml --wait --timeout 10m
sudo rm -f /etc/rancher/k3s/config.yaml.d/50-control-plane-metrics.yaml
sudo systemctl restart k3s
kubectl wait --for=condition=Ready nodes --all --timeout=180s
if [ "$NODE_NET" != REPLACE_ME ] && [ -n "$NODE_NET" ]; then
  for port in 2381 10257 10259; do
    sudo firewall-cmd --permanent \
      --remove-rich-rule="rule family=\"ipv4\" source address=\"$NODE_NET\" port port=\"$port\" protocol=\"tcp\" accept"
  done
  sudo firewall-cmd --reload
fi
)
```

The `helm upgrade` only needs to run once; on the other server nodes it changes nothing.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

Use the values file at `labs/prometheus-values.yaml` to install kube-prometheus-stack.

```bash
# 1. Add repo
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# 2. Create namespace and the Grafana admin Secret (skipped if they exist)
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 || \
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24)"

# 3. Install (run from the 10_monitoring folder; upgrade --install is safe to repeat)
helm upgrade --install kube-prometheus-stack \
  prometheus-community/kube-prometheus-stack \
  --version 94.5.0 \
  --namespace monitoring \
  --values labs/prometheus-values.yaml \
  --wait --timeout 10m

# 4. Wait for pods. The operator creates the Prometheus StatefulSet after Helm
#    returns, so first wait (up to 5 min) for it to exist.
kubectl rollout status deployment/kube-prometheus-stack-grafana -n monitoring --timeout=300s
for i in $(seq 60); do
  kubectl get statefulset/prometheus-kube-prometheus-stack-prometheus -n monitoring >/dev/null 2>&1 && break
  sleep 5
done
kubectl rollout status statefulset/prometheus-kube-prometheus-stack-prometheus -n monitoring --timeout=300s

# 5. Open Prometheus UI
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090 &
# Visit http://localhost:9090

# 6. Try a PromQL query
# In the Prometheus UI Expression field, enter:
# 100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [kube-prometheus-stack (Helm chart)](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack)
- [Prometheus Operator — Design](https://prometheus-operator.dev/docs/getting-started/design/)
- [Prometheus Documentation](https://prometheus.io/docs/introduction/overview/)
- [k3s — Metrics](https://docs.k3s.io/reference/metrics)
- [k3s — server options (etcd-expose-metrics, *-arg)](https://docs.k3s.io/cli/server)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

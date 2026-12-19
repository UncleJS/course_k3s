# Performance Tuning
> Module 15 · Lesson 05 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
1. [Identifying Bottlenecks](#identifying-bottlenecks)
   - [Performance Investigation Checklist](#performance-investigation-checklist)
2. [kubectl top — Resource Usage](#kubectl-top--resource-usage)
   - [Metrics Server Troubleshooting](#metrics-server-troubleshooting)
3. [Common Performance Issues in k3s](#common-performance-issues-in-k3s)
   - [SQLite Datastore Bottleneck](#sqlite-datastore-bottleneck)
   - [Traefik Overhead](#traefik-overhead)
   - [etcd Tuning (Embedded etcd Clusters)](#etcd-tuning-embedded-etcd-clusters)
   - [API Server Memory](#api-server-memory)
4. [Node-Level Tuning](#node-level-tuning)
   - [Kernel Parameters (sysctl)](#kernel-parameters-sysctl)
   - [CPU Governor](#cpu-governor)
   - [Disk Scheduler](#disk-scheduler)
5. [Container Resource Limits Impact](#container-resource-limits-impact)
   - [CPU Throttling](#cpu-throttling)
   - [Memory Pressure and OOM](#memory-pressure-and-oom)
   - [Recommended Resource Sizing Process](#recommended-resource-sizing-process)
6. [HPA Configuration for Performance](#hpa-configuration-for-performance)
7. [Profiling Go Services with pprof](#profiling-go-services-with-pprof)
   - [Accessing pprof on k3s Components](#accessing-pprof-on-k3s-components)
   - [Profiling Your Own Go Applications](#profiling-your-own-go-applications)
8. [Benchmarking Commands and Tuning Reference](#benchmarking-commands-and-tuning-reference)
   - [Benchmarking Commands](#benchmarking-commands)
   - [Performance Tuning Reference Table](#performance-tuning-reference-table)
9. [Further Reading](#further-reading)

---

## Identifying Bottlenecks

Performance problems in Kubernetes typically fall into four resource categories:

```mermaid
graph TD
    Symptom([Poor Performance or High Latency]) --> CPU{"CPU Throttling?"}
    CPU -->|Yes| CPU_Fix[Increase CPU limits or scale out with HPA]
    CPU -->|No| MEM{"OOMKills or Memory Pressure?"}
    MEM -->|Yes| MEM_Fix[Increase memory limits or fix memory leak]
    MEM -->|No| DISK{"High disk I/O or IOPS saturation?"}
    DISK -->|Yes| DISK_Fix[Use faster storage or reduce write amplification]
    DISK -->|No| NET{"Network bandwidth / latency?"}
    NET -->|Yes| NET_Fix[Check CNI MTU or move pods closer]
    NET -->|No| APP{"Application-level bottleneck?"}
    APP -->|Yes| PROF[Profile with pprof or app profiler]

    style CPU_Fix fill:#d4edda,stroke:#28a745
    style MEM_Fix fill:#d4edda,stroke:#28a745
    style DISK_Fix fill:#d4edda,stroke:#28a745
    style NET_Fix fill:#d4edda,stroke:#28a745
    style PROF fill:#cce5ff,stroke:#004085
```

### Performance Investigation Checklist

```bash
# 1. Node resources
kubectl top nodes

# 2. Pod resources (sorted by CPU)
kubectl top pods -A --sort-by=cpu

# 3. Pod resources (sorted by memory)
kubectl top pods -A --sort-by=memory

# 4. Find CPU-throttled containers (via cgroup stats)
# On the node:
sudo find /sys/fs/cgroup/kubepods.slice -name cpu.stat -exec grep -H throttled {} +

# 5. Find OOMKill events
kubectl get events -A --field-selector reason=OOMKilling
dmesg | grep -i oom

# 6. Check disk I/O on the node (iostat and sar come from sysstat)
sudo dnf install -y sysstat
iostat -x 1 5
# Per-process I/O (interactive, Ctrl-C to quit): sudo dnf install -y iotop-c && sudo iotop-c -a

# 7. Check network I/O (per-interface counters)
sar -n DEV 1 5
ip -s link
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## kubectl top — Resource Usage

`kubectl top` queries the Metrics Server (built into k3s) for live CPU and memory usage.

```bash
# Node-level resource usage
kubectl top nodes

# Example output:
# NAME       CPU(cores)   CPU%   MEMORY(bytes)   MEMORY%
# server-1   312m         15%    1589Mi          41%
# worker-1   89m          4%     823Mi           21%

# Pod-level resource usage (all namespaces)
kubectl top pods -A

# Sort by CPU descending
kubectl top pods -A --sort-by=cpu

# Sort by memory descending
kubectl top pods -A --sort-by=memory

# Pod resource usage with container breakdown
kubectl top pods -A --containers

# Filter to a specific namespace
kubectl top pods -n my-app

# Watch mode (re-run every 3 seconds; Ctrl+C to stop). Run it on its own:
# watch -n3 kubectl top pods -A --sort-by=cpu
```

### Metrics Server Troubleshooting

```bash
# Verify metrics-server is running (k3s includes this by default)
kubectl get pods -n kube-system | grep metrics-server

# If kubectl top returns "error: Metrics API not available":
kubectl get apiservice v1beta1.metrics.k8s.io
# Should be Available: True

# Check metrics-server logs
kubectl logs -n kube-system -l k8s-app=metrics-server
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Performance Issues in k3s

### SQLite Datastore Bottleneck

Single-node k3s uses SQLite as the default datastore. SQLite is single-writer and can become a
bottleneck under heavy API server load.

**Symptoms:**
- High API server latency (`kubectl` commands are slow)
- k3s logs show: `slow SQL query` or SQLite lock contention

```bash
# Check API server latency
time kubectl get pods -A

# sqlite3 is not installed by default on Rocky/RHEL
command -v sqlite3 >/dev/null || sudo dnf install -y sqlite

# Note: k3s stores cluster state via kine on SQLite, which already runs in WAL mode.
# Inspect size/fragmentation, but the durable fix for write pressure is embedded etcd (below).
sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db \
  "SELECT page_count * page_size / 1024 / 1024 AS size_mb FROM pragma_page_count(), pragma_page_size();"
```

Vacuuming reclaims space and defragments the database. It is only safe with k3s stopped, so the API is down while it runs. The block backs up the database first, and does nothing until you set `VACUUM_DB=yes` in its first line:

```bash
( VACUUM_DB=REPLACE_ME   # set to yes to stop k3s and vacuum state.db
[ "$VACUUM_DB" = yes ] || { echo "Skipped: set VACUUM_DB=yes"; exit 0; }
sudo test -f /var/lib/rancher/k3s/server/db/state.db || { echo "SQLite datastore only: skipped"; exit 0; }
sudo systemctl stop k3s
sudo cp -a /var/lib/rancher/k3s/server/db "/root/k3s-db-pre-vacuum-$(date +%Y%m%d-%H%M%S)" \
  && sudo sqlite3 /var/lib/rancher/k3s/server/db/state.db "VACUUM;"
sudo systemctl start k3s
)
```

Once the cluster works normally again, remove the backup copy (it is as large as the database):

```bash
sudo sh -c 'rm -rf /root/k3s-db-pre-vacuum-*'
```

**Long-term fix:** Migrate to embedded etcd (`--cluster-init`) for clusters with > 100 nodes or
heavy API load.

### Traefik Overhead

Traefik processes all ingress traffic and can become a bottleneck under high request volume.

```bash
# Check Traefik CPU/memory
kubectl top pods -n kube-system -l app.kubernetes.io/name=traefik
```

To scale Traefik, set the replica count in its `HelmChartConfig`. A plain `kubectl scale deployment traefik` does not last: the k3s Helm controller resets it on the next chart run. Module 07 (and Module 08) keep the one `traefik` HelmChartConfig in `/var/lib/rancher/k3s/server/manifests/traefik-config.yaml`, and k3s re-applies that file whenever it starts, so the change goes into that file too. The block below keeps every setting already in the file (Module 07's access logs, dashboard and resource limits, or Module 08's metrics) and only adds `deployment.replicas`. If the file does not exist yet, it starts from Module 07's settings. It saves the file as it was to `~/traefik-config-before-15-05.yaml` for the undo block, and does nothing until you set `SCALE_TRAEFIK=yes` in its first line.

```bash
( SCALE_TRAEFIK=REPLACE_ME   # set to yes to run 3 Traefik replicas (undo with the block below)
[ "$SCALE_TRAEFIK" = yes ] || { echo "Skipped: set SCALE_TRAEFIK=yes"; exit 0; }
TCFG=/var/lib/rancher/k3s/server/manifests/traefik-config.yaml
# Save the file as it is now, once (an empty copy means there was no file)
[ -f ~/traefik-config-before-15-05.yaml ] || \
  { sudo cat "$TCFG" 2>/dev/null || true; } > ~/traefik-config-before-15-05.yaml
if sudo grep -q '^    deployment:' "$TCFG" 2>/dev/null; then
  echo "$TCFG already has a deployment: key: add replicas: 3 under it by hand"; exit 0
fi
if [ -s ~/traefik-config-before-15-05.yaml ]; then
  # valuesContent is the last key in the file, so new values go at the end.
  # sed adds a final newline if the file lacks one.
  sed -e '$a\' ~/traefik-config-before-15-05.yaml > traefik-scaled.yaml
else
  # No file yet: start from the Module 07 settings
  cat > traefik-scaled.yaml <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    # Enable access logs
    logs:
      access:
        enabled: true

    # Create the dashboard IngressRoute (on the internal "traefik" entrypoint)
    ingressRoute:
      dashboard:
        enabled: true

    # Optional: force an HTTP→HTTPS redirect on the web entrypoint.
    # Left commented out: with it on, every plain-HTTP test in the labs
    # (and in later modules) gets a 301 with an empty body instead of the app.
    # Turn it on only after you have working certificates.
    # ports:
    #   web:
    #     http:
    #       redirections:
    #         entryPoint:
    #           to: websecure
    #           scheme: https
    #           permanent: true

    # Set resource limits
    resources:
      requests:
        cpu: 100m
        memory: 50Mi
      limits:
        cpu: 300m
        memory: 150Mi
EOF
fi
# The one new setting (each replica keeps the small Module 07 requests,
# which matters on the 4 GB course node)
printf '\n    # Added in Module 15, Lesson 05\n    deployment:\n      replicas: 3\n' >> traefik-scaled.yaml
sudo tee "$TCFG" < traefik-scaled.yaml >/dev/null
rm -f traefik-scaled.yaml
)
```

Check that three replicas come up (k3s applies the file within seconds, then the Helm controller needs a minute to run):

```bash
sleep 60
kubectl -n kube-system get deploy traefik
```

Undo: write the file back as it was before the block above. If there was no file before the scaling, the block writes Module 07's original settings. Without a saved copy (the scaling never ran, or the undo already did) it changes nothing.

```bash
( SCALE_TRAEFIK=REPLACE_ME   # set to yes to undo the scaling above
[ "$SCALE_TRAEFIK" = yes ] || { echo "Skipped: set SCALE_TRAEFIK=yes"; exit 0; }
TCFG=/var/lib/rancher/k3s/server/manifests/traefik-config.yaml
[ -f ~/traefik-config-before-15-05.yaml ] || { echo "No saved copy in ~/traefik-config-before-15-05.yaml: nothing to undo"; exit 0; }
if [ -s ~/traefik-config-before-15-05.yaml ]; then
  sudo tee "$TCFG" < ~/traefik-config-before-15-05.yaml >/dev/null
else
  sudo tee "$TCFG" >/dev/null <<'EOF'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    # Enable access logs
    logs:
      access:
        enabled: true

    # Create the dashboard IngressRoute (on the internal "traefik" entrypoint)
    ingressRoute:
      dashboard:
        enabled: true

    # Optional: force an HTTP→HTTPS redirect on the web entrypoint.
    # Left commented out: with it on, every plain-HTTP test in the labs
    # (and in later modules) gets a 301 with an empty body instead of the app.
    # Turn it on only after you have working certificates.
    # ports:
    #   web:
    #     http:
    #       redirections:
    #         entryPoint:
    #           to: websecure
    #           scheme: https
    #           permanent: true

    # Set resource limits
    resources:
      requests:
        cpu: 100m
        memory: 50Mi
      limits:
        cpu: 300m
        memory: 150Mi
EOF
fi
rm -f ~/traefik-config-before-15-05.yaml
sleep 15
kubectl rollout status deploy/traefik -n kube-system --timeout=180s
)
```

### etcd Tuning (Embedded etcd Clusters)

For HA clusters with embedded etcd:

```bash
# k3s does not ship etcdctl and has no `k3s etcdctl` subcommand.
# Install etcdctl yourself (from the etcd release tarball), then point it
# at the k3s etcd client certs:
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
command -v etcdctl >/dev/null || { echo "etcdctl not installed: skipped"; exit 0; }
export ETCDCTL_ENDPOINTS=https://127.0.0.1:2379
export ETCDCTL_CACERT=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt
export ETCDCTL_CERT=/var/lib/rancher/k3s/server/tls/etcd/server-client.crt
export ETCDCTL_KEY=/var/lib/rancher/k3s/server/tls/etcd/server-client.key

# Check etcd performance (-E keeps the ETCDCTL_* variables under sudo)
sudo -E etcdctl endpoint status --write-out=table

# Check etcd I/O latency
sudo -E etcdctl check perf
)

# etcd tuning via a k3s config drop-in:
# /etc/rancher/k3s/config.yaml.d/50-etcd.yaml
# etcd-arg:
#   - "quota-backend-bytes=4294967296"    # 4Gi max DB size (default 2Gi)
#   - "auto-compaction-mode=periodic"
#   - "auto-compaction-retention=1h"
#   - "snapshot-count=5000"              # Raft snapshot interval in applied entries (default 10000 in etcd 3.6; 100000 in 3.5)
```

### API Server Memory

```bash
# Check API server memory usage (k3s runs it inside the k3s server process)
ps -o rss,args -C k3s-server

# ⚠ ADVANCED / LAST RESORT — disabling the watch cache shifts read load onto the
# datastore (kine/etcd) and usually makes a small k3s node SLOWER, not faster.
# Prefer reducing object count or moving to embedded etcd first.
# /etc/rancher/k3s/config.yaml
# kube-apiserver-arg:
#   - "watch-cache=false"               # disables watch cache: lower apiserver RAM, much higher datastore load
#   - "default-watch-cache-size=100"    # smaller cache (default: varies)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node-Level Tuning

### Kernel Parameters (sysctl)

These settings are for production nodes under heavy load; the course node does not need them. The block does nothing until you set `APPLY_SYSCTL=yes` in its first line, and the block after it removes them again.

```bash
( APPLY_SYSCTL=REPLACE_ME   # set to yes to write /etc/sysctl.d/99-k3s.conf
[ "$APPLY_SYSCTL" = yes ] || { echo "Skipped: set APPLY_SYSCTL=yes"; exit 0; }
cat <<'EOF' | sudo tee /etc/sysctl.d/99-k3s.conf
# Network performance
net.core.somaxconn = 32768
net.ipv4.tcp_max_syn_backlog = 8096
net.core.netdev_max_backlog = 16384
net.ipv4.ip_local_port_range = 10240 65535
# Keep outgoing connections off the NodePort range (30000-32767)
net.ipv4.ip_local_reserved_ports = 30000-32767

# TCP keep-alive (faster detection of dead connections)
net.ipv4.tcp_keepalive_time = 600
net.ipv4.tcp_keepalive_intvl = 60
net.ipv4.tcp_keepalive_probes = 9

# Memory: allow more file handles for pods
fs.file-max = 2097152
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288

# VM tuning for database workloads
# Reduce swap usage (0 = disable swap). sysctl.d files do not allow
# comments at the end of a line, so keep comments on their own lines.
vm.swappiness = 10
vm.dirty_ratio = 30
vm.dirty_background_ratio = 5
EOF

sudo sysctl --system
)
```

Undo: remove the file and reload. Values that no other file sets keep their current value until the next reboot.

```bash
( APPLY_SYSCTL=REPLACE_ME   # set to yes to remove /etc/sysctl.d/99-k3s.conf
[ "$APPLY_SYSCTL" = yes ] || { echo "Skipped: set APPLY_SYSCTL=yes"; exit 0; }
sudo rm -f /etc/sysctl.d/99-k3s.conf
sudo sysctl --system >/dev/null
)
```

### CPU Governor

Set the CPU scaling governor to `performance` to eliminate frequency scaling latency:

```bash
# Check current governor. Most VMs have no cpufreq: then there is nothing to tune.
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null \
  || echo "no cpufreq on this machine (common on VMs): skip this section"
```

The next block sets every CPU to `performance` now and at each boot, with a small systemd unit (`cpupower frequency-set -g performance` from the `kernel-tools` package does the same once, but does not persist). It does nothing until you set `SET_GOVERNOR=yes` in its first line, or if the machine has no cpufreq.

```bash
( SET_GOVERNOR=REPLACE_ME   # set to yes to use the performance governor (undo with the next block)
[ "$SET_GOVERNOR" = yes ] || { echo "Skipped: set SET_GOVERNOR=yes"; exit 0; }
[ -e /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ] || { echo "no cpufreq on this machine: nothing changed"; exit 0; }
# One write per CPU: a redirect to a glob that matches several files fails.
# $$ is how a systemd unit passes a literal $ to the shell.
cat <<'EOF' | sudo tee /etc/systemd/system/cpu-performance.service >/dev/null
[Unit]
Description=Set CPU governor to performance

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do echo performance > "$$f"; done'

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now cpu-performance
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor | sort | uniq -c
)
```

Undo: remove the unit. The governor goes back to the default at the next reboot.

```bash
( SET_GOVERNOR=REPLACE_ME   # set to yes to remove the cpu-performance unit
[ "$SET_GOVERNOR" = yes ] || { echo "Skipped: set SET_GOVERNOR=yes"; exit 0; }
sudo systemctl disable cpu-performance 2>/dev/null || true
sudo rm -f /etc/systemd/system/cpu-performance.service
sudo systemctl daemon-reload
)
```

### Disk Scheduler

For NVMe SSDs, use the `none` scheduler (no scheduling overhead); for SATA SSDs, `mq-deadline`. Disk names differ per machine (`nvme0n1`, `sda`, and `vda` on a KVM VM such as the course node), so check yours first:

```bash
# Current scheduler of every disk (the active one is in [brackets])
for d in $(lsblk -dno NAME,TYPE | awk '$2=="disk"{print $1}'); do
  printf '%-10s %s\n' "$d" "$(cat /sys/block/$d/queue/scheduler)"
done
```

The next block applies that policy now and keeps it with a udev rule. It only touches `nvme*` disks and non-rotational `sd*` disks, so a VM's `vda` keeps its setting (the hypervisor schedules the real I/O). It does nothing until you set `SET_SCHEDULER=yes` in its first line.

```bash
( SET_SCHEDULER=REPLACE_ME   # set to yes to install the udev rule (undo with the next block)
[ "$SET_SCHEDULER" = yes ] || { echo "Skipped: set SET_SCHEDULER=yes"; exit 0; }
cat <<'EOF' | sudo tee /etc/udev/rules.d/60-io-scheduler.rules >/dev/null
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ENV{DEVTYPE}=="disk", ATTR{queue/scheduler}="none"
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline"
EOF
sudo udevadm control --reload
sudo udevadm trigger --subsystem-match=block --action=change
for d in $(lsblk -dno NAME,TYPE | awk '$2=="disk"{print $1}'); do
  printf '%-10s %s\n' "$d" "$(cat /sys/block/$d/queue/scheduler)"
done
)
```

Undo: remove the rule. The kernel default comes back at the next reboot.

```bash
( SET_SCHEDULER=REPLACE_ME   # set to yes to remove the udev rule
[ "$SET_SCHEDULER" = yes ] || { echo "Skipped: set SET_SCHEDULER=yes"; exit 0; }
sudo rm -f /etc/udev/rules.d/60-io-scheduler.rules
sudo udevadm control --reload
)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Container Resource Limits Impact

### CPU Throttling

CPU throttling occurs when a container's CPU usage exceeds its `limits.cpu`. Throttled time is
counted in the `cpu.throttled_time` cgroup metric.

```bash
# Set these to your own values first:
( POD="REPLACE_ME"; NAMESPACE="default"
[ "$POD" != REPLACE_ME ] || { echo "set POD first"; exit 0; }

# Check CPU throttling stats for a pod's containers (run on the node)
# The systemd cgroup driver writes the pod UID with "_" instead of "-"
# (e.g. kubepods-burstable-pod1234_abcd.slice), so convert it first
POD_UID=$(kubectl get pod "${POD}" -n "${NAMESPACE}" -o jsonpath='{.metadata.uid}' | tr - _)
[ -n "$POD_UID" ] || { echo "pod $POD not found in $NAMESPACE"; exit 0; }
sudo find /sys/fs/cgroup -name "cpu.stat" -path "*${POD_UID}*" -exec grep -H throttled {} \;
)

# A simpler approach: check with cAdvisor metrics (if Prometheus installed)
# container_cpu_cfs_throttled_seconds_total{namespace="my-app"}

# Rule of thumb: if throttled_periods / total_periods > 25%, increase CPU limits
```

### Memory Pressure and OOM

```bash
# Check current memory usage vs limits for each container
kubectl top pods -n my-app --containers

# Check for OOMKill events
kubectl get events -n my-app --field-selector reason=OOMKilling

# Find containers approaching their memory limit
kubectl top pods -A --containers | awk '
NR>1 {
  # Parse memory usage (strip Mi suffix)
  # This is a basic example — use Prometheus for production monitoring
  print $0
}'
```

### Recommended Resource Sizing Process

```bash
# Step 1: Deploy with NO limits (or very high limits)
# Step 2: Run realistic load tests
# Step 3: Observe actual usage:
kubectl top pods -n my-app --containers
# Step 4: Set requests = P50 usage, limits = P99 usage (with 20% headroom)
# Step 5: Enable HPA to handle spikes rather than oversizing limits
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## HPA Configuration for Performance

HPA automatically adds replicas to handle increased load, reducing the need for oversized resource
limits.

```yaml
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
  maxReplicas: 20
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60    # Scale when avg CPU > 60% of requests.cpu
  behavior:
    scaleUp:
      # Scale up aggressively during traffic spikes
      stabilizationWindowSeconds: 30
      policies:
        - type: Percent
          value: 100        # Double replicas at most per period
          periodSeconds: 30
        - type: Pods
          value: 5          # Add at most 5 pods per period
          periodSeconds: 30
      selectPolicy: Max     # Use the more aggressive of the two policies
    scaleDown:
      # Scale down slowly to avoid flapping
      stabilizationWindowSeconds: 600   # 10 minutes
      policies:
        - type: Percent
          value: 10
          periodSeconds: 60
```

```bash
# Monitor HPA scaling activity
kubectl describe hpa my-api-hpa -n my-app
kubectl get events -n my-app | grep HorizontalPodAutoscaler

# Watch HPA status (Ctrl+C to stop). Run it on its own:
# watch kubectl get hpa -n my-app
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Profiling Go Services with pprof

The Kubernetes control plane and many in-cluster services (including k3s itself) are written in Go.
Go's `pprof` profiler can identify CPU and memory bottlenecks.

### Accessing pprof on k3s Components

In k3s the API server is not a pod: it runs inside the k3s server process. k3s has an experimental flag that serves pprof on the supervisor port (6443). It is not meant for production and it restarts k3s, so the block does nothing until you set `ENABLE_PPROF=yes` in its first line; remove the drop-in when you are done (block below).

```bash
( ENABLE_PPROF=REPLACE_ME   # set to yes to turn on pprof (restarts k3s)
[ "$ENABLE_PPROF" = yes ] || { echo "Skipped: set ENABLE_PPROF=yes"; exit 0; }
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/90-pprof.yaml > /dev/null <<'EOF'
enable-pprof: true
EOF
sudo systemctl restart k3s
)
```

Collect profiles on the server node. The files are analysed with `go tool pprof`, which needs a Go toolchain: the course node has none, so copy the files to a machine with Go.

```bash

# Collect profiles on the server node, using the admin client cert
TLS=/var/lib/rancher/k3s/server/tls
PPROF="https://127.0.0.1:6443/debug/pprof"

# 30-second CPU profile
sudo curl -s --cacert "$TLS/server-ca.crt" \
  --cert "$TLS/client-admin.crt" --key "$TLS/client-admin.key" \
  "$PPROF/profile?seconds=30" -o cpu.pprof
# On a machine with Go: go tool pprof cpu.pprof

# Heap memory profile
sudo curl -s --cacert "$TLS/server-ca.crt" \
  --cert "$TLS/client-admin.crt" --key "$TLS/client-admin.key" \
  "$PPROF/heap" -o heap.pprof
# On a machine with Go: go tool pprof heap.pprof

# Goroutine dump
sudo curl -s --cacert "$TLS/server-ca.crt" \
  --cert "$TLS/client-admin.crt" --key "$TLS/client-admin.key" \
  "$PPROF/goroutine?debug=1" | head -50
```

When you are done, turn pprof off again:

```bash
( sudo test -f /etc/rancher/k3s/config.yaml.d/90-pprof.yaml || { echo "pprof is not enabled: nothing to undo"; exit 0; }
sudo rm -f /etc/rancher/k3s/config.yaml.d/90-pprof.yaml
sudo systemctl restart k3s
)
sudo rm -f cpu.pprof heap.pprof
```

### Profiling Your Own Go Applications

```yaml
# Add pprof endpoint to your app
# import _ "net/http/pprof"
# go func() { log.Fatal(http.ListenAndServe(":6060", nil)) }()

# Then port-forward and profile:
kubectl port-forward pod/my-go-app-xxxx 6060:6060 &

# CPU profile
go tool pprof http://localhost:6060/debug/pprof/profile?seconds=30

# Memory profile
go tool pprof http://localhost:6060/debug/pprof/heap

# Visualise (requires graphviz)
# Inside pprof interactive:
# (pprof) web
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Benchmarking Commands and Tuning Reference

### Benchmarking Commands

```bash
# API Server latency benchmark
time kubectl get pods -A --request-timeout=60s

# etcd performance check (embedded etcd and etcdctl only; same ETCDCTL_* as above)
( sudo test -d /var/lib/rancher/k3s/server/db/etcd || { echo "etcd datastore only: skipped"; exit 0; }
  command -v etcdctl >/dev/null || { echo "etcdctl not installed: skipped"; exit 0; }
  export ETCDCTL_ENDPOINTS=https://127.0.0.1:2379
  export ETCDCTL_CACERT=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt
  export ETCDCTL_CERT=/var/lib/rancher/k3s/server/tls/etcd/server-client.crt
  export ETCDCTL_KEY=/var/lib/rancher/k3s/server/tls/etcd/server-client.key
  sudo -E etcdctl check perf --load=l )   # l = large dataset

# Network bandwidth between nodes (multi-node only; needs iperf3 on both nodes:
# sudo dnf install -y iperf3, then run "iperf3 -s" on the target node)
( TARGET_NODE_IP="REPLACE_ME"
  [ "$TARGET_NODE_IP" != REPLACE_ME ] || { echo "Skipped: set TARGET_NODE_IP (multi-node only)"; exit 0; }
  command -v iperf3 >/dev/null || sudo dnf install -y iperf3
  iperf3 -c "${TARGET_NODE_IP}" -t 30 -P 4 )

# Disk I/O benchmark (using fio). Writes a 1 GiB test file; check free space
# first (df -h /var/lib/rancher) — the course node has a 20 GB disk.
sudo dnf install -y fio
sudo fio --name=seqwrite --rw=write --bs=1M --size=1G \
  --numjobs=1 --runtime=30 --time_based \
  --filename=/var/lib/rancher/k3s/bench-test \
  --ioengine=libaio --iodepth=32 \
  --group_reporting
sudo rm -f /var/lib/rancher/k3s/bench-test

# DNS query benchmark
kubectl run dns-bench --rm --attach --restart=Never \
  --image=nicolaka/netshoot:v0.17 \
  -- bash -c 'for i in $(seq 1 100); do
    dig +short kubernetes.default.svc.cluster.local @10.43.0.10 > /dev/null
  done; echo done'
```

### Performance Tuning Reference Table

| Area | Default | Tuned Value | When to Apply |
|---|---|---|---|
| Datastore | SQLite/kine (already WAL) | embedded etcd (`--cluster-init`) | Single-node with heavy API writes, or > 100 nodes |
| etcd snapshot-count | 10000 | 5000 | Snapshot the raft log more often (smaller in-memory log; not keyspace compaction) |
| etcd quota-backend-bytes | 2Gi | 4–8Gi | Large clusters / many objects |
| CPU governor | powersave / ondemand | performance | Latency-sensitive workloads |
| Disk I/O scheduler (NVMe) | mq-deadline | none | NVMe SSDs only |
| net.core.somaxconn | kernel-dependent (check: `sysctl net.core.somaxconn`; 4096 on kernel 6.12) | 32768 | High connection rate services |
| fs.inotify.max_user_watches | scales with RAM (check: `sysctl fs.inotify.max_user_watches`) | 524288 | Large number of watched files (e.g., Prometheus) |
| vm.swappiness | 60 | 10 | All Kubernetes nodes |
| Traefik replicas | 1 | 2–4 | High-traffic ingress |
| CoreDNS replicas | 1 | 2–3 | Large clusters / high DNS query rate |
| HPA scaleUp window | 0s | 30s | Prevent rapid thrashing |
| HPA scaleDown window | 300s | 600s | Prevent premature scale-down |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Kubernetes — Resource Management for Pods](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [k3s — Datastore Options](https://docs.k3s.io/datastore)
- [Kubernetes — Considerations for Large Clusters](https://kubernetes.io/docs/setup/best-practices/cluster-large/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

# Alerting
> Module 10 · Lesson 03 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [PrometheusRule CRD](#prometheusrule-crd)
  - [Basic structure](#basic-structure)
  - [Label matching](#label-matching)
- [Alert Rule Examples](#alert-rule-examples)
  - [High CPU usage](#high-cpu-usage)
  - [Pod crashlooping](#pod-crashlooping)
  - [Disk usage high](#disk-usage-high)
  - [Memory pressure](#memory-pressure)
  - [Deployment not fully available](#deployment-not-fully-available)
- [Alertmanager Concepts](#alertmanager-concepts)
  - [Routes](#routes)
  - [Receivers](#receivers)
  - [Groups](#groups)
  - [Inhibitions](#inhibitions)
- [Alertmanager Configuration](#alertmanager-configuration)
  - [Global alertmanager.yaml (Helm values)](#global-alertmanageryaml-helm-values)
- [Slack and Email Receivers](#slack-and-email-receivers)
  - [Slack receiver — full example](#slack-receiver--full-example)
  - [Email receiver — full example](#email-receiver--full-example)
  - [Webhook receiver (generic)](#webhook-receiver-generic)
- [Silences and Inhibitions](#silences-and-inhibitions)
  - [Silences](#silences)
  - [Inhibitions — production patterns](#inhibitions--production-patterns)
- [Testing Alerts](#testing-alerts)
  - [Method 1: Check rule evaluation in Prometheus UI](#method-1-check-rule-evaluation-in-prometheus-ui)
  - [Method 2: Force an alert to fire (test environment only)](#method-2-force-an-alert-to-fire-test-environment-only)
  - [Method 3: amtool check-config](#method-3-amtool-check-config)
  - [Method 4: promtool check rules](#method-4-promtool-check-rules)
  - [Method 5: Alertmanager test notification](#method-5-alertmanager-test-notification)
- [Alert Fatigue Best Practices](#alert-fatigue-best-practices)
  - [The golden rules](#the-golden-rules)
  - [Severity tier definitions](#severity-tier-definitions)
  - [Reducing default kube-prometheus-stack noise](#reducing-default-kube-prometheus-stack-noise)
  - [Alert deduplication with Alertmanager](#alert-deduplication-with-alertmanager)
- [Alerts for the k3s control plane](#alerts-for-the-k3s-control-plane)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Alerting in the kube-prometheus-stack involves two components:

1. **Prometheus** — evaluates alert rules against collected metrics; when a condition fires it sends an alert to Alertmanager.
2. **Alertmanager** — receives alerts, deduplicates them, groups related alerts together, applies routing rules, and delivers notifications to receivers (Slack, email, PagerDuty, etc.).

```mermaid
sequenceDiagram
    participant P as Prometheus
    participant PR as PrometheusRule CRD
    participant AM as Alertmanager
    participant S as Slack
    participant E as Email

    P->>PR: Read alert rules (every evaluationInterval)
    PR-->>P: Rule definitions
    P->>P: Evaluate: is condition true?

    Note over P: Condition true for >= "for" duration
    P->>P: Alert state: FIRING

    P->>AM: POST /api/v2/alerts (alert payload)
    AM->>AM: Group alerts by (namespace, alertname)
    AM->>AM: Apply route matching
    AM->>AM: Wait groupWait (30s) for more alerts

    AM->>S: Send grouped notification
    AM->>E: Send grouped notification (if critical)

    Note over AM: Alert resolves
    P->>AM: POST /api/v2/alerts (resolved)
    AM->>S: Send resolved notification
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## PrometheusRule CRD

`PrometheusRule` is a CRD provided by the Prometheus Operator. It allows you to define alert rules and recording rules as Kubernetes objects — no manual `prometheus.yml` editing required.

### Basic structure

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: my-alert-rules
  namespace: monitoring
  labels:
    release: kube-prometheus-stack   # required with chart defaults (ruleSelector); optional if ruleSelectorNilUsesHelmValues=false
spec:
  groups:
    - name: group-name             # logical grouping
      interval: 1m                 # evaluation interval (overrides global)
      rules:
        - alert: AlertName         # alert rules
          expr: <promql>
          for: 5m                  # must be true for this duration before firing
          labels:
            severity: warning      # custom labels attached to the alert
          annotations:
            summary: "Short description"
            description: "Detailed description with {{ $value | humanize }}"

        - record: recorded:metric:name   # recording rules (no "alert" field)
          expr: <promql>
```

### Label matching

With chart defaults the `Prometheus` CRD has a `ruleSelector` on the Helm release label, so your PrometheusRule needs matching labels. (The lab values set `ruleSelectorNilUsesHelmValues: false`, which selects all rules and makes the label optional.)

```bash
kubectl get prometheus -n monitoring kube-prometheus-stack-prometheus \
  -o jsonpath='{.spec.ruleSelector}'
# Output: {"matchLabels":{"release":"kube-prometheus-stack"}}
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Alert Rule Examples

### High CPU usage

```yaml
- alert: HighNodeCPUUsage
  expr: |
    100 - (
      avg by (instance) (
        rate(node_cpu_seconds_total{mode="idle"}[5m])
      ) * 100
    ) > 80
  for: 5m
  labels:
    severity: warning
  annotations:
    summary: "High CPU usage on {{ $labels.instance }}"
    description: >
      Node {{ $labels.instance }} CPU usage is {{ $value | humanize }}%
      (threshold: 80%). Sustained for 5 minutes.
    runbook: "https://wiki.example.com/runbooks/high-cpu"
```

### Pod crashlooping

```yaml
- alert: PodCrashLooping
  expr: |
    rate(kube_pod_container_status_restarts_total[15m]) * 60 * 15 > 3
  for: 5m
  labels:
    severity: critical
  annotations:
    summary: "Pod {{ $labels.namespace }}/{{ $labels.pod }} is crashlooping"
    description: >
      Container {{ $labels.container }} in pod {{ $labels.pod }}
      (namespace {{ $labels.namespace }}) has restarted
      {{ $value | humanize }} times in the last 15 minutes.
```

### Disk usage high

```yaml
- alert: NodeDiskUsageHigh
  expr: |
    (
      node_filesystem_size_bytes{fstype!~"tmpfs|overlay|squashfs"}
      - node_filesystem_free_bytes{fstype!~"tmpfs|overlay|squashfs"}
    )
    /
    node_filesystem_size_bytes{fstype!~"tmpfs|overlay|squashfs"}
    * 100 > 85
  for: 5m
  labels:
    severity: warning
  annotations:
    summary: "Disk {{ $labels.device }} on {{ $labels.instance }} is {{ $value | humanize }}% full"
    description: >
      Filesystem {{ $labels.mountpoint }} on {{ $labels.instance }}
      is {{ $value | humanize }}% full. Device: {{ $labels.device }}.
```

### Memory pressure

```yaml
- alert: NodeMemoryPressure
  expr: |
    (
      node_memory_MemAvailable_bytes /
      node_memory_MemTotal_bytes
    ) * 100 < 10
  for: 2m
  labels:
    severity: critical
  annotations:
    summary: "Low memory on {{ $labels.instance }}"
    description: >
      Node {{ $labels.instance }} has only {{ $value | humanize }}%
      memory available (less than 10%).
```

### Deployment not fully available

```yaml
- alert: DeploymentNotAvailable
  expr: |
    kube_deployment_status_replicas_available
    /
    kube_deployment_spec_replicas < 0.5
  for: 5m
  labels:
    severity: critical
  annotations:
    summary: "Deployment {{ $labels.namespace }}/{{ $labels.deployment }} has fewer than 50% replicas"
    description: >
      Deployment {{ $labels.deployment }} in namespace {{ $labels.namespace }}
      has {{ $value | humanizePercentage }} of desired replicas available.
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Alertmanager Concepts

### Routes

Routes define a tree of matchers. Alertmanager walks the tree top-to-bottom and routes each alert to the first matching node (or all matching nodes if `continue: true`).

```mermaid
flowchart TD
    IN[Incoming alert] --> ROOT["Root route receiver: default"]
    ROOT --> R1{"severity=critical?"}
    R1 -->|yes| C["Critical route receiver: slack-critical + email"]
    R1 -->|no| R2{"severity=warning?"}
    R2 -->|yes| W["Warning route receiver: slack-warnings"]
    R2 -->|no| D["Default route receiver: slack-general"]
```

### Receivers

Receivers define where to send notifications: Slack, email, PagerDuty, OpsGenie, webhook, etc.

### Groups

Alertmanager groups related alerts together before sending. Grouping reduces notification spam when many alerts fire simultaneously (e.g., a node goes down and 30 pod alerts fire at once).

```yaml
route:
  group_by: [namespace, alertname]   # group alerts with same namespace + alertname
  group_wait: 30s                    # wait 30s for more alerts before first notification
  group_interval: 5m                 # wait 5m between notifications for ongoing group
  repeat_interval: 4h                # re-notify after 4h if alert still firing
```

### Inhibitions

An inhibition rule **suppresses** one alert when another is already firing. Example: suppress all `warning` alerts for a namespace when a `critical` alert is firing for the same namespace.

```yaml
inhibit_rules:
  - source_matchers:
      - severity = "critical"
    target_matchers:
      - severity = "warning"
    equal: [namespace, alertname]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Alertmanager Configuration

Alertmanager configuration ends up in a Kubernetes Secret, but with kube-prometheus-stack that Secret (`alertmanager-kube-prometheus-stack-alertmanager`) is **owned by the Helm chart**: it is rendered from `alertmanager.config` in your values file and overwritten on every `helm upgrade`. Do not `kubectl apply` your own Secret with that name. You have two supported options:

1. **Global config in Helm values** (`alertmanager.config`): good for the base route, global defaults and a default `null` receiver.
2. **`AlertmanagerConfig` CRD** (namespace-scoped, `monitoring.coreos.com/v1alpha1`, the version the kube-prometheus-stack CRD serves; `v1beta1` additionally needs the operator's conversion webhook, which the chart does not deploy): the Prometheus Operator merges each selected CR into the final configuration. Credentials are referenced from Secrets, so no webhook URL or SMTP password sits in the manifest. The lab file `labs/alertmanager-config.yaml` uses this approach (together with `alertmanagerConfigSelector: {}` and `alertmanagerConfigMatcherStrategy.type: None` in `labs/prometheus-values.yaml`; without the `None` strategy the operator adds a `namespace` matcher to every route).

### Global alertmanager.yaml (Helm values)

```yaml
# values.yaml: the chart renders this into its Alertmanager Secret
alertmanager:
  config:
    global:
      resolve_timeout: 5m
      slack_api_url: "https://hooks.slack.com/services/PLACEHOLDER"
      smtp_smarthost: "smtp.example.com:587"
      smtp_from: "alertmanager@example.com"
      smtp_auth_username: "alertmanager@example.com"
      smtp_auth_password: "SMTP_PASSWORD_PLACEHOLDER"
      smtp_require_tls: true

    route:
      receiver: slack-warnings
      group_by: [namespace, alertname, severity]
      group_wait: 30s
      group_interval: 5m
      repeat_interval: 4h
      routes:
        - matchers:
            - severity =~ "critical"
          receiver: slack-critical
          continue: true
        - matchers:
            - severity = "critical"
          receiver: email-critical

    receivers:
      - name: slack-warnings
        slack_configs:
          - channel: "#alerts"
            send_resolved: true
            title: '{{ template "slack.default.title" . }}'
            text: '{{ template "slack.default.text" . }}'

      - name: slack-critical
        slack_configs:
          - channel: "#alerts-critical"
            send_resolved: true

      - name: email-critical
        email_configs:
          - to: "oncall@example.com"
            send_resolved: true

    inhibit_rules:
      - source_matchers:
          - severity = "critical"
        target_matchers:
          - severity = "warning"
        equal: [namespace, alertname]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Slack and Email Receivers

### Slack receiver — full example

```yaml
receivers:
  - name: slack-critical
    slack_configs:
      - api_url: "https://hooks.slack.com/services/T.../B.../..."
        channel: "#alerts-critical"
        username: "Alertmanager"
        icon_emoji: ":fire:"
        send_resolved: true
        title: |
          [{{ .Status | toUpper }}{{ if eq .Status "firing" }}:{{ .Alerts.Firing | len }}{{ end }}]
          {{ .CommonLabels.alertname }}
        text: |
          {{ range .Alerts }}
          *Alert:* {{ .Annotations.summary }}
          *Severity:* {{ .Labels.severity }}
          *Namespace:* {{ .Labels.namespace }}
          *Description:* {{ .Annotations.description }}
          {{ if .Annotations.runbook }}*Runbook:* {{ .Annotations.runbook }}{{ end }}
          {{ end }}
        actions:
          - type: button
            text: "View in Grafana"
            url: "https://grafana.example.com/d/kubernetes-cluster"
```

### Email receiver — full example

```yaml
receivers:
  - name: email-critical
    email_configs:
      - to: "oncall@example.com, team-lead@example.com"
        from: "alertmanager@example.com"
        smarthost: "smtp.gmail.com:587"
        auth_username: "alertmanager@example.com"
        auth_identity: "alertmanager@example.com"
        auth_password: "APP_PASSWORD_PLACEHOLDER"
        send_resolved: true
        html: |
          <h2>{{ .Status | title }}</h2>
          {{ range .Alerts }}
          <p><b>{{ .Annotations.summary }}</b></p>
          <p>{{ .Annotations.description }}</p>
          {{ end }}
```

### Webhook receiver (generic)

```yaml
receivers:
  - name: webhook-generic
    webhook_configs:
      - url: "https://webhook.example.com/alertmanager"
        send_resolved: true
        http_config:
          bearer_token: "TOKEN_PLACEHOLDER"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Silences and Inhibitions

### Silences

A silence **mutes** alerts for a defined time window. Useful during planned maintenance.

**Via the Alertmanager UI:**

1. Open Alertmanager UI (`http://localhost:9093` via port-forward or NodePort).
2. Click **Silences** → **Create Silence**.
3. Set matchers (e.g., `namespace=production`), duration, and a comment.
4. Click **Create**.

**Via the amtool CLI:**

amtool also ships inside the Alertmanager container, so you don't have to install it. To use it on the node instead, take it from the alertmanager tarball on the [Alertmanager releases page](https://github.com/prometheus/alertmanager/releases).

The block below runs amtool inside the Alertmanager pod, so it needs neither an install nor a port-forward. With amtool on the node, drop the `kubectl exec ... --` prefix.

```bash
# Create a 4-hour silence for all alerts in namespace production
kubectl exec -n monitoring alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager -- amtool silence add \
  --alertmanager.url=http://localhost:9093 \
  --duration=4h \
  --comment="Planned maintenance window" \
  namespace=production

# List active silences
kubectl exec -n monitoring alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager -- amtool silence query --alertmanager.url=http://localhost:9093

# Expire (delete) a silence: take its ID from the query output above
SILENCE_ID="REPLACE_ME"
if [ "$SILENCE_ID" = REPLACE_ME ]; then echo "set SILENCE_ID first"; else
  kubectl exec -n monitoring alertmanager-kube-prometheus-stack-alertmanager-0 -c alertmanager -- amtool silence expire --alertmanager.url=http://localhost:9093 "$SILENCE_ID"; fi
```

**Via kubectl (temporary silence as a YAML):**

Alertmanager doesn't natively use CRDs for silences — use the UI or amtool.

### Inhibitions — production patterns

| Pattern | Source alert | Suppresses |
|---|---|---|
| Critical overrides warning | `severity=critical` | `severity=warning` (same namespace + alertname) |
| Node down overrides pod alerts | `KubeNodeNotReady` | Pod alerts carrying the same `node` label |
| Maintenance mode | `MaintenanceMode` | All alerts (same namespace) |

```yaml
inhibit_rules:
  # Pattern 1: Critical overrides warning
  - source_matchers:
      - severity = "critical"
    target_matchers:
      - severity = "warning"
    equal: [namespace, alertname]

  # Pattern 2: NotReady node overrides pod-level alerts.
  # KubeNodeNotReady ships with kube-prometheus-stack and has a `node` label.
  # `equal: [node]` only works if the target alert also carries `node`; add it in
  # the rule expression with `* on (namespace, pod) group_left (node) kube_pod_info`
  # (see labs/alertmanager-config.yaml).
  - source_matchers:
      - alertname = "KubeNodeNotReady"
    target_matchers:
      - alertname =~ "PodCrashLooping|PodNotReady"
    equal: [node]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Testing Alerts

### Method 1: Check rule evaluation in Prometheus UI

1. Port-forward Prometheus: `kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090`.
2. Go to `http://localhost:9090/alerts`.
3. Verify your rules are listed. Rules show as `inactive`, `pending`, or `firing`.

### Method 2: Force an alert to fire (test environment only)

Artificially spike CPU to trigger `HighNodeCPUUsage`:

```bash
# Run a CPU-intensive pod: one busy loop per core, because the alert uses the
# node's average CPU and a single loop only fills one core. Each loop runs under
# its own "timeout 600", so they all stop after 10 minutes even if you forget the
# cleanup below.
kubectl delete pod cpu-stress --ignore-not-found
kubectl run cpu-stress --image=busybox:1.38 --restart=Never -- \
  sh -c 'for i in $(seq "$(nproc)"); do timeout 600 sh -c "while :; do :; done" & done; wait'

# After ~5 minutes, check Prometheus /alerts for FIRING state
```

When you have seen the alert fire, clean up:

```bash
kubectl delete pod cpu-stress --ignore-not-found
```

### Method 3: amtool check-config

amtool comes from the alertmanager tarball on the [Alertmanager releases page](https://github.com/prometheus/alertmanager/releases).

```bash
# Validate alertmanager config syntax (replace the path with your file)
command -v amtool >/dev/null || echo "amtool not installed: see the releases page above"
# amtool check-config /path/to/alertmanager.yaml
```

### Method 4: promtool check rules

promtool comes from the prometheus tarball on the [Prometheus releases page](https://github.com/prometheus/prometheus/releases); yq is a single binary from the [yq releases page](https://github.com/mikefarah/yq/releases) (`yq_linux_amd64`).

```bash
# promtool reads plain Prometheus rule files, not the PrometheusRule CR
# (it fails on apiVersion, kind and spec). Extract .spec first with yq:
# (replace the paths with your files)
command -v promtool >/dev/null && command -v yq >/dev/null || echo "promtool or yq not installed: see the releases pages above"
# yq '.spec' /path/to/prometheusrule.yaml > /path/to/rules.yaml
# promtool check rules /path/to/rules.yaml

# Example output:
# Checking /path/to/rules.yaml
#   SUCCESS: 5 rules found
```

### Method 5: Alertmanager test notification

The Alertmanager web UI has no "send test notification" button. Post a test alert to the API instead:

```bash
# Send a test alert to Alertmanager (v2 API; the v1 /api/v1/alerts endpoint
# was removed in Alertmanager 0.27+), through a short-lived port-forward
kubectl port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093 >/dev/null & PF_PID=$!
sleep 3
curl -X POST http://localhost:9093/api/v2/alerts \
  -H "Content-Type: application/json" \
  -d '[{
    "labels": {
      "alertname": "TestAlert",
      "severity": "warning",
      "namespace": "default"
    },
    "annotations": {
      "summary": "This is a test alert",
      "description": "Testing Alertmanager configuration"
    },
    "startsAt": "'$(date -u +%Y-%m-%dT%H:%M:%SZ)'"
  }]'
kill "$PF_PID"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Alert Fatigue Best Practices

Alert fatigue occurs when too many low-quality alerts are sent, causing the team to start ignoring notifications. This is one of the most common operational failures.

### The golden rules

| Rule | Detail |
|---|---|
| **Every alert must be actionable** | If you cannot act on the alert, it is noise. Delete it or make it a dashboard panel instead. |
| **Use the `for` duration** | Never set `for: 0s`. Always require the condition to be sustained before alerting. |
| **Alert on symptoms, not causes** | Alert on "users can't reach the service", not "CPU is high". |
| **Tier your severities** | Use `critical` (page immediately), `warning` (check soon), `info` (for dashboards only). |
| **Write runbooks** | Every alert `annotations` should include a `runbook` URL. |
| **Review alerts quarterly** | Delete or downgrade any alert that fired but no action was taken. |

### Severity tier definitions

```yaml
# CRITICAL — wake someone up NOW
# - User-facing service is down
# - Data loss is imminent
# - SLA breach within minutes

# WARNING — check within business hours
# - Performance degradation
# - Resource usage trending toward a limit
# - Non-critical components degraded

# INFO — never pages; used in dashboards only
# - Informational events (deployments, restarts)
```

### Reducing default kube-prometheus-stack noise

The chart ships with many default alerts, some of which are not appropriate for all environments. Disable specific groups. The control-plane groups are off on k3s because their targets are unreachable until you expose them; once you do, turn them back on as described in [Alerts for the k3s control plane](#alerts-for-the-k3s-control-plane):

```yaml
defaultRules:
  rules:
    etcd: false                  # no etcd metrics unless embedded etcd + etcd-expose-metrics
    kubeApiserverSlos: false     # SLO burn-rate rules are often too noisy on small clusters
    kubeControllerManager: false # k3s binds it to 127.0.0.1: unreachable for Prometheus
    kubeSchedulerAlerting: false # same for the scheduler
    kubeSchedulerRecording: false
  disabled:
    KubeAPIErrorBudgetBurn: true # too noisy on small clusters
    KubeClientErrors: true
```

### Alert deduplication with Alertmanager

Use `group_by` carefully. Over-grouping hides related issues; under-grouping creates notification storms:

```yaml
route:
  # Good: group by namespace + alertname + severity
  group_by: [namespace, alertname, severity]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 6h   # don't re-notify more often than every 6 hours
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Alerts for the k3s control plane

With the control plane scraped ([Lesson 01, Monitoring the k3s control plane](01_prometheus_stack.md#monitoring-the-k3s-control-plane)), the overlay also turns the chart's matching default rule groups back on. The ones that matter most:

| Alert (chart default) | Fires when | Group in `defaultRules.rules` |
|---|---|---|
| `KubeControllerManagerDown`, `KubeControllerManagerInstanceUnreachable` | The target disappears, or one is down, for 15 min | `kubeControllerManager` |
| `KubeSchedulerDown`, `KubeSchedulerInstanceUnreachable` | The same for the scheduler | `kubeSchedulerAlerting` |
| `etcdMembersDown`, `etcdInsufficientMembers` | Members are unreachable; quorum is at risk | `etcd` (embedded etcd only) |
| `etcdNoLeader` | A member has had no leader for 1 min | `etcd` |
| `etcdHighNumberOfLeaderChanges` | 4 or more leader elections within 15 min (slow disk or network) | `etcd` |
| `etcdHighFsyncDurations` | WAL fsync p99 above 0.5 s (warning) or 1 s (critical): the disk is too slow for etcd | `etcd` |
| `etcdDatabaseQuotaLowSpace` | The database is above 95% of its quota | `etcd` |
| `KubeClientCertificateExpiration` | A client certificate presented to the API server expires within 7 days (warning) or 24 h (critical) | `kubernetesSystem` (on in the lab) |

Two k3s-specific gaps remain, and [`labs/control-plane-rules.yaml`](labs/control-plane-rules.yaml) fills them instead of duplicating the defaults:

- **`K3sEtcdDatabaseNearQuota`** warns at **80%** of the etcd quota. The default fires at 95%, which leaves little time: at 100% etcd raises a `NOSPACE` alarm and rejects every write, so nothing in the cluster can change until you compact and defragment.
- **`K3sCertificateExpiringSoon`** watches k3s' own certificates through `k3s_certificate_expiration_seconds` (labels `subject` and `usage`), warning below 30 days and critical below 7. k3s issues 1-year certificates and renews them **at startup** when fewer than 120 days remain, so a node that restarts now and then never gets close. The alert catches servers that have run untouched for 8 months or more, and agents whose certificates the server cannot renew.

The certificate metric comes from the k3s process on port 6443, which the chart already scrapes as the `apiserver` job. Check that Prometheus has it before you rely on the alert; if the query returns nothing, add `supervisor-metrics: true` to the drop-in from Lesson 01, Step 1, and restart k3s:

```bash
command -v jq >/dev/null || sudo dnf install -y jq
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090 >/dev/null & PF=$!
sleep 3
# Days left per k3s certificate (well above 120 on a node that restarts now and then)
curl -s http://localhost:9090/api/v1/query \
  --data-urlencode 'query=min by (subject, usage) (k3s_certificate_expiration_seconds) / 86400' \
  | jq -r '.data.result[] | "\(.metric.subject)  \(.metric.usage)  \(.value[1] | tonumber | floor) days"'
kill "$PF"
```

Apply the rules from the `10_monitoring` folder. They are safe on any cluster: without embedded etcd the etcd rule simply has no data.

```bash
kubectl apply -f labs/control-plane-rules.yaml
# The group "k3s-etcd" and "k3s-certificates" appear on http://localhost:9090/rules
# Remove: kubectl delete -f labs/control-plane-rules.yaml
```

On the node itself, `sudo k3s certificate check --output table` shows the same expiry dates, and k3s adds a `CertificateExpirationWarning` Event to the Node when a certificate has fewer than 120 days left.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

The lab file sends every notification to `alert-sink`, a small echo-server in the `monitoring` namespace that logs what it receives. It works offline and needs no Slack or mail account. Real Slack and email receivers are included at the end of the file as a commented-out section; enable them only with real credentials, because a receiver that can't deliver makes `AlertmanagerFailedToSendAlerts` fire permanently. Run the lab from the `10_monitoring` folder.

```bash
# 1. Apply the alert sink, the AlertmanagerConfig and the PrometheusRule
kubectl apply -f labs/alertmanager-config.yaml
kubectl -n monitoring rollout status deploy/alert-sink --timeout=120s

# 2. Verify the rules are loaded in Prometheus
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090 >/dev/null & PROM_PF=$!
# Visit http://localhost:9090/rules: find the "node.alerts" and "pod.alerts" groups

# 3. Verify Alertmanager
kubectl port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093 >/dev/null & AM_PF=$!
sleep 3
# Visit http://localhost:9093

# 4. Send a test alert
curl -X POST http://localhost:9093/api/v2/alerts \
  -H "Content-Type: application/json" \
  -d '[{
    "labels": {
      "alertname": "TestAlert",
      "severity": "warning",
      "namespace": "default"
    },
    "annotations": {
      "summary": "Lab test alert",
      "description": "Verifying Alertmanager routing"
    },
    "startsAt": "'$(date -u +%Y-%m-%dT%H:%M:%SZ)'"
  }]'

# 5. Check the alert appears in the Alertmanager UI at http://localhost:9093,
#    and, after the 30s group wait, that alert-sink received the notification
sleep 45
kubectl -n monitoring logs deploy/alert-sink --tail=20

# 6. Create a silence for the test alert
#    In the UI: Silences → Create Silence
#    Matcher: alertname = TestAlert
#    Duration: 1h

# 7. Stop the port-forwards when you are done
kill "$PROM_PF" "$AM_PF" 2>/dev/null
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)


## Further Reading

- [Prometheus — Alerting Rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/)
- [Alertmanager Configuration](https://prometheus.io/docs/alerting/latest/configuration/)
- [Awesome Prometheus Alerts](https://samber.github.io/awesome-prometheus-alerts/)
- [k3s — Metrics (k3s_certificate_expiration_seconds)](https://docs.k3s.io/reference/metrics)
- [k3s — certificate management](https://docs.k3s.io/cli/certificate)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

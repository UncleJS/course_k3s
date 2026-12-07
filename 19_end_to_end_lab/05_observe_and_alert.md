# Observe and Alert
> Module 19 · Lesson 05 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Step 1 — Check the Scrape Targets](#step-1--check-the-scrape-targets)
- [Step 2 — Query the App's Metrics](#step-2--query-the-apps-metrics)
- [Step 3 — Open the Dashboard](#step-3--open-the-dashboard)
- [Step 4 — Fire the Error-Rate Alert](#step-4--fire-the-error-rate-alert)
- [Step 5 — Fire the Latency Alert](#step-5--fire-the-latency-alert)
- [Step 6 — Fire the Down Alert](#step-6--fire-the-down-alert)
- [How the Alert Rules Work](#how-the-alert-rules-work)
  - [Recording rules first](#recording-rules-first)
  - [Why absent() for the down alert](#why-absent-for-the-down-alert)
- [Checkpoint](#checkpoint)

---

## Overview

The monitoring objects were already in Git and deployed in Lesson 04: `servicemonitor.yaml`, `prometheusrule.yaml` and `dashboard-configmap.yaml` live in `app/` next to the Deployment. That is deliberate. When the app team adds an endpoint, they update the alert in the same pull request, and a rollback rolls the alert back too.

```mermaid
flowchart LR
    subgraph git["Your Git repo: app/"]
        SM["servicemonitor.yaml"]
        PRR["prometheusrule.yaml"]
        DB["dashboard-configmap.yaml"]
    end
    git -->|Flux| K8S[(k3s API)]
    K8S -->|watched by| OP[Prometheus Operator]
    OP -->|"scrape config + rules"| P[Prometheus]
    K8S -->|"ConfigMap label grafana_dashboard=1"| GS[Grafana sidecar]
    GS --> G[Grafana]
    P -->|"scrape :9797/metrics"| POD[podinfo pods]
    P -->|firing alerts| AM[Alertmanager]
    G -->|PromQL| P
```

Have the three port-forwards from [Lesson 02](02_platform_setup.md#step-4--install-kube-prometheus-stack) running: Prometheus on `localhost:9090`, Grafana on `localhost:3000`, Alertmanager on `localhost:9093`. Keep `HOST` (Lesson 03) and `CA` (Lesson 02) set in your shell, and run this lesson's blocks in that one terminal. In a new terminal, this block sets them again the same way (it only fills in what is missing; if you set `NODE_IP` by hand in Lesson 03, set `HOST` by hand too):

```bash
[ -n "${HOST:-}" ] || HOST="podinfo.$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}').sslip.io"
[ -f "${CA:-}" ] || { CA=~/lab-ca.crt; kubectl get secret lab-root-ca -n cert-manager -o jsonpath='{.data.ca\.crt}' | base64 -d > "$CA"; }
export HOST CA
echo "HOST=$HOST"; echo "CA=$CA"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1 — Check the Scrape Targets

Open **http://localhost:9090/targets** and filter for `podinfo`. You should see the pool `serviceMonitor/podinfo/podinfo/0` with one target per pod, all `UP`.

Or from the command line:

```bash
curl -s 'http://localhost:9090/api/v1/query' --data-urlencode 'query=up{namespace="podinfo"}' \
  | grep -o '"pod":"[^"]*"\|"value":\[[^]]*\]'
# "pod":"podinfo-6c9d8b7f9d-x2k4p"
# "value":[1765000000,"1"]
# "pod":"podinfo-6c9d8b7f9d-r8m2q"
# "value":[1765000000,"1"]
```

If the pool is missing or the targets are `DOWN`:

| Symptom | Likely cause | Check |
|---|---|---|
| No `serviceMonitor/podinfo/...` pool at all | Prometheus does not select the ServiceMonitor | `kubectl get prometheus -n monitoring -o yaml \| grep -A3 serviceMonitorSelector` |
| Pool exists, 0 targets | ServiceMonitor selector or port name does not match the Service | `kubectl get endpoints podinfo -n podinfo` and compare labels and port names |
| Targets `DOWN`, "context deadline exceeded" | NetworkPolicy blocks Prometheus | `kubectl get networkpolicy allow-prometheus-scrape -n podinfo` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2 — Query the App's Metrics

Send some traffic through Traefik, then explore at **http://localhost:9090/graph**:

```bash
for i in $(seq 1 200); do curl -s -o /dev/null --cacert "$CA" "https://${HOST}/"; done
```

| Query | Shows |
|---|---|
| `http_requests_total{namespace="podinfo"}` | Raw counters, one series per pod and status code |
| `sum by (status) (rate(http_requests_total{namespace="podinfo"}[5m]))` | Requests per second per status code |
| `podinfo:http_requests:rate5m` | The same, precomputed by the lab's recording rule |
| `podinfo:http_request_duration_seconds:p95_5m` | 95th percentile latency |
| `ALERTS{alertname=~"Podinfo.*"}` | Lab alerts in `pending` or `firing` state |

> **Why is there traffic before you sent any?** The liveness and readiness probes call `/healthz` and `/readyz` every few seconds, and podinfo counts those requests too. That steady baseline is why the alerts below need a sustained fault to fire.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3 — Open the Dashboard

Log in to **http://localhost:3000** as `admin` (password from Lesson 02) and open **Dashboards → podinfo (e2e lab)**.

| Panel | Query behind it |
|---|---|
| Healthy targets | `sum(up{namespace="podinfo", job="podinfo"})` |
| Error ratio (5xx, 5m) | 5xx share of `podinfo:http_requests:rate5m`, red above 5 % |
| p95 latency (5m) | `podinfo:http_request_duration_seconds:p95_5m`, red above 0.5 s |
| Firing alerts | `count(ALERTS{alertname=~"Podinfo.*", alertstate="firing"})` |
| Requests per second by status | `podinfo:http_requests:rate5m` by `status` |
| p95 latency | the p95 recording rule over time |

The dashboard came from the `podinfo-dashboard` ConfigMap in the `monitoring` namespace, delivered by Flux. Try to edit a panel in the Grafana UI and save: Grafana refuses ("Cannot save provisioned dashboard") and offers only **Save as** a copy, because the dashboard is provisioned from the ConfigMap. To change it for good, export its JSON (**Export → Export as JSON**), paste it into `app/dashboard-configmap.yaml`, and push.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4 — Fire the Error-Rate Alert

podinfo's `/status/<code>` endpoint returns any status code you ask for. This block sends a steady stream of 500s for about 5 minutes in the background, so you can keep using this terminal:

```bash
if [ -z "${HOST:-}" ] || [ ! -f "${CA:-}" ]; then
  echo "STOP: set HOST and CA in this terminal first (see the Overview)"
else
  ( end=$((SECONDS + 300))
    while [ $SECONDS -lt $end ]; do
      curl -s -o /dev/null --cacert "$CA" "https://${HOST}/status/500"
      sleep 0.2
    done ) &
  ERRORS_PID=$!
  echo "Sending 500s for 5 minutes (stop early with: kill $ERRORS_PID)"
fi
```

Watch the alert move through its states at **http://localhost:9090/alerts**:

```mermaid
stateDiagram-v2
    [*] --> Inactive
    Inactive --> Pending: expr true<br/>(error ratio > 5 %)
    Pending --> Inactive: expr false before 2m
    Pending --> Firing: expr still true after for 2m
    Firing --> Inactive: expr false<br/>(resolved)
```

| Time after start | What you see |
|---|---|
| ~1 min | Dashboard "Error ratio" turns red; alert `PodinfoHighErrorRate` is **Pending** |
| ~3 min | Alert is **Firing**; it appears in Alertmanager at http://localhost:9093 |
| ~5-10 min after the loop stops | The 5-minute rate drains, the alert resolves |

In Alertmanager, try a **silence**: *New Silence*, matcher `alertname="PodinfoHighErrorRate"`, 15 minutes. That is how an on-call engineer mutes a known problem while working on it ([Module 10, Lesson 03](../10_monitoring/03_alerting.md#silences-and-inhibitions)).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5 — Fire the Latency Alert

`/delay/<seconds>` waits before answering. Run four slow callers in parallel for about 5 minutes:

```bash
if [ -z "${HOST:-}" ] || [ ! -f "${CA:-}" ]; then
  echo "STOP: set HOST and CA in this terminal first (see the Overview)"
else
  SLOW_PIDS=""
  for n in 1 2 3 4; do
    ( end=$((SECONDS + 300))
      while [ $SECONDS -lt $end ]; do
        curl -s -o /dev/null --cacert "$CA" "https://${HOST}/delay/2"
      done ) &
    SLOW_PIDS="$SLOW_PIDS $!"
  done
  wait $SLOW_PIDS    # only these four, not the port-forwards from Lesson 02
fi
```

About 2 requests per second take 2 s, against a probe baseline of under 1 request per second. Far more than 5 % of requests are slow, so the 95th percentile climbs to about 2 s and `PodinfoHighLatency` goes Pending, then Firing two minutes later.

> **Why p95 and not the average?** An average hides a slow tail: 90 fast requests and 10 requests that take 5 s average to about 0.5 s, which looks fine. The p95 says "1 in 20 users waits this long", which matches how users feel the problem.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 6 — Fire the Down Alert

To take podinfo down, you must stop Flux from undoing it. That is the drift correction from Lesson 04 working against you:

```bash
# Works without the flux CLI (with it: flux suspend kustomization podinfo)
kubectl patch kustomization podinfo -n flux-system --type=merge -p '{"spec":{"suspend":true}}'
kubectl get kustomization podinfo -n flux-system -o jsonpath='{.spec.suspend}{"\n"}'   # true

kubectl scale deploy/podinfo -n podinfo --replicas=0
```

Within about 3 minutes `PodinfoDown` is Firing (severity `critical`), and the dashboard's "Healthy targets" shows no data. Then bring it back through Flux:

```bash
# Works without the flux CLI (with it: flux resume kustomization podinfo)
kubectl patch kustomization podinfo -n flux-system --type=merge -p '{"spec":{"suspend":false}}'
kubectl annotate --overwrite kustomization/podinfo -n flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)"
sleep 20
kubectl -n flux-system wait --for=condition=Ready kustomization/podinfo --timeout=6m
kubectl -n podinfo rollout status deploy/podinfo --timeout=180s   # replicas restored from Git
kubectl get pods -n podinfo                                       # the alert resolves within minutes
```

> **Lesson learned:** a suspended Kustomization is itself a risk. If someone forgets to resume it, the cluster stops following Git without any error. `flux get kustomizations` shows `SUSPENDED True` (without the CLI: `kubectl get kustomization -n flux-system -o custom-columns=NAME:.metadata.name,SUSPENDED:.spec.suspend`); check it after every incident.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## How the Alert Rules Work

### Recording rules first

`prometheusrule.yaml` has two groups. The first precomputes expensive expressions every evaluation interval; the alerts and the dashboard reuse them:

```yaml
- record: podinfo:http_requests:rate5m
  expr: sum by (namespace, status) (rate(http_requests_total{namespace="podinfo"}[5m]))
```

The name follows the Prometheus convention `level:metric:operations`. The dashboard, the error alert and any ad-hoc query now agree on one definition of "request rate", and Prometheus computes it once instead of once per viewer.

### Why absent() for the down alert

```yaml
expr: absent(up{namespace="podinfo", job="podinfo"} == 1)
```

A naive `up{namespace="podinfo"} == 0` never fires when you scale to zero. With no pods there are no targets, so there is no `up` series at all, and a comparison against nothing returns nothing. `absent(... == 1)` asks the right question: "is there **no** healthy target?" It covers zero replicas, every pod crashing, and the ServiceMonitor being deleted.

| Situation | `up == 0` fires? | `absent(up == 1)` fires? |
|---|---|---|
| 1 of 2 pods failing scrapes | yes, though users are still served by the other pod (too noisy for a `critical` page) | no |
| All pods failing scrapes | yes | yes |
| Scaled to 0 | **no** | yes |
| ServiceMonitor deleted | **no** | yes |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checkpoint

Before the final lesson, [Lesson 06](06_verify_break_and_teardown.md):

- [ ] Prometheus shows one `UP` target per podinfo pod.
- [ ] The "podinfo (e2e lab)" dashboard shows data in every panel.
- [ ] `PodinfoHighErrorRate`, `PodinfoHighLatency` and `PodinfoDown` each reached **Firing** and then resolved.
- [ ] The Kustomization is resumed: `flux get kustomizations` shows `SUSPENDED False` (or `kubectl get kustomization podinfo -n flux-system -o jsonpath='{.spec.suspend}'` prints `false`).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

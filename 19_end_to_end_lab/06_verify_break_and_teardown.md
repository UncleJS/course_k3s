# Verify, Break and Tear Down
> Module 19 · Lesson 06 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Run the Full Check](#run-the-full-check)
- [Break and Fix](#break-and-fix)
  - [How to plant a fault](#how-to-plant-a-fault)
  - [Fault 1 — The empty Service](#fault-1--the-empty-service)
  - [Fault 2 — The wrong certificate](#fault-2--the-wrong-certificate)
  - [Fault 3 — The policy on the wrong port](#fault-3--the-policy-on-the-wrong-port)
  - [Fault 4 — The pod that is never created](#fault-4--the-pod-that-is-never-created)
  - [Fault 5 — The silent monitoring gap](#fault-5--the-silent-monitoring-gap)
- [A Debugging Order That Works](#a-debugging-order-that-works)
- [Tear Down](#tear-down)
- [Where to Go Next](#where-to-go-next)

---

## Overview

You have built the whole stack once. This lesson checks it in one pass, then breaks it five times in ways that happen in real clusters. Each fault is planted through **Git**, because Flux would revert a `kubectl` change within minutes. That is also how most real faults arrive: through a reviewed, merged pull request that looked fine.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Run the Full Check

[`labs/verify.sh`](labs/verify.sh) tests every layer and prints PASS or FAIL with a hint. It only reads, apart from one throwaway test pod it deletes again (the Pod Security check is a server-side dry run). If no Prometheus port-forward is running, it starts a temporary one for the monitoring checks. Exit status 0 means every check passed; 2 means some checks were skipped, which is **not** a pass.

`COURSE` is the course checkout path from [Lesson 03](03_app_ingress_and_tls.md#step-1--make-your-copy-of-the-app):

```bash
[ -f "$COURSE/19_end_to_end_lab/labs/verify.sh" ] || echo "STOP: set COURSE first (export COURSE=/full/path/to/course_k3s)"
bash "$COURSE"/19_end_to_end_lab/labs/verify.sh --host "$HOST" --ca "$CA"
```

```text
== Platform ==
  PASS cert-manager is running
  PASS ClusterIssuer e2e-lab-ca is Ready
  PASS Prometheus Operator CRDs exist
  PASS Flux controllers are running

== GitOps ==
  PASS GitRepository e2e-lab is Ready
  PASS Kustomization podinfo is Ready
  PASS Kustomization podinfo is not suspended
       applied revision: main@sha1:9b2e...
  PASS Deployment is managed by Flux

== Workload ==
  PASS Namespace enforces the restricted Pod Security Standard
  PASS Deployment has all 2 replicas available
  PASS Service podinfo has 2 ready endpoint(s)

== TLS and Ingress ==
  PASS Certificate podinfo is Ready
  PASS Traefik serves a certificate for podinfo.192.168.1.10.sslip.io
  PASS HTTPS request returns podinfo JSON (certificate trusted via lab CA)
  PASS HTTP redirects to HTTPS (301 https://podinfo.192.168.1.10.sslip.io/)

== Security ==
  PASS Pods outside the allow list cannot reach podinfo
  PASS Pod Security rejects a non-hardened pod

== Monitoring ==
  PASS Prometheus scrapes 2 podinfo target(s)
  PASS Prometheus loaded the three podinfo alert rules
  PASS No podinfo alerts are firing
  PASS Grafana dashboard ConfigMap exists

== Summary ==
  21 passed, 0 failed, 0 skipped
```

Get everything to PASS before you start breaking things. Run the script again after every fix below.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Break and Fix

### How to plant a fault

Each fault is one `sed` command in your app repository, then a commit and push. Plant **one fault at a time**, find the cause from the symptoms **before** you open the solution, fix it with `git revert`, and wait until `verify.sh` passes again.

The routine has two separate blocks. Never paste them together: the fix block reverts whatever commit is at the top, so it must only run after the plant block has really committed a fault.

**Plant** (after running the fault's `sed` command). The block stops if there is nothing to commit, for example because the `sed` did not match:

```bash
cd ~/k3s-e2e-lab
( git diff --quiet && { echo "STOP: nothing changed; run the fault's sed first"; exit 1; }
  git commit -am "fault N" && git push || exit 1
  kubectl annotate --overwrite gitrepository/e2e-lab -n flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)"
  echo "planted: $(git log -1 --format='%h %s')" )
```

**Fix** (only after you found the cause). It refuses to revert anything that is not a `fault` commit:

```bash
cd ~/k3s-e2e-lab
( case "$(git log -1 --format=%s)" in
    fault*) ;;
    *) echo "STOP: HEAD is not a fault commit: $(git log -1 --format=%s)"; exit 1 ;;
  esac
  git revert --no-edit HEAD && git push || exit 1
  kubectl annotate --overwrite gitrepository/e2e-lab -n flux-system reconcile.fluxcd.io/requestedAt="$(date +%s)" )
```

With the `flux` CLI, `flux reconcile kustomization podinfo --with-source` does the same as the `kubectl annotate` line and waits for the result.

A good habit for each fault: write down which `verify.sh` check failed first, and which command showed you the cause.

### Fault 1 — The empty Service

```bash
sed -i '/^  selector:/,/^  ports:/s/name: podinfo$/name: podinfo-web/' app/service.yaml
grep -A2 'selector:' app/service.yaml      # app.kubernetes.io/name: podinfo-web
```

**Symptoms:** the pods are healthy and the Deployment is fine, yet the site returns `503 Service Unavailable` (Traefik: "no available server"). A few minutes later `PodinfoDown` fires.

<details>
<summary>Solution</summary>

The Service selector no longer matches any pod label, so the Service has no endpoints. Traefik has nowhere to send the request, and Prometheus (which discovers targets through the same Service) loses the targets.

```bash
kubectl get endpointslices -n podinfo -l kubernetes.io/service-name=podinfo   # ENDPOINTS <unset>
kubectl get svc podinfo -n podinfo -o jsonpath='{.spec.selector}'; echo
kubectl get pods -n podinfo --show-labels
```

**Lesson:** "pods Running, Service empty" is always a label or selector mismatch. Flux reported `Ready` because a Service with no endpoints is still a valid, "healthy" Service; health checks do not test the connections between objects.

</details>

### Fault 2 — The wrong certificate

```bash
sed -i 's/^  - podinfo\./  - podlnfo./' app/certificate.yaml
grep -A1 dnsNames app/certificate.yaml
```

**Symptoms:** cert-manager issues a new certificate without complaint and Flux is `Ready`, but `curl --cacert "$CA" "https://$HOST/"` now fails with a certificate error (`curl: (60) SSL certificate problem: self-signed certificate`).

<details>
<summary>Solution</summary>

The certificate is valid, but for `podlnfo` (a lowercase L, not an i). Traefik picks a certificate by matching the requested name (SNI) against each certificate's names. Nothing matches `podinfo...`, so it falls back to its built-in `TRAEFIK DEFAULT CERT`, which is self-signed, and the client correctly refuses it.

```bash
openssl s_client -connect "$HOST:443" -servername "$HOST" </dev/null 2>/dev/null \
  | openssl x509 -noout -ext subjectAltName
kubectl get certificate podinfo -n podinfo -o jsonpath='{.spec.dnsNames}'; echo
kubectl get ingress podinfo -n podinfo -o jsonpath='{.spec.tls[0].hosts}'; echo
```

**Lesson:** the hostname appears in four places (Certificate, HTTPS Ingress `tls.hosts` and `rules.host`, redirect Ingress). Keeping them in step is fragile; a kustomize `replacements` entry, or the cert-manager Ingress annotation `cert-manager.io/cluster-issuer` (which derives the Certificate from the Ingress), removes the duplication.

</details>

### Fault 3 — The policy on the wrong port

```bash
sed -i 's/port: 9898}   # the container port, not the Service port/port: 80}     # the Service port (wrong!)/' app/networkpolicy.yaml
grep -n 'port: 80' app/networkpolicy.yaml
```

**Symptoms:** Traefik answers `504 Gateway Timeout` after a delay, or `502 Bad Gateway` straight away, depending on whether the blocked packets are dropped or rejected. Pods are Running, endpoints are fine, monitoring is fine.

<details>
<summary>Solution</summary>

NetworkPolicy is enforced at the pod, after the Service has translated port 80 to the container port 9898. A rule for port 80 matches nothing, so the default-deny policy drops Traefik's connections to 9898. Prometheus still works because it has its own rule for 9797.

```bash
kubectl get networkpolicy allow-traefik-to-app -n podinfo -o yaml | grep -A3 ports
kubectl get svc podinfo -n podinfo -o jsonpath='{.spec.ports[?(@.name=="http")]}'; echo
```

**Lesson:** a 502/504 from Traefik while pods and endpoints look healthy points at the path between them: NetworkPolicy, firewall, or a dead route. In a NetworkPolicy, always use the container port, or its name (`port: http`), which can never drift.

</details>

### Fault 4 — The pod that is never created

```bash
sed -i '/seccompProfile:/,/type: RuntimeDefault/d' app/deployment.yaml
git diff
```

**Symptoms:** the site still works. But the Kustomization goes `Ready False` after 5 minutes, and the Deployment's rollout never finishes.

<details>
<summary>Solution</summary>

Without `seccompProfile` the new pod template violates the restricted profile. Pod Security rejects every pod the ReplicaSet tries to create. There is no failing pod to look at: the error is only in the ReplicaSet's events.

```bash
kubectl get deploy podinfo -n podinfo                 # READY 2/2, UP-TO-DATE 0
kubectl describe rs -n podinfo | grep -A3 FailedCreate
# Warning  FailedCreate ... violates PodSecurity "restricted:latest": seccompProfile ...
kubectl get kustomization podinfo -n flux-system
```

**Lesson:** "no pod, no error on the pod" means look one level up, at the ReplicaSet (or Job, or StatefulSet) events. The site stayed up because the old pods were never replaced: `maxUnavailable: 0` and Flux's `wait: true` turned a broken change into a visible, harmless failure.

</details>

### Fault 5 — The silent monitoring gap

```bash
sed -i 's/- port: http-metrics       # the Service port name/- port: metrics            # the Service port name/' app/servicemonitor.yaml
grep -n 'port:' app/servicemonitor.yaml
```

**Symptoms:** everything works for users. Flux is `Ready`. The dashboard's rate and latency panels go empty ("Healthy targets" shows no data), and a few minutes later `PodinfoDown` fires as **critical**, even though nothing is down.

<details>
<summary>Solution</summary>

The ServiceMonitor names a port `metrics` that the Service does not have, so the Prometheus Operator generates a scrape job whose relabel rules drop every endpoint. The pool `serviceMonitor/podinfo/podinfo/0` still exists, but with 0 active targets, so there is no `up` series, and the `absent()` alert does exactly what it was built for.

```bash
kubectl get servicemonitor podinfo -n podinfo -o jsonpath='{.spec.endpoints[*].port}'; echo
kubectl get svc podinfo -n podinfo -o jsonpath='{.spec.ports[*].name}'; echo
# Prometheus → Status → Targets: serviceMonitor/podinfo/podinfo/0 shows 0 targets
# (Status → Service Discovery lists them all as dropped)
```

**Lesson:** the alert fired for a monitoring fault, not an app fault, and that is the right outcome. A monitoring setup that cannot tell you when it has gone blind is worse than none, because the silence looks like health. This is why `PodinfoDown` uses `absent()` and not `up == 0` ([Lesson 05](05_observe_and_alert.md#why-absent-for-the-down-alert)).

</details>

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## A Debugging Order That Works

All five faults are found fastest by following the request from the outside in, and asking at each hop "does this layer have what it needs from the next one?":

```mermaid
flowchart TD
    A{"Does Flux show Ready<br/>at my commit?"} -->|no| A1["kubectl describe kustomization<br/>→ apply error or health check"]
    A -->|yes| B{"DNS + TLS OK?<br/>openssl s_client"}
    B -->|no| B1["Certificate dnsNames,<br/>Ingress tls.hosts, Secret"]
    B -->|yes| C{"HTTP status from Traefik?"}
    C -->|404| C1["Ingress host / path / class"]
    C -->|503| C2["Service has no endpoints:<br/>selector vs labels"]
    C -->|"502 / 504"| C3["Traefik cannot reach pod:<br/>NetworkPolicy, targetPort"]
    C -->|200| D{"Metrics present?"}
    D -->|no| D1["ServiceMonitor selector + port name,<br/>Prometheus selector, NetworkPolicy"]
    D -->|yes| E([Healthy])
    style E fill:#22c55e,color:#fff
```

The same order is in [Module 15](../15_troubleshooting/02_common_problems.md), applied to one real stack.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Tear Down

Teardown has two parts. Part 1 removes only what this lab created and is always safe. Part 2 removes the shared platform and is opt-in.

**Part 1: the lab app.** Remove it through Flux: deleting a Kustomization with `prune: true` deletes everything it created, including the dashboard ConfigMap in `monitoring`.

```bash
# App (Flux prunes the podinfo namespace and everything in it)
kubectl delete kustomization podinfo -n flux-system
kubectl wait --for=delete namespace/podinfo --timeout=3m
kubectl delete gitrepository e2e-lab -n flux-system
kubectl delete secret e2e-lab-git-auth -n flux-system --ignore-not-found

# Lab CA issuers (COURSE is the course checkout path from Lesson 03)
[ -f "$COURSE/19_end_to_end_lab/labs/platform-issuers.yaml" ] \
  && kubectl delete -f "$COURSE"/19_end_to_end_lab/labs/platform-issuers.yaml --ignore-not-found \
  || echo "set COURSE first, then delete platform-issuers.yaml"
kubectl delete secret lab-root-ca -n cert-manager --ignore-not-found   # cert-manager keeps a Certificate's Secret

# Leftovers outside the cluster (~/lab-ca.crt exists if you re-exported the CA in Lesson 05)
rm -f "$CA" ~/lab-ca.crt
```

If you imported `lab-ca.crt` into a browser or your system trust store, **remove it now**. A trusted CA whose private key sat in a lab cluster is a standing risk.

To delete the Git repository too (optional): with `gh`, run `gh auth refresh -s delete_repo` once (the default login cannot delete repos), then `gh repo delete k3s-e2e-lab`; without `gh`, delete it in the web UI. If you want to redo the lab later, also run `git -C ~/k3s-e2e-lab remote remove origin`, or `gh repo create --source .` fails because `origin` already exists.

**Part 2: the shared platform (opt-in).**

> **Warning: this destroys the setups from earlier modules.** Flux, kube-prometheus-stack and cert-manager are shared. If you did Modules 07, 10 and 11 on this cluster, the block below deletes Module 11's Flux (and can prune what it deployed), Module 10's Prometheus and Grafana data, every ServiceMonitor and PrometheusRule, and every Certificate and Issuer in the cluster. Skip it unless you are done with the whole course on this cluster. If you installed cert-manager with Helm in Module 07, remove it with `helm uninstall` instead of the `kubectl delete -f` line.

The block only runs after you set `CONFIRM=yes`, and it refuses to delete a Helm-installed cert-manager:

```bash
CONFIRM="no"       # change to yes to really delete the shared platform
( [ "$CONFIRM" = yes ] || { echo "skipped: set CONFIRM=yes to delete Flux, monitoring and cert-manager"; exit 1; }

  # Flux: prefer the CLI, it removes finalizers in the right order
  if command -v flux >/dev/null; then flux uninstall --silent
  else kubectl delete -f https://github.com/fluxcd/flux2/releases/download/v2.10.1/install.yaml --ignore-not-found
  fi

  # Monitoring (Helm does not remove CRDs or PVCs)
  helm uninstall kube-prometheus-stack -n monitoring --ignore-not-found
  kubectl delete namespace monitoring --ignore-not-found
  kubectl delete service kube-prometheus-stack-kubelet -n kube-system --ignore-not-found   # left behind by the operator
  kubectl get crd -o name | grep monitoring.coreos.com | xargs -r kubectl delete

  # cert-manager
  if helm status cert-manager -n cert-manager >/dev/null 2>&1; then
    echo "cert-manager is a Helm release: run helm uninstall cert-manager -n cert-manager instead"
  else
    kubectl delete -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml --ignore-not-found
  fi )
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Where to Go Next

You can now take an app from a Git repository to a secured, monitored HTTPS endpoint on k3s. Natural next steps:

| Next step | Builds on | Module |
|---|---|---|
| Build the image yourself in CI and let Flux pick up new tags | Lesson 04 | [12 CI/CD](../12_cicd/01_cicd_patterns_for_k3s.md), [Flux image automation](../11_gitops/04_managing_apps_with_gitops.md#image-update-automation-with-flux) |
| Move the platform (cert-manager, monitoring) into its own Flux repo | Lesson 02 | [11 GitOps](../11_gitops/04_managing_apps_with_gitops.md#structuring-your-git-repository) |
| Back up the `podinfo` namespace and restore it to a new cluster | Whole lab | [13 Backup & DR](../13_backup_and_dr/02_velero_backup.md) |
| Run the stack on three nodes and drain one during load | `pdb.yaml` | [06 Multi-Node](../06_multi_node_cluster/01_adding_agent_nodes.md), [14 Maintenance](../14_maintenance/02_node_drain_cordon.md) |
| Route the alerts to Slack or email | Lesson 05 | [10 Alerting](../10_monitoring/03_alerting.md#slack-and-email-receivers) |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

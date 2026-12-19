# Platform Setup
> Module 19 · Lesson 02 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [Step 1 — Check the Cluster](#step-1--check-the-cluster)
- [Step 2 — Install cert-manager](#step-2--install-cert-manager)
- [Step 3 — Create the Lab CA](#step-3--create-the-lab-ca)
- [Step 4 — Install kube-prometheus-stack](#step-4--install-kube-prometheus-stack)
- [Step 5 — Install Flux](#step-5--install-flux)
- [Checkpoint](#checkpoint)
- [Why the Platform Is Not in the App Repo](#why-the-platform-is-not-in-the-app-repo)

---

## Overview

Before any app can use HTTPS, metrics or GitOps, the cluster needs the shared services that provide them. In a company a platform team owns these; in this lab you play that role first.

| Component | Version | Namespace | Installed with |
|---|---|---|---|
| Traefik | bundled with k3s | `kube-system` | already there |
| cert-manager | v1.21.3 | `cert-manager` | `kubectl apply` |
| Lab CA issuers | — | cluster-wide + `cert-manager` | `kubectl apply -f 19_end_to_end_lab/labs/platform-issuers.yaml` |
| kube-prometheus-stack | chart 94.5.0 | `monitoring` | `helm upgrade --install` |
| Flux | v2.10.1 | `flux-system` | `kubectl apply` |

Install them in this order: the app's `Certificate` needs cert-manager's CRDs, its `ServiceMonitor` needs the Prometheus Operator CRDs, and Flux applies all of it.

```mermaid
flowchart LR
    K["k3s + Traefik"] --> CM[cert-manager]
    CM --> CA[e2e-lab-ca issuer]
    K --> MON[kube-prometheus-stack]
    K --> FX[Flux]
    CA --> APP(["App, Lesson 03"])
    MON --> APP
    FX --> APP
```

If you already did Modules 07, 10 and 11 on this cluster, check the versions and skip the steps you have. Do not re-apply a component that is already installed another way: `kubectl apply` of `cert-manager.yaml` over a Helm-installed cert-manager, or of Flux's `install.yaml` over a bootstrapped Flux, causes ownership conflicts. This block shows what is already there:

```bash
kubectl get deploy -n cert-manager cert-manager 2>/dev/null && helm list -n cert-manager
helm list -n monitoring 2>/dev/null | grep kube-prometheus-stack
kubectl get deploy -n flux-system 2>/dev/null && kubectl get gitrepository -n flux-system 2>/dev/null
kubectl get ns argocd >/dev/null 2>&1 && echo "WARNING: Argo CD from Module 11 is still installed: run the teardown at the end of 11_gitops/03_argocd_install_and_setup.md first (it also frees the podinfo namespace)"
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 1 — Check the Cluster

```bash
kubectl get nodes -o wide
kubectl get pods -n kube-system -l app.kubernetes.io/name=traefik
kubectl get svc -n kube-system traefik     # EXTERNAL-IP = your node IP, ports 80 and 443
kubectl get storageclass                   # local-path (default)
```

Traefik must be running and its Service must have an external IP from ServiceLB. If it shows `<pending>`, another process on the node probably holds port 80 or 443 ([Module 07, Lesson 01](../07_ingress_and_tls/01_traefik_builtin.md)).

Check the NetworkPolicy controller too. k3s enforces policies with its embedded controller unless the server was started with `--disable-network-policy`:

```bash
# Should print nothing: the flag must not be set
sudo grep -rs disable-network-policy /etc/rancher/k3s/config.yaml /etc/rancher/k3s/config.yaml.d/ /etc/systemd/system/k3s.service
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 2 — Install cert-manager

```bash
kubectl get deploy -n cert-manager cert-manager >/dev/null 2>&1 && echo "cert-manager already installed, skipping" || \
  kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml

# Wait for the three deployments, the webhook especially
kubectl -n cert-manager rollout status deploy/cert-manager --timeout=180s
kubectl -n cert-manager rollout status deploy/cert-manager-webhook --timeout=180s
kubectl -n cert-manager rollout status deploy/cert-manager-cainjector --timeout=180s
```

> **Why wait?** Creating an `Issuer` or `Certificate` before the webhook is ready fails with `failed calling webhook "webhook.cert-manager.io"`. This is the most common first error with cert-manager.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 3 — Create the Lab CA

[`labs/platform-issuers.yaml`](labs/platform-issuers.yaml) creates three objects: a self-signed bootstrap issuer, a root CA certificate signed by it, and the `e2e-lab-ca` ClusterIssuer that signs app certificates with that root. The name differs from Module 07's `lab-ca` on purpose, so this lab neither changes nor deletes that issuer.

```bash
kubectl apply -f 19_end_to_end_lab/labs/platform-issuers.yaml

kubectl get clusterissuer
# NAME                   READY   AGE
# e2e-lab-ca             True    10s
# selfsigned-bootstrap   True    10s
# (plus Module 07's issuers, such as lab-ca, if you did Module 07)

kubectl get certificate -n cert-manager
# NAME          READY   SECRET        AGE
# lab-root-ca   True    lab-root-ca   10s
```

Export the CA certificate. You will hand it to `curl` (and optionally import it into your browser) so the app's certificate is trusted:

```bash
kubectl get secret lab-root-ca -n cert-manager \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > lab-ca.crt

openssl x509 -in lab-ca.crt -noout -subject -dates
# subject=CN = k3s-course-lab-ca
# notBefore=...
# notAfter=...

export CA="$PWD/lab-ca.crt"     # absolute path: the later lessons use "$CA" from any folder
```

The later lessons change directory, so they refer to the file as `"$CA"`. If you open a new terminal, set it again: `export CA=/full/path/to/lab-ca.crt`.

> **Keep the CA private.** Anyone with the `lab-root-ca` Secret can sign a certificate for any name your workstation would then trust. Remove the CA from your browser when you finish the lab (Lesson 06).

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 4 — Install kube-prometheus-stack

Use the values file from Module 10. It is tuned for small k3s clusters, and two of its settings matter for this lab:

| Setting | Effect here |
|---|---|
| `serviceMonitorSelectorNilUsesHelmValues: false` (and the same for rules) | Prometheus picks up the app's `ServiceMonitor` and `PrometheusRule` from any namespace |
| `grafana.sidecar.dashboards.searchNamespace: monitoring`, label `grafana_dashboard: "1"` | Grafana loads the app's dashboard `ConfigMap` from `monitoring` |

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
# Both are safe if Module 10's install is still there: the Secret is kept, the release upgraded
kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 || \
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24)"

helm upgrade --install kube-prometheus-stack \
  prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --version 94.5.0 \
  --values 10_monitoring/labs/prometheus-values.yaml

# Wait until all pods are Ready (2-4 minutes)
kubectl -n monitoring wait --for=condition=Ready pods --all --timeout=600s
kubectl -n monitoring get pods
```

Open the UIs; you need them again in Lessons 05 and 06. Each `port-forward` runs until you stop it, so either run each line in its own terminal, or paste this block to run all three in the background (they stop when you close the terminal):

```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090 >/dev/null 2>&1 &
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80 >/dev/null 2>&1 &
kubectl port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093 >/dev/null 2>&1 &
sleep 3; curl -fs -o /dev/null http://localhost:9090/-/ready && echo "Prometheus reachable"

# Grafana password
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
# Stop the port-forwards later with: kill %1 %2 %3   (or: pkill -f "kubectl port-forward")
```

> **Installed the chart without the course values?** Then Prometheus only selects objects labelled `release: kube-prometheus-stack`. The lab's `ServiceMonitor` and `PrometheusRule` carry that label for this reason, but the dashboard sidecar may watch a different namespace. Check with `helm get values kube-prometheus-stack -n monitoring -a | grep -A4 'dashboards:'`.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Step 5 — Install Flux

This lab installs the Flux controllers directly and adds the sync objects by hand in Lesson 04. That keeps the moving parts visible. `flux bootstrap` ([Module 11, Lesson 02](../11_gitops/02_flux_install_and_setup.md)) does the same and also commits Flux's own manifests into Git, which is what you want for a long-lived cluster.

```bash
# Skipped if Flux is already installed (for example bootstrapped in Module 11)
kubectl get deploy -n flux-system source-controller >/dev/null 2>&1 && echo "Flux already installed" || \
  kubectl apply -f https://github.com/fluxcd/flux2/releases/download/v2.10.1/install.yaml
kubectl -n flux-system wait --for=condition=Available deploy --all --timeout=180s

kubectl -n flux-system get deploy
# NAME                          READY
# helm-controller               1/1
# kustomize-controller          1/1
# notification-controller       1/1
# source-controller             1/1
```

With the optional `flux` CLI. Install it first if you do not have it (from the checksummed release tarball, into `/usr/local/bin`, as in [Module 11](../11_gitops/02_flux_install_and_setup.md#lab)):

```bash
command -v flux >/dev/null || ( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_linux_amd64.tar.gz &&
  curl -fsSLO https://github.com/fluxcd/flux2/releases/download/v2.10.1/flux_2.10.1_checksums.txt &&
  grep ' flux_2.10.1_linux_amd64.tar.gz$' flux_2.10.1_checksums.txt | sha256sum -c - &&
  tar xzf flux_2.10.1_linux_amd64.tar.gz flux &&
  sudo install -m 755 flux /usr/local/bin/flux )   # matches the controllers
flux check
# ✔ all checks passed
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Checkpoint

Run this block. Every line must report what the comment says before you continue to [Lesson 03](03_app_ingress_and_tls.md).

```bash
kubectl get clusterissuer e2e-lab-ca -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'; echo   # True
kubectl get crd servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com -o name    # 2 lines
kubectl get crd kustomizations.kustomize.toolkit.fluxcd.io gitrepositories.source.toolkit.fluxcd.io -o name  # 2 lines
kubectl get crd middlewares.traefik.io -o name                                                         # 1 line
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded                     # No resources found
test -s lab-ca.crt && echo "CA exported"                                                               # CA exported
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Why the Platform Is Not in the App Repo

It is tempting to put cert-manager, Prometheus and Flux into the same Git folder as the app. Do not:

| Concern | Platform (this lesson) | App (`app/` folder) |
|---|---|---|
| Owner | Cluster admins | App team |
| Lifecycle | Upgraded a few times a year | Changes daily |
| Blast radius | Every app on the cluster | One app |
| Permissions needed | Cluster-wide (CRDs, ClusterIssuers, webhooks) | One namespace (plus a dashboard ConfigMap) |

On a real cluster the platform lives in its own repository, also managed by Flux (`infrastructure/` in the [monorepo layout](../11_gitops/04_managing_apps_with_gitops.md#structuring-your-git-repository)), and app Kustomizations use `dependsOn` to wait for it.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

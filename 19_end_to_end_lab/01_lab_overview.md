# End-to-End Lab: Overview and Plan
> Module 19 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [What You Will Build](#what-you-will-build)
- [Architecture](#architecture)
  - [Request path](#request-path)
  - [Delivery path](#delivery-path)
  - [Certificate chain](#certificate-chain)
- [Which Module Each Piece Comes From](#which-module-each-piece-comes-from)
- [Prerequisites](#prerequisites)
  - [Cluster](#cluster)
  - [Tools on your workstation](#tools-on-your-workstation)
  - [A hostname without buying a domain](#a-hostname-without-buying-a-domain)
- [Lab Files](#lab-files)
- [Lesson Plan](#lesson-plan)
- [Definition of Done](#definition-of-done)

---

## Overview

Every earlier module teaches one tool in isolation. Real clusters do not work that way: a single request to your app passes through Traefik, a TLS certificate issued by cert-manager, a NetworkPolicy, and a Service before it reaches a pod that Flux deployed from Git, while Prometheus watches all of it.

This capstone module puts those pieces together on one k3s cluster. You deploy one small app, [podinfo](https://github.com/stefanprodan/podinfo), and by the end:

- it is reachable over **HTTPS** at a real hostname, with HTTP redirected to HTTPS;
- it runs under the **restricted** Pod Security Standard and a **default-deny** NetworkPolicy;
- every change reaches the cluster through **Git** and **Flux**, never through `kubectl apply`;
- **Prometheus** scrapes it, **alerts** fire when it breaks, and a **Grafana** dashboard that is itself stored in Git shows its health.

Plan two to three hours, spread over six lessons. Each lesson ends with a checkpoint: do not move on until it passes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## What You Will Build

| Layer | Object(s) | Lab file |
|---|---|---|
| Namespace + Pod Security | `Namespace` `podinfo` with `enforce: restricted` | `labs/app/namespace.yaml` |
| Workload | `Deployment` (2 replicas, non-root, read-only root FS), `PodDisruptionBudget` | `labs/app/deployment.yaml`, `labs/app/pdb.yaml` |
| Service | `Service` with named ports `http` and `http-metrics` | `labs/app/service.yaml` |
| Network security | Four `NetworkPolicy` objects: deny all, DNS, Traefik, Prometheus | `labs/app/networkpolicy.yaml` |
| TLS | Lab CA (`ClusterIssuer` `e2e-lab-ca`) and the app `Certificate` | `labs/platform-issuers.yaml`, `labs/app/certificate.yaml` |
| Ingress | HTTPS `Ingress`, HTTP redirect `Ingress`, Traefik `Middleware` | `labs/app/ingress.yaml` |
| GitOps | Flux `GitRepository` + `Kustomization` | `labs/flux-sync.yaml`, `labs/app/kustomization.yaml` |
| Monitoring | `ServiceMonitor`, `PrometheusRule`, Grafana dashboard `ConfigMap` | `labs/app/servicemonitor.yaml`, `labs/app/prometheusrule.yaml`, `labs/app/dashboard-configmap.yaml` |
| Verification | A script that checks every layer above | `labs/verify.sh` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Architecture

### Request path

A browser request enters through the k3s ServiceLB on ports 80/443, reaches Traefik, and is forwarded straight to a podinfo pod. Only Traefik and Prometheus may open connections to the pods.

```mermaid
flowchart LR
    U(["Browser / curl"]) -->|"https://podinfo.NODE-IP.sslip.io"| LB["ServiceLB<br/>:80 / :443"]
    LB --> T["Traefik<br/>kube-system"]
    T -->|"HTTP :80 → 30x redirect"| U
    T -->|"TLS ends here<br/>secret podinfo-tls"| S["Service podinfo<br/>port http"]
    S --> P1["podinfo pod 1<br/>:9898"]
    S --> P2["podinfo pod 2<br/>:9898"]
    PR["Prometheus<br/>monitoring"] -->|"scrape :9797/metrics"| P1
    PR --> P2
    NP{{"NetworkPolicy<br/>default deny"}} -. allows only .-> T
    NP -. allows only .-> PR

    style T fill:#0ea5e9,color:#fff
    style PR fill:#f59e0b,color:#fff
    style NP fill:#ef4444,color:#fff
```

### Delivery path

You never apply the app by hand once Lesson 04 is done. You push to Git; Flux pulls and applies.

```mermaid
sequenceDiagram
    participant You
    participant Git as Your Git repo
    participant SC as Flux source-controller
    participant KC as Flux kustomize-controller
    participant API as k3s API server

    You->>Git: git push (app/ changed)
    loop every 1m
        SC->>Git: fetch main
    end
    SC->>SC: new revision → artifact
    KC->>SC: download artifact
    KC->>KC: kustomize build ./app
    KC->>API: server-side apply (+ prune removed objects)
    KC->>API: wait until Deployment, Certificate, ... are Ready
    KC-->>You: Kustomization Ready=True (kubectl get kustomization -n flux-system)
```

### Certificate chain

The lab does not need public DNS or an open port 80. cert-manager runs a small private certificate authority, and you tell `curl` (or your browser) to trust it.

```mermaid
flowchart TD
    B["ClusterIssuer<br/>selfsigned-bootstrap"] -->|signs| CA["Certificate lab-root-ca<br/>isCA: true<br/>Secret in cert-manager ns"]
    CA -->|key pair used by| I["ClusterIssuer<br/>e2e-lab-ca"]
    I -->|signs| L["Certificate podinfo<br/>Secret podinfo-tls"]
    L -->|served by| T[Traefik]
    CA -.->|"export ca.crt → curl --cacert"| U([You])
```

On a public cluster with a real DNS name, swap `e2e-lab-ca` for the Let's Encrypt issuers from [Module 07](../07_ingress_and_tls/03_cert_manager_lets_encrypt.md); nothing else changes.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Which Module Each Piece Comes From

| Piece | Where it was taught | What is new here |
|---|---|---|
| Deployment, Service | [Module 03](../03_first_steps/03_pods_deployments_services.md) | Named ports used by both the Ingress and the ServiceMonitor |
| Traefik Ingress, Middleware | [Module 07](../07_ingress_and_tls/02_custom_ingress_rules.md) | Separate HTTP and HTTPS routers instead of one mixed router |
| cert-manager | [Module 07](../07_ingress_and_tls/03_cert_manager_lets_encrypt.md) | A private CA issuer for offline labs |
| NetworkPolicy, Pod Security | [Module 09](../09_security/02_network_policies.md) | Policies that must allow the platform (Traefik, Prometheus) back in |
| Prometheus, Grafana, alerts | [Module 10](../10_monitoring/01_prometheus_stack.md) | Monitoring objects shipped with the app, in the same Git folder |
| Flux | [Module 11](../11_gitops/02_flux_install_and_setup.md) | `wait: true` health gating, drift correction, prune on delete |
| PodDisruptionBudget | [Module 14](../14_maintenance/02_node_drain_cordon.md) | Survives `kubectl drain` during an upgrade |
| Debugging | [Module 15](../15_troubleshooting/02_common_problems.md) | Lesson 06 breaks the stack on purpose |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Prerequisites

### Cluster

- A k3s v1.35 or later cluster (single node is fine) with the default **Traefik**, **ServiceLB** and **local-path** add-ons enabled ([Module 02](../02_installation/01_single_node_quickstart.md)).
- About **2 vCPU and 2.5 GB RAM** free for this lab: kube-prometheus-stack alone needs about 1.5 GB, plus cert-manager, Flux and podinfo. On the course's 4 GB node that only fits if the cluster runs little else.
- **Remove Rancher before you start** if you installed it in [Module 18](../18_rancher/01_rancher_overview.md). Upstream lists **4 vCPU and 16 GB RAM** as the smallest node size for Rancher on K3s ([Rancher installation requirements](https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/installation-requirements)); next to this lab on a 4 GB node it causes OOMKilled and evicted pods. Use the [Module 18 uninstall script](../18_rancher/02_install_rancher_on_k3s.md#uninstall-ranchersh), not a manual `helm uninstall`. If memory is still tight, remove Velero (Module 13) as well. Check with `free -h` and `kubectl top nodes`.
- Ports **80** and **443** on the node reachable from your workstation.

### Tools on your workstation

| Tool | Why |
|---|---|
| `kubectl` | Everything ([Module 03](../03_first_steps/01_kubectl_basics.md)) |
| `helm` 3.x or 4.x | Installs kube-prometheus-stack ([Module 08](../08_helm/01_helm_basics.md)) |
| `git` and a Git hosting account | Your app repository for Flux (GitHub, GitLab, Gitea, ...). Install with `sudo dnf install -y git` and set `git config --global user.name` / `user.email`, or `git commit` fails |
| `gh` CLI (optional) | Creates the GitHub repo in Lesson 04 ([install for RHEL](https://github.com/cli/cli/blob/trunk/docs/install_linux.md), then `gh auth login`). Deleting the repo in Lesson 06 also needs `gh auth refresh -s delete_repo`. Without `gh`, create the repo in the web UI; Lesson 04 shows both paths |
| `curl`, `openssl` | Testing HTTPS and inspecting certificates |
| `flux` CLI (optional) | Nicer status output and `flux reconcile`; every step also works with `kubectl` |

### A hostname without buying a domain

[sslip.io](https://sslip.io) resolves any name of the form `anything.<ip>.sslip.io` to `<ip>`. If your node's IP is `192.168.1.10`, the lab hostname is:

```text
podinfo.192.168.1.10.sslip.io
```

Find your node IP and check that the name resolves:

```bash
kubectl get nodes -o wide              # INTERNAL-IP column
getent hosts podinfo.192.168.1.10.sslip.io
```

> **Offline or DNS filtered?** Some home routers block DNS answers that point to private IPs ("DNS rebinding protection"). If the lookup fails, add a line to `/etc/hosts` on your workstation instead: `192.168.1.10 podinfo.192.168.1.10.sslip.io`.

The lab files use `podinfo.192.168.1.10.sslip.io` as a placeholder, marked `← CHANGE THIS`. Replace it in `certificate.yaml` and `ingress.yaml` with your own.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab Files

```text
19_end_to_end_lab/labs/
├── platform-issuers.yaml      # Lesson 02: private CA for cert-manager (applied once, by hand)
├── flux-sync.yaml             # Lesson 04: points Flux at your Git repo
├── verify.sh                  # Lesson 06: checks every layer, prints PASS/FAIL
└── app/                       # Lessons 03-05: copy this folder into your Git repo
    ├── kustomization.yaml
    ├── namespace.yaml
    ├── deployment.yaml
    ├── service.yaml
    ├── pdb.yaml
    ├── networkpolicy.yaml
    ├── certificate.yaml
    ├── ingress.yaml
    ├── servicemonitor.yaml
    ├── prometheusrule.yaml
    └── dashboard-configmap.yaml
```

The split matters. `platform-issuers.yaml` is **platform** configuration that a cluster admin owns, shared by every app. Everything under `app/` belongs to the **app team** and lives in the app's Git repository, monitoring included.

Lessons 01-03 start in the root of the course checkout. Lesson 03 saves that path as `COURSE` before it changes to `~/k3s-e2e-lab`; later lessons use `"$COURSE"/19_end_to_end_lab/...` for the course files.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lesson Plan

| Lesson | You do | Checkpoint |
|---|---|---|
| [02 Platform Setup](02_platform_setup.md) | Install cert-manager, the lab CA, kube-prometheus-stack and Flux | All platform pods Running, `e2e-lab-ca` Ready |
| [03 App, Ingress and TLS](03_app_ingress_and_tls.md) | Apply `app/` by hand, test HTTPS, test the NetworkPolicy, then delete it again | `curl --cacert lab-ca.crt https://...` returns podinfo JSON |
| [04 Deliver with GitOps](04_deliver_with_gitops.md) | Push `app/` to Git, point Flux at it, ship a change, watch drift correction | Kustomization `podinfo` Ready; a Git commit changes the UI |
| [05 Observe and Alert](05_observe_and_alert.md) | Scrape metrics, load the dashboard, fire and resolve three alerts | Each alert reaches Firing, then resolves |
| [06 Verify, Break and Tear Down](06_verify_break_and_teardown.md) | Run the full check, fix five planted faults, remove everything | All checks pass, cluster clean |

```mermaid
flowchart LR
    A[02 Platform] --> B[03 App by hand]
    B --> C[04 GitOps]
    C --> D[05 Monitoring]
    D --> E["06 Verify & break"]
    E --> F([Done])
    style F fill:#6366f1,color:#fff
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Definition of Done

You have finished the capstone when all of these are true:

- [ ] `curl --cacert lab-ca.crt https://podinfo.<ip>.sslip.io/` returns JSON, and plain HTTP redirects to HTTPS.
- [ ] A pod outside the allowed sources cannot reach podinfo on port 9898.
- [ ] `kubectl get kustomization podinfo -n flux-system` shows `READY True` at your latest Git commit.
- [ ] A change merged into `main` reaches the cluster without you running `kubectl apply`.
- [ ] Prometheus shows the podinfo targets as `UP`, and the Grafana dashboard "podinfo (e2e lab)" has data.
- [ ] You have seen `PodinfoHighErrorRate`, `PodinfoHighLatency` and `PodinfoDown` fire and resolve.
- [ ] You have fixed every fault in Lesson 06 and removed the lab cleanly.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

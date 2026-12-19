# k3s Hardening Guide
> Module 09 · Lesson 05 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents
- [Overview](#overview)
- [CIS Benchmark Basics](#cis-benchmark-basics)
  - [Running kube-bench](#running-kube-bench)
  - [CIS check categories](#cis-check-categories)
- [k3s-Specific Hardening Flags](#k3s-specific-hardening-flags)
  - [API Server Hardening](#api-server-hardening)
  - [Controller Manager Flags](#controller-manager-flags)
  - [Scheduler Flags](#scheduler-flags)
  - [kubelet Flags via k3s](#kubelet-flags-via-k3s)
- [Audit Logging](#audit-logging)
  - [Audit policy file](#audit-policy-file)
- [Node OS Hardening](#node-os-hardening)
  - [Firewall Configuration](#firewall-configuration)
  - [SSH Hardening](#ssh-hardening)
  - [Minimal Package Surface](#minimal-package-surface)
- [Limiting API Server Exposure](#limiting-api-server-exposure)
  - [Using a bastion / jump host](#using-a-bastion--jump-host)
  - [API server RBAC for kubeconfig](#api-server-rbac-for-kubeconfig)
- [Image Scanning with Trivy](#image-scanning-with-trivy)
  - [Trivy in CI/CD](#trivy-in-cicd)
  - [Image best practices](#image-best-practices)
- [Runtime Security with Falco](#runtime-security-with-falco)
  - [Installing Falco](#installing-falco)
  - [Key Falco rules](#key-falco-rules)
  - [Custom rule example](#custom-rule-example)
- [Hardening Checklist](#hardening-checklist)
  - [API Server & k3s Configuration](#api-server--k3s-configuration)
  - [RBAC](#rbac)
  - [Network](#network)
  - [Pod Security](#pod-security)
  - [Secrets](#secrets)
  - [Node OS](#node-os)
  - [Images & Runtime](#images--runtime)
  - [Monitoring & Response](#monitoring--response)
- [Lab](#lab)
- [Further Reading](#further-reading)

---

## Overview

Security is a process, not a destination. This lesson covers the layered approach to hardening a k3s cluster: from CIS Benchmark alignment and k3s-specific flags, through OS-level controls, to runtime threat detection. No single control is sufficient — defence-in-depth means assuming each layer will eventually be breached and ensuring the next layer still holds.

```mermaid
flowchart TD
    subgraph "Defence in Depth"
        L1["Layer 1: Image security<br/>Scanned, minimal, non-root images"]
        L2["Layer 2: Pod security<br/>PSA Restricted, SecurityContext"]
        L3["Layer 3: Network security<br/>NetworkPolicies, TLS everywhere"]
        L4["Layer 4: RBAC<br/>Least-privilege, no cluster-admin"]
        L5["Layer 5: Secrets security<br/>Encryption at rest, Sealed Secrets"]
        L6["Layer 6: Node OS security<br/>Firewall, SSH, minimal packages"]
        L7["Layer 7: k3s/API hardening<br/>CIS Benchmark, audit logging"]
        L8["Layer 8: Runtime detection<br/>Falco, anomaly detection"]

        L1 --> L2 --> L3 --> L4 --> L5 --> L6 --> L7 --> L8
    end
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## CIS Benchmark Basics

The Center for Internet Security (CIS) publishes a Kubernetes Benchmark — a detailed guide of configuration checks for hardening Kubernetes components. The benchmark is divided into:

- **Control Plane components:** API server, controller manager, scheduler, etcd
- **Worker node components:** kubelet, configuration files
- **Policies:** RBAC, PSA, network policies

k3s ships with a companion [CIS Hardening Guide](https://docs.k3s.io/security/hardening-guide) that maps each CIS check to k3s-specific configuration.

### Running kube-bench

`kube-bench` is the de facto tool for automated CIS Benchmark scanning:

```bash
# Run kube-bench as a Job in the cluster. The generic job.yaml auto-detects the
# benchmark and looks for kubeadm file paths, so on k3s it reports many false
# FAIL/WARN results; prefer the local run with the k3s benchmark below.
kubectl apply -f https://raw.githubusercontent.com/aquasecurity/kube-bench/v0.17.0/job.yaml

# View results once the Job has finished, then delete it (it stays after completing)
kubectl wait --for=condition=complete job/kube-bench --timeout=300s
kubectl logs job/kube-bench
kubectl delete job kube-bench --ignore-not-found

# Run locally against a k3s node
# Download the release tarball into ~/kube-bench and check it against the release
# checksums. The tarball holds the binary and its cfg/ directory.
mkdir -p ~/kube-bench
( cd ~/kube-bench &&
  curl -fsSLO https://github.com/aquasecurity/kube-bench/releases/download/v0.17.0/kube-bench_0.17.0_linux_amd64.tar.gz &&
  curl -fsSLO https://github.com/aquasecurity/kube-bench/releases/download/v0.17.0/kube-bench_0.17.0_checksums.txt &&
  grep ' kube-bench_0.17.0_linux_amd64.tar.gz$' kube-bench_0.17.0_checksums.txt | sha256sum -c - &&
  tar xzf kube-bench_0.17.0_linux_amd64.tar.gz )

# Run with k3s profile
sudo ~/kube-bench/kube-bench --config-dir ~/kube-bench/cfg --config ~/kube-bench/cfg/config.yaml \
  --benchmark k3s-cis-1.11    # native k3s benchmark; run `ls ~/kube-bench/cfg/` for the k3s-cis-* versions your release ships
```

### CIS check categories

| Category | Examples |
|---|---|
| API Server | Anonymous auth disabled, audit logging enabled, TLS cipher suites |
| etcd | TLS peer/client auth, data encryption at rest |
| kubelet | Read-only port disabled, webhook auth enabled, protect-kernel-defaults |
| RBAC | No cluster-admin bindings to service accounts, no wildcard permissions |
| Networking | NetworkPolicies present, no default-allow |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## k3s-Specific Hardening Flags

k3s consolidates all components (API server, controller manager, scheduler, kubelet) into a single binary. Flags for each component are passed via `kube-apiserver-arg`, `kube-controller-manager-arg`, `kube-scheduler-arg`, and `kubelet-arg` in `/etc/rancher/k3s/config.yaml`.

```mermaid
flowchart LR
    CONFIG["/etc/rancher/k3s/config.yaml"]
    K3S["k3s server binary"]
    APISERVER["kube-apiserver<br/>(--kube-apiserver-arg flags)"]
    CM["kube-controller-manager<br/>(--kube-controller-manager-arg flags)"]
    SCH["kube-scheduler<br/>(--kube-scheduler-arg flags)"]
    KL["kubelet<br/>(--kubelet-arg flags)"]

    CONFIG --> K3S
    K3S --> APISERVER
    K3S --> CM
    K3S --> SCH
    K3S --> KL
```

### API Server Hardening

```yaml
# /etc/rancher/k3s/config.yaml
kube-apiserver-arg:
  # Disable anonymous authentication (any unauthenticated request is rejected)
  - "anonymous-auth=false"

  # Admission control. NodeRestriction, PodSecurity and ServiceAccount are already
  # enabled by default, so `enable-admission-plugins` does NOT restrict anything
  # (it only ADDS plugins to the defaults; use disable-admission-plugins to remove).
  # To set cluster-wide Pod Security Admission defaults and exemptions, supply an
  # admission configuration file, as in the k3s CIS hardening guide.
  # (EventRateLimit is intentionally not enabled: it needs its own Configuration
  #  inside this same file, or the apiserver fails to start.)
  # Create psa.yaml BEFORE restarting k3s (see the note below the block).
  - "admission-control-config-file=/var/lib/rancher/k3s/server/psa.yaml"

  # Disable profiling endpoint (reduces attack surface)
  - "profiling=false"

  # Enable audit logging (see Audit Logging section below); the path is the
  # one the k3s hardening guide uses (create the directory first:
  # sudo mkdir -p -m 700 /var/lib/rancher/k3s/server/logs)
  - "audit-log-path=/var/lib/rancher/k3s/server/logs/audit.log"
  - "audit-log-maxage=30"
  - "audit-log-maxbackup=10"
  - "audit-log-maxsize=100"
  - "audit-policy-file=/etc/k3s/audit-policy.yaml"

  # NOTE: do NOT set kube-apiserver bind-address/secure-port here. In k3s the API
  # server listen address and port are managed by the k3s flags --bind-address,
  # --advertise-address, and --https-listen-port — overriding them via
  # kube-apiserver-arg can conflict with k3s's own configuration. See the
  # "Limiting API Server Exposure" section for restricting access.

  # TLS hardening — restrict to strong cipher suites
  - "tls-min-version=VersionTLS12"
  - "tls-cipher-suites=TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384"

  # Encryption at rest for secrets: do NOT set encryption-provider-config by hand.
  # Use the built-in k3s option instead (see 04_secrets_management.md):
  #   secrets-encryption: true        <- top-level key in config.yaml
  # and manage keys with `k3s secrets-encrypt status|rotate-keys`.

  # Service account token security
  - "service-account-lookup=true"        # verify SA tokens against the datastore on every request
  # Keep the k3s default service-account-issuer; changing it can make existing
  # projected tokens fail validation, and CIS does not require it.

  # Request timeout
  - "request-timeout=300s"
```

If a file named in `admission-control-config-file` or `audit-policy-file` does not exist, the API server does not start. So **before** you add these flags to `config.yaml` and restart k3s, create the files with the block below. It writes:

- `/var/lib/rancher/k3s/server/psa.yaml`: the `AdmissionConfiguration` format from [`03_pod_security_standards.md`](03_pod_security_standards.md#namespace-exemptions-most-common) (defaults `enforce: baseline`, `warn`/`audit: restricted`). It exempts the system namespaces and the namespaces of later modules whose agents need host access (`monitoring` for node-exporter, `velero` for the node-agent, `longhorn-system`); without those exemptions their DaemonSets are rejected.
- `/etc/k3s/audit-policy.yaml`: a minimal Metadata-level policy, so k3s starts. Replace it with the full policy from [Audit policy file](#audit-policy-file) when you get there.
- the audit log directory.

Existing files are left alone.

```bash
sudo mkdir -p -m 700 /var/lib/rancher/k3s/server/logs
sudo mkdir -p /etc/k3s

[ -f /var/lib/rancher/k3s/server/psa.yaml ] || sudo tee /var/lib/rancher/k3s/server/psa.yaml >/dev/null <<'EOF'
apiVersion: apiserver.config.k8s.io/v1
kind: AdmissionConfiguration
plugins:
  - name: PodSecurity
    configuration:
      apiVersion: pod-security.admission.config.k8s.io/v1
      kind: PodSecurityConfiguration
      defaults:
        enforce: baseline
        enforce-version: latest
        warn: restricted
        warn-version: latest
        audit: restricted
        audit-version: latest
      exemptions:
        usernames: []
        runtimeClasses: []
        namespaces:
          - kube-system
          - kube-public
          - kube-node-lease
          - monitoring
          - velero
          - longhorn-system
EOF

[ -f /etc/k3s/audit-policy.yaml ] || sudo tee /etc/k3s/audit-policy.yaml >/dev/null <<'EOF'
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: Metadata
    omitStages:
      - RequestReceived
EOF

# Both must exist before k3s restarts with the flags above
sudo ls -l /var/lib/rancher/k3s/server/psa.yaml /etc/k3s/audit-policy.yaml
```

### Controller Manager Flags

```yaml
kube-controller-manager-arg:
  # Disable profiling
  - "profiling=false"

  # Listen on loopback only (k3s already defaults to 127.0.0.1; shown for explicitness)
  - "bind-address=127.0.0.1"

  # Terminate and rotate service account tokens
  - "use-service-account-credentials=true"

  # Root CA bundle for pod service account verification
  - "root-ca-file=/var/lib/rancher/k3s/server/tls/server-ca.crt"
```

### Scheduler Flags

```yaml
kube-scheduler-arg:
  # Disable profiling
  - "profiling=false"

  # Bind to loopback only (k3s already defaults to 127.0.0.1; shown for explicitness)
  - "bind-address=127.0.0.1"
```

### kubelet Flags via k3s

```yaml
kubelet-arg:
  # CIS Benchmark: protect kernel defaults
  # Ensures sysctl settings required by Kubernetes match expectations.
  # Set the sysctls FIRST (see the note below), or the kubelet will not start.
  # (k3s also offers this as a top-level option: protect-kernel-defaults: true)
  - "protect-kernel-defaults=true"

  # Disable the read-only port (10255) — exposes pod/node info without auth
  - "read-only-port=0"

  # Enable webhook authentication (use API server to authenticate)
  - "authentication-token-webhook=true"
  - "authorization-mode=Webhook"

  # Restrict anonymous access
  - "anonymous-auth=false"

  # Event recording limits
  - "event-qps=5"

  # Rotate kubelet certificates automatically
  - "rotate-certificates=true"

  # The sandbox (pause) image is NOT a kubelet arg in k3s and is not a registry
  # allowlist; set it with the top-level k3s option if you mirror images:
  #   pause-image: registry.example.com/pause:3.10

  # Streaming connection timeout
  - "streaming-connection-idle-timeout=5m"
```

> **Note on `protect-kernel-defaults`:** With this flag the kubelet exits if the kernel parameters differ from what it expects, and most distros ship different values. Set them persistently **before** you enable the flag (as the k3s hardening guide does); `sysctl -w` alone is lost at the next reboot:
> ```bash
> sudo tee /etc/sysctl.d/90-kubelet.conf <<'EOF'
> vm.panic_on_oom=0
> vm.overcommit_memory=1
> kernel.panic=10
> kernel.panic_on_oops=1
> EOF
> sudo sysctl --system
> ```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Audit Logging

Audit logging records every request made to the API server — essential for incident response and compliance.

```mermaid
flowchart LR
    REQ(["kubectl / API Client"])
    API["kube-apiserver"]
    POL["Audit Policy<br/>(rules: level, verb, resource)"]
    LOG["Audit Log File<br/>/var/lib/rancher/k3s/server/logs/audit.log"]
    SIEM["SIEM / Log Aggregator<br/>(Loki, Splunk, Elastic)"]
    ALERT["Alert / Dashboard"]

    REQ -->|"request"| API
    API -->|"evaluate policy"| POL
    POL -->|"write event"| LOG
    LOG -->|"ship"| SIEM
    SIEM --> ALERT
```

### Audit policy file

```yaml
# /etc/k3s/audit-policy.yaml
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  # Log secret accesses at the Metadata level (don't log values)
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets"]

  # Log pod exec/attach/portforward at Request level
  - level: Request
    verbs: ["create"]
    resources:
      - group: ""
        resources: ["pods/exec", "pods/attach", "pods/portforward"]

  # Log RBAC changes at RequestResponse level
  - level: RequestResponse
    resources:
      - group: "rbac.authorization.k8s.io"
        resources: ["clusterroles", "clusterrolebindings", "roles", "rolebindings"]

  # Log namespace changes
  - level: RequestResponse
    resources:
      - group: ""
        resources: ["namespaces"]

  # Skip high-volume, low-value events
  - level: None
    users: ["system:kube-proxy"]
    verbs: ["watch"]
    resources:
      - group: ""
        resources: ["endpoints", "services", "services/status"]

  - level: None
    userGroups: ["system:nodes"]
    verbs: ["get"]
    resources:
      - group: ""
        resources: ["nodes", "nodes/status"]

  # Default: log everything else at Metadata level
  - level: Metadata
    omitStages:
      - RequestReceived
```

```bash
sudo dnf install -y jq

# Query audit logs for secret reads
sudo grep '"resource":"secrets"' /var/lib/rancher/k3s/server/logs/audit.log | \
  jq 'select(.verb=="get") | {user: .user.username, secret: .objectRef.name, ns: .objectRef.namespace, time: .requestReceivedTimestamp}'

# List pod creations (who created which pod)
sudo grep '"resource":"pods"' /var/lib/rancher/k3s/server/logs/audit.log | \
  jq 'select(.verb=="create") | {user: .user.username, pod: .objectRef.name, ns: .objectRef.namespace}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Node OS Hardening

The k3s binary and API are only as secure as the OS they run on. Node hardening is essential.

### Firewall Configuration

```mermaid
flowchart TD
    subgraph "k3s Node Ports"
        P1[":6443 — API server (kubectl, agents)"]
        P2[":10250 — kubelet API (metrics-server)"]
        P3[":8472/UDP — Flannel VXLAN (multi-node)"]
        P4[":51820/UDP — Flannel WireGuard (if enabled)"]
        P5[":2379-2380 — etcd (HA multi-server only)"]
    end

    INTERNET(["internet"])
    NODES(["other nodes"])

    INTERNET -->|"restrict to trusted IPs only"| P1
    NODES --> P2
    NODES --> P3
    NODES --> P4
    NODES --> P5
```

There are two host firewalls below. **Choose ONE**: UFW is for Ubuntu/Debian only. On Rocky/RHEL (this course's setup) use firewalld and skip the UFW block.

**UFW (choose ONE): Ubuntu/Debian only, not for Rocky/RHEL.**

**Explanation only** on the course VM (Rocky/RHEL has no `ufw`; use the firewalld steps below). On an Ubuntu/Debian node, replace the example networks with your own before you run it.

```text
# Using UFW (Ubuntu/Debian)
# Default deny incoming, allow outgoing
sudo ufw default deny incoming
sudo ufw default allow outgoing

# Allow SSH from your management network only
sudo ufw allow from 192.168.1.0/24 to any port 22 proto tcp

# Allow the API server from kubectl workstations and from the other nodes
sudo ufw allow from 192.168.1.0/24 to any port 6443 proto tcp
sudo ufw allow from 10.0.0.0/8 to any port 6443 proto tcp

# Pods and Services must reach the node: in-cluster clients call 10.43.0.1,
# which is DNAT'd to node:6443 with a pod source IP. Without these two rules
# CoreDNS, Traefik and metrics-server lose API access (the k3s docs require them).
sudo ufw allow from 10.42.0.0/16 to any
sudo ufw allow from 10.43.0.0/16 to any

# Allow kubelet and Flannel VXLAN between nodes
sudo ufw allow from 10.0.0.0/8 to any port 10250 proto tcp
sudo ufw allow from 10.0.0.0/8 to any port 8472 proto udp

# Only if used: embedded etcd (HA servers) and Flannel WireGuard
# sudo ufw allow from 10.0.0.0/8 to any port 2379:2380 proto tcp
# sudo ufw allow from 10.0.0.0/8 to any port 51820 proto udp

# Enable firewall
sudo ufw enable
sudo ufw status verbose
```

**firewalld (choose ONE): Rocky/RHEL/AlmaLinux.**

> **Warning: these steps can lock you out of SSH, Cockpit and kubectl.** Step 4 removes SSH and Cockpit from the default `public` zone, so afterwards only the sources you put into `k3s-mgmt` can reach the node. Before you start, make sure you can reach the VM's **console** (hypervisor or cloud console), not only SSH. Do the steps in order, one block at a time, and don't skip the test in step 4.

**Recovery from the console** if you do get locked out:

```bash
sudo firewall-cmd --permanent --zone=public --add-service=ssh --add-service=cockpit
sudo firewall-cmd --reload
```

Steps 1-3 only **add** access, so they can't lock you out. Set your own values on the first lines:

```bash
# Your management network (where your workstation lives), e.g. 192.168.1.0/24
MGMT_NET="REPLACE_ME"
# The address your current SSH session comes from (empty if you're on the console)
MY_IP=${SSH_CLIENT%% *}
echo "SSH session source: ${MY_IP:-none (console)}"

if [ "$MGMT_NET" = REPLACE_ME ]; then
  echo "set MGMT_NET first"
else
  # firewalld is on by default on RHEL. Keep it, and give each source network its
  # own zone: a packet goes to the zone of its source address, and anything that
  # matches no source lands in the default zone (public), which step 4 locks down.
  # (On Fedora Server/Workstation first run "sudo firewall-cmd --set-default-zone=public":
  # their default zones are looser.)

  # 1. Pod and Service CIDRs go to the trusted zone (accept everything).
  #    In-cluster clients reach the API via 10.43.0.1, DNAT'd to node:6443 with a
  #    pod source IP; CoreDNS, Traefik and metrics-server need this (k3s docs).
  sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
  sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16

  # 2. Management zone: SSH, Cockpit and the API server from your workstations.
  #    Your current SSH source is added too, in case it is outside MGMT_NET
  #    (VPN, another LAN, a NAT'd hypervisor).
  sudo firewall-cmd --permanent --new-zone=k3s-mgmt 2>/dev/null || true
  sudo firewall-cmd --permanent --zone=k3s-mgmt --add-source="$MGMT_NET"
  [ -n "$MY_IP" ] && sudo firewall-cmd --permanent --zone=k3s-mgmt --add-source="$MY_IP/32"
  sudo firewall-cmd --permanent --zone=k3s-mgmt --add-service=ssh
  sudo firewall-cmd --permanent --zone=k3s-mgmt --add-service=cockpit
  sudo firewall-cmd --permanent --zone=k3s-mgmt --add-port=6443/tcp

  # 3. Load the new zones. public still allows SSH at this point.
  sudo firewall-cmd --reload
  sudo firewall-cmd --get-active-zones
fi
```

> A bastion host or VPN that runs kubectl or SSH needs its address in `k3s-mgmt` too: `sudo firewall-cmd --permanent --zone=k3s-mgmt --add-source=BASTION_IP/32`, then `--reload`.

**Multi-node only:** a node zone for the API server, kubelet and Flannel VXLAN between nodes. Skip this on a single node. Use your real node subnet. It must not overlap the pod/service CIDRs (10.42/16, 10.43/16): with overlapping sources firewalld may match the wrong zone and drop pod traffic. 10.0.0.0/8 would overlap, so don't use it.

```bash
NODE_NET="REPLACE_ME"     # e.g. 192.168.10.0/24
if [ "$NODE_NET" = REPLACE_ME ]; then
  echo "set NODE_NET first"
else
  sudo firewall-cmd --permanent --new-zone=k3s-nodes 2>/dev/null || true
  sudo firewall-cmd --permanent --zone=k3s-nodes --add-source="$NODE_NET"
  sudo firewall-cmd --permanent --zone=k3s-nodes --add-port=6443/tcp
  sudo firewall-cmd --permanent --zone=k3s-nodes --add-port=10250/tcp
  sudo firewall-cmd --permanent --zone=k3s-nodes --add-port=8472/udp
  # Only if used: embedded etcd (HA servers) and Flannel WireGuard
  # sudo firewall-cmd --permanent --zone=k3s-nodes --add-port=2379-2380/tcp
  # sudo firewall-cmd --permanent --zone=k3s-nodes --add-port=51820/udp
  sudo firewall-cmd --reload
  sudo firewall-cmd --zone=k3s-nodes --list-all
fi
```

**Step 4: lock down the default zone, with an automatic undo.** This removes SSH and Cockpit from `public` in the **runtime** config only, and schedules a `--reload` in 5 minutes, which restores the permanent config (where `public` still allows SSH). If you get locked out, wait 5 minutes and reconnect. The block does nothing unless steps 1-3 created a `k3s-mgmt` zone with sources and SSH.

```bash
(
# Without a k3s-mgmt zone that has sources and SSH (steps 1-3), removing SSH
# from public would lock you out: stop here
if ! sudo firewall-cmd --zone=k3s-mgmt --list-sources 2>/dev/null | grep -q . ||
   ! sudo firewall-cmd --zone=k3s-mgmt --query-service=ssh >/dev/null 2>&1; then
  echo "k3s-mgmt has no sources or no SSH: set MGMT_NET and run steps 1-3 first; nothing changed"
  exit 0
fi
# Clear a failed fw-revert unit left over from an earlier try, then remove SSH
# and Cockpit only if the automatic undo was really scheduled
sudo systemctl reset-failed fw-revert.timer fw-revert.service 2>/dev/null || true
if sudo systemd-run --unit=fw-revert --on-active=5m /usr/bin/firewall-cmd --reload; then
  sudo firewall-cmd --zone=public --remove-service=ssh
  sudo firewall-cmd --zone=public --remove-service=cockpit
  echo "SSH and Cockpit removed from public until the automatic undo in 5 minutes"
else
  echo "Could not schedule the automatic undo: nothing removed."
  echo "If fw-revert.timer is still active from an earlier try, wait 5 minutes or run: sudo systemctl stop fw-revert.timer"
fi
)
```

Now open a **new** SSH session from your workstation (keep the old one open) and run `kubectl get nodes` from the workstation. Only if both work, set `CONFIRMED=yes` on the first line below and run it **within the 5 minutes**: it cancels the undo and makes the change permanent.

```bash
( CONFIRMED=REPLACE_ME   # set to yes only after a new SSH session and kubectl from your workstation both worked
[ "$CONFIRMED" = yes ] || { echo "Skipped: test a new SSH session first, then set CONFIRMED=yes"; exit 0; }
if ! sudo firewall-cmd --zone=k3s-mgmt --list-sources 2>/dev/null | grep -q . ||
   ! sudo firewall-cmd --zone=k3s-mgmt --query-service=ssh >/dev/null 2>&1; then
  echo "k3s-mgmt has no sources or no SSH: run steps 1-4 first; nothing changed"
  exit 0
fi
if ! systemctl is-active --quiet fw-revert.timer; then
  echo "The automatic undo is not pending (it already ran, or step 4 did not run): run step 4 again, test, then this block; nothing changed"
  exit 0
fi
sudo systemctl stop fw-revert.timer
sudo firewall-cmd --runtime-to-permanent
sudo firewall-cmd --get-active-zones
)
```

> On a live cluster, prefer adding rules both with `--permanent` and without it (runtime) over `--reload`.

> **Zones do not filter Service traffic.** NodePorts (30000-32767) and the ServiceLB ports Traefik uses (80/443) are DNAT'd by kube-proxy before firewalld's input rules run, and firewalld accepts DNAT'd packets. So they stay reachable from every network, whatever the zones say. To restrict them, put a firewall in front of the nodes, limit NodePorts with the kube-proxy `nodeport-addresses` setting, or (firewalld 2.3+) set `StrictForwardPorts=yes` in `/etc/firewalld/firewalld.conf`.

> The k3s docs suggest turning firewalld off as the simplest option. Keeping it with zones as above works too, and keeps the host firewall managed by the OS tools. Don't mix the two: either firewalld manages the host rules, or a hand-written nftables ruleset does, never both.

### SSH Hardening

> **This turns off password logins.** Only run it after you have logged in with an SSH key (the block checks that your user has an `authorized_keys` file), and keep your current session open until a new key-based login works. sshd uses the **first** value it reads for each setting and reads drop-ins in name order, so the file is called `10-hardening.conf` to come before RHEL's `50-redhat.conf` and cloud-init's `50-cloud-init.conf`.

```bash
if [ "$(id -u)" -eq 0 ]; then
  echo "You are root: PermitRootLogin no would lock root out. Log in as a normal user with a key; nothing changed"
elif [ ! -s ~/.ssh/authorized_keys ]; then
  echo "No ~/.ssh/authorized_keys for $USER: set up key login first; nothing changed"
else
# /etc/ssh/sshd_config.d/10-hardening.conf
sudo tee /etc/ssh/sshd_config.d/10-hardening.conf <<'EOF'
# Disable password authentication — key-based only
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no

# Use modern key exchange algorithms only
KexAlgorithms curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group16-sha512,diffie-hellman-group18-sha512
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com
MACs hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com

# Connection limits
MaxAuthTries 3
MaxSessions 5
LoginGraceTime 30

# Disable unused features
X11Forwarding no
AllowAgentForwarding no
# Not on the bastion: the SSH tunnel below needs TCP forwarding there
AllowTcpForwarding no

# Log level
LogLevel VERBOSE
EOF

# Check the config, then reload only if it is valid; otherwise remove the
# drop-in again so it cannot break sshd at its next restart
if sudo sshd -t; then
  sudo systemctl reload sshd
else
  sudo rm -f /etc/ssh/sshd_config.d/10-hardening.conf
  echo "sshd -t failed: 10-hardening.conf removed, sshd unchanged"
fi
fi
```

### Minimal Package Surface

Remove unneeded services: **choose ONE** block for your distribution.

Ubuntu/Debian (choose ONE). **Explanation only** on the course VM, which is Rocky/RHEL:

```text
sudo systemctl disable --now avahi-daemon 2>/dev/null || true
sudo systemctl disable --now cups 2>/dev/null || true
sudo systemctl disable --now bluetooth 2>/dev/null || true
sudo apt-get remove --purge -y telnet rsh-client ftp 2>/dev/null || true
sudo apt-get autoremove -y
```

RHEL/Rocky (choose ONE):

```bash
sudo systemctl disable --now avahi-daemon 2>/dev/null || true
sudo dnf remove -y telnet rsh ftp 2>/dev/null || true
```

Then, on any distribution:

```bash

# Check listening ports — reduce to minimum
sudo ss -tlnp
sudo ss -ulnp

# Disable IPv6 if not needed (reduces attack surface). This is permanent and
# breaks anything that uses IPv6 (a dual-stack cluster, IPv6-only SSH), so it is opt-in.
( DISABLE_IPV6=REPLACE_ME   # set to yes to disable IPv6 on this node
[ "$DISABLE_IPV6" = yes ] || { echo "Skipped: set DISABLE_IPV6=yes"; exit 0; }
sudo tee /etc/sysctl.d/99-disable-ipv6.conf >/dev/null <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
EOF
sudo sysctl --system )

# Undo: sudo rm /etc/sysctl.d/99-disable-ipv6.conf, then reboot
# (sysctl --system does not turn IPv6 back on by itself)
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Limiting API Server Exposure

The API server (port 6443) should never be exposed to the internet:

```bash
# Check current exposure
curl -k "https://$(hostname -I | awk '{print $1}'):6443/version"
sudo ss -tlnp | grep 6443    # 0.0.0.0:6443 or *:6443 means every interface
```

> **Before you change the bind address:** afterwards the API no longer answers on 127.0.0.1, so every kubeconfig that points at `https://127.0.0.1:6443` (for example a copy in `~/.kube/config` on the node, or an SSH tunnel) stops working until you change its `server:` to `https://NODE_IP:6443`. k3s rewrites `/etc/rancher/k3s/k3s.yaml` itself on restart. The address must be one that this host really has, or k3s fails to start; the block below checks that.

This is optional. If you do it, a few later blocks that use `https://127.0.0.1:6443` directly need `NODE_IP` instead: the CI kubeconfig in Module 12 Lesson 02 (`K3S_SERVER`), the certificate check in Module 12 Lesson 01, and the pprof URL in Module 15 Lesson 05. The block only runs if you set `BIND_API=yes` on its first line. It copies the rewritten `k3s.yaml` to `~/.kube/config` again, so `kubectl` on the node keeps working.

```bash
( BIND_API=REPLACE_ME   # set to yes to bind the API server to one address (127.0.0.1:6443 stops working)
[ "$BIND_API" = yes ] || { echo "Skipped: set BIND_API=yes"; exit 0; }
# Listen on the internal interface only. Use the k3s flags, not
# kube-apiserver-arg (see the note in the API server flags above).
# NODE_IP defaults to this node's first address. If the node has several and
# you want a different one, run `NODE_IP=...` first: the check below then makes
# sure the address you typed really belongs to this host.
NODE_IP=${NODE_IP:-$(hostname -I | awk '{print $1}')}
echo "Binding the API server to $NODE_IP"
if [ -n "$NODE_IP" ] && ip -o addr show | grep -q "inet $NODE_IP/"; then
  sudo mkdir -p /etc/rancher/k3s/config.yaml.d
  sudo tee /etc/rancher/k3s/config.yaml.d/60-bind-address.yaml >/dev/null <<EOF
bind-address: $NODE_IP
advertise-address: $NODE_IP
EOF
  sudo systemctl restart k3s
  # k3s rewrote k3s.yaml with the new address: copy it to your kubeconfig again
  sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
  for i in $(seq 1 60); do
    kubectl get --raw /readyz >/dev/null 2>&1 && break
    sleep 2
  done
  kubectl get nodes
else
  echo "$NODE_IP is not an address of this host; nothing changed"
fi
)
```

To undo: `sudo rm -f /etc/rancher/k3s/config.yaml.d/60-bind-address.yaml && sudo systemctl restart k3s && sudo install -m 600 -o "$(id -u)" -g "$(id -g)" /etc/rancher/k3s/k3s.yaml ~/.kube/config`.

### Using a bastion / jump host

```mermaid
flowchart TD
    WS["External workstation"] -->|"SSH tunnel (port forwarding)"| BH["Bastion host (DMZ)"]
    BH -->|"Private network"| NODE["k3s node (API server :6443)"]
```

**Explanation only:** `bastion.example.com` and `10.0.1.5` stand for your own bastion and node, and `my-k3s` for your cluster entry.

```text
# Set up kubectl via SSH tunnel
ssh -L 6443:10.0.1.5:6443 bastion.example.com -N &

# Configure kubeconfig to use localhost
kubectl config set-cluster my-k3s \
  --server=https://127.0.0.1:6443 \
  --kubeconfig="$HOME/.kube/config-k3s"
```

### API server RBAC for kubeconfig

```bash
# Revoke kubeconfig access for a user
# (delete their client certificate — requires CA key rotation for full revocation)
# Better practice: use short-lived tokens or OIDC with instant revocation capability

# List the users and clusters in YOUR local kubeconfig. It cannot show who
# else holds credentials; for that, review RBAC bindings and issued certs.
kubectl config view -o jsonpath='{range .users[*]}{.name}{"\n"}{end}'
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Image Scanning with Trivy

Every container image is a potential attack vector — outdated packages, misconfigured files, embedded secrets. Trivy is the most widely adopted open-source image scanner.

```mermaid
sequenceDiagram
    participant DEV as "Developer"
    participant CI as "CI Pipeline"
    participant TRIVY as "Trivy Scanner"
    participant REG as "Container Registry"
    participant K8S as "k3s Cluster"

    DEV->>CI: "git push (triggers build)"
    CI->>CI: "podman build -t myapp:sha ."
    CI->>TRIVY: "trivy image myapp:sha"
    TRIVY-->>CI: "Scan results (CVEs)"
    alt "HIGH/CRITICAL found"
        CI-->>DEV: "Build FAILED — fix CVEs"
    else "Clean scan"
        CI->>REG: "podman push myapp:sha"
        CI->>K8S: "kubectl set image..."
        K8S-->>DEV: "Deployment updated"
    end
```

```bash
# Install Trivy from the pinned release tarball, checked against the release checksums
# (find newer releases at https://github.com/aquasecurity/trivy/releases)
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_checksums.txt &&
  grep ' trivy_0.77.0_Linux-64bit.tar.gz$' trivy_0.77.0_checksums.txt | sha256sum -c - &&
  tar xzf trivy_0.77.0_Linux-64bit.tar.gz trivy &&
  sudo install -m 755 trivy /usr/local/bin/trivy )

# Scan a single image
trivy image nginx:1.30-alpine

# Scan with severity filter — fail CI if HIGH or CRITICAL found
trivy image --exit-code 1 --severity HIGH,CRITICAL nginx:1.30-alpine

# The next three use placeholders (a manifest folder, a pod and an image of
# your own), so they are commented out:
# Scan for misconfigurations in Kubernetes manifests
# trivy config ./k8s-manifests/

# Scan a running pod's image
# POD_IMAGE=$(kubectl get pod my-pod -o jsonpath='{.spec.containers[0].image}')
# trivy image "$POD_IMAGE"

# Generate an SBOM (Software Bill of Materials)
# trivy image --format spdx-json --output sbom.json myapp:1.0.0

# Scan all images currently running in the cluster
kubectl get pods --all-namespaces \
  -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' | \
  sort -u | \
  while read -r img; do
    echo "=== Scanning: $img ==="
    trivy image --severity HIGH,CRITICAL --quiet "$img"
  done
```

### Trivy in CI/CD

```yaml
# .github/workflows/security.yml (GitHub Actions example)
jobs:
  trivy-scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Scan image
        uses: aquasecurity/trivy-action@v0.36.0
        with:
          image-ref: myapp:${{ github.sha }}
          format: sarif
          output: trivy-results.sarif
          severity: HIGH,CRITICAL
          exit-code: '1'
      - name: Upload SARIF
        uses: github/codeql-action/upload-sarif@v4
        with:
          sarif_file: trivy-results.sarif
```

### Image best practices

```containerfile
# Containerfile
# Use minimal base images. Containerfile syntax has no inline comments,
# so every comment sits on its own line.
# distroless: no shell, no package manager
FROM gcr.io/distroless/static-debian13
# or alpine: a minimal shell for debugging
FROM alpine:3.25

# Run as non-root
RUN addgroup -S appgroup && adduser -S appuser -G appgroup
USER appuser

# Don't copy secrets into the image
# Use build args with --secret mount instead
RUN --mount=type=secret,id=npm_token \
    npm config set //registry.npmjs.org/:_authToken "$(cat /run/secrets/npm_token)"

# Keep base image updated
# Use Renovate or Dependabot to get automatic image update PRs
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Runtime Security with Falco

While Trivy scans images before deployment, Falco monitors running workloads for suspicious behaviour at runtime — syscall-level threat detection.

```mermaid
flowchart TD
    subgraph "Falco Architecture"
        SC["Linux Kernel syscall events"]
        PROBE["Falco eBPF probe<br/>or kernel module"]
        FALCO["Falco engine<br/>(rule evaluation)"]
        SYSLOG["syslog"]
        STDOUT["stdout/JSON"]
        FALCOSIDEKICK["Falcosidekick<br/>(webhooks, Slack, PagerDuty...)"]

        SC --> PROBE
        PROBE --> FALCO
        FALCO -->|"alert"| SYSLOG
        FALCO -->|"alert"| STDOUT
        FALCO -->|"alert"| FALCOSIDEKICK
    end
```

### Installing Falco

The commands below install Falco 0.45.2 (Helm chart `falcosecurity/falco` 9.2.2) with the modern eBPF driver, which needs no kernel headers.

Falco runs a pod on every node and uses a few hundred MB of RAM. The [Lab](#lab) installs it too, so this block is opt-in: set `INSTALL_FALCO=yes` to run it here.

```bash
( INSTALL_FALCO=REPLACE_ME   # set to yes to install Falco now
[ "$INSTALL_FALCO" = yes ] || { echo "Skipped: set INSTALL_FALCO=yes"; exit 0; }

# Install via Helm (upgrade --install: safe to run again)
helm repo add falcosecurity https://falcosecurity.github.io/charts --force-update
helm repo update falcosecurity

helm upgrade --install falco falcosecurity/falco \
  --version 9.2.2 \
  --namespace falco \
  --create-namespace \
  --set driver.kind=modern_ebpf \
  --set falcosidekick.enabled=true
)

# To send alerts to Slack, add your own webhook to the command above:
#   --set falcosidekick.config.slack.webhookurl="https://hooks.slack.com/..."

# Remove Falco again: helm uninstall falco -n falco --ignore-not-found; kubectl delete ns falco --ignore-not-found
```

### Key Falco rules

Falco's default ruleset detects many common attack patterns:

| Rule | What it detects |
|---|---|
| `Terminal shell in container` | `exec /bin/bash` or `/bin/sh` in a running container |
| `Read sensitive file untrusted` | Reading `/etc/shadow`, `/etc/passwd`, SSH keys |
| `Contact K8S API Server From Container` | Pod calling the Kubernetes API directly |
| `Drop and execute new binary in container` | A binary written to the container filesystem and then run |
| `Netcat Remote Code Execution in Container` | `nc` used to open a remote shell |
| `Clear Log Activities` | Log files truncated or deleted |

These rules ship in Falco's stable ruleset. Rules such as `Write below etc` live in the incubating or sandbox rulesets and are off by default. Check the rule list of your Falco version with `kubectl exec -n falco ds/falco -c falco -- falco -L`.

### Custom rule example

```yaml
# /etc/falco/rules.d/custom.yaml
- rule: Unexpected kubectl in container
  desc: Detect kubectl binary execution inside a container
  condition: >
    spawned_process and
    container and
    proc.name = "kubectl"
  output: >
    kubectl executed in container
    (user=%user.name container=%container.name
     image=%container.image.repository:%container.image.tag
     command=%proc.cmdline)
  priority: WARNING
  tags: [container, lateral_movement]
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Hardening Checklist

Use this checklist as a baseline before promoting a cluster to production:

### API Server & k3s Configuration

- [ ] `anonymous-auth=false` — no unauthenticated API access
- [ ] `profiling=false` — API server, controller-manager, scheduler
- [ ] `protect-kernel-defaults=true` — kubelet sysctl protection
- [ ] `read-only-port=0` — kubelet read-only port disabled
- [ ] Encryption at rest enabled for Secrets
- [ ] Audit logging enabled with an appropriate policy
- [ ] TLS minimum version set to TLS 1.2
- [ ] Strong cipher suites configured
- [ ] `service-account-lookup=true` — token validation against etcd

### RBAC

- [ ] No ClusterRoleBinding to `cluster-admin` for application ServiceAccounts
- [ ] No wildcard (`*`) permissions in custom Roles
- [ ] All ServiceAccounts have `automountServiceAccountToken: false` where not needed
- [ ] `kubectl auth can-i --list` reviewed for all application ServiceAccounts
- [ ] `default` ServiceAccount in each namespace has no bound roles

### Network

- [ ] NetworkPolicy enforcement confirmed (stock k3s enforces by default; verify it was not disabled with `--disable-network-policy`)
- [ ] `deny-all` NetworkPolicy in every application namespace
- [ ] API server port (6443) not exposed to the internet
- [ ] `allow-dns` NetworkPolicy present in deny-all namespaces
- [ ] Firewall configured on each node (UFW or firewalld)
- [ ] Unused ports closed

### Pod Security

- [ ] PSA `enforce: restricted` (or at minimum `baseline`) on all application namespaces
- [ ] All containers run as non-root (`runAsNonRoot: true`)
- [ ] `readOnlyRootFilesystem: true` where possible
- [ ] `allowPrivilegeEscalation: false` on all containers
- [ ] `capabilities.drop: [ALL]` with minimal adds
- [ ] `seccompProfile: RuntimeDefault` on all pods

### Secrets

- [ ] No plain Secret YAMLs committed to Git
- [ ] Sealed Secrets or External Secrets Operator in use
- [ ] Secrets mounted as volumes (not env vars) where possible
- [ ] Volume mounts use `defaultMode: 0400` (non-root pods: `fsGroup` + `0440`)
- [ ] RBAC restricts `get/list secrets` to only required subjects
- [ ] etcd backups encrypted and access-controlled

### Node OS

- [ ] SSH password authentication disabled
- [ ] Root SSH login disabled
- [ ] Unnecessary services disabled
- [ ] SELinux enforcing on RHEL-family hosts, `k3s-selinux` installed and `selinux: true` set in k3s config
- [ ] Firewall enabled and configured
- [ ] OS packages up to date
- [ ] `aide` or equivalent file integrity monitoring installed

### Images & Runtime

- [ ] All images scanned with Trivy (no HIGH/CRITICAL unpatched CVEs)
- [ ] Images use minimal base (distroless or Alpine)
- [ ] Images run as non-root user
- [ ] No secrets embedded in image layers
- [ ] Falco deployed for runtime threat detection
- [ ] Image pull policy is `Always` for mutable tags

### Monitoring & Response

- [ ] Audit log aggregation configured (ship to SIEM or log storage)
- [ ] Falco alerts routed to incident response channel
- [ ] kube-bench run and results reviewed
- [ ] Security contact and incident response runbook documented

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab

```bash
# Install kube-bench into ~/kube-bench, checked against the release checksums
mkdir -p ~/kube-bench
( cd ~/kube-bench &&
  curl -fsSLO https://github.com/aquasecurity/kube-bench/releases/download/v0.17.0/kube-bench_0.17.0_linux_amd64.tar.gz &&
  curl -fsSLO https://github.com/aquasecurity/kube-bench/releases/download/v0.17.0/kube-bench_0.17.0_checksums.txt &&
  grep ' kube-bench_0.17.0_linux_amd64.tar.gz$' kube-bench_0.17.0_checksums.txt | sha256sum -c - &&
  tar xzf kube-bench_0.17.0_linux_amd64.tar.gz )

# Run against k3s using the native k3s benchmark (kube-bench v0.17.0).
# The tarball holds the binary and its cfg/ directory.
sudo ~/kube-bench/kube-bench --config-dir ~/kube-bench/cfg --config ~/kube-bench/cfg/config.yaml \
  --benchmark k3s-cis-1.11

# Persist the kernel parameters that protect-kernel-defaults checks.
# Without them the kubelet refuses to start after the restart below.
sudo tee /etc/sysctl.d/90-kubelet.conf <<'EOF'
vm.panic_on_oom=0
vm.overcommit_memory=1
kernel.panic=10
kernel.panic_on_oops=1
EOF
sudo sysctl --system

# Apply the hardening configuration as a drop-in file. Do NOT overwrite
# /etc/rancher/k3s/config.yaml: it may hold token/server (HA and joined nodes),
# secrets-encryption (lesson 04), disable and tls-san settings.
# The "+" suffix appends to args set in other files instead of replacing them.
# (Review each flag carefully before applying to production)
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
sudo tee /etc/rancher/k3s/config.yaml.d/99-hardening.yaml <<'EOF'
protect-kernel-defaults: true
kubelet-arg+:
  - "read-only-port=0"
  - "anonymous-auth=false"
  - "authentication-token-webhook=true"
  - "authorization-mode=Webhook"
  - "streaming-connection-idle-timeout=5m"
  - "event-qps=5"
  - "rotate-certificates=true"
kube-apiserver-arg+:
  - "anonymous-auth=false"
  - "profiling=false"
  - "service-account-lookup=true"
  - "tls-min-version=VersionTLS12"
kube-controller-manager-arg+:
  - "profiling=false"
  - "bind-address=127.0.0.1"
  - "use-service-account-credentials=true"
kube-scheduler-arg+:
  - "profiling=false"
  - "bind-address=127.0.0.1"
EOF

# Restart k3s to apply
sudo systemctl restart k3s

# Install Trivy (pinned release tarball, checked against the release checksums)
# and scan a common image
( cd "$(mktemp -d)" &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz &&
  curl -fsSLO https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_checksums.txt &&
  grep ' trivy_0.77.0_Linux-64bit.tar.gz$' trivy_0.77.0_checksums.txt | sha256sum -c - &&
  tar xzf trivy_0.77.0_Linux-64bit.tar.gz trivy &&
  sudo install -m 755 trivy /usr/local/bin/trivy )
trivy image --severity HIGH,CRITICAL nginx:1.30-alpine

# Install Falco (requires Helm; upgrade --install is safe to run again)
helm repo add falcosecurity https://falcosecurity.github.io/charts --force-update
helm repo update falcosecurity
helm upgrade --install falco falcosecurity/falco \
  --version 9.2.2 \
  --namespace falco \
  --create-namespace \
  --set driver.kind=modern_ebpf

# The DaemonSet creates its pod a few seconds after helm returns: wait for it to exist first
timeout 120 sh -c 'until kubectl get pod -n falco -l app.kubernetes.io/name=falco -o name 2>/dev/null | grep -q .; do sleep 2; done'
kubectl wait --for=condition=Ready pod -l app.kubernetes.io/name=falco -n falco --timeout=300s

# Trigger a Falco alert (terminal shell in container)
kubectl run test-shell --image=alpine:3.25 --restart=Never \
  --dry-run=client -o yaml -- sleep 3600 | kubectl apply -f -
kubectl wait --for=condition=Ready pod/test-shell --timeout=120s
# -t gives the shell a terminal, which the "Terminal shell in container" rule looks for
kubectl exec -t test-shell -- sh -c 'id'

# Check the Falco logs for the alert
kubectl logs -n falco daemonset/falco --tail=50 | grep -i shell

# Clean up the test pod
kubectl delete pod test-shell --ignore-not-found
```

To watch Falco detections live, run this in its own terminal (Ctrl-C to stop):

```bash
kubectl logs -n falco daemonset/falco -f
```

When you are done, remove Falco (it uses a few hundred MB of RAM) and the kube-bench download:

```bash
helm uninstall falco -n falco --ignore-not-found
kubectl delete namespace falco --ignore-not-found
rm -rf ~/kube-bench
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [k3s — Hardening Guide](https://docs.k3s.io/security/hardening-guide)
- [k3s — CIS Benchmark Self-Assessment](https://docs.k3s.io/security/self-assessment)
- [CIS Kubernetes Benchmark](https://www.cisecurity.org/benchmark/kubernetes)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

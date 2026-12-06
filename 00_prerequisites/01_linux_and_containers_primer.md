# Linux & Containers Primer

> Module 00 · Lesson 01 | [↑ Course Index](../README.md)


[![Course Index](https://img.shields.io/badge/Course-Index-0f766e)](../README.md)
[![License: CC BY-NC-SA 4.0](https://img.shields.io/badge/License-CC%20BY--NC--SA%204.0-lightgrey)](../LICENSE.md)

## Table of Contents

- [Why This Primer?](#why-this-primer)
- [Linux Fundamentals for k3s](#linux-fundamentals-for-k3s)
  - [Essential command reference](#essential-command-reference)
  - [File system paths you will encounter frequently](#file-system-paths-you-will-encounter-frequently)
- [Processes, Namespaces & Cgroups](#processes-namespaces--cgroups)
  - [Linux Namespaces](#linux-namespaces)
  - [Cgroups (Control Groups)](#cgroups-control-groups)
- [Container Concepts](#container-concepts)
  - [What is a container image?](#what-is-a-container-image)
  - [Image registries](#image-registries)
  - [Containers vs VMs](#containers-vs-vms)
- [Container Runtimes](#container-runtimes)
  - [Runtime hierarchy](#runtime-hierarchy)
  - [Useful containerd commands (via k3s)](#useful-containerd-commands-via-k3s)
- [Networking Basics](#networking-basics)
  - [IP addressing](#ip-addressing)
  - [Ports and firewalls](#ports-and-firewalls)
- [Storage Basics](#storage-basics)
  - [Block vs filesystem vs object storage](#block-vs-filesystem-vs-object-storage)
  - [Mount points](#mount-points)
- [systemd Essentials](#systemd-essentials)
  - [systemd unit file anatomy](#systemd-unit-file-anatomy)
- [Lab: Verify Your Environment](#lab-verify-your-environment)
- [Common Pitfalls](#common-pitfalls)
- [Further Reading](#further-reading)

---

## Why This Primer?

k3s is a Kubernetes distribution. Kubernetes is a container orchestrator. To understand either, you need a solid foundation in:

- How Linux processes and isolation work
- What containers actually are under the hood
- How Linux networking enables pod-to-pod communication
- How `systemd` manages long-running services (like k3s itself)

If you already know Linux and containers well, skim or skip this module. If any of the above sounds unfamiliar, work through every section carefully — it will save you hours of confusion later.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Linux Fundamentals for k3s

### Essential command reference

This is a reference list, not a block to paste: some lines need a value from you (shown in `CAPITALS`), and some only work after k3s is installed.

```bash
# File system navigation (after k3s is installed)
sudo ls -la /etc/rancher/k3s/      # list files with permissions
sudo cat /etc/rancher/k3s/k3s.yaml # print file contents
sudo journalctl -n 50 --no-pager   # recent system log lines (RHEL has no /var/log/syslog)
sudo less /var/log/messages        # page through the log file on RHEL (Ubuntu: /var/log/syslog)

# Process management
ps aux                         # list all processes
top                            # live process monitor (q to quit)
kill -9 PID                    # force-kill a process: replace PID with a number from ps

# User & permissions
id                             # show current user & groups
sudo COMMAND                   # run COMMAND as root
chmod 600 ~/.kube/config       # restrict file permissions
chown USER:GROUP FILE          # change ownership

# Networking
ip addr                        # show network interfaces
ip route                       # show routing table
sudo ss -tulnp                 # show open ports (sudo shows the process names)
ping -c 3 HOST                 # test connectivity
curl -sv https://example.com   # test HTTP/HTTPS

# Disk
df -h                          # disk usage
sudo du -sh /var/lib/rancher   # directory size
lsblk                          # list block devices
```

### File system paths you will encounter frequently

| Path | Purpose |
|------|---------|
| `/etc/rancher/k3s/` | k3s configuration files |
| `/var/lib/rancher/k3s/` | k3s data directory (etcd, images, etc.) |
| `/usr/local/bin/k3s` | k3s binary |
| `/usr/local/bin/kubectl` | kubectl symlink |
| `/etc/systemd/system/k3s.service` | k3s systemd unit |
| `~/.kube/config` | kubectl authentication config |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Processes, Namespaces & Cgroups

Containers are not magic — they are Linux processes with extra isolation. That isolation comes from two kernel features: **namespaces** and **cgroups**.

### Linux Namespaces

A namespace wraps a global resource and makes it appear private to a process:

```mermaid
graph LR
    subgraph "Linux Kernel"
        K[Global Resources]
    end
    subgraph "Container A Namespaces"
        A_PID[PID namespace]
        A_NET[NET namespace]
        A_MNT[MNT namespace]
        A_UTS[UTS hostname]
        A_IPC[IPC namespace]
        A_USER[USER namespace]
    end
    subgraph "Container B Namespaces"
        B_PID[PID namespace]
        B_NET[NET namespace]
        B_MNT[MNT namespace]
    end
    K --> A_PID & A_NET & A_MNT & A_UTS & A_IPC & A_USER
    K --> B_PID & B_NET & B_MNT
```

| Namespace | Isolates |
|-----------|---------|
| `pid` | Process IDs — container thinks PID 1 is its init |
| `net` | Network interfaces, routing tables, sockets |
| `mnt` | Mount points — container has its own filesystem view |
| `uts` | Hostname and domain name |
| `ipc` | Inter-process communication (shared memory, semaphores) |
| `user` | User/group IDs — map host UIDs to container UIDs |

### Cgroups (Control Groups)

Cgroups **limit and account for** resource usage (CPU, memory, disk I/O, network):

```bash
# See cgroup limits for a cgroup (cgroup v2 file names)
CG=system.slice/sshd.service   # any cgroup path under /sys/fs/cgroup
cat "/sys/fs/cgroup/$CG/memory.max"
cat "/sys/fs/cgroup/$CG/cpu.weight"

# k3s uses cgroup v2 — check if enabled
mount | grep cgroup2
# or:
stat -fc %T /sys/fs/cgroup/
# outputs "cgroup2fs" if v2 is active
```

> **Why it matters:** k3s v1.35 and later (Kubernetes 1.35+) requires cgroup v2. On a cgroup v1 host the kubelet refuses to start by default. If cgroups are misconfigured, pods will fail with cryptic OOM or CPU throttle errors.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Container Concepts

### What is a container image?

A container image is a **read-only, layered filesystem** built from a `Containerfile` (Docker calls the same file a `Dockerfile`). Each instruction in the Containerfile adds a new layer:

```mermaid
graph TB
    L1["Layer 1: Base OS (Ubuntu 24.04)"]
    L2["Layer 2: apt install nginx"]
    L3["Layer 3: COPY index.html /usr/share/nginx/html"]
    L4["Layer 4: CMD nginx -g 'daemon off;'"]
    L1 --> L2 --> L3 --> L4
    L4 --> R["Runtime Container (writable layer on top)"]

    style R fill:#6366f1,color:#fff
```

### Image registries

Images are stored in registries:

| Registry | URL | Notes |
|----------|-----|-------|
| Docker Hub | `docker.io` | Default public registry |
| GitHub Container Registry | `ghcr.io` | GitHub-hosted images |
| Quay.io | `quay.io` | Red Hat hosted |
| Your own | any hostname | Used in air-gap setups |

### Containers vs VMs

```mermaid
graph TB
    subgraph "Virtual Machines"
        HW1[Hardware]
        HY[Hypervisor]
        VM1[Guest OS 1]
        VM2[Guest OS 2]
        APP1[App A]
        APP2[App B]
        HW1 --> HY --> VM1 --> APP1
        HY --> VM2 --> APP2
    end
    subgraph "Containers"
        HW2[Hardware]
        OS["Host OS + Kernel"]
        RT[Container Runtime]
        C1[Container 1]
        C2[Container 2]
        APP3[App A]
        APP4[App B]
        HW2 --> OS --> RT --> C1 --> APP3
        RT --> C2 --> APP4
    end
```

Key differences:
- Containers share the **host kernel** — no guest OS overhead
- Containers start in **milliseconds** vs seconds for VMs
- Containers are **less isolated** than VMs by default
- VMs provide **stronger security boundaries**

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Container Runtimes

k3s uses **containerd** as its embedded container runtime. You do not need Docker installed.

### Runtime hierarchy

```mermaid
flowchart TD
    K["k3s / Kubernetes kubelet"]
    CRI["CRI — Container Runtime Interface"]
    CD[containerd]
    RUNC["runc / runsc / kata"]
    OCI[OCI Container]

    K -->|"CRI calls"| CRI
    CRI --> CD
    CD -->|"OCI spec"| RUNC
    RUNC --> OCI
```

| Layer | Tool | Role |
|-------|------|------|
| Orchestrator | k3s (kubelet) | Schedules containers on nodes |
| CRI | containerd | Manages image pull, container lifecycle |
| OCI runtime | runc | Low-level: creates namespaces, cgroups, mounts |

### Useful containerd commands (via k3s)

These work once k3s is installed (Module 02). On RHEL-family systems sudo's `secure_path` leaves out `/usr/local/bin`, so always call k3s by its full path under sudo (see [Configure kubectl Access](../02_installation/01_single_node_quickstart.md#configure-kubectl-access)).

```bash
# k3s bundles crictl and ctr
sudo /usr/local/bin/k3s crictl ps                  # list running containers
sudo /usr/local/bin/k3s crictl images              # list images
CID=$(sudo /usr/local/bin/k3s crictl ps -q | head -1)   # pick the first container ID
sudo /usr/local/bin/k3s crictl logs --tail 20 "$CID"   # view container logs
sudo /usr/local/bin/k3s ctr images ls              # ctr image list
sudo /usr/local/bin/k3s ctr containers ls          # ctr container list
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Networking Basics

### IP addressing

Every node and every pod in k3s has an IP address. You need to understand:

```bash
# View all network interfaces
ip addr show

# Example output:
# 1: lo: <LOOPBACK> 127.0.0.1/8
# 2: eth0: <BROADCAST> 192.168.1.10/24   ← your node IP
# 3: flannel.1: 10.42.0.0/32             ← k3s pod network (added by Flannel CNI)
```

### Ports and firewalls

k3s requires specific ports to be open:

| Port | Protocol | Purpose |
|------|----------|---------|
| 6443 | TCP | Kubernetes API server |
| 10250 | TCP | Kubelet API (logs, exec, metrics) |
| 8472 | UDP | Flannel VXLAN (node-to-node pod traffic) |
| 51820 | UDP | Flannel WireGuard (if enabled) |
| 2379–2380 | TCP | etcd (HA clusters only) |

```bash
# Check if a port is in use
sudo ss -tulnp | grep 6443
```

Opening 6443 alone is **not enough**. Pods reach the API server through the service address `10.43.0.1`, which is translated to the node's port 6443, and pod traffic comes from `10.42.0.0/16`. A host firewall that doesn't trust those networks leaves CoreDNS and metrics-server stuck at `0/1` Ready. Use the rules from the [k3s requirements](https://docs.k3s.io/installation/requirements#operating-systems). Pick the block for **your** firewall.

**firewalld (RHEL / Rocky / AlmaLinux / Fedora):**

```bash
sudo dnf install -y kernel-modules-extra    # RHEL 10 needs this for k3s networking
sudo firewall-cmd --permanent --add-port=6443/tcp
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16   # pods
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16   # services
sudo firewall-cmd --reload
```

**ufw (Ubuntu / Debian, only if `sudo ufw status` says active):**

```bash
sudo ufw allow 6443/tcp
sudo ufw allow from 10.42.0.0/16 to any
sudo ufw allow from 10.43.0.0/16 to any
```

Multi-node clusters also need 8472/udp and 10250/tcp between nodes; [Module 06](../06_multi_node_cluster/01_adding_agent_nodes.md) covers them.

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Storage Basics

### Block vs filesystem vs object storage

| Type | Examples | Use case |
|------|----------|---------|
| Block | EBS, iSCSI, raw disk | Databases, high-performance I/O |
| Filesystem | NFS, CephFS, local dirs | General-purpose shared storage |
| Object | S3, SeaweedFS | Backups, images, unstructured data |

k3s's default `local-path` provisioner uses **filesystem storage** (a directory on the local disk). Longhorn provides **block storage** with replication.

### Mount points

```bash
# List mounted filesystems
mount | grep -E "(ext4|xfs|btrfs)"

# Check available disk space
df -h

# Check inode usage (can cause "no space" errors even with free disk)
df -i
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## systemd Essentials

k3s runs as a **systemd service**. You must be comfortable with basic systemd operations:

```bash
# Service lifecycle
sudo systemctl start k3s        # start the service
sudo systemctl stop k3s         # stop the service
sudo systemctl restart k3s      # restart the service

# Service status
sudo systemctl status k3s       # current state + last log lines
sudo systemctl is-active k3s    # prints "active" or "inactive"
sudo systemctl is-enabled k3s   # prints "enabled" if starts on boot

# Enable/disable on boot
sudo systemctl enable k3s       # start on boot
sudo systemctl disable k3s      # do not start on boot

# Logs (via journald)
sudo journalctl -u k3s          # all k3s logs
# sudo journalctl -u k3s -f     # follow live: run it on its own, Ctrl-C to stop
sudo journalctl -u k3s --since "1 hour ago"
sudo journalctl -u k3s -n 100   # last 100 lines
```

### systemd unit file anatomy

```ini
[Unit]
Description=Lightweight Kubernetes
After=network-online.target

[Service]
Type=notify
ExecStart=/usr/local/bin/k3s server
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Lab: Verify Your Environment

Run these checks before starting the course. Every command should succeed. The first block saves the script to `prereq-check.sh` in your current directory.

```bash
cat > prereq-check.sh <<'SCRIPT'
#!/usr/bin/env bash
# prereq-check.sh — run as root or with sudo

echo "=== OS Version ==="
cat /etc/os-release | grep PRETTY_NAME

echo "=== Kernel Version ==="
uname -r

echo "=== cgroup version ==="
if stat -fc %T /sys/fs/cgroup/ | grep -q cgroup2fs; then
  echo "cgroup v2: OK"
else
  echo "cgroup v1 detected — NOT supported: k3s v1.35+ needs cgroup v2"
fi

echo "=== Available RAM ==="
free -h

echo "=== Available Disk ==="
df -h /

echo "=== Network interfaces ==="
ip addr show | grep "inet " | awk '{print $2, $NF}'

echo "=== Required ports free? ==="
for port in 6443 10250 8472; do
  if ss -tulnp | grep -q ":$port"; then
    echo "  Port $port: IN USE (may conflict)"
  else
    echo "  Port $port: FREE"
  fi
done

echo "=== curl available? ==="
command -v curl && echo "curl: OK" || echo "curl: MISSING — install it"

echo "=== Done ==="
SCRIPT
```

Make it executable and run it:

```bash
chmod +x prereq-check.sh
sudo ./prereq-check.sh
```

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Common Pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| cgroup v1 host | kubelet refuses to start (k3s v1.35+ needs cgroup v2) | Boot with cgroup v2 (`systemd.unified_cgroup_hierarchy=1` on the kernel cmdline) or use a newer distro |
| SELinux enforcing | k3s fails to start or pods crash | Install the `k3s-selinux` policy package (the install script does this on RHEL-family hosts); keep SELinux enforcing |
| AppArmor blocking containerd | Containers fail to start | Load k3s AppArmor profile or set to complain mode |
| Swap enabled | Unpredictable memory pressure (k3s sets `fail-swap-on=false`, so the kubelet still starts) | Disable swap: `sudo swapoff -a` and remove from `/etc/fstab` |
| Firewall blocking 6443 or pod traffic | kubectl times out; CoreDNS/metrics-server stuck at `0/1` | Apply the [firewall rules](#ports-and-firewalls): 6443/tcp plus 10.42.0.0/16 and 10.43.0.0/16 trusted |
| Non-root user without sudo | Permission denied on k3s files | Add the user to the `wheel` group (RHEL) or `sudo` group (Ubuntu/Debian), or run as root |
| `sudo k3s ...` says "command not found" | RHEL's sudo `secure_path` leaves out `/usr/local/bin` | Use the full path: `sudo /usr/local/bin/k3s ...` |

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

## Further Reading

- [Linux Namespaces — man7.org](https://man7.org/linux/man-pages/man7/namespaces.7.html)
- [cgroups v2 — Kernel docs](https://www.kernel.org/doc/html/latest/admin-guide/cgroup-v2.html)
- [containerd documentation](https://containerd.io/docs/)
- [OCI Runtime Spec](https://opencontainers.org/posts/announcements/2021-07-release/)
- [systemd documentation](https://systemd.io/)

[↑ Back to TOC](#table-of-contents) · [↑ Course Index](../README.md)

---

*Licensed under [CC BY-NC-SA 4.0](../LICENSE.md) · © 2026 UncleJS*

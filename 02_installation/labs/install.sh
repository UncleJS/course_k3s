#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#
# install.sh — k3s single-node installation lab script
# Module 02 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/
#
# Environment variables:
#   K3S_VERSION      Pin a k3s release, e.g. K3S_VERSION=v1.37.3+k3s1
#                    (empty = current "stable" channel)
#   K3S_TOKEN        Cluster (server) token. If unset, an existing token is
#                    reused, otherwise a random one is generated.
#   KUBECONFIG_MODE  File mode for /etc/rancher/k3s/k3s.yaml (default 600)
#   KUBECTL          kubectl command to use (default "k3s kubectl")

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: sudo [K3S_VERSION=v1.37.3+k3s1] [K3S_TOKEN=...] [KUBECONFIG_MODE=600] bash install.sh

Installs a single-node k3s server, waits until the node is Ready and prints
how to use the kubeconfig.

Environment:
  KUBECTL   kubectl command to use (default "k3s kubectl"). The k3s binary is
            called by its full path when it is not on sudo's PATH (on
            RHEL/Fedora sudo's secure_path omits /usr/local/bin).

Options:
  -h, --help   Show this help and exit
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
esac

K3S_VERSION="${K3S_VERSION:-}"   # e.g. v1.37.3+k3s1; empty = latest stable
TOKEN_FILE="/var/lib/rancher/k3s/server/token"
# 600 = only root can read the kubeconfig. It holds cluster-admin credentials,
# so a world-readable 644 file would let any local user control the cluster.
KUBECONFIG_MODE="${KUBECONFIG_MODE:-600}"
KUBECONFIG_PATH="/etc/rancher/k3s/k3s.yaml"
# Use "k3s kubectl" rather than a bare "kubectl": under sudo on RHEL/Fedora
# the secure_path omits /usr/local/bin, where the kubectl symlink lives.
read -r -a KUBECTL_CMD <<< "${KUBECTL:-k3s kubectl}"

kctl() {
  local cmd=("${KUBECTL_CMD[@]}")
  # Fall back to the full path when k3s is not on PATH (sudo secure_path).
  if [[ "${cmd[0]}" == k3s ]] && ! command -v k3s &>/dev/null && [[ -x /usr/local/bin/k3s ]]; then
    cmd[0]=/usr/local/bin/k3s
  fi
  "${cmd[@]}" --kubeconfig "$KUBECONFIG_PATH" "$@"
}

echo "================================================"
echo "  Mastering k3s — Single-Node Install Lab"
echo "================================================"

# Preflight checks
echo ""
echo "--- Preflight Checks ---"
echo "Note: this lab installs a single-node server (not an agent-only node)."
echo "      Server minimums are 2 CPU cores and 2 GB RAM."

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: This script must be run as root (or with sudo)"
  exit 1
fi

for tool in curl openssl; do
  if ! command -v "$tool" &>/dev/null; then
    echo "ERROR: '$tool' is required but not installed"
    exit 1
  fi
done

# Check swap
if grep -q . < <(swapon --show); then
  echo "WARNING: Swap is enabled."
  echo "  For older k3s/kubelet versions, disable it: swapoff -a"
  echo "  For newer versions, configure kubelet swap behavior explicitly if needed"
else
  echo "Swap: OK (disabled)"
fi

# Check cgroup
if [[ "$(stat -fc %T /sys/fs/cgroup/)" == "cgroup2fs" ]]; then
  echo "cgroup v2: OK"
else
  echo "ERROR: cgroup v1 detected. k3s v1.35+ (Kubernetes 1.35+) needs cgroup v2;"
  echo "  the kubelet refuses to start on cgroup v1. Boot with cgroup v2"
  echo "  (systemd.unified_cgroup_hierarchy=1) or use a newer distro."
  exit 1
fi

# Check free disk
DISK_FREE=$(df -BG / | tail -1 | awk '{print $4}' | sed 's/G//')
if [[ $DISK_FREE -lt 5 ]]; then
  echo "ERROR: Less than 5 GB free disk space (found: ${DISK_FREE}G)"
  exit 1
fi
echo "Disk space: OK (${DISK_FREE}G free)"

# Check RAM
RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
if [[ $RAM_MB -lt 2048 ]]; then
  echo "WARNING: Less than 2 GB RAM detected for a server node (found: ${RAM_MB}MB)"
  echo "         Control plane and datastore may be unstable under load"
fi
echo "RAM: OK (${RAM_MB}MB)"

# Check CPU cores
CPU_CORES=$(nproc)
if [[ $CPU_CORES -lt 2 ]]; then
  echo "WARNING: Less than 2 CPU cores detected for a server node (found: ${CPU_CORES})"
  echo "         API responsiveness and scheduling may degrade"
fi
echo "CPU: OK (${CPU_CORES} cores)"

# Token: re-running the script must NOT rotate the cluster token, otherwise
# k3s refuses to start ("bootstrap data already found and encrypted with
# different token"). Reuse the existing token when k3s was installed before.
if [[ -z "${K3S_TOKEN:-}" ]]; then
  if [[ -s "$TOKEN_FILE" ]]; then
    K3S_TOKEN="$(cat "$TOKEN_FILE")"
    echo "Token: reusing existing server token from $TOKEN_FILE"
  else
    K3S_TOKEN="k3s-course-$(openssl rand -hex 12)"
    echo "Token: generated a new random server token"
  fi
fi

echo ""
echo "--- Installing k3s ---"

echo "Running installer..."
# INSTALL_K3S_VERSION is only passed when set; an empty value would be
# treated as "no version" anyway, but keeping it out makes the intent clear.
install_env=(K3S_TOKEN="$K3S_TOKEN")
if [[ -n "$K3S_VERSION" ]]; then
  install_env+=(INSTALL_K3S_VERSION="$K3S_VERSION")
fi
# On an SELinux host the installer adds the k3s-selinux RPM, but k3s only
# uses the policy when started with --selinux.
k3s_args=(--write-kubeconfig-mode "$KUBECONFIG_MODE")
if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != Disabled ]]; then
  k3s_args+=(--selinux)
fi
curl -sfL https://get.k3s.io | \
  env "${install_env[@]}" sh -s - "${k3s_args[@]}"

echo ""
echo "--- Waiting for k3s to be Ready ---"
# The node object appears a few seconds after the service starts, so wait for
# it to exist first; then let kubectl wait check the real Ready condition.
# (A plain `grep Ready` would also match "NotReady".)
deadline=$((SECONDS + 60))
until grep -q . < <(kctl get nodes --no-headers 2>/dev/null); do
  if (( SECONDS >= deadline )); then
    echo "ERROR: the node did not register within 60s (see: journalctl -u k3s -n 50)"
    exit 1
  fi
  echo "  Waiting for the node to register..."
  sleep 3
done
kctl wait --for=condition=Ready node --all --timeout=120s

echo ""
echo "--- Installation Complete! ---"
echo ""
echo "Node status:"
kctl get nodes
echo ""
echo "System pods:"
kctl get pods -n kube-system
echo ""
echo "Server token (file: /var/lib/rancher/k3s/server/node-token):"
echo "  This is the SERVER token — it can join both servers and agents, so treat"
echo "  it like a root password. For agents, prefer a scoped, expiring token:"
echo "    sudo /usr/local/bin/k3s token create --ttl 24h"
echo "  (or set a dedicated 'agent-token:' in /etc/rancher/k3s/config.yaml)"
echo ""
echo "Kubeconfig saved to: $KUBECONFIG_PATH (mode $KUBECONFIG_MODE, root only)"
echo "Use it either with sudo:"
echo "  sudo /usr/local/bin/k3s kubectl get nodes   # reads $KUBECONFIG_PATH"
echo "  (full path: on RHEL/Fedora sudo's secure_path omits /usr/local/bin)"
echo "or copy it to your user (recommended):"
echo "  mkdir -p ~/.kube"
echo "  sudo cp $KUBECONFIG_PATH ~/.kube/config"
echo "  sudo chown \"\$(id -u):\$(id -g)\" ~/.kube/config"
echo "  chmod 600 ~/.kube/config"
echo "  export KUBECONFIG=~/.kube/config"

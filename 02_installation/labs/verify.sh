#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#
# verify.sh — k3s post-install verification lab script
# Module 02 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: sudo bash verify.sh

Runs post-install checks against a local k3s server. Run it with sudo: the
kubeconfig (/etc/rancher/k3s/k3s.yaml) is root-only (mode 600) after install.sh.

Environment:
  KUBECONFIG_PATH   Kubeconfig to use (default /etc/rancher/k3s/k3s.yaml)
  KUBECTL           kubectl command to use (default "k3s kubectl"; the k3s
                    binary is called by full path when sudo's secure_path
                    omits /usr/local/bin, as on RHEL/Fedora)

Options:
  -h, --help   Show this help and exit
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
esac

PASS=0
FAIL=0
WARN=0
KUBECONFIG_PATH="${KUBECONFIG_PATH:-/etc/rancher/k3s/k3s.yaml}"
# Use "k3s kubectl" rather than a bare "kubectl": under sudo on RHEL/Fedora
# the secure_path omits /usr/local/bin, where k3s and its kubectl symlink live.
read -r -a KUBECTL_CMD <<< "${KUBECTL:-k3s kubectl}"
if [[ "${KUBECTL_CMD[0]}" == k3s ]] && ! command -v k3s &>/dev/null && [[ -x /usr/local/bin/k3s ]]; then
  KUBECTL_CMD[0]=/usr/local/bin/k3s
fi
# kctl is a function, so the eval'd check strings can call it safely.
kctl() { "${KUBECTL_CMD[@]}" "$@"; }

# Exporting KUBECONFIG (instead of building "--kubeconfig <path>" into a
# string) keeps paths with spaces safe inside the eval'd check commands.
if [[ -f "$KUBECONFIG_PATH" ]]; then
  export KUBECONFIG="$KUBECONFIG_PATH"
fi

green() { echo -e "\033[0;32m✔ $*\033[0m"; }
red()   { echo -e "\033[0;31m✘ $*\033[0m"; }
yellow(){ echo -e "\033[0;33m⚠ $*\033[0m"; }

# Counters use x=$((x + 1)): under `set -e`, ((x++)) returns status 1 when x
# is 0 and would silently abort the script on the first increment.
check() {
  local desc="$1"
  local cmd="$2"
  if eval "$cmd" &>/dev/null; then
    green "$desc"
    PASS=$((PASS + 1))
  else
    red "$desc"
    FAIL=$((FAIL + 1))
  fi
}

warn_check() {
  local desc="$1"
  local cmd="$2"
  if eval "$cmd" &>/dev/null; then
    green "$desc"
    PASS=$((PASS + 1))
  else
    yellow "$desc (warning only)"
    WARN=$((WARN + 1))
  fi
}

echo "================================================"
echo "  Mastering k3s — Installation Verification"
echo "================================================"
echo ""

echo "--- Binary Checks ---"
check "k3s binary exists at /usr/local/bin/k3s" "test -f /usr/local/bin/k3s"
check "k3s binary is executable" "test -x /usr/local/bin/k3s"
check "kubectl symlink exists" "test -e /usr/local/bin/kubectl || command -v kubectl"
check "k3s crictl available" "/usr/local/bin/k3s crictl --help || k3s crictl --help"

echo ""
echo "--- Service Checks ---"
check "k3s service is active" "systemctl is-active k3s"
check "k3s service is enabled" "systemctl is-enabled k3s"

echo ""
echo "--- API Server Checks ---"
# Anonymous access to /healthz is disabled in k3s, so a bare
# `curl -k https://localhost:6443/healthz` gets 401 Unauthorized.
# `kubectl get --raw` sends an authenticated request for us.
check "API server responds (/readyz)" "kctl get --raw /readyz | grep -q ok"
check "Kubeconfig exists" "test -f '$KUBECONFIG_PATH'"
check "kubectl can reach API" "kctl cluster-info"

echo ""
echo "--- Node Checks ---"
# Check the Ready *condition*: `grep Ready` would also match "NotReady".
check "All nodes are Ready" "kctl wait --for=condition=Ready node --all --timeout=30s"
NODES=$(kctl get nodes --no-headers 2>/dev/null | wc -l || true)
green "Total nodes: $NODES"

echo ""
echo "--- Core Component Checks ---"
# Check the pods' Ready condition, not the STATUS column: "Running" also
# matches a pod at 0/1 READY (for example CoreDNS when a host firewall blocks
# pod traffic to the API server). kubectl wait fails if no pod matches.
pods_ready() {
  kctl wait --for=condition=Ready pod -n kube-system -l "$1" --timeout="${2:-90s}"
}
check "CoreDNS pods are Ready" "pods_ready k8s-app=kube-dns"
warn_check "Traefik pods are Ready" "pods_ready app.kubernetes.io/name=traefik"
check "local-path-provisioner pods are Ready" "pods_ready app=local-path-provisioner"
warn_check "metrics-server pods are Ready" "pods_ready k8s-app=metrics-server"

# In-cluster DNS lookup: a throwaway pod resolves the kubernetes service.
# Needs the busybox image (pulled from Docker Hub, or preloaded when air-gapped).
DNS_POD="verify-dns-$$"
dns_lookup() {
  local rc=0
  kctl run "$DNS_POD" -n default --image=busybox:1.38 --restart=Never \
    --command -- nslookup kubernetes.default.svc.cluster.local || return 1
  kctl wait -n default --for=jsonpath='{.status.phase}'=Succeeded \
    "pod/$DNS_POD" --timeout=90s || rc=1
  kctl delete pod -n default "$DNS_POD" --ignore-not-found --wait=false || true
  return "$rc"
}
check "In-cluster DNS resolves kubernetes.default" "dns_lookup"

echo ""
echo "--- Storage Checks ---"
check "local-path StorageClass exists" "kctl get storageclass local-path"
check "local-path is default StorageClass" "kctl get storageclass local-path -o jsonpath='{.metadata.annotations}' | grep -q 'is-default-class.*true'"

echo ""
echo "--- Networking Checks ---"
check "flannel.1 interface exists" "ip link show flannel.1"
warn_check "cni0 bridge exists" "ip link show cni0"

echo ""
echo "--- Token & Certs ---"
# node-token and token hold the same server token (node-token is kept for
# backwards compatibility).
check "Server token file (node-token) exists" "test -f /var/lib/rancher/k3s/server/node-token"
warn_check "Server token file (token) exists" "test -f /var/lib/rancher/k3s/server/token"
check "TLS certs directory exists" "test -d /var/lib/rancher/k3s/server/tls"

echo ""
echo "================================================"
echo "  Results: ${PASS} passed | ${FAIL} failed | ${WARN} warnings"
echo "================================================"

if [[ $FAIL -gt 0 ]]; then
  echo ""
  red "Some checks FAILED. Review the output above."
  echo "Check logs with: sudo journalctl -u k3s -n 50"
  echo "CoreDNS not Ready or DNS failing? Check the host firewall rules:"
  echo "  02_installation/01_single_node_quickstart.md#firewall-and-kernel-modules-before-the-first-install"
  exit 1
else
  echo ""
  green "All critical checks passed! Your k3s cluster is ready."
fi

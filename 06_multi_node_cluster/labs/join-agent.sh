#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# =============================================================================
# join-agent.sh — Helper script for joining k3s agent nodes
# Module 06 · Lab | Mastering k3s Course
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/
# =============================================================================
# Usage:
#   On the SERVER, generate a join command:
#     sudo bash join-agent.sh --generate
#
#   On each WORKER, join the cluster. The token is read from K3S_TOKEN (or a
#   hidden prompt), never from the command line, so it stays out of shell
#   history and `ps` output. Run the two lines one at a time (pasted together,
#   the hidden prompt would read the second line as the token):
#     read -rsp 'k3s token: ' K3S_TOKEN; echo; export K3S_TOKEN
#     sudo --preserve-env=K3S_TOKEN bash join-agent.sh --join --server <SERVER_IP>
#
#   Run pre-join checks on the worker:
#     bash join-agent.sh --check --server <SERVER_IP>
# =============================================================================
set -euo pipefail

# ── Colours ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }
step()  { echo -e "${BLUE}[STEP]${NC}  $*"; }

# ── Defaults ─────────────────────────────────────────────────────────────────
MODE=""
SERVER_IP=""
NODE_TOKEN="${K3S_TOKEN:-}"
NODE_LABEL=""
NODE_NAME=""
K3S_VERSION="${K3S_VERSION:-}"   # e.g. v1.37.3+k3s1; empty = latest stable

# ── Argument Parsing ─────────────────────────────────────────────────────────
usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Modes:
  --generate              Print the join command (run on SERVER)
  --join                  Join this machine as an agent (run on WORKER)
  --check                 Run pre-join checks only (run on WORKER)

Options:
  --server   <IP>         IP address (IPv4 or IPv6) or hostname of the k3s server
  --label    <key=value>  Optional node label to apply on join
  --node-name <name>      Register with this node name instead of the hostname
  --version  <version>    k3s version to install, e.g. v1.37.3+k3s1
                          (default: latest stable; match the server version)
  -h, --help              Show this help

Environment:
  K3S_TOKEN               Join token for --join. If unset, you are prompted
                          for it (input hidden). There is no --token option:
                          a token on the command line ends up in shell history
                          and is visible to every local user in `ps`.
  K3S_VERSION             Same as --version

Examples:
  sudo bash join-agent.sh --generate
  bash join-agent.sh --check  --server 192.168.1.10
  read -rsp 'k3s token: ' K3S_TOKEN; echo; export K3S_TOKEN
  sudo --preserve-env=K3S_TOKEN bash join-agent.sh --join --server 192.168.1.10
  sudo --preserve-env=K3S_TOKEN bash join-agent.sh --join --server 192.168.1.10 \
       --label zone=us-east-1a --version v1.37.3+k3s1
  sudo bash join-agent.sh --join --server fd00::10   # prompts for the token
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --generate) MODE="generate" ;;
    --join)     MODE="join" ;;
    --check)    MODE="check" ;;
    --server)   SERVER_IP="${2:?--server needs a value}"; shift ;;
    --token)    error "--token was removed: a token on the command line leaks via shell history and ps."
                error "Export K3S_TOKEN instead (sudo --preserve-env=K3S_TOKEN ...) or answer the hidden prompt."
                exit 1 ;;
    --label)    NODE_LABEL="${2:?--label needs a value}"; shift ;;
    --node-name) NODE_NAME="${2:?--node-name needs a value}"; shift ;;
    --version)  K3S_VERSION="${2:?--version needs a value}"; shift ;;
    -h|--help)  usage; exit 0 ;;
    *) error "Unknown option: $1"; usage; exit 1 ;;
  esac
  shift
done

# Host part of a URL: IPv6 literals (they contain ':') need [brackets].
url_host() {
  local h="$1"
  if [[ "$h" == *:* && "$h" != \[* ]]; then
    printf '[%s]' "$h"
  else
    printf '%s' "$h"
  fi
}

# ── Mode: generate (run on server) ───────────────────────────────────────────
generate_join_command() {
  if [[ $EUID -ne 0 ]]; then
    error "Run with sudo on the server node."
    exit 1
  fi

  TOKEN_FILE="/var/lib/rancher/k3s/server/node-token"
  if [[ ! -f "$TOKEN_FILE" ]]; then
    error "Token file not found. Is k3s server running on this node?"
    exit 1
  fi

  TOKEN=$(cat "$TOKEN_FILE")
  SERVER_IP_AUTO=$(hostname -I | awk '{print $1}')

  echo ""
  info "===== k3s Agent Join Command ====="
  echo ""
  warn "The token below is a secret. Do NOT paste it into shared terminals,"
  warn "chat, tickets or screen shares, and never put it on a command line."
  echo ""
  echo "Token (from ${TOKEN_FILE}):"
  echo "  ${TOKEN}"
  echo ""
  echo "On each worker node (NOT on this server), run these two lines ONE AT A TIME."
  echo "Type or paste the first line alone and press Enter; paste the token at the"
  echo "hidden prompt; only then run the second line. Pasting both lines together"
  echo "makes the prompt read the second line as the token."
  echo ""
  echo -e "  1) ${BLUE}read -rsp 'k3s token: ' K3S_TOKEN; echo; export K3S_TOKEN${NC}"
  echo -e "  2) ${BLUE}sudo --preserve-env=K3S_TOKEN bash join-agent.sh --join --server ${SERVER_IP_AUTO}${NC}"
  echo ""
  warn "This is the SERVER token: it can join servers as well as agents."
  warn "For agents prefer a short-lived bootstrap token instead:"
  warn "  sudo /usr/local/bin/k3s token create --ttl 24h"
  echo ""
  # Node names must be unique in the cluster. Show the names already taken so
  # the operator can compare them with the hostname of each new worker.
  info "Node names already registered (each new worker needs a different one):"
  # Full path: under sudo, RHEL's secure_path leaves out /usr/local/bin.
  /usr/local/bin/k3s kubectl get nodes -o custom-columns=NAME:.metadata.name --no-headers 2>/dev/null \
    | sed 's/^/    /' || warn "Could not list nodes (is the API up?)"
}

# ── Mode: check (run on worker) ───────────────────────────────────────────────
run_checks() {
  if [[ -z "$SERVER_IP" ]]; then
    error "--server is required for --check mode"
    exit 1
  fi

  # k3s registers the node under its hostname (or --node-name). If another node
  # already uses that name, the server rejects the agent with
  # "Node password rejected, duplicate hostname or contents of
  # '/etc/rancher/node/password' may not match server node-passwd entry".
  # A worker cannot list cluster nodes without credentials, so this check
  # catches the common causes (cloned VMs / default image hostnames) and the
  # final comparison is done with `--generate` output on the server.
  step "1/5  Checking node name"
  local name="${NODE_NAME:-$(hostname)}"
  info "Node will register as: $name"
  case "$name" in
    ""|localhost|localhost.localdomain)
      error "Node name '$name' is not usable — set a hostname (hostnamectl set-hostname <name>) or pass --node-name"
      exit 1 ;;
    raspberrypi|ubuntu|debian|fedora|rocky|alma|almalinux|centos|rhel|k3s|node)
      warn "'$name' is a default image hostname — if you cloned this machine, other nodes probably share it."
      warn "Give each node a unique name (hostnamectl set-hostname <name>) or pass --node-name." ;;
    *)
      info "Compare it with the node list printed by --generate on the server" ;;
  esac
  if [[ "$name" =~ [A-Z_] ]]; then
    error "Node name '$name' must be lowercase RFC 1123 (a-z, 0-9, '-', '.')"
    exit 1
  fi

  step "2/5  Checking time synchronisation"
  if command -v chronyc &>/dev/null; then
    OFFSET=$(chronyc tracking 2>/dev/null | grep "System time" | awk '{print $4}' || echo "unknown")
    info "Chrony offset: ${OFFSET}s"
  elif command -v timedatectl &>/dev/null; then
    timedatectl status | grep -E "NTP|synchronized" || true
  else
    warn "Cannot detect time sync daemon — ensure NTP is running"
  fi

  step "3/5  Checking network reachability to server"
  # /ping is served by the k3s supervisor without authentication and answers
  # "pong". (/readyz and /healthz need credentials — anonymous requests get 401.)
  local server_url_host
  server_url_host="$(url_host "$SERVER_IP")"
  if [[ "$(curl -sk --connect-timeout 5 "https://${server_url_host}:6443/ping" || true)" == *pong* ]]; then
    info "Server API at ${SERVER_IP}:6443 is reachable ✓"
  else
    error "Cannot reach ${SERVER_IP}:6443 — check firewall and server status"
    exit 1
  fi

  step "4/5  Checking for existing k3s installation"
  if systemctl is-active k3s-agent &>/dev/null 2>&1; then
    warn "k3s-agent is already running on this node. Joining again will restart it."
  elif systemctl is-active k3s &>/dev/null 2>&1; then
    # Installing an agent next to a server breaks both: the agent fights the
    # server for its ports, and k3s-agent-uninstall.sh later stops the server.
    error "k3s (server mode) is running on this node. Run --join/--check on a separate worker machine."
    exit 1
  else
    info "No existing k3s installation detected ✓"
  fi

  step "5/5  Checking required port is accessible"
  # Agents join over 6443 (the supervisor is multiplexed onto it). 6444 is bound to
  # localhost on the server, so it is intentionally NOT checked here.
  # /dev/tcp takes the bare address (no IPv6 brackets); pass it as an argument
  # instead of splicing it into the command string.
  local port=6443
  local bare_ip="${SERVER_IP#[}"; bare_ip="${bare_ip%]}"
  # shellcheck disable=SC2016  # $1/$2 are expanded by the inner bash
  if timeout 3 bash -c '>"/dev/tcp/$1/$2"' _ "$bare_ip" "$port" 2>/dev/null; then
    info "Port ${port} is open ✓"
  else
    warn "Port ${port} appears closed — agent may not connect properly"
  fi

  echo ""
  info "Pre-join checks complete. Run with --join to proceed."
}

# ── Mode: join (run on worker) ────────────────────────────────────────────────
join_agent() {
  if [[ -z "$SERVER_IP" ]]; then
    error "--server is required for --join mode"
    exit 1
  fi
  # sudo resets the environment, so K3S_TOKEN only arrives when it is passed
  # through (sudo --preserve-env=K3S_TOKEN / sudo -E). Otherwise ask for it.
  if [[ -z "$NODE_TOKEN" && -t 0 ]]; then
    read -rsp "k3s join token (input hidden): " NODE_TOKEN
    echo ""
  fi
  if [[ -z "$NODE_TOKEN" ]]; then
    error "No token: export K3S_TOKEN and run sudo --preserve-env=K3S_TOKEN ..., or run interactively to be prompted"
    exit 1
  fi

  step "Running pre-join checks..."
  run_checks

  step "Installing k3s agent..."
  # Pass the installer's settings as environment assignments on the `sh`
  # command (not via `env NAME=value`): bash puts them straight into the
  # child's environment, so the token never shows up in any process's argv.
  # Flags go in an ARRAY, not one eval'd string: a label containing spaces or
  # shell characters would otherwise be re-parsed (and could even run commands).
  local k3s_url
  k3s_url="https://$(url_host "$SERVER_IP"):6443"

  local -a agent_args=()
  if [[ -n "$NODE_LABEL" ]]; then
    agent_args+=(--node-label "${NODE_LABEL}")
  fi
  if [[ -n "$NODE_NAME" ]]; then
    agent_args+=(--node-name "${NODE_NAME}")
  fi

  # On an SELinux host, ask k3s to use the k3s-selinux policy (k3s-uninstall.sh
  # deletes /etc/rancher/k3s, so do not rely on an earlier config.yaml).
  if command -v getenforce >/dev/null 2>&1 && [[ "$(getenforce)" != Disabled ]]; then
    agent_args+=(--selinux)
  fi

  # An empty INSTALL_K3S_VERSION means "latest stable" to the installer.
  curl -sfL https://get.k3s.io | \
    K3S_URL="$k3s_url" K3S_TOKEN="$NODE_TOKEN" INSTALL_K3S_VERSION="$K3S_VERSION" \
    sh -s - agent "${agent_args[@]}"

  step "Waiting for the k3s-agent service to become active (up to 60s)..."
  local active=false
  for _ in $(seq 1 12); do
    if systemctl is-active --quiet k3s-agent; then
      active=true
      break
    fi
    sleep 5
    echo -n "."
  done
  echo ""

  if [[ "$active" != "true" ]]; then
    error "k3s-agent did not become active within 60s."
    error "Check the logs: sudo journalctl -u k3s-agent -n 50"
    exit 1
  fi

  info "k3s-agent service is active ✓"
  info "Agent joined successfully!"
  info ""
  info "Verify on the server with:"
  info "  kubectl get nodes -o wide"
  info ""
  info "View agent logs with:"
  info "  sudo journalctl -u k3s-agent -f"
}

# ── Dispatch ──────────────────────────────────────────────────────────────────
case "$MODE" in
  generate) generate_join_command ;;
  check)    run_checks ;;
  join)     join_agent ;;
  *)        usage; exit 1 ;;
esac

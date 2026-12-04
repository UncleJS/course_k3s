#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#
# uninstall.sh — remove k3s (server or agent) from this host
# Module 02 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/
#
# Prefers the official k3s-uninstall.sh / k3s-agent-uninstall.sh scripts
# (they also run k3s-killall.sh, which unmounts pod volumes and flushes the
# KUBE-*/CNI-*/flannel iptables rules). Falls back to a manual cleanup.

set -euo pipefail

FORCE=false
MODE="auto"

# Matches ONLY the exact KUBECONFIG lines the course tells users to add to
# their shell profile, optionally quoted:
#   export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
#   export KUBECONFIG=~/.kube/config
#   export KUBECONFIG=$HOME/.kube/config   (also ${HOME})
# Any other value (e.g. ~/.kube/prod-cluster.yaml) is left alone.
KUBECONFIG_EXPORT_RE='^[[:space:]]*export[[:space:]]+KUBECONFIG=(["'"'"']?)(/etc/rancher/k3s/k3s\.yaml|~/\.kube/config|\$HOME/\.kube/config|\$\{HOME\}/\.kube/config)\1[[:space:]]*$'

usage() {
  cat <<'EOF'
Usage: uninstall.sh [--force] [--mode auto|server|agent|manual]

Options:
  --force                Skip confirmation prompt
  --mode <mode>          Cleanup mode (default: auto)
  -h, --help             Show this help

Modes:
  auto                   Detect server/agent uninstall script, else manual cleanup
  server                 Run k3s-uninstall.sh (fallback to manual on failure)
  agent                  Run k3s-agent-uninstall.sh (fallback to manual on failure)
  manual                 Run manual cleanup only
EOF
}

log() {
  printf '[INFO] %s\n' "$*"
}

warn() {
  printf '[WARN] %s\n' "$*"
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    die "Run as root: sudo ./uninstall.sh"
  fi
}

remove_symlink_if_points_to_k3s() {
  local path="$1"
  if [[ -L "$path" ]]; then
    local target
    target="$(readlink -f "$path" 2>/dev/null || true)"
    if [[ "$target" == "/usr/local/bin/k3s" ]]; then
      rm -f "$path"
      log "Removed symlink: $path"
    else
      warn "Skipped $path (not linked to /usr/local/bin/k3s)"
    fi
  fi
}

run_manual_cleanup() {
  log "Running manual cleanup"

  systemctl stop k3s k3s-agent 2>/dev/null || true
  systemctl disable k3s k3s-agent 2>/dev/null || true

  rm -f /etc/systemd/system/k3s.service
  rm -f /etc/systemd/system/k3s-agent.service
  rm -f /etc/systemd/system/multi-user.target.wants/k3s.service
  rm -f /etc/systemd/system/multi-user.target.wants/k3s-agent.service
  systemctl daemon-reload || true

  if [[ -x /usr/local/bin/k3s-killall.sh ]]; then
    /usr/local/bin/k3s-killall.sh || warn "k3s-killall.sh reported warnings"
  fi

  remove_symlink_if_points_to_k3s /usr/local/bin/kubectl
  remove_symlink_if_points_to_k3s /usr/local/bin/crictl
  remove_symlink_if_points_to_k3s /usr/local/bin/ctr

  rm -f /usr/local/bin/k3s
  rm -f /usr/local/bin/k3s-killall.sh
  rm -f /usr/local/bin/k3s-uninstall.sh
  rm -f /usr/local/bin/k3s-agent-uninstall.sh

  rm -rf /etc/rancher/k3s
  rm -rf /var/lib/rancher/k3s
  rm -rf /run/k3s /run/flannel

  # kubelet and CNI state. Never rm -rf a directory that still has pod volumes
  # mounted below it: that would delete the *contents* of those volumes.
  # k3s-killall.sh (above) normally unmounts them; double-check here.
  local dir
  for dir in /var/lib/kubelet /var/lib/cni; do
    if [[ -d "$dir" ]]; then
      if grep -q " ${dir}/" /proc/mounts; then
        warn "Skipped $dir: filesystems are still mounted below it (reboot, then remove it)"
      else
        rm -rf "$dir"
        log "Removed $dir"
      fi
    fi
  done

  for iface in cni0 flannel.1 flannel-v6.1 kube-ipvs0 flannel-wg flannel-wg-v6; do
    if ip link show "$iface" >/dev/null 2>&1; then
      ip link delete "$iface" || warn "Failed to remove interface: $iface"
    fi
  done

  # iptables: k3s-killall.sh flushes the rules k3s created. If it was missing,
  # leftover KUBE-*/CNI-*/flannel rules can be removed manually with:
  warn "If k3s-killall.sh was not available, clean leftover iptables rules with:"
  warn "  iptables-save | grep -v KUBE- | grep -v CNI- | grep -iv flannel | iptables-restore"
  warn "  ip6tables-save | grep -v KUBE- | grep -v CNI- | grep -iv flannel | ip6tables-restore"
  warn "(or simply reboot the host)"
}

# Resolve the real invoking user's home directory.
# When run via sudo the script's EUID is 0, so ~ and $HOME point to /root.
# SUDO_USER contains the original unprivileged username when available.
resolve_real_user_home() {
  local real_user="${SUDO_USER:-}"
  if [[ -z "$real_user" || "$real_user" == "root" ]]; then
    # Running directly as root or SUDO_USER not set — nothing to clean.
    printf ''
    return
  fi
  # Use getent for reliable home lookup across non-standard configurations.
  getent passwd "$real_user" | cut -d: -f6
}

cleanup_user_files() {
  local user_home
  user_home="$(resolve_real_user_home)"

  if [[ -z "$user_home" ]]; then
    log "Skipping user-file cleanup: not invoked via sudo or running directly as root"
    return
  fi

  log "Cleaning up user files for home: $user_home"

  # ~/.kube/config may hold contexts for OTHER clusters too, so never delete it
  # blindly. Only touch it if it points at the local k3s API server, and always
  # keep a timestamped backup first.
  local kubeconfig="${user_home}/.kube/config"
  if [[ -f "$kubeconfig" ]] && kubeconfig_is_local_k3s "$kubeconfig"; then
    local stamp backup_file contexts
    stamp="$(date '+%Y-%m-%d_%H%M%S')"
    backup_file="${kubeconfig}.pre-k3s-uninstall.${stamp}"
    cp -p "$kubeconfig" "$backup_file"
    log "Backed up ${kubeconfig} to ${backup_file}"

    # Count contexts (kubectl writes one '- context:' entry per context).
    contexts="$(grep -c '^- context:' "$kubeconfig" || true)"
    if [[ "${contexts:-0}" -le 1 ]]; then
      rm -f "$kubeconfig"
      log "Removed ${kubeconfig} (it only contained the k3s context)"
    else
      warn "${kubeconfig} has ${contexts} contexts — kept it. Remove the k3s entry yourself, e.g.:"
      warn "  kubectl config delete-context default"
      warn "  kubectl config delete-cluster default"
      warn "  kubectl config delete-user default"
    fi
  fi

  # Remove any pre-flight kubeconfig backups created by this lesson
  local backup
  for backup in "${user_home}"/.kube/config.backup.*; do
    if [[ -f "$backup" ]]; then
      rm -f "$backup"
      log "Removed backup: $backup"
    fi
  done

  # Remove KUBECONFIG export lines from shell profiles
  local profile
  for profile in \
    "${user_home}/.bashrc" \
    "${user_home}/.bash_profile" \
    "${user_home}/.profile"; do
    # Only log "Removed" when a matching line actually existed.
    if [[ -f "$profile" ]] && grep -Eq "$KUBECONFIG_EXPORT_RE" "$profile"; then
      # Keep a timestamped copy (UTC) before editing, ownership and mode intact.
      local profile_backup
      profile_backup="${profile}.k3s-uninstall.$(date -u '+%Y-%m-%d_%H:%M:%S').bak"
      cp -p "$profile" "$profile_backup"
      sed -E -i "\#${KUBECONFIG_EXPORT_RE}#d" "$profile"
      log "Removed k3s KUBECONFIG export from $profile (backup: $profile_backup)"
    fi
  done
}

# True if the kubeconfig talks to a k3s API server on this host.
kubeconfig_is_local_k3s() {
  grep -Eq 'server: https://(127\.0\.0\.1|localhost|\[::1\]):6443' "$1"
}

detect_mode() {
  if [[ "$MODE" != "auto" ]]; then
    return
  fi

  if [[ -x /usr/local/bin/k3s-uninstall.sh ]]; then
    MODE="server"
    return
  fi

  if [[ -x /usr/local/bin/k3s-agent-uninstall.sh ]]; then
    MODE="agent"
    return
  fi

  MODE="manual"
}

confirm() {
  if [[ "$FORCE" == "true" ]]; then
    return
  fi

  printf 'This will uninstall k3s and remove local cluster data from this host. Type YES to continue: '
  local answer
  read -r answer
  if [[ "$answer" != "YES" ]]; then
    die "Aborted"
  fi
}

run_selected_mode() {
  case "$MODE" in
    server)
      if [[ -x /usr/local/bin/k3s-uninstall.sh ]]; then
        log "Running /usr/local/bin/k3s-uninstall.sh"
        /usr/local/bin/k3s-uninstall.sh || {
          warn "Server uninstall script failed, falling back to manual cleanup"
          run_manual_cleanup
        }
      else
        warn "Server uninstall script not found, running manual cleanup"
        run_manual_cleanup
      fi
      cleanup_user_files
      ;;
    agent)
      if [[ -x /usr/local/bin/k3s-agent-uninstall.sh ]]; then
        log "Running /usr/local/bin/k3s-agent-uninstall.sh"
        /usr/local/bin/k3s-agent-uninstall.sh || {
          warn "Agent uninstall script failed, falling back to manual cleanup"
          run_manual_cleanup
        }
      else
        warn "Agent uninstall script not found, running manual cleanup"
        run_manual_cleanup
      fi
      cleanup_user_files
      ;;
    manual)
      run_manual_cleanup
      cleanup_user_files
      ;;
    *)
      die "Invalid mode: $MODE"
      ;;
  esac
}

post_uninstall_audit() {
  log "Running post-uninstall audit"

  local leftovers=0
  local path

  for path in \
    /etc/rancher/k3s \
    /var/lib/rancher/k3s \
    /run/k3s \
    /var/lib/kubelet \
    /var/lib/cni \
    /etc/systemd/system/k3s.service \
    /etc/systemd/system/k3s-agent.service \
    /usr/local/bin/k3s \
    /usr/local/bin/k3s-killall.sh \
    /usr/local/bin/k3s-uninstall.sh \
    /usr/local/bin/k3s-agent-uninstall.sh; do
    if [[ -e "$path" ]]; then
      warn "Leftover path: $path"
      leftovers=$((leftovers + 1))
    fi
  done

  if pgrep -fa 'k3s|containerd.*k3s' >/dev/null 2>&1; then
    warn "Detected running k3s-related processes"
    pgrep -fa 'k3s|containerd.*k3s' || true
    leftovers=$((leftovers + 1))
  fi

  if ip link show cni0 >/dev/null 2>&1; then
    warn "Leftover interface: cni0"
    leftovers=$((leftovers + 1))
  fi

  if ip link show flannel.1 >/dev/null 2>&1; then
    warn "Leftover interface: flannel.1"
    leftovers=$((leftovers + 1))
  fi

  # Check invoking user's local files
  local user_home
  user_home="$(resolve_real_user_home)"
  if [[ -n "$user_home" ]]; then
    if [[ -f "${user_home}/.kube/config" ]] && kubeconfig_is_local_k3s "${user_home}/.kube/config"; then
      warn "User kubeconfig still points at the local k3s API: ${user_home}/.kube/config"
      leftovers=$((leftovers + 1))
    fi
    if ls "${user_home}"/.kube/config.backup.* >/dev/null 2>&1; then
      warn "Leftover kubeconfig backups in ${user_home}/.kube/"
      leftovers=$((leftovers + 1))
    fi
    local profile
    for profile in \
      "${user_home}/.bashrc" \
      "${user_home}/.bash_profile" \
      "${user_home}/.profile"; do
      if grep -Eq "$KUBECONFIG_EXPORT_RE" "$profile" 2>/dev/null; then
        warn "k3s KUBECONFIG export still present in $profile"
        leftovers=$((leftovers + 1))
      fi
    done
  fi

  if [[ "$leftovers" -eq 0 ]]; then
    log "Audit passed: no common k3s artifacts detected"
  else
    warn "Audit found ${leftovers} issue(s). Review warnings above."
  fi
}

parse_args() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --force)
        FORCE=true
        shift
        ;;
      --mode)
        [[ "$#" -ge 2 ]] || die "--mode requires a value"
        MODE="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1"
        ;;
    esac
  done

  case "$MODE" in
    auto|server|agent|manual) ;;
    *) die "Invalid --mode value: $MODE" ;;
  esac
}

main() {
  parse_args "$@"
  require_root
  detect_mode

  log "Selected mode: $MODE"
  confirm
  run_selected_mode
  post_uninstall_audit
}

main "$@"

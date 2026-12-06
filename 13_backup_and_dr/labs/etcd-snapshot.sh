#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# =============================================================================
# etcd-snapshot.sh — k3s etcd snapshot management helper
# Module 13 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/
# =============================================================================
# Modes:
#   --snapshot               Take an on-demand snapshot
#   --list                   List available snapshots (k3s etcd-snapshot ls)
#   --delete <name>...       Delete one or more snapshots by name
#   --prune <n>              Keep only the <n> newest snapshots
#   --restore --revision <n> Restore from a snapshot (file name or full path)
#   --schedule               Show how to configure scheduled snapshots
#
# Optional extra copy to S3 (requires 'aws' CLI and env vars):
#   AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, S3_BUCKET, S3_ENDPOINT
#
# Usage:
#   sudo ./etcd-snapshot.sh --snapshot
#   sudo ./etcd-snapshot.sh --list
#   sudo ./etcd-snapshot.sh --restore --revision etcd-snapshot-2026-03-01-060000-server1-1772344800
#   ./etcd-snapshot.sh --schedule
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# Color helpers
# $'...' (ANSI-C quoting) stores the real ESC character, so the colors work
# with plain `cat`/heredocs as well as with `echo -e`.
# ---------------------------------------------------------------------------
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'
CYAN=$'\033[0;36m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

info()    { echo -e "${BLUE}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[OK]${RESET}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
error()   { echo -e "${RED}[ERROR]${RESET} $*" >&2; }
header()  { echo -e "\n${BOLD}${CYAN}==> $*${RESET}"; }
divider() { echo -e "${CYAN}$(printf '%.0s─' {1..72})${RESET}"; }

# ---------------------------------------------------------------------------
# Configuration — override via environment variables
# ---------------------------------------------------------------------------
K3S_BIN="${K3S_BIN:-/usr/local/bin/k3s}"
K3S_DATA_DIR="${K3S_DATA_DIR:-/var/lib/rancher/k3s}"
SNAPSHOT_DIR="${SNAPSHOT_DIR:-${K3S_DATA_DIR}/server/db/snapshots}"
SNAPSHOT_PREFIX="${SNAPSHOT_PREFIX:-etcd-snapshot}"
TIMESTAMP=$(date +%Y-%m-%d-%H%M%S)
# k3s appends "-<node-name>-<unix-timestamp>" to this name when saving.
SNAPSHOT_NAME="${SNAPSHOT_PREFIX}-${TIMESTAMP}"

# S3 settings (optional) — used by this script's own `aws s3 cp` copy.
# The aws CLI wants a full URL here (with scheme), e.g. for a SeaweedFS S3
# gateway: http://seaweedfs-s3.internal:8333
S3_BUCKET="${S3_BUCKET:-}"
S3_REGION="${S3_REGION:-us-east-1}"
S3_ENDPOINT="${S3_ENDPOINT:-}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-}"

# Temporary files to remove on exit (e.g. a snapshot downloaded from S3).
TMP_DIR=""
cleanup() {
    if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
        rm -rf -- "${TMP_DIR}"
    fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Utility functions
# ---------------------------------------------------------------------------

require_root() {
    if [[ $EUID -ne 0 ]]; then
        error "This operation must be run as root (or with sudo)."
        exit 1
    fi
}

require_k3s() {
    if [[ ! -x "${K3S_BIN}" ]]; then
        error "k3s binary not found at ${K3S_BIN}. Set K3S_BIN env var if installed elsewhere."
        exit 1
    fi
}

require_embedded_etcd() {
    # The datastore type is visible on disk: embedded etcd keeps its data in
    # server/db/etcd, the default single-server SQLite in server/db/state.db.
    # (Checking the process command line misses servers configured through
    # /etc/rancher/k3s/config.yaml, or joined with --server.)
    if [[ -d "${K3S_DATA_DIR}/server/db/etcd" ]]; then
        return 0
    fi
    error "No embedded etcd found at ${K3S_DATA_DIR}/server/db/etcd."
    if [[ -f "${K3S_DATA_DIR}/server/db/state.db" ]]; then
        error "This server uses SQLite (state.db): 'k3s etcd-snapshot' does not apply."
        error "See the SQLite backup section of the lesson instead."
    else
        error "With an external datastore (MySQL/MariaDB/PostgreSQL), back up that database instead."
    fi
    exit 1
}

aws_available() {
    command -v aws &>/dev/null
}

s3_configured() {
    [[ -n "${S3_BUCKET}" && -n "${AWS_ACCESS_KEY_ID}" && -n "${AWS_SECRET_ACCESS_KEY}" ]]
}

# Fills the global array AWS_EXTRA_ARGS with --endpoint-url when needed.
AWS_EXTRA_ARGS=()
set_aws_extra_args() {
    AWS_EXTRA_ARGS=()
    if [[ -n "${S3_ENDPOINT}" ]]; then
        AWS_EXTRA_ARGS+=(--endpoint-url "${S3_ENDPOINT}")
    fi
}

upload_to_s3() {
    local snapshot_path="$1"
    local snapshot_file
    snapshot_file=$(basename "${snapshot_path}")

    if ! aws_available; then
        warn "aws CLI not found — skipping S3 upload."
        warn "Install the AWS CLI and set S3_BUCKET, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY"
        warn "to enable automatic S3 upload."
        return 0
    fi

    if ! s3_configured; then
        warn "S3 environment variables not fully set — skipping S3 upload."
        warn "Required: S3_BUCKET, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY"
        return 0
    fi

    header "Uploading snapshot to S3"
    info "Bucket  : s3://${S3_BUCKET}"
    info "Object  : snapshots/${snapshot_file}"
    if [[ -n "${S3_ENDPOINT}" ]]; then
        info "Endpoint: ${S3_ENDPOINT}"
    fi

    set_aws_extra_args
    AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID}" \
    AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY}" \
    aws s3 cp "${snapshot_path}" \
        "s3://${S3_BUCKET}/snapshots/${snapshot_file}" \
        --region "${S3_REGION}" \
        "${AWS_EXTRA_ARGS[@]}"

    success "Snapshot uploaded to S3 successfully."
}

# Resolve a snapshot given as a full path, a file name in SNAPSHOT_DIR, or a
# name prefix (newest match wins). Prints the absolute path, or nothing.
resolve_local_snapshot() {
    local revision="$1"
    if [[ -f "${revision}" ]]; then
        readlink -f -- "${revision}"
    elif [[ -f "${SNAPSHOT_DIR}/${revision}" ]]; then
        printf '%s\n' "${SNAPSHOT_DIR}/${revision}"
    else
        # shellcheck disable=SC2012  # names are k3s-generated, no newlines
        ls -t -- "${SNAPSHOT_DIR}/${revision}"-* 2>/dev/null | head -n1 || true
    fi
}

# ---------------------------------------------------------------------------
# Mode: --snapshot
# ---------------------------------------------------------------------------
cmd_snapshot() {
    require_root
    require_k3s
    require_embedded_etcd

    header "Creating on-demand etcd snapshot"
    info "Snapshot name : ${SNAPSHOT_NAME} (k3s appends -<node>-<unix-ts>)"
    info "Directory     : ${SNAPSHOT_DIR}"

    # Take the snapshot. --dir keeps the CLI and this script in agreement on
    # where the file lands. If S3 is configured in config.yaml (etcd-s3: true),
    # k3s also uploads it there itself.
    "${K3S_BIN}" etcd-snapshot save --dir "${SNAPSHOT_DIR}" --name "${SNAPSHOT_NAME}"

    # `--name X` produces a file called X-<node-name>-<unix-timestamp>
    # (plus .zip with --snapshot-compress), so look it up by prefix.
    local snapshot_file
    snapshot_file=$(resolve_local_snapshot "${SNAPSHOT_NAME}")

    if [[ -z "${snapshot_file}" ]]; then
        error "Snapshot file ${SNAPSHOT_NAME}-* not found in ${SNAPSHOT_DIR} after save command."
        exit 1
    fi

    # Verify
    local snapshot_size
    snapshot_size=$(du -sh "${snapshot_file}" | awk '{print $1}')
    success "Snapshot created: ${snapshot_file} (${snapshot_size})"

    # Show metadata if available (k3s keeps it in a .metadata sub-directory)
    local meta_file
    meta_file="${SNAPSHOT_DIR}/.metadata/$(basename "${snapshot_file}")"
    if [[ -f "${meta_file}" ]]; then
        info "Metadata:"
        if command -v jq &>/dev/null; then
            jq . "${meta_file}" | sed 's/^/  /'
        else
            sed 's/^/  /' "${meta_file}"
        fi
    fi

    # Optional extra copy with the aws CLI
    upload_to_s3 "${snapshot_file}"

    divider
    success "Snapshot operation complete."
    info "Full path (use it with --cluster-reset-restore-path):"
    echo -e "  ${YELLOW}${snapshot_file}${RESET}"
    info "To restore this snapshot later, run:"
    echo -e "  ${YELLOW}sudo $0 --restore --revision $(basename "${snapshot_file}")${RESET}"
}

# ---------------------------------------------------------------------------
# Mode: --list
# ---------------------------------------------------------------------------
cmd_list() {
    require_root
    require_k3s

    header "Listing etcd snapshots"

    # `k3s etcd-snapshot ls` (alias: list) shows local snapshots and, when
    # etcd-s3 is configured in config.yaml, the S3 ones too.
    info "Snapshots known to k3s:"
    "${K3S_BIN}" etcd-snapshot ls --dir "${SNAPSHOT_DIR}" 2>/dev/null || {
        warn "k3s etcd-snapshot ls failed — showing the directory instead."
        ls -lh "${SNAPSHOT_DIR}" 2>/dev/null || true
    }

    # Copies made by this script's own aws upload (optional)
    if aws_available && s3_configured; then
        echo ""
        info "S3 copies (s3://${S3_BUCKET}/snapshots/):"
        set_aws_extra_args
        if ! AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID}" \
             AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY}" \
             aws s3 ls "s3://${S3_BUCKET}/snapshots/" \
                 --region "${S3_REGION}" \
                 "${AWS_EXTRA_ARGS[@]}" 2>/dev/null; then
            warn "No S3 snapshots found or S3 is unreachable."
        fi
    fi
}

# ---------------------------------------------------------------------------
# Mode: --delete <name>...  /  --prune <n>
# ---------------------------------------------------------------------------
cmd_delete() {
    require_root
    require_k3s
    if [[ $# -eq 0 ]]; then
        error "--delete needs at least one snapshot name (see --list)."
        exit 1
    fi
    header "Deleting snapshot(s): $*"
    # Names are positional arguments: k3s etcd-snapshot delete <name> [<name>...]
    "${K3S_BIN}" etcd-snapshot delete --dir "${SNAPSHOT_DIR}" "$@"
    success "Deleted."
}

cmd_prune() {
    local keep="$1"
    require_root
    require_k3s
    if ! [[ "${keep}" =~ ^[0-9]+$ ]] || [[ "${keep}" -lt 1 ]]; then
        error "--prune needs a positive number of snapshots to keep."
        exit 1
    fi
    header "Pruning snapshots — keeping the ${keep} newest"
    # Prune only touches snapshots whose name starts with --name (default
    # "etcd-snapshot"), so on-demand snapshots with this prefix are included.
    "${K3S_BIN}" etcd-snapshot prune --dir "${SNAPSHOT_DIR}" \
        --name "${SNAPSHOT_PREFIX}" --snapshot-retention "${keep}"
    success "Prune complete."
}

# ---------------------------------------------------------------------------
# Mode: --restore --revision <name>
# ---------------------------------------------------------------------------
cmd_restore() {
    local revision="$1"

    require_root
    require_k3s

    if [[ -z "${revision}" ]]; then
        error "--restore requires --revision <snapshot-file-name or path>"
        echo "  Example: sudo $0 --restore --revision etcd-snapshot-2026-03-01-060000-server1-1772344800"
        exit 1
    fi

    header "etcd Snapshot Restore"

    echo -e "${RED}${BOLD}"
    echo "  ██╗    ██╗ █████╗ ██████╗ ███╗   ██╗██╗███╗   ██╗ ██████╗"
    echo "  ██║    ██║██╔══██╗██╔══██╗████╗  ██║██║████╗  ██║██╔════╝"
    echo "  ██║ █╗ ██║███████║██████╔╝██╔██╗ ██║██║██╔██╗ ██║██║  ███╗"
    echo "  ██║███╗██║██╔══██║██╔══██╗██║╚██╗██║██║██║╚██╗██║██║   ██║"
    echo "  ╚███╔███╔╝██║  ██║██║  ██║██║ ╚████║██║██║ ╚████║╚██████╔╝"
    echo "   ╚══╝╚══╝ ╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═══╝╚═╝╚═╝  ╚═══╝ ╚═════╝"
    echo -e "${RESET}"

    warn "THIS IS A DESTRUCTIVE OPERATION."
    warn "Restoring from snapshot will REPLACE ALL CURRENT CLUSTER STATE."
    warn "All changes made after the snapshot was taken will be PERMANENTLY LOST."
    echo ""
    warn "Snapshot to restore: ${revision}"
    echo ""

    # Confirmation prompt
    echo -ne "${YELLOW}Type 'yes-i-am-sure' to proceed: ${RESET}"
    read -r confirmation
    if [[ "${confirmation}" != "yes-i-am-sure" ]]; then
        info "Restore aborted by user."
        exit 0
    fi

    # Locate snapshot file: full path, file name, or name prefix
    local snapshot_path
    snapshot_path=$(resolve_local_snapshot "${revision}")

    # If not found locally and S3 is configured, download into a private temp
    # dir. The EXIT trap removes it again, whether the restore succeeds or not.
    if [[ -z "${snapshot_path}" ]] && aws_available && s3_configured; then
        header "Downloading snapshot from S3"
        TMP_DIR=$(mktemp -d)
        local download_path
        download_path="${TMP_DIR}/$(basename "${revision}")"
        set_aws_extra_args

        AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID}" \
        AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY}" \
        aws s3 cp \
            "s3://${S3_BUCKET}/snapshots/$(basename "${revision}")" \
            "${download_path}" \
            --region "${S3_REGION}" \
            "${AWS_EXTRA_ARGS[@]}"

        snapshot_path="${download_path}"
        success "Downloaded to ${snapshot_path} (removed automatically on exit)"
    fi

    if [[ -z "${snapshot_path}" ]]; then
        error "Snapshot '${revision}' not found locally or on S3."
        error "Local paths checked: ${revision}, ${SNAPSHOT_DIR}/${revision}[-*]"
        error "Tip: k3s etcd-snapshot ls (or k3s server --etcd-s3 ... --cluster-reset-restore-path=<name> restores straight from S3)"
        exit 1
    fi

    info "Using snapshot: ${snapshot_path}"

    # Step 1: Stop k3s
    header "Step 1 — Stopping k3s service"
    warn "Stopping k3s on THIS node. You must stop k3s on ALL other server nodes manually."
    echo -ne "${YELLOW}Press ENTER to stop k3s on this node (or Ctrl+C to abort): ${RESET}"
    read -r _
    systemctl stop k3s
    success "k3s stopped."

    # Confirm other nodes stopped
    echo ""
    warn "IMPORTANT: Ensure k3s is stopped on ALL other server nodes before continuing:"
    warn "  sudo systemctl stop k3s   (run on each server node)"
    echo -ne "${YELLOW}Confirm ALL server nodes are stopped [yes/no]: ${RESET}"
    read -r all_stopped
    if [[ "${all_stopped}" != "yes" ]]; then
        warn "Please stop all server nodes first, then re-run this script."
        info "Restarting k3s on this node..."
        systemctl start k3s
        exit 1
    fi

    # Step 2: Run cluster reset
    header "Step 2 — Running cluster reset with snapshot restore"
    info "This will reset etcd and restore state from: ${snapshot_path}"
    info "The command will exit after completion — this is expected."

    local reset_log
    reset_log="/var/log/k3s-restore-$(date +%Y-%m-%d_%H%M%S).log"
    # Run the reset inside `if !`: with `set -e` and `pipefail`, a failing
    # pipeline on its own line would end the script before we could print a
    # helpful message. pipefail makes the pipeline fail if k3s (not just tee)
    # fails. k3s exits 0 after a successful cluster reset — that is expected.
    if ! "${K3S_BIN}" server \
            --cluster-reset \
            --cluster-reset-restore-path="${snapshot_path}" \
            2>&1 | tee "${reset_log}"; then
        error "cluster-reset FAILED. See ${reset_log}."
        error "Refusing to start k3s on a half-reset datastore."
        error "Fix the snapshot path/credentials and re-run; do NOT 'systemctl start k3s' manually yet."
        exit 1
    fi
    success "cluster-reset completed (log: ${reset_log})."

    # Step 3: Restart k3s (only reached when the reset succeeded)
    header "Step 3 — Restarting k3s on this node"
    systemctl start k3s

    info "Waiting for k3s to become ready (up to 120s)..."
    local timeout=120
    local elapsed=0
    while ! "${K3S_BIN}" kubectl get nodes &>/dev/null; do
        sleep 5
        elapsed=$((elapsed + 5))
        if [[ ${elapsed} -ge ${timeout} ]]; then
            error "k3s did not become ready within ${timeout}s."
            error "Check: sudo journalctl -u k3s -n 100"
            exit 1
        fi
        echo -n "."
    done
    echo ""
    success "k3s is ready."
    "${K3S_BIN}" kubectl get nodes

    divider
    success "Snapshot restore on this node is complete."
    echo ""
    warn "NEXT STEPS (for HA clusters):"
    warn "  On each additional server node (ONE AT A TIME):"
    warn "    sudo rm -rf /var/lib/rancher/k3s/server/db/"
    warn "    sudo systemctl start k3s"
    warn "  Then restart all agent nodes:"
    warn "    sudo systemctl restart k3s-agent"
    echo ""
    warn "  After all nodes are up, run the verification checklist:"
    warn "    kubectl get nodes"
    warn "    kubectl get pods -A | grep -v Running"
}

# ---------------------------------------------------------------------------
# Mode: --schedule
# ---------------------------------------------------------------------------
cmd_schedule() {
    header "Configuring Scheduled Snapshots"

    echo -e "${BOLD}Option 1 — k3s config file (recommended):${RESET}"
    cat <<'YAML'

  # /etc/rancher/k3s/config.yaml
  etcd-snapshot-schedule-cron: "0 */6 * * *"   # every 6 hours
  etcd-snapshot-retention: 5                    # keep the 5 most recent
  etcd-snapshot-dir: /var/lib/rancher/k3s/server/db/snapshots

  # Optional — k3s uploads every snapshot to S3 itself.
  # Example: a SeaweedFS S3 gateway inside your network (plain HTTP).
  etcd-s3: true
  etcd-s3-endpoint: seaweedfs-s3.internal:8333  # host[:port] — NO http:// scheme
  etcd-s3-insecure: true                        # plain HTTP (drop this for HTTPS)
  etcd-s3-bucket: k3s-etcd-backups
  etcd-s3-region: us-east-1
  etcd-s3-access-key: <access-key>
  etcd-s3-secret-key: <secret-key>
  # Self-signed HTTPS endpoint instead? Use etcd-s3-endpoint-ca: /path/ca.pem
  # (or, for labs only, etcd-s3-skip-ssl-verify: true).
  # AWS S3 itself: leave etcd-s3-endpoint at its default (s3.amazonaws.com).

  # Keeping keys out of config.yaml: put them in a Secret in kube-system and
  # point k3s at it (only read while the cluster is running):
  # etcd-s3-config-secret: k3s-etcd-s3-config

YAML

    echo -e "${BOLD}Option 2 — drop-in file (keeps snapshot settings separate):${RESET}"
    cat <<'YAML'

  # /etc/rancher/k3s/config.yaml.d/snapshots.yaml
  # k3s merges every *.yaml in config.yaml.d after config.yaml, using the
  # same keys — no systemd unit edits needed.
  etcd-snapshot-schedule-cron: "0 */6 * * *"
  etcd-snapshot-retention: 5

YAML

    echo -e "${BOLD}After editing, apply the configuration:${RESET}"
    cat <<'BASH'

  sudo systemctl restart k3s
  # Verify the scheduler is active:
  sudo journalctl -u k3s -f | grep -i snapshot

BASH

    echo -e "${BOLD}Verify scheduled snapshots are being created:${RESET}"
    cat <<'BASH'

  sudo /usr/local/bin/k3s etcd-snapshot ls
  # or watch the directory:
  watch ls -lh /var/lib/rancher/k3s/server/db/snapshots/

BASH
}

# ---------------------------------------------------------------------------
# Usage / help
# ---------------------------------------------------------------------------
usage() {
    # Color variables hold real ESC characters ($'...'), so a plain heredoc
    # renders them correctly.
    cat <<USAGE
${BOLD}etcd-snapshot.sh${RESET} — k3s etcd snapshot management

${BOLD}Usage:${RESET}
  sudo $0 --snapshot              Take an on-demand snapshot
  sudo $0 --list                  List available snapshots
  sudo $0 --delete <name>...      Delete snapshots by name
  sudo $0 --prune <n>             Keep only the <n> newest snapshots
  sudo $0 --restore \\
          --revision <name>       Restore from a snapshot (file name or path)
       $0 --schedule              Show scheduled snapshot configuration
       $0 -h | --help             Show this help

${BOLD}Environment variables:${RESET}
  SNAPSHOT_DIR       Local snapshot directory (default: /var/lib/rancher/k3s/server/db/snapshots)
  SNAPSHOT_PREFIX    Snapshot name prefix    (default: etcd-snapshot)
  S3_BUCKET          S3 bucket name          (optional — enables extra aws CLI copy)
  S3_REGION          S3 region               (default: us-east-1)
  S3_ENDPOINT        S3 endpoint URL         (optional — e.g. http://seaweedfs-s3.internal:8333)
  AWS_ACCESS_KEY_ID  S3 access key           (required if S3_BUCKET is set)
  AWS_SECRET_ACCESS_KEY  S3 secret key       (required if S3_BUCKET is set)

${BOLD}Examples:${RESET}
  # On-demand snapshot with S3 upload
  S3_BUCKET=k3s-etcd-backups \\
  S3_ENDPOINT=http://seaweedfs-s3.internal:8333 \\
  AWS_ACCESS_KEY_ID=<access-key> \\
  AWS_SECRET_ACCESS_KEY=<secret-key> \\
  sudo -E $0 --snapshot

  # List snapshots
  sudo $0 --list

  # Restore from a specific snapshot (name as shown by --list)
  sudo $0 --restore --revision etcd-snapshot-2026-03-01-060000-server1-1772344800

USAGE
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
MODE=""
REVISION=""
PRUNE_KEEP=""
DELETE_NAMES=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --snapshot)  MODE="snapshot" ;;
        --list)      MODE="list" ;;
        --restore)   MODE="restore" ;;
        --schedule)  MODE="schedule" ;;
        --revision)  REVISION="${2:?--revision needs a value}"; shift ;;
        --prune)     MODE="prune"; PRUNE_KEEP="${2:?--prune needs a number}"; shift ;;
        --delete)
            MODE="delete"
            # Collect every following argument that is not an option.
            while [[ $# -gt 1 && "$2" != --* ]]; do
                DELETE_NAMES+=("$2")
                shift
            done
            ;;
        -h|--help)   usage; exit 0 ;;
        *)
            error "Unknown argument: $1"
            usage
            exit 1
            ;;
    esac
    shift
done

if [[ -z "${MODE}" ]]; then
    usage
    exit 1
fi

# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------
case "${MODE}" in
    snapshot)  cmd_snapshot ;;
    list)      cmd_list ;;
    delete)    cmd_delete "${DELETE_NAMES[@]}" ;;
    prune)     cmd_prune "${PRUNE_KEEP}" ;;
    restore)   cmd_restore "${REVISION}" ;;
    schedule)  cmd_schedule ;;
esac

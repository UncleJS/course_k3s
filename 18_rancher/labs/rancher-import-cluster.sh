#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# =============================================================================
# rancher-import-cluster.sh
# Automates importing a downstream k3s cluster into Rancher Manager.
# Module 18 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/
#
# Usage:
#   export RANCHER_TOKEN='token-xxxx:yyyyyyyy'   # or omit and get prompted
#   ./rancher-import-cluster.sh \
#     --rancher-url https://rancher.example.com \
#     --cluster-name my-downstream-k3s \
#     --kubeconfig  /path/to/downstream-kubeconfig.yaml
#
#   Add --dry-run to print what would happen without changing anything.
#
# Why the token is NOT a command-line flag: arguments are visible to every
# local user via `ps` / /proc/<pid>/cmdline and land in shell history. The
# token is read from RANCHER_TOKEN (or a hidden prompt) and handed to curl
# on stdin, so it never appears on any command line.
#
# Requirements:
#   - curl, jq, kubectl
#   - Rancher API token with permission to create clusters
# =============================================================================

set -euo pipefail

# sudo's secure_path on RHEL/Fedora/Rocky omits /usr/local/bin, where k3s puts
# its kubectl symlink and get-helm installs helm. Add it so bare kubectl/helm
# resolve under sudo, and fall back to the kubectl built into k3s.
case ":${PATH}:" in
  *:/usr/local/bin:*) ;;
  *) PATH="${PATH}:/usr/local/bin"; export PATH ;;
esac
if ! command -v kubectl &>/dev/null && command -v k3s &>/dev/null; then
  kubectl() { k3s kubectl "$@"; }
fi

# --------------------------------------------------------------------------- #
# Colour helpers
# --------------------------------------------------------------------------- #
RED='\033[0;31m'
YEL='\033[0;33m'
GRN='\033[0;32m'
CYA='\033[0;36m'
NC='\033[0m'   # No Colour

info()    { echo -e "${CYA}[INFO]${NC}  $*"; }
success() { echo -e "${GRN}[OK]${NC}    $*"; }
warn()    { echo -e "${YEL}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
die()     { error "$*"; exit 1; }

# --------------------------------------------------------------------------- #
# Defaults
# --------------------------------------------------------------------------- #
RANCHER_URL=""
API_TOKEN="${RANCHER_TOKEN:-}"
CLUSTER_NAME=""
DOWNSTREAM_KUBECONFIG=""
DRY_RUN=false
INSECURE=false
POLL_TIMEOUT=300   # 5 minutes
POLL_INTERVAL=10   # seconds between status checks
CLUSTER_ID=""
MANIFEST_URL=""
MANIFEST_FILE=""

# The registration manifest contains credentials for the downstream agent.
# Keep it in a private temp dir and always delete it on exit.
TMP_DIR=""
cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf -- "$TMP_DIR"
  fi
}
trap cleanup EXIT

# --------------------------------------------------------------------------- #
# Argument parsing
# --------------------------------------------------------------------------- #
usage() {
  cat <<EOF
Usage: $0 [OPTIONS]

Required:
  --rancher-url   <url>        Rancher server URL  (e.g. https://rancher.example.com)
  --cluster-name  <name>       Name for the imported cluster in Rancher
  --kubeconfig    <path>       Path to the downstream cluster's kubeconfig file

Environment:
  RANCHER_TOKEN                Rancher API token (e.g. token-xxxx:yyyyyyyy).
                               If unset you are prompted for it (input hidden).

Optional:
  --insecure                   Skip TLS verification for Rancher API calls
                               (lab only: self-signed Rancher certificate)
  --dry-run                    Print what would happen without making changes
  --poll-timeout  <seconds>    Max seconds to wait for Active state (default: 300)
  -h, --help                   Show this help

Examples:
  # Standard import
  export RANCHER_TOKEN='token-xxxx:yyyyyyyy'
  $0 --rancher-url https://rancher.example.com \\
     --cluster-name my-k3s-edge \\
     --kubeconfig ~/.kube/edge-cluster.yaml

  # Dry-run — see what would happen without making any changes
  $0 --rancher-url https://rancher.example.com \\
     --cluster-name my-k3s-edge \\
     --kubeconfig ~/.kube/edge-cluster.yaml \\
     --dry-run
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rancher-url)   RANCHER_URL="${2:?'--rancher-url requires a value'}"; shift 2 ;;
    --api-token)     die "--api-token was removed: export RANCHER_TOKEN instead (or answer the prompt)." ;;
    --cluster-name)  CLUSTER_NAME="${2:?'--cluster-name requires a value'}"; shift 2 ;;
    --kubeconfig)    DOWNSTREAM_KUBECONFIG="${2:?'--kubeconfig requires a value'}"; shift 2 ;;
    --insecure)      INSECURE=true; shift ;;
    --dry-run)       DRY_RUN=true; shift ;;
    --poll-timeout)  POLL_TIMEOUT="${2:?'--poll-timeout requires a value'}"; shift 2 ;;
    --help|-h)       usage; exit 0 ;;
    *) die "Unknown argument: $1. Run $0 --help for usage." ;;
  esac
done

# Strip a trailing slash so "${RANCHER_URL}/v3" never becomes "//v3".
RANCHER_URL="${RANCHER_URL%/}"

# Ask for the token if it was not provided via the environment.
if [[ -z "$API_TOKEN" && -t 0 ]]; then
  read -rsp "Rancher API token (input hidden): " API_TOKEN
  echo ""
fi

# --------------------------------------------------------------------------- #
# Helper: curl options shared by every call
# --------------------------------------------------------------------------- #
CURL_TLS_ARGS=()
if [[ "$INSECURE" == "true" ]]; then
  CURL_TLS_ARGS+=(--insecure)
fi

# rancher_api METHOD PATH [JSON_BODY]
# The Authorization header is passed as a curl config on stdin (-K -), so the
# token is not visible in the process list.
rancher_api() {
  local method="$1"
  local path="$2"
  local body="${3:-}"
  local -a args=(
    -sS --fail-with-body
    "${CURL_TLS_ARGS[@]}"
    -X "$method"
    -H "Content-Type: application/json"
    -K -
  )
  if [[ -n "$body" ]]; then
    args+=(--data-binary "$body")
  fi
  curl "${args[@]}" "${RANCHER_URL}${path}" \
    <<<"header = \"Authorization: Bearer ${API_TOKEN}\""
}

# --------------------------------------------------------------------------- #
# Preflight checks
# --------------------------------------------------------------------------- #
preflight() {
  # NOTE: counters use errors=$((errors + 1)). Under `set -e`, ((errors++))
  # evaluates to 0 the first time, returns status 1 and kills the script.
  local errors=0

  echo ""
  info "=== Preflight Checks ==="

  # 1. Tools available
  local tool
  for tool in curl jq kubectl; do
    if command -v "$tool" &>/dev/null; then
      success "${tool}: found"
    else
      error "${tool} not found — install ${tool} before running this script"
      errors=$((errors + 1))
    fi
  done

  # 2. Required arguments present
  if [[ -z "$RANCHER_URL" ]]; then
    error "--rancher-url is required"
    errors=$((errors + 1))
  fi
  if [[ -z "$API_TOKEN" ]]; then
    error "RANCHER_TOKEN is not set (and no token was entered at the prompt)"
    errors=$((errors + 1))
  fi
  if [[ -z "$CLUSTER_NAME" ]]; then
    error "--cluster-name is required"
    errors=$((errors + 1))
  fi
  if [[ -z "$DOWNSTREAM_KUBECONFIG" ]]; then
    error "--kubeconfig is required"
    errors=$((errors + 1))
  fi

  # 3. Downstream kubeconfig exists
  if [[ -n "$DOWNSTREAM_KUBECONFIG" && ! -f "$DOWNSTREAM_KUBECONFIG" ]]; then
    error "Kubeconfig not found: $DOWNSTREAM_KUBECONFIG"
    errors=$((errors + 1))
  fi

  # 4. Downstream cluster is reachable
  if [[ -n "$DOWNSTREAM_KUBECONFIG" && -f "$DOWNSTREAM_KUBECONFIG" ]]; then
    if KUBECONFIG="$DOWNSTREAM_KUBECONFIG" kubectl get nodes --request-timeout=10s &>/dev/null; then
      local node_count
      node_count=$(KUBECONFIG="$DOWNSTREAM_KUBECONFIG" kubectl get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
      success "Downstream cluster: reachable — $node_count node(s)"
      # 4b. Refuse to import the management cluster into itself: applying the
      #     import manifest there rewrites Rancher's own cattle-system agent.
      if KUBECONFIG="$DOWNSTREAM_KUBECONFIG" kubectl -n cattle-system get deploy rancher \
          --request-timeout=10s &>/dev/null; then
        error "The --kubeconfig cluster runs Rancher itself (cattle-system/rancher): that is the management cluster, not a downstream cluster"
        errors=$((errors + 1))
      fi
    else
      error "Cannot reach downstream cluster using kubeconfig: $DOWNSTREAM_KUBECONFIG"
      errors=$((errors + 1))
    fi
  fi

  # 5. Rancher reachable: /ping answers "pong" without authentication.
  #    -k here only tests reachability; it sends no credentials.
  if [[ -n "$RANCHER_URL" ]]; then
    if [[ "$(curl -sk --connect-timeout 5 "${RANCHER_URL}/ping" 2>/dev/null || true)" == *pong* ]]; then
      success "Rancher URL: ${RANCHER_URL} (ping → pong)"
    else
      error "Rancher did not answer ${RANCHER_URL}/ping — check the URL, DNS and firewall"
      errors=$((errors + 1))
    fi
  fi

  # 6. Validate API token by calling /v3
  if [[ -n "$API_TOKEN" && -n "$RANCHER_URL" ]] && command -v jq &>/dev/null; then
    # rancher_api uses curl --fail-with-body, so a non-2xx status (401/403
    # for a bad token) makes curl exit non-zero. Rancher also answers errors
    # with a JSON body of {"type":"error",...}, so check the type explicitly.
    local api_response api_rc=0 api_type
    api_response=$(rancher_api GET "/v3" 2>/dev/null) || api_rc=$?
    api_type=$(jq -r '.type // empty' <<<"$api_response" 2>/dev/null || true)
    if [[ $api_rc -eq 0 && -n "$api_type" && "$api_type" != "error" ]]; then
      success "API token: valid (authenticated to Rancher v3 API)"
    else
      local api_detail
      api_detail=$(jq -r '[.status // empty, .code // empty, .message // empty] | map(tostring) | join(" ")' \
        <<<"$api_response" 2>/dev/null || true)
      error "API token check failed (curl exit ${api_rc}${api_detail:+, Rancher: ${api_detail}})"
      error "  Check the token, the URL, and (for self-signed certs) --insecure"
      errors=$((errors + 1))
    fi
  fi

  echo ""
  if [[ $errors -gt 0 ]]; then
    die "Preflight failed with $errors error(s). Fix the issues above and retry."
  fi
  success "All preflight checks passed."
  echo ""
}

# --------------------------------------------------------------------------- #
# Step 1: Create the cluster import record in Rancher
# --------------------------------------------------------------------------- #
create_cluster_record() {
  info "=== Step 1: Create cluster import record in Rancher ==="

  # A bare "cluster" object without a provisioning config = an imported cluster.
  local payload
  payload=$(
    jq -n --arg name "$CLUSTER_NAME" '{
      "type": "cluster",
      "name": $name,
      "labels": {},
      "annotations": {}
    }'
  )

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YEL}[DRY-RUN]${NC} POST ${RANCHER_URL}/v3/clusters"
    echo -e "${YEL}[DRY-RUN]${NC} Body: $payload"
    CLUSTER_ID="c-dryrun"
    return
  fi

  local response
  response=$(rancher_api POST "/v3/clusters" "$payload" || true)

  if ! jq -e '.id' <<<"$response" &>/dev/null; then
    error "Failed to create cluster record. Response:"
    jq . <<<"$response" 2>/dev/null || echo "$response"
    die "Cluster creation failed. Check your API token permissions (needs to create clusters)."
  fi

  CLUSTER_ID=$(jq -r '.id' <<<"$response")
  success "Cluster record created: id=${CLUSTER_ID}"
}

# --------------------------------------------------------------------------- #
# Step 2: Get the registration manifest URL
# --------------------------------------------------------------------------- #
get_manifest_url() {
  info "=== Step 2: Retrieve registration manifest URL ==="

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YEL}[DRY-RUN]${NC} GET ${RANCHER_URL}/v3/clusters/${CLUSTER_ID}/clusterregistrationtokens"
    MANIFEST_URL="${RANCHER_URL}/v3/import/<token>_${CLUSTER_ID}.yaml"
    return
  fi

  # Poll for the registration token (may take a few seconds to be created)
  local attempts=0
  local max_attempts=12
  MANIFEST_URL=""

  while [[ $attempts -lt $max_attempts ]]; do
    local token_response
    token_response=$(rancher_api GET "/v3/clusters/${CLUSTER_ID}/clusterregistrationtokens" || true)

    MANIFEST_URL=$(jq -r '.data[0].manifestUrl // empty' <<<"$token_response" 2>/dev/null || true)
    if [[ -n "$MANIFEST_URL" ]]; then
      success "Registration manifest URL received"
      return
    fi

    attempts=$((attempts + 1))
    info "Waiting for registration token... (attempt $attempts/$max_attempts)"
    sleep 5
  done

  die "Timed out waiting for registration manifest URL. Check Rancher logs: kubectl -n cattle-system logs -l app=rancher --tail=50"
}

# --------------------------------------------------------------------------- #
# Step 3: Download the manifest
# --------------------------------------------------------------------------- #
download_manifest() {
  info "=== Step 3: Download registration manifest ==="

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YEL}[DRY-RUN]${NC} curl -sSf -o <private-temp-dir>/rancher-import.yaml '${MANIFEST_URL}'"
    MANIFEST_FILE="<private-temp-dir>/rancher-import.yaml"
    return
  fi

  # umask 077 → the directory and file are readable by the current user only.
  TMP_DIR=$(umask 077 && mktemp -d)
  MANIFEST_FILE="${TMP_DIR}/rancher-import.yaml"

  # The manifest URL embeds its own registration token, so no API token is
  # sent here.
  curl -sSf "${CURL_TLS_ARGS[@]}" -o "$MANIFEST_FILE" "$MANIFEST_URL"

  local line_count
  line_count=$(wc -l < "$MANIFEST_FILE" | tr -d ' ')
  success "Manifest downloaded to a private temp file ($line_count lines; deleted on exit)"
}

# --------------------------------------------------------------------------- #
# Step 4: Apply the manifest to the downstream cluster
# --------------------------------------------------------------------------- #
apply_manifest() {
  info "=== Step 4: Apply manifest to downstream cluster ==="

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YEL}[DRY-RUN]${NC} KUBECONFIG=${DOWNSTREAM_KUBECONFIG} kubectl apply -f ${MANIFEST_FILE}"
    echo ""
    echo "The manifest would create:"
    echo "  - cattle-system namespace"
    echo "  - ServiceAccount: cattle"
    echo "  - ClusterRole + ClusterRoleBinding: cattle-admin"
    echo "  - Secret: cattle-credentials-<hash>"
    echo "  - Deployment: cattle-cluster-agent"
    return
  fi

  KUBECONFIG="$DOWNSTREAM_KUBECONFIG" kubectl apply -f "$MANIFEST_FILE"
  success "Manifest applied successfully."
}

# --------------------------------------------------------------------------- #
# Step 5: Poll until cluster reaches Active state
# --------------------------------------------------------------------------- #
wait_for_active() {
  info "=== Step 5: Waiting for cluster to reach Active state (timeout: ${POLL_TIMEOUT}s) ==="

  if [[ "$DRY_RUN" == "true" ]]; then
    echo -e "${YEL}[DRY-RUN]${NC} Polling GET ${RANCHER_URL}/v3/clusters/${CLUSTER_ID} for state=active"
    return
  fi

  local elapsed=0
  local state=""

  while [[ $elapsed -lt $POLL_TIMEOUT ]]; do
    local cluster_info
    cluster_info=$(rancher_api GET "/v3/clusters/${CLUSTER_ID}" || true)
    state=$(jq -r '.state // "unknown"' <<<"$cluster_info" 2>/dev/null || echo "unknown")

    case "$state" in
      active)
        success "Cluster reached Active state after ${elapsed}s."
        return 0
        ;;
      error)
        local message
        message=$(jq -r '.message // "no message"' <<<"$cluster_info")
        die "Cluster entered Error state: $message"
        ;;
      *)
        info "Current state: ${state} — elapsed: ${elapsed}s / ${POLL_TIMEOUT}s"
        ;;
    esac

    sleep "$POLL_INTERVAL"
    elapsed=$((elapsed + POLL_INTERVAL))
  done

  warn "Timed out after ${POLL_TIMEOUT}s waiting for Active state. Last state: ${state}"
  warn "Manual verification commands:"
  warn "  kubectl -n cattle-system get pods --kubeconfig=${DOWNSTREAM_KUBECONFIG}"
  warn "  kubectl -n cattle-system logs -l app=cattle-cluster-agent --kubeconfig=${DOWNSTREAM_KUBECONFIG}"
  exit 1
}

# --------------------------------------------------------------------------- #
# Print summary
# --------------------------------------------------------------------------- #
print_summary() {
  local dry_label=""
  if [[ "$DRY_RUN" == "true" ]]; then
    dry_label=" (DRY-RUN — no changes were made)"
  fi

  echo ""
  echo "============================================================"
  echo "  Import Summary${dry_label}"
  echo "============================================================"
  echo "  Cluster Name  : ${CLUSTER_NAME}"
  echo "  Cluster ID    : ${CLUSTER_ID:-n/a}"
  echo "  Rancher URL   : ${RANCHER_URL}"
  echo "  Kubeconfig    : ${DOWNSTREAM_KUBECONFIG}"
  echo ""
  if [[ "$DRY_RUN" == "false" ]]; then
    echo "  Next steps:"
    echo "  1. Open Rancher UI → Cluster Management → verify '${CLUSTER_NAME}' is Active"
    echo "  2. Add cluster labels for Fleet targeting. Fleet names its Cluster"
    echo "     object after the Rancher cluster ID (${CLUSTER_ID}), not the display"
    echo "     name. Run against the Rancher (local) cluster:"
    echo "       kubectl -n fleet-default label clusters.fleet.cattle.io ${CLUSTER_ID} env=staging"
    echo "     (or set the label in the Rancher UI: Cluster → Edit Config → Labels)"
    echo "  3. Download Rancher-proxied kubeconfig from Cluster → ⋮ → Download KubeConfig"
  fi
  echo "============================================================"
  echo ""
}

# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #
main() {
  echo ""
  echo "================================================="
  echo "  Rancher Import Cluster Script"
  echo "  Rancher URL: ${RANCHER_URL:-<not set>}"
  echo "  Cluster:     ${CLUSTER_NAME:-<not set>}"
  echo "  Kubeconfig:  ${DOWNSTREAM_KUBECONFIG:-<not set>}"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "  Mode:        DRY-RUN"
  fi
  echo "================================================="

  preflight
  create_cluster_record
  get_manifest_url
  download_manifest
  apply_manifest
  wait_for_active
  print_summary
}

main "$@"

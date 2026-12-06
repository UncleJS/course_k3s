# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# Shared names for all scripts. Source this file; do not execute it.
# shellcheck shell=bash disable=SC2034  # variables are used by the sourcing scripts
# Parallel job worktrees: JOB=<slug> gives every name (containers, image,
# volumes, units, label) its own prefix, so two runs never share anything.
# Without JOB the names are the plain course-k3s-* ones.
JOB="${JOB:-}"
if [[ -n "$JOB" && ! "$JOB" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  echo "JOB must be lowercase letters, digits and '-' (got: $JOB)" >&2; exit 1
fi
PREFIX="course-k3s${JOB:+-job-$JOB}"
REPO_LABEL_KEY="io.unclejs.repo"
REPO_LABEL_VAL="course_k3s${JOB:+-job-$JOB}"
IMAGE="localhost/${PREFIX}-lint:latest"
BASE_IMAGE="docker.io/library/alpine:3.25"
SERVICE="${PREFIX}-lint.service"
# Quadlet generates "<name>-volume.service" for <name>.volume.
VOLUME_SERVICE="${PREFIX}-lint-cache-volume.service"
# Regex for names (containers, volumes, secrets) that belong to this run.
# Anchored at both ends, so JOB=a never matches the names of a job called a-lint.
NAME_RE="^${PREFIX}-(lint|lint-cache|smoke|smoke-data)$"
CONTAINER_NAME="${PREFIX}-lint"
VOLUME_NAME="${PREFIX}-lint-cache"
QUADLET_SRC_DIR="quadlet"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
# Smoke-test cluster (scripts/smoke.sh): a throwaway k3s control plane.
SMOKE_IMAGE="docker.io/rancher/k3s:v1.37.3-k3s1"
SMOKE_SERVICE="${PREFIX}-smoke.service"
SMOKE_VOLUME_SERVICE="${PREFIX}-smoke-data-volume.service"
SMOKE_CONTAINER="${PREFIX}-smoke"
SMOKE_VOLUME="${PREFIX}-smoke-data"
# Unit templates in quadlet/ (plain names); install.sh renders them with PREFIX.
TEMPLATE_UNITS=(course-k3s-lint.container course-k3s-lint-cache.volume course-k3s-smoke.container course-k3s-smoke-data.volume)
UNITS=("${TEMPLATE_UNITS[@]/#course-k3s/$PREFIX}")
SERVICES=("$SERVICE" "$VOLUME_SERVICE" "$SMOKE_SERVICE" "$SMOKE_VOLUME_SERVICE")
VOLUMES=("$VOLUME_NAME" "$SMOKE_VOLUME")
# Third-party images pulled for this repo (removed by uninstall.sh if unused).
PULLED_IMAGES=("$BASE_IMAGE" "$SMOKE_IMAGE")

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

ts() { date -u '+%Y-%m-%d %H:%M:%S'; }
log() { printf '[%s UTC] %s\n' "$(ts)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

# Print usage from the leading "#@ " comment lines of the calling script.
usage() { sed -n 's/^#@ \{0,1\}//p' "$1"; }
want_help() { local a; for a in "$@"; do [[ "$a" == -h || "$a" == --help ]] && return 0; done; return 1; }

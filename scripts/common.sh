# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# Shared names for all scripts. Source this file; do not execute it.
# shellcheck shell=bash disable=SC2034  # variables are used by the sourcing scripts
REPO_LABEL_KEY="io.unclejs.repo"
REPO_LABEL_VAL="course_k3s"
IMAGE="localhost/course-k3s-lint:latest"
BASE_IMAGE="docker.io/library/alpine:3.25"
SERVICE="course-k3s-lint.service"
# Quadlet generates "<name>-volume.service" for course-k3s-lint-cache.volume.
VOLUME_SERVICE="course-k3s-lint-cache-volume.service"
# Glob matching every systemd user unit this repo's Quadlet units generate.
UNIT_GLOB="course-k3s-*"
CONTAINER_NAME="course-k3s-lint"
VOLUME_NAME="course-k3s-lint-cache"
QUADLET_SRC_DIR="quadlet"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
# Smoke-test cluster (scripts/smoke.sh): a throwaway k3s control plane.
SMOKE_IMAGE="docker.io/rancher/k3s:v1.37.3-k3s1"
SMOKE_SERVICE="course-k3s-smoke.service"
SMOKE_VOLUME_SERVICE="course-k3s-smoke-data-volume.service"
SMOKE_CONTAINER="course-k3s-smoke"
SMOKE_VOLUME="course-k3s-smoke-data"
UNITS=(course-k3s-lint.container course-k3s-lint-cache.volume course-k3s-smoke.container course-k3s-smoke-data.volume)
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

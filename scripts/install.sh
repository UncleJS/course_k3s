#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/install.sh   Check prerequisites, build the lint image, pull the k3s
#@   image for scripts/smoke.sh, install the Quadlet units.
#@   JOB=<slug> (env) installs a separate copy with course-k3s-job-<slug>-* names.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }

command -v podman >/dev/null || die "podman not found"
[[ "$(id -u)" != 0 ]] || die "run rootless, not as root"
[[ "$(podman info --format "{{.Host.Security.Rootless}}")" == true ]] || die "podman is not rootless"
systemctl --user show-environment >/dev/null 2>&1 || die "no systemd user session (systemctl --user)"
"$REPO_ROOT/scripts/build.sh"
podman image exists "$SMOKE_IMAGE" || podman pull "$SMOKE_IMAGE"
mkdir -p "$QUADLET_DST_DIR"
# Render each template with this run's names (a no-op without JOB).
for u in "${TEMPLATE_UNITS[@]}"; do
  sed -e "s/course-k3s-/${PREFIX}-/g" \
      -e "s/^Label=${REPO_LABEL_KEY}=course_k3s\$/Label=${REPO_LABEL_KEY}=${REPO_LABEL_VAL}/" \
    "$QUADLET_SRC_DIR/$u" > "$QUADLET_DST_DIR/${u/#course-k3s/$PREFIX}"
done
systemctl --user daemon-reload
log "installed units to $QUADLET_DST_DIR; run scripts/start.sh (lint) or scripts/smoke.sh (k3s smoke test)"

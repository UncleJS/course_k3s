#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/install.sh   Check prerequisites, build the lint image, pull the k3s
#@   image for scripts/smoke.sh, install the Quadlet units and check that systemd
#@   can load them.
#@   JOB=<slug> (env) installs a separate copy with course-k3s-job-<slug>-* names.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }
no_args "$@"

need_podman
[[ "$(id -u)" != 0 ]] || die "run rootless, not as root"
[[ "$(podman info --format "{{.Host.Security.Rootless}}")" == true ]] || die "podman is not rootless"
need_session
take_lock
run_child "$REPO_ROOT/scripts/build.sh"
podman image exists "$SMOKE_IMAGE" || podman pull "$SMOKE_IMAGE"
# Record the unit directories this creates, so uninstall.sh --remove-quadlets
# removes only those (never a directory the user made).
created=()
[[ -d "$(dirname "$QUADLET_DST_DIR")" ]] || created+=("$(dirname "$QUADLET_DST_DIR")")
[[ -d "$QUADLET_DST_DIR" ]] || created+=("$QUADLET_DST_DIR")
mkdir -p "$QUADLET_DST_DIR"
if [[ ${#created[@]} -gt 0 ]]; then printf '%s\n' "${created[@]}" >> "$DIRS_MARKER"; fi
# Render each template with this run's names (a no-op without JOB).
for u in "${TEMPLATE_UNITS[@]}"; do
  sed -e "s/course-k3s-/${PREFIX}-/g" \
      -e "s/^Label=${REPO_LABEL_KEY}=course_k3s\$/Label=${REPO_LABEL_KEY}=${REPO_LABEL_VAL}/" \
    "$QUADLET_SRC_DIR/$u" > "$QUADLET_DST_DIR/${u/#course-k3s/$PREFIX}"
done
systemctl --user daemon-reload
# Quadlet reports generator errors only in the journal: check that systemd now
# knows every service (catches a unit directory Quadlet does not read, e.g. a
# different XDG_CONFIG_HOME than the systemd user manager's).
for svc in "${SERVICES[@]}"; do
  [[ "$(systemctl --user show -p LoadState --value "$svc" 2>/dev/null)" == loaded ]] \
    || die "systemd cannot load $svc after daemon-reload (units are in $QUADLET_DST_DIR; see: journalctl --user -b | grep -i quadlet)"
done
log "installed units to $QUADLET_DST_DIR; run scripts/start.sh (lint) or scripts/smoke.sh (k3s smoke test)"

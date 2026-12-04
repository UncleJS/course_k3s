#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/build.sh   Build localhost/course-k3s-lint:latest with podman (course source is COPYd in).
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }

command -v podman >/dev/null || die "podman not found"
log "building $IMAGE"
podman build --label "$REPO_LABEL_KEY=$REPO_LABEL_VAL" -t "$IMAGE" -f Containerfile .

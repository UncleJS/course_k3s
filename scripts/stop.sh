#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/stop.sh   Stop the lint service and the smoke-test cluster if running.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }

for svc in "$SERVICE" "$SMOKE_SERVICE"; do
  systemctl --user stop "$svc" 2>/dev/null || true
  log "stopped $svc"
done

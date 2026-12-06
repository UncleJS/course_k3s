#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/stop.sh   Stop the lint service and the smoke-test cluster if running.
#@   Takes no lock, so it also stops a lint or smoke run that is in progress.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }
no_args "$@"

need_session
rc=0
for svc in "$SERVICE" "$SMOKE_SERVICE"; do
  if [[ "$(systemctl --user show -p LoadState --value "$svc" 2>/dev/null)" != loaded ]]; then
    log "$svc is not installed: nothing to stop"
  elif systemctl --user stop "$svc"; then
    log "stopped $svc"
  else
    log "ERROR: could not stop $svc"; rc=1
  fi
done
exit "$rc"

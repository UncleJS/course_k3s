#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/start.sh [--no-build]
#@   Rebuild the image (scripts/build.sh; the course sources are COPYd in at
#@   build time, so this picks up your latest edits), then run the lint
#@   service once and print its output. Exits non-zero if the lint failed.
#@   --no-build   skip the rebuild and lint the image as it was last built
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }

BUILD=1
for a in "$@"; do
  case "$a" in
    --no-build) BUILD=0 ;;
    *) die "unknown argument: $a (see --help)" ;;
  esac
done
if [[ $BUILD -eq 1 ]]; then
  "$REPO_ROOT/scripts/build.sh"
else
  log "skipping rebuild (--no-build): linting the image as last built"
fi

since="$(date '+%Y-%m-%d %H:%M:%S')"
rc=0
systemctl --user start "$SERVICE" || rc=$?
journalctl --user -u "$SERVICE" --no-pager -o cat --since "$since" || true
res="$(systemctl --user show "$SERVICE" -p Result --value)"
if [[ $rc -ne 0 || "$res" != success ]]; then log "lint FAILED (result=$res)"; exit 1; fi
log "lint PASSED"

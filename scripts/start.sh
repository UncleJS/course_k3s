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
need_podman
need_session
need_units
take_lock
if [[ $BUILD -eq 1 ]]; then
  run_child "$REPO_ROOT/scripts/build.sh"
else
  podman image exists "$IMAGE" || die "$IMAGE not built: run scripts/build.sh (or start.sh without --no-build)"
  log "skipping rebuild (--no-build): linting the image as last built"
fi

# journalctl -I (this invocation's log only) needs systemd 257 or later; older
# versions fall back to --since a timestamp taken before the start.
jver="$(journalctl --version 2>/dev/null | awk 'NR == 1 { print $2 + 0 }')"
since="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"

# "systemctl start" waits for the lint to finish. It runs in the background so
# that Ctrl-C or SIGTERM (e.g. from restart.sh) can stop the unit too, instead
# of leaving the lint running after this script has exited.
spid=""
on_signal() {
  trap '' INT TERM
  log "interrupted ($1): stopping $SERVICE"
  systemctl --user stop "$SERVICE" 2>/dev/null || true
  [[ -z "$spid" ]] || wait "$spid" 2>/dev/null || true
  exit "$2"
}
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
command systemctl --user start "$SERVICE" 9>&- &
spid=$!
rc=0
wait "$spid" || rc=$?
spid=""
trap - INT TERM
if [[ "${jver:-0}" -ge 257 ]]; then
  journalctl --user -u "$SERVICE" -I --no-pager -o cat || log "could not read the journal of $SERVICE"
else
  journalctl --user -u "$SERVICE" --since "$since" --no-pager -o cat || log "could not read the journal of $SERVICE"
fi
res="$(systemctl --user show "$SERVICE" -p Result --value)"
if [[ $rc -ne 0 ]]; then log "lint FAILED (systemctl start exited $rc, unit result: $res)"; exit 1; fi
if [[ "$res" != success ]]; then log "lint FAILED (unit result: $res)"; exit 1; fi
log "lint PASSED"

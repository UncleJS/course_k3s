#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/restart.sh [--no-build]   Stop, then start (--no-build is passed to start.sh).
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }
for a in "$@"; do
  case "$a" in
    --no-build) ;;
    *) die "unknown argument: $a (see --help)" ;;
  esac
done

# Check everything start.sh needs before stopping anything.
need_podman
need_session
need_units
take_lock
run_child "$REPO_ROOT/scripts/stop.sh"
run_child "$REPO_ROOT/scripts/start.sh" "$@"

#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/build.sh   Build localhost/course-k3s-lint:latest with podman (course source is COPYd in).
#@   With JOB=<slug> the image is localhost/course-k3s-job-<slug>-lint:latest.
#@   Ctrl-C (or SIGTERM) stops the build and removes its buildah working containers.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }
no_args "$@"

need_podman
take_lock
# A build killed with SIGKILL could not clean up after itself. Its podman build
# may even still be running on its own (it does not hold the lock); it would
# race this build for the same image tag, so its working containers are removed
# too, which stops it.
rm_working_containers

# The Containerfile's LABEL line carries the main label; a JOB build gets its own
# value in the instruction text itself (fed to podman on stdin), so its layers
# never come from the main checkout's build cache (a --build-arg would not
# change the cache key) and every layer is labelled for this run only.
LABEL_LINE='LABEL io.unclejs.repo="course_k3s"'
grep -qxF "$LABEL_LINE" Containerfile || die "Containerfile has no line: $LABEL_LINE"
podman image exists "$BASE_IMAGE" || podman pull "$BASE_IMAGE"
# Another setup's uninstall may remove the base image between the check above
# and the tag (when no other name holds it): pull again and retry once.
podman tag "$BASE_IMAGE" "$BASE_TAG" 2>/dev/null \
  || { podman pull "$BASE_IMAGE" && podman tag "$BASE_IMAGE" "$BASE_TAG"; }

log "building $IMAGE"
# Run podman in the background and wait for it, so a signal to this script is
# forwarded to the build instead of leaving it running on its own. "command
# podman" (not the fd-closing wrapper function) so that $! is podman itself.
pid=""
on_signal() {
  local sig="$1" code="$2"
  trap '' INT TERM
  if [[ -n "$pid" ]]; then
    kill -s TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm_working_containers
  log "build interrupted ($sig)"
  exit "$code"
}
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
sed "s|^${LABEL_LINE}\$|LABEL io.unclejs.repo=\"${REPO_LABEL_VAL}\"|" Containerfile \
  | command podman build --force-rm --from "$BASE_TAG" --label "$REPO_LABEL_KEY=$REPO_LABEL_VAL" \
      -t "$IMAGE" -f - . 9>&- &
pid=$!
rc=0
wait "$pid" || rc=$?
pid=""
trap - INT TERM
if [[ $rc -ne 0 ]]; then
  rm_working_containers
  die "podman build failed (exit $rc)"
fi

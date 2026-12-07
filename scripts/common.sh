# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# Shared names for all scripts. Source this file; do not execute it.
# shellcheck shell=bash disable=SC2034  # variables are used by the sourcing scripts

# -h/--help always prints the usage, even if JOB below is invalid. A sourced
# file sees the caller's arguments; $0 is the calling script.
for _a in "$@"; do
  if [[ "$_a" == -h || "$_a" == --help ]]; then sed -n 's/^#@ \{0,1\}//p' "$0"; exit 0; fi
done
unset _a

# The lock fd 9 (see take_lock) is closed for every external command these
# scripts run, so no podman, conmon, pause or systemctl process can hold the
# lock after the script exits. (Child scripts of this repo keep it on purpose.)
podman() { command podman "$@" 9>&-; }
systemctl() { command systemctl "$@" 9>&-; }
journalctl() { command journalctl "$@" 9>&-; }
xargs() { command xargs "$@" 9>&-; }

# Parallel job worktrees: JOB=<slug> gives every name (containers, image,
# volumes, units, label) its own prefix, so two runs never share anything.
# Without JOB the names are the plain course-k3s-* ones.
# JOB set but empty is an error, not "main": a caller whose slug variable is
# accidentally empty ("JOB=$SLUG scripts/uninstall.sh --purge") must never act
# on the main setup. Unset JOB to work on the main setup.
if [[ -v JOB && -z "$JOB" ]]; then
  echo "JOB is set but empty: unset it for the main setup, or give a slug" >&2; exit 1
fi
JOB="${JOB:-}"
# The character classes are spelled out (no a-z ranges), so the check is
# ASCII-only in every locale. Max 40 characters keeps unit and image names valid.
JOB_ALNUM=abcdefghijklmnopqrstuvwxyz0123456789
JOB_RE="^[$JOB_ALNUM][$JOB_ALNUM-]*\$"
if [[ -n "$JOB" && ( ! "$JOB" =~ $JOB_RE || ${#JOB} -gt 40 ) ]]; then
  echo "JOB must be 1-40 characters: ASCII lowercase letters, digits and '-', starting with a letter or digit (got: $JOB)" >&2; exit 1
fi
# See BASE_TAG below: a slug containing the repo prefix could make buildah
# name one setup's working container after another setup's base image.
if [[ "$JOB" == *course-k3s* ]]; then
  echo "JOB may not contain 'course-k3s' (got: $JOB)" >&2; exit 1
fi
PREFIX="course-k3s${JOB:+-job-$JOB}"
REPO_LABEL_KEY="io.unclejs.repo"
REPO_LABEL_VAL="course_k3s${JOB:+-job-$JOB}"
IMAGE="localhost/${PREFIX}-lint:latest"
# Must match the Containerfile's FROM line.
BASE_IMAGE="docker.io/library/alpine:3.25"
# A local name for the base image, used as the build's FROM (podman build
# --from). Buildah names its working containers after the FROM image, so an
# interrupted build leaves "<PREFIX>_base-working-container" behind, which
# uninstall.sh can attribute to this run (a plain "alpine-working-container"
# could belong to any repo).
# Buildah takes the first name of the image that *contains* the --from name,
# so one setup's name must never be part of another's. The "_" separator
# cannot occur in a slug, and a slug may not contain "course-k3s": then no
# setup's base name is a substring of another's.
BASE_TAG="localhost/${PREFIX}_base:latest"
WORKING_RE="^${PREFIX}_base-working-container(-[0-9]+)?\$"
# The name an earlier version of build.sh used; uninstall.sh still removes it.
LEGACY_BASE_TAG="localhost/${PREFIX}-base:latest"
SERVICE="${PREFIX}-lint.service"
# Quadlet generates "<name>-volume.service" for <name>.volume.
VOLUME_SERVICE="${PREFIX}-lint-cache-volume.service"
# Regex for names (containers, volumes, secrets) that belong to this run.
# Anchored at both ends, so JOB=a never matches the names of a job called a-lint.
NAME_RE="^${PREFIX}-(lint|lint-cache|smoke|smoke-data)$"
CONTAINER_NAME="${PREFIX}-lint"
VOLUME_NAME="${PREFIX}-lint-cache"
QUADLET_SRC_DIR="quadlet"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
# Lists the unit directories install.sh created (shared by main and all jobs;
# Quadlet ignores it). uninstall.sh removes them once no course-k3s unit is left.
DIRS_MARKER="$QUADLET_DST_DIR/.course-k3s-created-dirs"
# Smoke-test cluster (scripts/smoke.sh): a throwaway k3s control plane.
SMOKE_IMAGE="docker.io/rancher/k3s:v1.37.3-k3s1"
SMOKE_SERVICE="${PREFIX}-smoke.service"
SMOKE_VOLUME_SERVICE="${PREFIX}-smoke-data-volume.service"
SMOKE_CONTAINER="${PREFIX}-smoke"
SMOKE_VOLUME="${PREFIX}-smoke-data"
# Unit templates in quadlet/ (plain names); install.sh renders them with PREFIX.
TEMPLATE_UNITS=(course-k3s-lint.container course-k3s-lint-cache.volume course-k3s-smoke.container course-k3s-smoke-data.volume)
UNITS=("${TEMPLATE_UNITS[@]/#course-k3s/$PREFIX}")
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
no_args() { [[ $# -eq 0 ]] || die "unknown argument: $1 (see --help)"; }

need_podman() { command -v podman >/dev/null || die "podman not found"; }
need_session() {
  command -v systemctl >/dev/null || die "systemctl not found"
  systemctl --user show-environment >/dev/null 2>&1 || die "no systemd user session (systemctl --user)"
}
# The units are installed and systemd has loaded them.
need_units() {
  [[ -f "$QUADLET_DST_DIR/${CONTAINER_NAME}.container" ]] || die "Quadlet units not installed: run scripts/install.sh"
  local svc
  for svc in "$SERVICE" "$SMOKE_SERVICE"; do
    [[ "$(systemctl --user show -p LoadState --value "$svc" 2>/dev/null)" == loaded ]] \
      || die "systemd cannot load $svc: run scripts/install.sh (and check that $QUADLET_DST_DIR is where Quadlet looks)"
  done
}

# Run another script of this repo and wait for it. A SIGINT or SIGTERM to this
# script is passed on to the child as SIGTERM (a child started this way
# ignores SIGINT), so the child, e.g. a running build, never outlives it.
run_child() {
  local pid rc sig=""
  "$@" &
  pid=$!
  trap 'sig=INT; kill -s TERM "$pid" 2>/dev/null || true' INT
  trap 'sig=TERM; kill -s TERM "$pid" 2>/dev/null || true' TERM
  while :; do
    rc=0; wait "$pid" || rc=$?
    kill -0 "$pid" 2>/dev/null || break  # still running: wait was cut short by a signal
  done
  trap - INT TERM
  case "$sig" in INT) exit 130 ;; TERM) exit 143 ;; esac
  return "$rc"
}

# One run per name prefix at a time: a second install/build/start/restart/
# smoke/uninstall with the same JOB (or two on the main setup) is refused
# instead of breaking the first. The lock is an flock on a file in
# $XDG_RUNTIME_DIR (per-user tmpfs, gone at logout); the kernel drops it when
# the script exits, however it exits. Scripts called by a locked script
# (install -> build, restart -> start) inherit it. stop.sh takes no lock, so it
# can always stop a running lint or smoke run.
LOCK_FILE="${XDG_RUNTIME_DIR:-}/${PREFIX}.lock"
take_lock() {
  # A child script keeps the parent's lock only if it really inherited it: fd 9
  # is open on the current lock file and the lock is held through it. The
  # variable alone (e.g. exported into a shell) does not skip the lock.
  if [[ "${COURSE_K3S_LOCKED:-}" == "$PREFIX" && -e "/proc/$$/fd/9" ]] \
     && [[ "$(stat -L -c %d:%i "/proc/$$/fd/9" 2>/dev/null)" == "$(stat -c %d:%i "$LOCK_FILE" 2>/dev/null)" ]] \
     && flock -n 9; then
    return 0
  fi
  [[ -n "${XDG_RUNTIME_DIR:-}" && -d "$XDG_RUNTIME_DIR" && -w "$XDG_RUNTIME_DIR" ]] \
    || die "XDG_RUNTIME_DIR is not set or not writable (needs a systemd user session)"
  command -v flock >/dev/null || die "flock not found (util-linux)"
  # Fixed fd 9: the wrappers at the top close it for external commands.
  exec 9>>"$LOCK_FILE"
  flock -n 9 || die "another scripts/ run for $PREFIX is in progress (lock $LOCK_FILE)"
  # uninstall.sh deletes the lock file as its last step, while it still holds
  # the lock. A run that opened the file just before that holds a lock on a
  # deleted file, which a later run would not see: refuse it.
  [[ "$(stat -L -c %d:%i "/proc/$$/fd/9")" == "$(stat -c %d:%i "$LOCK_FILE" 2>/dev/null)" ]] \
    || die "another scripts/ run for $PREFIX is in progress (lock $LOCK_FILE was replaced)"
  export COURSE_K3S_LOCKED="$PREFIX"
}

# Buildah working containers this run's builds left behind (an interrupted or
# killed "podman build" does not remove them; plain "podman ps -a" does not show
# them). They are attributed by name (FROM is BASE_TAG) or by their image:
# every layer after the Containerfile's LABEL step carries this run's label.
working_containers() {
  local ids
  ids="$(podman images -a --no-trunc --filter "label=$REPO_LABEL_KEY=$REPO_LABEL_VAL" --format '{{.ID}}' | sed 's/^sha256://' | sort -u)"
  podman ps -a --external --no-trunc --format '{{.ID}}|{{.ImageID}}|{{.Names}}' \
    | awk -F'|' -v ids="$ids" -v re="$WORKING_RE" '
        BEGIN { n = split(ids, a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") own[a[i]] = 1 }
        $3 ~ re || (($2 in own) && $3 ~ /-working-container(-[0-9]+)?$/) { print $1 "|" $3 }'
}
# Never fails: a container that cannot be removed is logged (and reported by
# uninstall.sh's leftover check).
rm_working_containers() {
  local list id name ok="" bad=""
  list="$(working_containers)" || return 0
  [[ -n "$list" ]] || return 0
  while IFS='|' read -r id name; do
    if podman rm -f "$id" >/dev/null 2>&1; then ok+="$name "; else bad+="$name "; fi
  done <<<"$list"
  [[ -z "$ok" ]] || log "removed buildah working containers: $ok"
  [[ -z "$bad" ]] || log "could not remove buildah working containers: $bad"
  return 0
}

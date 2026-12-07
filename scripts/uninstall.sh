#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# shellcheck disable=SC2033  # "xargs podman" runs the podman binary on purpose: the xargs wrapper in common.sh already closes the lock fd
#@ Usage: scripts/uninstall.sh [--purge] [--remove-quadlets]
#@   Stops the services and removes everything this repo (or this JOB) created:
#@   containers (including buildah working containers left by an interrupted
#@   build), pods, networks and secrets with its label or names, the built image,
#@   its intermediate/dangling layers (only those labelled for this repo or JOB;
#@   other repos' build cache is left alone), and the pulled alpine and rancher/k3s
#@   images unless something still uses them (a container, another name, an
#@   image built on them, or the installed units of the main setup or another JOB).
#@   --purge            also remove the lint cache and smoke-test cluster volumes
#@   --remove-quadlets  also remove the Quadlet units from ~/.config/containers/systemd and daemon-reload
#@   Without the flags the volumes and units are kept (and reported as kept).
#@   Exits non-zero if anything remains that is not reported as kept; with both
#@   flags nothing may remain.
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }

PURGE=0; RMQ=0
for a in "$@"; do
  case "$a" in
    --purge) PURGE=1 ;;
    --remove-quadlets) RMQ=1 ;;
    *) die "unknown argument: $a (see --help)" ;;
  esac
done
# Check everything before changing anything.
need_podman
need_session
take_lock
LBL="label=$REPO_LABEL_KEY=$REPO_LABEL_VAL"
KEPT_IMAGES=()

for svc in "${SERVICES[@]}"; do
  systemctl --user stop "$svc" 2>/dev/null || true
  systemctl --user reset-failed "$svc" 2>/dev/null || true
done

# Pods, then containers (by label, plus the fixed names).
podman pod ls --filter "$LBL" --format '{{.ID}}' | xargs -r podman pod rm -f >/dev/null 2>&1 || true
podman ps -a --filter "$LBL" --format '{{.ID}}' | xargs -r podman rm -f >/dev/null 2>&1 || true
podman rm -f "$CONTAINER_NAME" "$SMOKE_CONTAINER" >/dev/null 2>&1 || true
# Buildah working containers (before the images they were created from).
rm_working_containers
# Built image and its intermediate layers (the build cache of rootless podman):
# every layer after the Containerfile's LABEL step carries the run's label.
# No global "podman builder prune": that would wipe other repos' build cache.
podman images -a --filter "$LBL" --format '{{.ID}}' | sort -u | xargs -r podman rmi -f >/dev/null 2>&1 || true
podman image rm -f "$IMAGE" >/dev/null 2>&1 || true
# Dangling (untagged) images left by earlier builds of this repo only.
podman images -a --filter dangling=true --filter "$LBL" --format '{{.ID}}' | sort -u \
  | xargs -r podman rmi -f >/dev/null 2>&1 || true
# The local base-image name build.sh adds. Without -f this only removes the
# name while the image has others (alpine:3.25) or is still in use.
for t in "$BASE_TAG" "$LEGACY_BASE_TAG"; do
  if podman image exists "$t"; then
    podman rmi "$t" >/dev/null 2>&1 || log "could not remove $t"
  fi
done
# No -f: that would also remove containers of other repos attached to it.
podman network ls --filter "$LBL" --format '{{.Name}}' | xargs -r podman network rm >/dev/null 2>&1 || true
# Podman secrets have no label filter: match the run's names.
podman secret ls --format '{{.Name}}' | { grep -E "$NAME_RE" || true; } | xargs -r podman secret rm >/dev/null 2>&1 || true

# Third-party images pulled for this repo (build base, k3s). Removed only if
# nothing else uses them: the main checkout and other jobs share them.
for img in "${PULLED_IMAGES[@]}"; do
  podman image exists "$img" || continue
  others="$(podman image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' "$img" | grep -vxF "$img" | tr '\n' ' ' || true)"
  # Layers of other images on top of this one ("podman rmi" would only untag it,
  # leaving them on an unnamed base). The tree always has one line for the
  # image's own top layer; more lines are other images.
  children="$(podman image tree --whatrequires "$img" 2>/dev/null | grep -c -- '── ID:' || true)"
  # Units of other installed setups (main or other jobs) that run this image.
  users=""
  for u in "$QUADLET_DST_DIR"/course-k3s*.container; do
    [[ -f "$u" ]] || continue
    [[ " ${UNITS[*]} " == *" ${u##*/} "* ]] && continue
    grep -qxF "Image=$img" "$u" && users+="${u##*/} "
  done
  if [[ -n "$(podman ps -a --filter "ancestor=$img" --format '{{.ID}}')" ]]; then
    KEPT_IMAGES+=("$img"); log "kept $img: still used by a container"
  elif [[ -n "$users" ]]; then
    KEPT_IMAGES+=("$img"); log "kept $img: used by installed units $users"
  elif [[ -n "${others// /}" ]]; then
    KEPT_IMAGES+=("$img"); log "kept $img: the image also has the names $others"
  elif [[ "${children:-0}" -gt 1 ]]; then
    KEPT_IMAGES+=("$img"); log "kept $img: other images are built on it"
  elif err="$(podman rmi "$img" 2>&1 >/dev/null)"; then
    log "removed $img"
  else
    log "could not remove $img: $err"
  fi
done

if [[ $PURGE -eq 1 ]]; then
  for v in $( (printf '%s\n' "${VOLUMES[@]}"; podman volume ls --filter "$LBL" --format '{{.Name}}') | sort -u); do
    podman volume exists "$v" || continue
    if podman volume rm -f "$v" >/dev/null 2>&1; then log "removed volume $v"; else log "could not remove volume $v"; fi
  done
else
  log "kept volumes ${VOLUMES[*]} (use --purge)"
fi

if [[ $RMQ -eq 1 ]]; then
  removed=0
  for u in "${UNITS[@]}"; do
    if [[ -e "$QUADLET_DST_DIR/$u" ]]; then rm -f "$QUADLET_DST_DIR/$u"; removed=$((removed + 1)); fi
  done
  # Once no course-k3s unit (main or any job) is left, remove the directories
  # install.sh created (listed in the marker), if they are empty. Directories
  # the user made are never removed.
  if [[ -f "$DIRS_MARKER" ]] && ! compgen -G "$QUADLET_DST_DIR/course-k3s*" >/dev/null; then
    mapfile -t made < <(sort -ru "$DIRS_MARKER")  # deepest first
    rm -f "$DIRS_MARKER"
    for d in "${made[@]}"; do
      [[ "$d" == "$QUADLET_DST_DIR" || "$d" == "$(dirname "$QUADLET_DST_DIR")" ]] || continue
      if rmdir "$d" 2>/dev/null; then log "removed directory $d (created by install.sh)"; fi
    done
  fi
  # Always reload: a run that died after deleting the files, or files removed
  # by hand, can leave the generated units loaded until the next reload.
  systemctl --user daemon-reload
  if [[ $removed -gt 0 ]]; then
    log "removed $removed Quadlet unit(s) from $QUADLET_DST_DIR"
  else
    log "no Quadlet units to remove in $QUADLET_DST_DIR"
  fi
  systemctl --user reset-failed "${SERVICES[@]}" 2>/dev/null || true
else
  log "kept Quadlet units in $QUADLET_DST_DIR (use --remove-quadlets)"
fi

# Leftover check: anything found here was not removed and is not kept on
# purpose, so the script exits non-zero whatever the flags.
left=0
chk() { local what="$1" out="$2"; if [[ -n "$out" ]]; then log "LEFTOVER $what: $(tr '\n' ' ' <<<"$out")"; left=1; fi; }
chk containers "$( (podman ps -a --filter "$LBL" --format '{{.Names}}'; podman ps -a --filter "name=$NAME_RE" --format '{{.Names}}') | sort -u)"
chk working-containers "$(working_containers | cut -d'|' -f2)"
chk pods "$(podman pod ls --filter "$LBL" --format '{{.Name}}')"
chk images "$(podman images -a --filter "$LBL" --format '{{.Repository}}:{{.Tag}} {{.ID}}'; for i in "$IMAGE" "$BASE_TAG" "$LEGACY_BASE_TAG"; do podman image exists "$i" && echo "$i"; done || true)"
chk pulled-images "$(for img in "${PULLED_IMAGES[@]}"; do podman image exists "$img" && [[ " ${KEPT_IMAGES[*]} " != *" $img "* ]] && echo "$img"; done || true)"
chk networks "$(podman network ls --filter "$LBL" --format '{{.Name}}')"
chk secrets "$(podman secret ls --format '{{.Name}}' | grep -E "$NAME_RE" || true)"
if [[ $PURGE -eq 1 ]]; then
  chk volumes "$( (podman volume ls --format '{{.Name}}' | grep -E "$NAME_RE"; podman volume ls --filter "$LBL" --format '{{.Name}}') | sort -u || true)"
fi
if [[ $RMQ -eq 1 ]]; then
  chk units "$(for u in "${UNITS[@]}"; do [[ -e "$QUADLET_DST_DIR/$u" ]] && echo "$u"; done || true)"
  # systemd user units still loaded (generated services, failed leftovers).
  chk systemd-units "$(systemctl --user list-units --all --no-legend --plain "${SERVICES[@]}" 2>/dev/null | awk '{print $1}' || true)"
fi
# Delete this prefix's lock file (in tmpfs) so nothing is left behind. This
# script still holds the lock; take_lock refuses a run that locked the deleted
# file, and a later run creates a new one.
rm -f "$LOCK_FILE"
if [[ $left -ne 0 ]]; then
  die "leftovers remain (listed above)"
fi
log "clean: nothing from $REPO_LABEL_VAL remains apart from what is reported as kept"

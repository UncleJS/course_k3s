#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/uninstall.sh [--purge] [--remove-quadlets]
#@   Stops the services and removes containers, the built image, its
#@   intermediate/dangling layers (only those labelled for this repo; other
#@   repos' build cache is left alone), and the pulled alpine and rancher/k3s
#@   images (if nothing else uses them).
#@   --purge            also remove the lint cache and smoke-test cluster volumes
#@   --remove-quadlets  also remove the Quadlet units from ~/.config/containers/systemd and daemon-reload
#@   Without the flags the volume and units are kept (and reported as kept).
#@   With both flags, exits non-zero if anything from this repo remains.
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
command -v podman >/dev/null || die "podman not found"
LBL="label=$REPO_LABEL_KEY=$REPO_LABEL_VAL"

for svc in "${SERVICES[@]}"; do
  systemctl --user stop "$svc" 2>/dev/null || true
  systemctl --user reset-failed "$svc" 2>/dev/null || true
done

# Containers (by label, plus the fixed name).
podman ps -a --filter "$LBL" --format '{{.ID}}' | xargs -r podman rm -f >/dev/null 2>&1 || true
podman rm -f "$CONTAINER_NAME" "$SMOKE_CONTAINER" >/dev/null 2>&1 || true
# Built image and its intermediate layers (the build cache of rootless podman):
# every layer after the Containerfile's LABEL step carries the repo label.
# No global "podman builder prune": that would wipe other repos' build cache.
podman images -a --filter "$LBL" --format '{{.ID}}' | sort -u | xargs -r podman rmi -f >/dev/null 2>&1 || true
podman image rm -f "$IMAGE" >/dev/null 2>&1 || true
# Dangling (untagged) images left by earlier builds of this repo only.
podman images -a --filter dangling=true --filter "$LBL" --format '{{.ID}}' | sort -u \
  | xargs -r podman rmi -f >/dev/null 2>&1 || true

# Third-party images pulled for this repo (build base, k3s). A JOB run shares
# them with the main checkout and other jobs, so it leaves them alone.
[[ -n "$JOB" ]] && log "kept ${PULLED_IMAGES[*]}: shared with the main checkout (JOB=$JOB)"
for img in "${PULLED_IMAGES[@]}"; do
  [[ -z "$JOB" ]] || break
  podman image exists "$img" || continue
  if [[ -n "$(podman ps -a --filter "ancestor=$img" --format '{{.ID}}')" ]]; then
    log "kept $img: still used by another container"
  elif ! err="$(podman rmi "$img" 2>&1 >/dev/null)"; then
    if [[ "$err" == *"in use"* || "$err" == *"has dependent"* || "$err" == *"child images"* ]]; then
      log "kept $img: still referenced by another image"
    else
      log "could not remove $img: $err"
    fi
  else
    log "removed $img"
  fi
done

if [[ $PURGE -eq 1 ]]; then
  for v in "${VOLUMES[@]}"; do
    podman volume exists "$v" || continue
    if podman volume rm -f "$v" >/dev/null 2>&1; then log "removed volume $v"; else log "could not remove volume $v"; fi
  done
else
  log "kept volumes ${VOLUMES[*]} (use --purge)"
fi

if [[ $RMQ -eq 1 ]]; then
  for u in "${UNITS[@]}"; do rm -f "$QUADLET_DST_DIR/$u"; done
  # Remove the unit directory too if this repo left it empty (install.sh may have created it).
  rmdir --ignore-fail-on-non-empty "$QUADLET_DST_DIR" 2>/dev/null || true
  systemctl --user daemon-reload
  systemctl --user reset-failed "${SERVICES[@]}" 2>/dev/null || true
  log "removed Quadlet units from $QUADLET_DST_DIR"
else
  log "kept Quadlet units in $QUADLET_DST_DIR (use --remove-quadlets)"
fi

# Leftover check.
left=0
chk() { local what="$1" out="$2"; if [[ -n "$out" ]]; then log "LEFTOVER $what: $out"; left=1; fi; }
chk containers "$(podman ps -a --filter "$LBL" --format '{{.Names}}'; podman ps -a --filter "name=$NAME_RE" --format '{{.Names}}')"
chk pods "$(podman pod ls --filter "$LBL" --format '{{.Name}}')"
chk images "$(podman images -a --filter "$LBL" --format '{{.Repository}}:{{.Tag}} {{.ID}}')"
[[ -n "$JOB" ]] || chk pulled-images "$(for img in "${PULLED_IMAGES[@]}"; do podman image exists "$img" && [[ -z "$(podman ps -a --filter "ancestor=$img" --format '{{.ID}}')" ]] && echo "$img"; done || true)"
chk networks "$(podman network ls --filter "$LBL" --format '{{.Name}}')"
chk secrets "$(podman secret ls --format '{{.Name}}' | grep -E "$NAME_RE" || true)"
if [[ $PURGE -eq 1 ]]; then chk volumes "$(podman volume ls --format '{{.Name}}' | grep -E "$NAME_RE" || true)"; fi
if [[ $RMQ -eq 1 ]]; then
  chk units "$(for u in "${UNITS[@]}"; do [[ -e "$QUADLET_DST_DIR/$u" ]] && echo "$u"; done || true)"
fi
# systemd user units still loaded (generated services, failed leftovers).
chk systemd-units "$(systemctl --user list-units --all --no-legend --plain "${SERVICES[@]}" 2>/dev/null | awk '{print $1}' || true)"
if [[ $left -ne 0 ]]; then
  [[ $PURGE -eq 1 && $RMQ -eq 1 ]] && die "leftovers remain"
  log "leftovers listed above are expected without --purge/--remove-quadlets"
else
  log "clean: nothing from $REPO_LABEL_VAL remains (apart from what is reported as kept)"
fi

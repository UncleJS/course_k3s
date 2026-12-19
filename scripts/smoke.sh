#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#@ Usage: scripts/smoke.sh [--keep]
#@   Smoke-test the lab manifests against a real k3s API server.
#@   1. Starts a fresh, throwaway k3s control plane (course-k3s-smoke.service,
#@      k3s v1.37.3+k3s1, rootless Podman, no published ports).
#@   2. Installs the CRDs the labs use, at the versions the course pins.
#@   3. For every lab manifest: "kubectl apply -f" it on the empty cluster, the
#@      way a student would, then deletes what it created. A labs/ folder (at
#@      any depth) with a kustomization.yaml, overlays included, is rendered
#@      with "kubectl kustomize" and applied as one unit, like "kubectl apply
#@      -k". Nested manifests that no kustomization lists are applied on their
#@      own. Namespaces that a chart install would create (velero,
#@      cattle-system, ...) are made first.
#@   Reports PASS/FAIL per file and every API warning (PodSecurity, deprecations).
#@   There is no node, so no pod is ever scheduled: this checks what the API
#@   server accepts (schemas, API versions, admission, ordering within a file),
#@   not how the workloads behave at runtime.
#@   --keep   leave the cluster running (inspect it with
#@            "podman exec -it course-k3s-smoke kubectl ..."; stop with scripts/stop.sh)
#@   Needs scripts/install.sh first. Exits non-zero if any file fails.
#@   Only one smoke run per JOB at a time (a second one is refused).
set -euo pipefail
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/common.sh"
want_help "$@" && { usage "${BASH_SOURCE[0]}"; exit 0; }
KEEP=0
for a in "$@"; do
  case "$a" in
    --keep) KEEP=1 ;;
    *) die "unknown argument: $a (see --help)" ;;
  esac
done
need_podman
need_session
[[ -f "$QUADLET_DST_DIR/${SMOKE_CONTAINER}.container" ]] || die "Quadlet units not installed: run scripts/install.sh"
need_units
# A second smoke run with the same JOB would restart the cluster under this one.
take_lock

# CRDs for the third-party kinds in the labs. Keep these versions in step with
# the versions the lessons install.
CRD_URLS=(
  https://raw.githubusercontent.com/traefik/traefik/v3.7.19/docs/content/reference/dynamic-configuration/kubernetes-crd-definition-v1.yml
  https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.crds.yaml
  # k3s ships these from a chart whose install Job needs a node, so add them here.
  https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.1/standard-install.yaml
  https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.4/manifests/crds/application-crd.yaml
  https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.4/manifests/crds/appproject-crd.yaml
  https://raw.githubusercontent.com/bitnami-labs/sealed-secrets/v0.41.2/helm/sealed-secrets/crds/bitnami.com_sealedsecrets.yaml
  https://raw.githubusercontent.com/rancher/fleet/v0.17.0/charts/fleet-crd/templates/crds.yaml
  # Flux publishes its CRDs only inside the full install manifest. The
  # controllers it also creates stay Pending (no node), which is harmless here.
  https://github.com/fluxcd/flux2/releases/download/v2.10.1/install.yaml
  https://raw.githubusercontent.com/prometheus-community/helm-charts/kube-prometheus-stack-94.5.0/charts/kube-prometheus-stack/charts/crds/crds/crd-prometheusrules.yaml
  https://raw.githubusercontent.com/prometheus-community/helm-charts/kube-prometheus-stack-94.5.0/charts/kube-prometheus-stack/charts/crds/crds/crd-alertmanagerconfigs.yaml
  https://raw.githubusercontent.com/prometheus-community/helm-charts/kube-prometheus-stack-94.5.0/charts/kube-prometheus-stack/charts/crds/crds/crd-servicemonitors.yaml
  https://raw.githubusercontent.com/vmware-tanzu/velero/v1.19.0/config/crd/v1/bases/velero.io_backups.yaml
  https://raw.githubusercontent.com/vmware-tanzu/velero/v1.19.0/config/crd/v1/bases/velero.io_backupstoragelocations.yaml
  https://raw.githubusercontent.com/vmware-tanzu/velero/v1.19.0/config/crd/v1/bases/velero.io_schedules.yaml
  https://raw.githubusercontent.com/vmware-tanzu/velero/v1.19.0/config/crd/v1/bases/velero.io_restores.yaml
)

# kc never reads stdin: inside "while read" loops it would swallow the loop's
# input. kci passes stdin through, for the "-f -" calls fed by <<<"$doc".
kc() { podman exec "$SMOKE_CONTAINER" kubectl "$@" </dev/null; }
kci() { podman exec -i "$SMOKE_CONTAINER" kubectl "$@"; }

stop_cluster() {
  systemctl --user stop "$SMOKE_SERVICE" 2>/dev/null || true
  systemctl --user reset-failed "$SMOKE_SERVICE" 2>/dev/null || true
}
finish() {
  if [[ $KEEP -eq 1 ]]; then
    log "cluster left running (--keep): podman exec -it $SMOKE_CONTAINER kubectl get all -A"
  else
    stop_cluster
  fi
}

# 1. Fresh cluster: drop the state of any previous run, then start.
log "starting a fresh k3s control plane ($SMOKE_IMAGE)"
stop_cluster
systemctl --user stop "$SMOKE_VOLUME_SERVICE" 2>/dev/null || true
podman volume rm -f "$SMOKE_VOLUME" >/dev/null 2>&1 || true
trap finish EXIT
systemctl --user start "$SMOKE_SERVICE"
ready=0
for _ in $(seq 1 60); do
  if kc get --raw /readyz >/dev/null 2>&1; then ready=1; break; fi
  sleep 3
done
[[ $ready -eq 1 ]] || die "k3s API not ready after 180 s (journalctl --user -u $SMOKE_SERVICE)"
log "API ready: $(kc version 2>/dev/null | grep '^Server' || true)"

# 2. CRDs (server-side apply: some CRDs exceed the client-side annotation limit).
log "installing ${#CRD_URLS[@]} CRD sources"
for u in "${CRD_URLS[@]}"; do
  kc apply --server-side --force-conflicts -f "$u" >/dev/null || die "could not apply CRDs from $u"
done
kc wait --for=condition=Established crd --all --timeout=120s >/dev/null || die "CRDs not established"
log "CRDs ready: $(kc get crd --no-headers | wc -l)"

# 3. The same top-level manifest selection as lint/run-all.sh (kubeconform step),
#    plus each kustomize folder as one unit.
FILES=()
# Every depth under */labs/ is covered, in two groups:
#  - a folder with a kustomization.yaml is one unit, like "kubectl apply -k"
#    (apps in 19_end_to_end_lab/labs/app/, 16_podman_to_k3s/labs/taskr/ and
#    each of its overlays/*);
#  - any other manifest is applied on its own, including a file that sits
#    next to a kustomization but is not one of its resources (e.g.
#    16_podman_to_k3s/labs/taskr/base/ingressroute.yaml, applied at cutover).
while IFS= read -r k; do
  FILES+=("$(dirname "${k#./}")/")
done < <(find . -path '*/labs/*' \( -name kustomization.yaml -o -name kustomization.yml \) -not -path './.git/*' | sort)
while IFS= read -r f; do
  f="${f#./}"
  case "$f" in
    12_cicd/labs/*|*/values*.yaml|*prometheus-values.yaml|*rancher-values.yaml|08_helm/labs/mychart/*|*/kustomization.yaml|*/kustomization.yml) continue ;;
  esac
  grep -q '^apiVersion:' "$f" || continue
  # Skip a file that a kustomization in its own folder lists as a resource.
  d="$(dirname "$f")"; b="$(basename "$f")"
  for k in "$d/kustomization.yaml" "$d/kustomization.yml"; do
    [[ -f "$k" ]] && grep -qE "^[[:space:]]*-[[:space:]]+(\./)?${b//./\.}[[:space:]]*(#.*)?\$" "$k" && continue 2
  done
  FILES+=("$f")
done < <(find . -path '*/labs/*' \( -name '*.yaml' -o -name '*.yml' \) -not -path './.git/*' | sort)

# Print the manifests for one item: the file itself, or a kustomize folder
# rendered inside the cluster container (podman cp needs no tools in the image).
# The whole module's labs/ folder is copied, so an overlay's "../.." base resolves.
KDIR=/var/lib/rancher/k3s/smoke-kustomize
render() {
  local item="$1" root
  if [[ "$item" == */ ]]; then
    item="${item%/}"
    case "$item" in */labs) root="$item" ;; *) root="${item%%/labs/*}/labs" ;; esac
    podman exec "$SMOKE_CONTAINER" rm -rf "$KDIR" >/dev/null
    podman cp "$root" "$SMOKE_CONTAINER:$KDIR" >/dev/null || return 1
    kc kustomize "$KDIR/${item#"$root"/}"
  else
    cat "$item"
  fi
}

# kind|name|namespace|namespace-labels (labels only for Namespace objects)
TPL='{{.kind}}|{{.metadata.name}}|{{or .metadata.namespace ""}}|{{if eq .kind "Namespace"}}{{range $k,$v := .metadata.labels}}{{$k}}={{$v}} {{end}}{{end}}{{"\n"}}'
pass=0; fail=0; warned=0
RESULTS=()
for f in "${FILES[@]}"; do
  printf '\n=== %s ===\n' "$f"
  # Only stdout is captured; stderr goes to the terminal, so warnings never
  # end up in the YAML that gets applied.
  if ! doc="$(render "$f")"; then
    RESULTS+=("FAIL  $f  (kustomize build failed)"); fail=$((fail+1)); continue
  fi
  if ! objs="$(kci create --dry-run=client -o go-template="$TPL" -f - <<<"$doc" 2>&1)"; then
    printf '%s\n' "$objs"; RESULTS+=("FAIL  $f  (does not parse / unknown kind)"); fail=$((fail+1)); continue
  fi
  # Namespaces the file uses but does not create: a chart install makes them.
  defined="$(awk -F'|' '$1=="Namespace"{print $2}' <<<"$objs" | sort -u)"
  while IFS= read -r ns; do
    [[ -z "$ns" ]] && continue
    grep -qxF "$ns" <<<"$defined" && continue
    kc get namespace "$ns" >/dev/null 2>&1 || { kc create namespace "$ns" >/dev/null; echo "(created prerequisite namespace $ns)"; }
  done < <(awk -F'|' '{print $3}' <<<"$objs" | sort -u)

  if out="$(kci apply -f - <<<"$doc" 2>&1)"; then rc=0; else rc=$?; fi
  printf '%s\n' "$out"
  warns="$(grep -c '^Warning:' <<<"$out" || true)"
  if [[ $rc -ne 0 ]]; then
    RESULTS+=("FAIL  $f"); fail=$((fail+1))
  elif [[ $warns -gt 0 ]]; then
    RESULTS+=("WARN  $f  ($warns API warning(s))"); warned=$((warned+1)); pass=$((pass+1))
  else
    RESULTS+=("PASS  $f"); pass=$((pass+1))
  fi
  # Clean up so the next file starts from the same state. No controllers run in
  # this cluster, so nothing removes finalizers (e.g. Argo CD's): if the delete
  # does not finish, clear them and wait again.
  if ! kci delete -f - --ignore-not-found --wait=true --timeout=30s <<<"$doc" >/dev/null 2>&1; then
    kci patch -f - --type=merge -p '{"metadata":{"finalizers":null}}' <<<"$doc" >/dev/null 2>&1 || true
    kci delete -f - --ignore-not-found --wait=true --timeout=60s <<<"$doc" >/dev/null 2>&1 \
      || echo "(cleanup of $f did not finish; later files may see its objects)"
  fi
done

printf '\n=== summary (k3s %s) ===\n' "$(kc version 2>/dev/null | awk '/^Server/{print $3}')"
printf '%s\n' "${RESULTS[@]}"
log "smoke test: ${#FILES[@]} files, $pass passed ($warned with warnings), $fail failed"
[[ $fail -eq 0 ]]

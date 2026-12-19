#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
# Runs every course check inside the container and prints a summary.
# Usage: lint/run-all.sh [-h|--help]
#   Run by the lint container (scripts/start.sh); not meant for the host.
#   Checks: shellcheck, yamllint, kubeconform, helm lint/template, Markdown,
#   code blocks inside the lessons (lint/check_blocks.py).
# set -e is left off on purpose: every check runs and the summary lists them all.
set -uo pipefail
case "${1:-}" in -h|--help) sed -n '5,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." || exit 1

CACHE=/cache
KVER=1.37.0
# CRD schemas pinned to a catalog commit (2026-12-02) so results are reproducible.
CRDS_REF=a156431e79b70bc42c4a280a90abc1d5f1045e69
CRDS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/'"$CRDS_REF"'/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
MYCHART=08_helm/labs/mychart
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

declare -a NAMES RESULTS
record() { NAMES+=("$1"); RESULTS+=("$2"); }
section() { printf '\n=== %s ===\n' "$1"; }

# Pick the Kubernetes version: use 1.37.0 if its schemas exist, else master.
if curl -fsI --max-time 20 "https://raw.githubusercontent.com/yannh/kubernetes-json-schema/master/v${KVER}-standalone-strict/deployment-apps-v1.json" >/dev/null 2>&1; then
  KV="$KVER"
else
  KV=master
  echo "NOTE: schemas for Kubernetes $KVER not found in yannh/kubernetes-json-schema; using 'master'"
fi
KC=(kubeconform -strict -summary -ignore-missing-schemas -kubernetes-version "$KV" -cache "$CACHE" -schema-location default -schema-location "$CRDS")

# 1. shellcheck
section "shellcheck"
mapfile -t SH < <(find . -name '*.sh' -not -path './.git/*' | sort)
if shellcheck -S warning "${SH[@]}"; then record shellcheck "PASS (${#SH[@]} files)"; else record shellcheck FAIL; fi

# 2. yamllint (not Helm templates)
section "yamllint"
mapfile -t YML < <(find . \( -name '*.yaml' -o -name '*.yml' \) -not -path './.git/*' -not -path "./$MYCHART/templates/*" -not -path './lint/yamllint.yaml' | sort)
if yamllint -c lint/yamllint.yaml "${YML[@]}"; then record yamllint "PASS (${#YML[@]} files)"; else record yamllint FAIL; fi

# 3. kubeconform on Kubernetes manifests
section "kubeconform (manifests)"
K8S=()
# Every depth under */labs/: apps split into one file per object
# (19_end_to_end_lab/labs/app/, 16_podman_to_k3s/labs/taskr/, overlays, ...).
while IFS= read -r f; do
  f="${f#./}"
  case "$f" in
    12_cicd/labs/*|*/values*.yaml|*prometheus-values.yaml|*rancher-values.yaml|*/kustomization.yaml|*/kustomization.yml|"$MYCHART"/*) continue ;;
  esac
  grep -q '^apiVersion:' "$f" || continue
  K8S+=("$f")
done < <(find . -path '*/labs/*' \( -name '*.yaml' -o -name '*.yml' \) -not -path './.git/*' | sort)
"${KC[@]}" -output text "${K8S[@]}" 2>&1 | tee "$TMP/kc.txt"
kc=${PIPESTATUS[0]}
# kubeconform prints "could not find schema" only with -ignore-missing-schemas off; list skipped kinds separately.
if [[ $kc -eq 0 ]]; then record "kubeconform (${#K8S[@]} files)" PASS; else record "kubeconform (${#K8S[@]} files)" FAIL; fi
echo "Skipped kinds (no schema in default or CRD catalog):"
kubeconform -strict -kubernetes-version "$KV" -cache "$CACHE" -schema-location default -schema-location "$CRDS" -output json "${K8S[@]}" 2>/dev/null \
  | python3 -I -c '
import json,sys,re
d=json.load(sys.stdin)
seen=set()
for r in d.get("resources",[]):
    if "could not find schema" in (r.get("msg") or "") :
        seen.add((r.get("kind"),r.get("version"),r.get("filename")))
for k in sorted(seen,key=str): print("  SKIPPED %s %s  (%s)"%k)
if not seen: print("  none")
'

# 4. helm
section "helm"
helm lint --strict "$MYCHART"; r1=$?
helm template rel "$MYCHART" > "$TMP/default.yaml"; r2=$?
helm template rel "$MYCHART" -f 08_helm/labs/values-override.yaml > "$TMP/override.yaml"; r3=$?
r4=0
for rendered in default override; do
  [[ -s "$TMP/$rendered.yaml" ]] || continue
  "${KC[@]}" "$TMP/$rendered.yaml" || r4=1
done
if [[ $r1 -eq 0 && $r2 -eq 0 && $r3 -eq 0 && $r4 -eq 0 ]]; then record helm PASS; else record helm "FAIL (lint=$r1 tmpl=$r2 override=$r3 kubeconform=$r4)"; fi

# 5. compose
section "compose"
COMPOSE=()
while IFS= read -r f; do
  grep -q '^services:' "$f" && ! grep -q '^apiVersion:' "$f" && COMPOSE+=("$f")
done < <(find . \( -name '*compose*.yml' -o -name '*compose*.yaml' \) -not -path './.git/*' | sort)
if [[ ${#COMPOSE[@]} -gt 0 ]]; then
  if python3 -I lint/check_compose.py "${COMPOSE[@]}"; then record compose PASS; else record compose FAIL; fi
else record compose "PASS (no files)"; fi

# 6. markdown
section "markdown"
if python3 -I lint/check_markdown.py .; then record markdown PASS; else record markdown FAIL; fi

# 7. code blocks inside the lessons (bash -n, yamllint, kubeconform)
section "lesson code blocks"
if KC_CMD="${KC[*]} -output text" python3 -I lint/check_blocks.py .; then record "lesson blocks" PASS; else record "lesson blocks" FAIL; fi

# Summary
section "summary"
fail=0
printf '%-32s %s\n' CHECK RESULT
for i in "${!NAMES[@]}"; do
  printf '%-32s %s\n' "${NAMES[$i]}" "${RESULTS[$i]}"
  [[ "${RESULTS[$i]}" == FAIL* ]] && fail=1
done
exit $fail

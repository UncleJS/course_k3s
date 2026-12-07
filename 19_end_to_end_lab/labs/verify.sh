#!/usr/bin/env bash
# SPDX-License-Identifier: CC-BY-NC-SA-4.0
# Copyright (C) 2026 UncleJS
#
# verify.sh — end-to-end lab check
# Module 19 · Lab | Course: Mastering k3s
# Licensed under CC BY-NC-SA 4.0 — https://creativecommons.org/licenses/by-nc-sa/4.0/

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash verify.sh --host <hostname> --ca <lab-ca.crt> [--prometheus <url>]

Checks every layer of the end-to-end lab (Module 19) and prints PASS/FAIL per
check: platform, Flux, workload, TLS, ingress, NetworkPolicy, Pod Security and
monitoring. Read-only, apart from one short-lived test pod in the "default"
namespace, which is deleted again. The Pod Security check in "podinfo" is a
server-side dry run and creates nothing.

Run it as the user whose kubeconfig points at the lab cluster.

Options:
  --host <name>        App hostname, e.g. podinfo.192.168.1.10.sslip.io
  --ca <file>          The exported lab CA certificate (Lesson 02)
  --prometheus <url>   Prometheus base URL for the monitoring checks
                       (default http://localhost:9090. If nothing answers
                       there, the script starts its own temporary
                       port-forward to kube-prometheus-stack and stops it
                       again at exit)
  -h, --help           Show this help and exit

Exit status: 0 if every check passed, 1 if any check failed, 2 if no check
failed but some were skipped (the result is INCOMPLETE, not a pass).
EOF
}

HOST=""
CA=""
PROM="http://localhost:9090"
PROM_SET=0
PF_PID=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --host) HOST="${2:-}"; shift 2 ;;
    --ca) CA="${2:-}"; shift 2 ;;
    --prometheus) PROM="${2:-}"; PROM_SET=1; shift 2 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done
[[ -n "$HOST" && -n "$CA" ]] || { usage >&2; exit 1; }
[[ -r "$CA" ]] || { echo "Cannot read CA file: $CA" >&2; exit 1; }
for tool in kubectl curl openssl; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done

NS=podinfo
PASS=0
FAIL=0
SKIP=0
GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'; RESET=$'\033[0m'
[[ -t 1 ]] || { GREEN=""; RED=""; YELLOW=""; RESET=""; }

pass() { echo "  ${GREEN}PASS${RESET} $1"; PASS=$((PASS + 1)); }
fail() { echo "  ${RED}FAIL${RESET} $1"; [[ -n "${2:-}" ]] && echo "       hint: $2"; FAIL=$((FAIL + 1)); }
skip() { echo "  ${YELLOW}SKIP${RESET} $1"; SKIP=$((SKIP + 1)); }
section() { printf '\n== %s ==\n' "$1"; }

# check "<description>" "<hint>" command...
check() {
  local desc="$1" hint="$2"
  shift 2
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc" "$hint"; fi
}

ready_condition() { # kind name namespace -> prints the Ready condition status
  kubectl get "$1" "$2" ${3:+-n "$3"} -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null
}
is_ready() { [[ "$(ready_condition "$@")" == "True" ]]; }

section "Platform"
check "cert-manager is running" "Lesson 02, step 2" \
  kubectl -n cert-manager rollout status deploy/cert-manager-webhook --timeout=5s
check "ClusterIssuer e2e-lab-ca is Ready" "kubectl describe clusterissuer e2e-lab-ca" \
  is_ready clusterissuer e2e-lab-ca
check "Prometheus Operator CRDs exist" "Lesson 02, step 4" \
  kubectl get crd servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com
check "Flux controllers are running" "Lesson 02, step 5" \
  kubectl -n flux-system rollout status deploy/kustomize-controller --timeout=5s

section "GitOps"
check "GitRepository e2e-lab is Ready" "kubectl describe gitrepository e2e-lab -n flux-system (URL, credentials)" \
  is_ready gitrepository e2e-lab flux-system
check "Kustomization podinfo is Ready" "kubectl describe kustomization podinfo -n flux-system" \
  is_ready kustomization podinfo flux-system
suspended="$(kubectl get kustomization podinfo -n flux-system -o jsonpath='{.spec.suspend}' 2>/dev/null || true)"
if [[ "$suspended" == "true" ]]; then
  fail "Kustomization podinfo is not suspended" "flux resume kustomization podinfo"
else
  pass "Kustomization podinfo is not suspended"
fi
rev="$(kubectl get kustomization podinfo -n flux-system -o jsonpath='{.status.lastAppliedRevision}' 2>/dev/null || true)"
[[ -n "$rev" ]] && echo "       applied revision: $rev"
owner="$(kubectl get deploy podinfo -n "$NS" -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}' 2>/dev/null || true)"
if [[ "$owner" == "podinfo" ]]; then
  pass "Deployment is managed by Flux"
else
  fail "Deployment is managed by Flux" "applied by hand? see Lesson 03, step 7 and Lesson 04"
fi

section "Workload"
check "Namespace enforces the restricted Pod Security Standard" "app/namespace.yaml labels" \
  bash -c "[[ \$(kubectl get ns $NS -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}') == restricted ]]"
desired="$(kubectl get deploy podinfo -n "$NS" -o jsonpath='{.spec.replicas}' 2>/dev/null || echo 0)"
available="$(kubectl get deploy podinfo -n "$NS" -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)"
if [[ "${desired:-0}" -gt 0 && "${available:-0}" == "$desired" ]]; then
  pass "Deployment has all $desired replicas available"
else
  fail "Deployment has all replicas available (${available:-0}/${desired:-0})" "kubectl describe deploy podinfo -n $NS; kubectl get events -n $NS"
fi
eps="$(kubectl get endpointslices -n "$NS" -l kubernetes.io/service-name=podinfo \
  -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' 2>/dev/null | grep -c '^true$' || true)"
if [[ "${eps:-0}" -gt 0 ]]; then
  pass "Service podinfo has $eps ready endpoint(s)"
else
  fail "Service podinfo has ready endpoints" "Service selector vs pod labels: kubectl get pods -n $NS --show-labels"
fi

section "TLS and Ingress"
check "Certificate podinfo is Ready" "kubectl describe certificate podinfo -n $NS" \
  is_ready certificate podinfo "$NS"
san="$(openssl s_client -connect "${HOST}:443" -servername "$HOST" </dev/null 2>/dev/null \
  | openssl x509 -noout -ext subjectAltName 2>/dev/null || true)"
if grep -q "DNS:${HOST}" <<<"$san"; then
  pass "Traefik serves a certificate for $HOST"
else
  fail "Traefik serves a certificate for $HOST" "TRAEFIK DEFAULT CERT? check Certificate dnsNames and Ingress tls.hosts"
fi
body="$(curl -s -m 10 --cacert "$CA" "https://${HOST}/" || true)"
if grep -q '"hostname"' <<<"$body"; then
  pass "HTTPS request returns podinfo JSON (certificate trusted via lab CA)"
else
  code="$(curl -s -o /dev/null -m 10 -w '%{http_code}' --cacert "$CA" "https://${HOST}/" || true)"
  fail "HTTPS request returns podinfo JSON (got HTTP ${code:-error})" "502/504: NetworkPolicy or Service port; 404: Ingress host; 503: no endpoints"
fi
redir="$(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "http://${HOST}/" || true)"
if [[ "$redir" =~ ^30[1278]\ https:// ]]; then
  pass "HTTP redirects to HTTPS ($redir)"
else
  fail "HTTP redirects to HTTPS (got: ${redir:-no answer})" "Ingress podinfo-http-redirect and Middleware redirect-https"
fi

section "Security"
# A NetworkPolicy block shows as a connect timeout (curl exit 28) when packets
# are dropped, or as a fast refusal (curl exit 7) when kube-router rejects them.
# Both count as blocked (a Service with no ready endpoints is also refused with
# exit 7, but the Workload section above already fails in that case). Any other failure (e.g. exit 6, DNS failed) means the
# test itself did not work.
kubectl delete pod e2e-verify-nettest -n default --ignore-not-found >/dev/null 2>&1 || true
nettest="$(kubectl run e2e-verify-nettest -n default --rm -i --restart=Never --quiet \
  --image=curlimages/curl:8.23.0 --command -- \
  sh -c "curl -s -o /dev/null -m 5 -w '%{http_code}' http://podinfo.${NS}.svc.cluster.local/; echo \" rc=\$?\"" 2>/dev/null || true)"
if [[ "$nettest" == *"rc=28"* || "$nettest" == *"rc=7"* ]]; then
  pass "Pods outside the allow list cannot reach podinfo"
elif [[ "$nettest" == *"rc=0"* ]]; then
  fail "Pods outside the allow list cannot reach podinfo (got HTTP ${nettest%% *})" "is NetworkPolicy enforced? k3s must run without --disable-network-policy"
else
  fail "NetworkPolicy test did not run cleanly (got: ${nettest:-no output})" "curl exit 6 = DNS failed; kubectl get pods -n default"
fi
kubectl delete pod e2e-verify-nettest -n default --ignore-not-found >/dev/null 2>&1 || true
psa="$(kubectl run e2e-verify-root -n "$NS" --image=busybox:1.38 --restart=Never \
  --dry-run=server -- true 2>&1 || true)"
if [[ "$psa" == *"violates PodSecurity"* ]]; then
  pass "Pod Security rejects a non-hardened pod"
else
  fail "Pod Security rejects a non-hardened pod (got: ${psa:-no output})" "namespace label pod-security.kubernetes.io/enforce=restricted"
fi

section "Monitoring"
if [[ $PROM_SET -eq 0 ]] && ! curl -fs -m 5 -o /dev/null "${PROM}/-/ready"; then
  # No port-forward running (the ones from Lesson 02 are often gone by now):
  # start a temporary one and stop it when the script exits.
  kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090 >/dev/null 2>&1 &
  PF_PID=$!
  trap 'kill "$PF_PID" 2>/dev/null || true' EXIT
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -fs -m 2 -o /dev/null "${PROM}/-/ready" && break
    sleep 1
  done
fi
if curl -fs -m 5 -o /dev/null "${PROM}/-/ready"; then
  q() { curl -s -m 10 "${PROM}/api/v1/query" --data-urlencode "query=$1"; }
  up="$(q 'sum(up{namespace="podinfo",job="podinfo"})' || true)"
  if [[ "$up" =~ \"value\":\[[0-9.]+,\"([0-9]+)\"\] ]] && [[ "${BASH_REMATCH[1]}" -gt 0 ]]; then
    pass "Prometheus scrapes ${BASH_REMATCH[1]} podinfo target(s)"
  else
    fail "Prometheus scrapes podinfo" "Prometheus → Status → Targets; ServiceMonitor port name; NetworkPolicy allow-prometheus-scrape"
  fi
  rules="$(curl -s -m 10 "${PROM}/api/v1/rules?type=alert" || true)"
  missing=""
  for a in PodinfoDown PodinfoHighErrorRate PodinfoHighLatency; do
    grep -q "\"name\":\"$a\"" <<<"$rules" || missing="$missing $a"
  done
  if [[ -z "$missing" ]]; then
    pass "Prometheus loaded the three podinfo alert rules"
  else
    fail "Prometheus loaded the podinfo alert rules (missing:$missing)" "kubectl get prometheusrule -n $NS; Prometheus ruleSelector"
  fi
  firing="$(q 'count(ALERTS{alertname=~"Podinfo.*",alertstate="firing"})' || true)"
  if [[ "$firing" =~ \"value\":\[[0-9.]+,\"([0-9]+)\"\] ]]; then
    fail "No podinfo alerts are firing (${BASH_REMATCH[1]} firing)" "http://localhost:9093 (Alertmanager)"
  else
    pass "No podinfo alerts are firing"
  fi
else
  skip "Prometheus not reachable at $PROM (kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090)"
fi
check "Grafana dashboard ConfigMap exists" "app/dashboard-configmap.yaml, namespace monitoring" \
  kubectl get configmap podinfo-dashboard -n monitoring

printf '\n== Summary ==\n  %s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -gt 0 ]]; then
  exit 1
elif [[ $SKIP -gt 0 ]]; then
  echo "  ${YELLOW}INCOMPLETE${RESET}: $SKIP check(s) skipped, so this is NOT a pass. Fix the SKIP lines above and run again."
  exit 2
fi
exit 0

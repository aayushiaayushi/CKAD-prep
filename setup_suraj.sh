#!/usr/bin/env bash
#
# setup.sh - Prepare, reset, or clean up the CKAD exam-preparation labs.
#
# Usage:
#   ./setup.sh <lab>... | all              Set up lab(s)            e.g. ./setup.sh 01 07
#   ./setup.sh --reset <lab>... | all      Delete + set up again (also restores lab files
#                                          you edited, e.g. lab 03 pod.yaml, lab 04 manifest)
#   ./setup.sh --cleanup <lab>... | all    Delete lab resources (README "Cleanup" step)
#   ./setup.sh --check                     Check prerequisites only
#   ./setup.sh --install-ingress           Install ingress-nginx for kind (labs 07/08)
#   ./setup.sh --list                      List labs
#
# Lab ids may be written as 1, 01, lab01 or 01-secret-env.
# Environment: TIMEOUT=180s (rollout wait timeout)
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABS="$ROOT/labs"
STATE="$ROOT/.ckad-state"
TIMEOUT="${TIMEOUT:-180s}"
KIND_INGRESS_URL="https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml"

if [ -t 1 ]; then R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; B=$'\033[1;34m'; D=$'\033[2m'; N=$'\033[0m'
else R=; G=; Y=; B=; D=; N=; fi

ok()   { printf '  %s✔%s %s\n' "$G" "$N" "$*"; }
warn() { printf '  %s!%s %s\n' "$Y" "$N" "$*"; }
note() { printf '  %s%s%s\n' "$D" "$*" "$N"; }
die()  { printf '%sERROR:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

lab_ns() {
  case "$1" in
    01) echo ckad-secret ;;      02) echo ckad-rollout ;;   03) echo ckad-pod-cpu ;;
    04) echo ckad-api ;;         05) echo ckad-container ;; 06) echo ckad-cron ;;
    07) echo ckad-ingress ;;     08) echo ckad-ingress-fix ;; 09) echo ckad-canary ;;
    10) echo ckad-security ;;    11) echo ckad-network ;;   12) echo "" ;;
    13) echo ckad-rbac ;;        14) echo ckad-workload-sa ;; 15) echo ckad-probe ;;
    16) echo ckad-nodeport ;;    17) echo ckad-resources ;;
  esac
}

lab_dir() { local d; for d in "$LABS/$1"-*; do [ -d "$d" ] && { echo "$d"; return 0; }; done; return 1; }

norm() {
  local s="${1#lab}"; s="${s#-}"
  s="$(printf '%s' "$s" | sed -E 's/^([0-9]+).*/\1/')"
  case "$s" in ''|*[!0-9]*) return 1 ;; esac
  s=$((10#$s)); { [ "$s" -ge 1 ] && [ "$s" -le 17 ]; } || return 1
  printf '%02d' "$s"
}

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }

list_labs() {
  local n d
  for n in $(seq -w 1 17); do
    d="$(lab_dir "$n" || true)"
    printf '  %s  %-32s ns: %s\n' "$n" "$(basename "${d:-?}")" "$(lab_ns "$n" || true)"
  done
}

# ---------------------------------------------------------------- prerequisites
check_cluster() {
  command -v kubectl >/dev/null 2>&1 || die "kubectl not found in PATH"
  local ctx; ctx="$(kubectl config current-context 2>/dev/null || echo '<none>')"
  kubectl cluster-info --request-timeout=8s >/dev/null 2>&1 \
    || die "Cannot reach the Kubernetes API (current context: $ctx). Configure kubectl first."
  ok "Connected to cluster (context: $ctx)"
  SERVER_MINOR="$(kubectl version -o json 2>/dev/null | tr -d ' \n' \
    | sed -n 's/.*"serverVersion":{[^}]*"minor":"\([0-9]*\).*/\1/p')"
  [ -n "$SERVER_MINOR" ] && ok "Server version: v1.$SERVER_MINOR"
}

check_ingress() {
  if kubectl get ingressclass nginx >/dev/null 2>&1 \
     && kubectl -n ingress-nginx get deploy ingress-nginx-controller >/dev/null 2>&1; then
    if kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=120s >/dev/null 2>&1; then
      ok "IngressClass 'nginx' and ingress-nginx controller are ready"
    else
      warn "ingress-nginx controller exists but is not ready: kubectl -n ingress-nginx get pods"
    fi
  else
    warn "IngressClass 'nginx' / ingress-nginx controller not found (needed for labs 07/08)."
    note "On kind run: ./setup.sh --install-ingress   (other clusters: install ingress-nginx for your provider)"
  fi
}

check_cni_hint() {
  local cni
  cni="$(kubectl -n kube-system get pods -o jsonpath='{.items[*].metadata.name}' 2>/dev/null \
        | tr ' ' '\n' | grep -Eo '^(calico|cilium|antrea|weave|kube-router|canal|kindnet|flannel)' | sort -u | tr '\n' ' ' || true)"
  note "CNI pods detected: ${cni:-unknown}. Lab 11 needs a CNI that enforces NetworkPolicy;"
  note "validate.sh 11 actively tests enforcement and will tell you if it is not enforced."
}

install_ingress() {
  check_cluster
  echo "${B}Installing ingress-nginx (kind provider manifest)${N}"
  if [ -z "$(kubectl get nodes -l ingress-ready=true -o name 2>/dev/null)" ]; then
    local node; node="$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')"
    kubectl label node "$node" ingress-ready=true --overwrite >/dev/null
    ok "Labelled node $node with ingress-ready=true (required by the kind manifest's nodeSelector)"
  fi
  kubectl apply -f "$KIND_INGRESS_URL"
  kubectl -n ingress-nginx wait --for=condition=Ready pod \
    -l app.kubernetes.io/component=controller --timeout=300s
  check_ingress
}

# ---------------------------------------------------------------- helpers
apply_file() { kubectl apply -f "$1" >/dev/null && ok "Applied ${1#$ROOT/}"; }

wait_deployments() {
  local ns="$1" d
  for d in $(kubectl -n "$ns" get deploy -o name 2>/dev/null); do
    if kubectl -n "$ns" rollout status "$d" --timeout="$TIMEOUT" >/dev/null 2>&1; then
      ok "$d is ready"
    else
      warn "$d not ready after $TIMEOUT - inspect: kubectl -n $ns get pods; kubectl -n $ns describe pods"
    fi
  done
}

# snapshot <file> <namespace> <kind>...  -> records uid/resourceVersion so validate.sh
# can prove "existing objects were not modified, deleted or replaced".
snapshot() {
  local file="$STATE/$1" ns="$2" kind; shift 2
  mkdir -p "$STATE"; : > "$file"
  for kind in "$@"; do
    kubectl -n "$ns" get "$kind" -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.uid}{" "}{.metadata.resourceVersion}{"\n"}{end}' \
      | while read -r name uid rv; do
          [ -n "$name" ] && echo "$ns $kind/$name $uid $rv"
        done >> "$file"
  done
  ok "Recorded baseline of original objects (${file#$ROOT/})"
}

restore_file() {  # restore a lab file the user is expected to edit
  local f="$1"
  if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if ! git -C "$ROOT" diff --quiet -- "$f" 2>/dev/null; then
      git -C "$ROOT" checkout -- "$f" && ok "Restored original ${f#$ROOT/}"
    fi
  else
    note "Not a git checkout - cannot restore ${f#$ROOT/} automatically"
  fi
}

# ---------------------------------------------------------------- setup per lab
setup_lab() {
  local n="$1" dir ns
  dir="$(lab_dir "$n")" || die "Lab $n directory not found"
  ns="$(lab_ns "$n")"
  printf '\n%s== Setting up lab %s (%s) ==%s\n' "$B" "$n" "$(basename "$dir")" "$N"

  case "$n" in
    03)
      apply_file "$dir/setup.yaml"
      note "Task file: ${dir#$ROOT/}/pod.yaml (inspect: kubectl -n $ns get limitrange cpu-constraints -o yaml)"
      ;;
    04)
      apply_file "$dir/setup.yaml"
      note "Applying deprecated-deployment.yaml - this is EXPECTED to fail:"
      if kubectl apply -f "$dir/deprecated-deployment.yaml" 2>&1 | sed 's/^/      /'; then
        warn "The deprecated manifest was accepted - this cluster still serves the old API"
      else
        ok "Starting condition reached (manifest rejected by the API server)"
      fi
      ;;
    06)
      kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
      ok "Namespace $ns ready"
      ;;
    07|08)
      check_ingress
      apply_file "$dir/setup.yaml"
      wait_deployments "$ns"
      ;;
    11)
      check_cni_hint
      apply_file "$dir/setup.yaml"
      wait_deployments "$ns"
      kubectl -n "$ns" wait --for=condition=Ready pod/client --timeout="$TIMEOUT" >/dev/null 2>&1 \
        && ok "pod/client is ready" || warn "pod/client not ready yet"
      snapshot lab11-networkpolicies.txt "$ns" networkpolicy
      ;;
    12)
      command -v docker >/dev/null 2>&1 || die "docker CLI not found (required for lab 12)"
      docker version >/dev/null 2>&1 || die "Docker daemon not reachable (required for lab 12)"
      ok "Docker is available"
      note "Work in: ${dir#$ROOT/}   (build ckad-web:v1 and save it to ckad-web-v1.tar there)"
      return 0
      ;;
    13)
      if [ -n "${SERVER_MINOR:-}" ]; then
        local skew=$(( SERVER_MINOR - 34 )); [ "$skew" -lt 0 ] && skew=$(( -skew ))
        [ "$skew" -gt 1 ] && warn "Lab image alpine/kubectl:1.34.1 is outside the supported skew of v1.$SERVER_MINOR (still usually works for 'get pods')."
      fi
      apply_file "$dir/setup.yaml"
      wait_deployments "$ns"
      { snapshot lab13-rbac.txt "$ns" role rolebinding serviceaccount; } >/dev/null
      grep -v ' serviceaccount/default ' "$STATE/lab13-rbac.txt" > "$STATE/lab13-rbac.tmp" || true
      mv "$STATE/lab13-rbac.tmp" "$STATE/lab13-rbac.txt"
      ok "Recorded baseline of ServiceAccounts/Roles/RoleBindings (.ckad-state/lab13-rbac.txt)"
      ;;
    *)
      apply_file "$dir/setup.yaml"
      wait_deployments "$ns"
      ;;
  esac
  note "Next: read ${dir#$ROOT/}/README.md (Question + Expectation), solve, then run ./validate.sh $n"
}

# ---------------------------------------------------------------- cleanup per lab
cleanup_lab() {
  local n="$1" restore="${2:-0}" dir ns
  dir="$(lab_dir "$n")" || die "Lab $n directory not found"
  ns="$(lab_ns "$n")"
  printf '\n%s== Cleaning up lab %s (%s) ==%s\n' "$B" "$n" "$(basename "$dir")" "$N"
  if [ -n "$ns" ]; then
    if kubectl get namespace "$ns" >/dev/null 2>&1; then
      kubectl delete namespace "$ns" --wait=true --timeout=180s >/dev/null && ok "Deleted namespace $ns"
    else
      note "Namespace $ns not present"
    fi
  fi
  case "$n" in
    04) kubectl delete namespace ckad-xyz --ignore-not-found >/dev/null 2>&1 || true
        [ "$restore" = 1 ] && restore_file "$dir/deprecated-deployment.yaml" ;;
    03) [ "$restore" = 1 ] && restore_file "$dir/pod.yaml" ;;
    11) rm -f "$STATE/lab11-networkpolicies.txt" ;;
    13) rm -f "$STATE/lab13-rbac.txt" ;;
    12) if command -v docker >/dev/null 2>&1; then
          docker rm -f ckad-web-test ckad-web-validate >/dev/null 2>&1 || true
          docker image rm ckad-web:v1 >/dev/null 2>&1 && ok "Removed image ckad-web:v1" || true
        fi
        rm -f "$dir/ckad-web-v1.tar" && ok "Removed ${dir#$ROOT/}/ckad-web-v1.tar" ;;
  esac
  return 0
}

# ---------------------------------------------------------------- main
MODE=setup; SEL=""
[ $# -eq 0 ] && { usage; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    -r|--reset)       MODE=reset ;;
    -c|--cleanup)     MODE=cleanup ;;
    --check)          MODE=check ;;
    --install-ingress) install_ingress; exit 0 ;;
    -l|--list)        list_labs; exit 0 ;;
    -h|--help)        usage; exit 0 ;;
    all)              SEL="$(seq -w 1 17 | tr '\n' ' ')" ;;
    *)                n="$(norm "$1")" || die "Unknown lab '$1' (use 01-17 or 'all')"; SEL="$SEL $n" ;;
  esac
  shift
done

if [ "$MODE" = check ]; then
  echo "${B}Prerequisite check${N}"
  check_cluster; check_ingress; check_cni_hint
  if command -v docker >/dev/null 2>&1 && docker version >/dev/null 2>&1; then ok "Docker available (lab 12)"; else warn "Docker not available (only needed for lab 12)"; fi
  exit 0
fi

[ -z "${SEL// /}" ] && die "No lab selected (e.g. ./setup.sh 01 or ./setup.sh all)"

needs_cluster=0
for n in $SEL; do if [ "$n" != 12 ]; then needs_cluster=1; fi; done
if [ "$needs_cluster" = 1 ]; then check_cluster; fi

for n in $SEL; do
  case "$MODE" in
    setup)   setup_lab "$n" ;;
    cleanup) cleanup_lab "$n" 0 ;;
    reset)   cleanup_lab "$n" 1; setup_lab "$n" ;;
  esac
done
printf '\n%sDone.%s\n' "$G" "$N"

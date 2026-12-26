#!/usr/bin/env bash
#
# validate.sh - Validate your solutions for the CKAD exam-preparation labs.
#
# Usage:
#   ./validate.sh <lab>... | all     e.g. ./validate.sh 01 11      ./validate.sh all
#
# Lab ids may be written as 1, 01, lab01 or 01-secret-env.
# "all" validates every lab whose namespace exists (labs not set up are skipped).
#
# Environment:
#   TIMEOUT=90s     rollout / wait timeout
#   SKIP_LIVE=1     skip live traffic tests (curl through ingress, docker run,
#                   NetworkPolicy connectivity probes, liveness observation)
#   PROBE_WAIT=30   seconds to observe the liveness probe in lab 15
#
# Exit code: 0 if no check failed, 1 otherwise.
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABS="$ROOT/labs"
STATE="$ROOT/.ckad-state"
TIMEOUT="${TIMEOUT:-90s}"
SKIP_LIVE="${SKIP_LIVE:-0}"
PROBE_WAIT="${PROBE_WAIT:-30}"
ALL_MODE=0

if [ -t 1 ]; then R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'; B=$'\033[1;34m'; D=$'\033[2m'; N=$'\033[0m'
else R=; G=; Y=; B=; D=; N=; fi

PASS=0; FAIL=0; WARN=0; SKIP=0; SUMMARY=""; BG_PIDS=""
cleanup_bg() { local p; for p in $BG_PIDS; do kill "$p" 2>/dev/null; done; docker rm -f ckad-web-validate >/dev/null 2>&1 || true; }
trap cleanup_bg EXIT
trap 'cleanup_bg; exit 130' INT TERM

# ------------------------------------------------------------------ reporting
pass() { PASS=$((PASS+1)); printf '  %s[PASS]%s %s\n' "$G" "$N" "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  %s[FAIL]%s %s\n' "$R" "$N" "$1"; [ -n "${2:-}" ] && printf '         %s%s%s\n' "$D" "$2" "$N"; return 0; }
warn() { WARN=$((WARN+1)); printf '  %s[WARN]%s %s\n' "$Y" "$N" "$1"; [ -n "${2:-}" ] && printf '         %s%s%s\n' "$D" "$2" "$N"; return 0; }
skip() { SKIP=$((SKIP+1)); printf '  %s[SKIP]%s %s\n' "$D" "$N" "$1"; }
info() { printf '         %s%s%s\n' "$D" "$1" "$N"; }

eq()    { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected: '$3'   got: '${2:-<empty>}'"; fi; }
ge()    { if [ -n "$2" ] && [ "$2" -ge "$3" ] 2>/dev/null; then pass "$1"; else fail "$1" "expected >= $3, got '${2:-<empty>}'"; fi; }
has()   { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1" "'$3' not found in: ${2:-<empty>}" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1" "found '$3'" ;; *) pass "$1" ;; esac; }
run_ok(){ local d="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d" "failed: $*"; fi; }

# ------------------------------------------------------------------ kubectl helpers
jp()     { kubectl -n "$1" get "$2" -o "jsonpath=$3" 2>/dev/null; }
exists() { kubectl -n "$1" get "$2" >/dev/null 2>&1; }
must_exist() {
  if exists "$1" "$2"; then pass "$2 exists"; return 0; fi
  fail "$2 exists" "not found in namespace $1"; return 1
}
need_ns() {
  kubectl get namespace "$1" >/dev/null 2>&1 && return 0
  skip "Namespace $1 not found - run ./setup.sh $LAB first"; return 1
}
rollout() {
  if kubectl -n "$1" rollout status "$2" --timeout="$TIMEOUT" >/dev/null 2>&1; then
    pass "Rollout of $2 completed"; return 0
  fi
  fail "Rollout of $2 completed" "not complete after $TIMEOUT - kubectl -n $1 get pods; kubectl -n $1 describe pods"; return 1
}
# map_of <ns> <resource> <go-template map path>  ->  k=v,k=v  (usable as a label selector)
map_of() {
  local s
  s="$(kubectl -n "$1" get "$2" -o go-template="{{range \$k,\$v := $3}}{{\$k}}={{\$v}},{{end}}" 2>/dev/null)"
  printf '%s' "${s%,}"
}
# pod_rows <ns> [selector]  ->  name|ready|image|serviceAccount|restarts  for live (non-terminating) Pods
POD_JP='{range .items[*]}{.metadata.deletionTimestamp}{"|"}{.status.phase}{"|"}{.metadata.name}{"|"}{range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"|"}{.spec.containers[0].image}{"|"}{.spec.serviceAccountName}{"|"}{.status.containerStatuses[0].restartCount}{"\n"}{end}'
pod_rows() {
  if [ -n "${2:-}" ]; then kubectl -n "$1" get pods -l "$2" -o "jsonpath=$POD_JP" 2>/dev/null
  else kubectl -n "$1" get pods -o "jsonpath=$POD_JP" 2>/dev/null; fi \
  | awk -F'|' '$1=="" && $2!="Succeeded" && $2!="Failed" && $3!="" {print $3"|"$4"|"$5"|"$6"|"$7}'
}
count_rows()  { printf '%s\n' "$1" | awk 'NF{c++} END{print c+0}'; }
count_ready() { printf '%s\n' "$1" | awk -F'|' '$2=="True"{c++} END{print c+0}'; }
count_image() { printf '%s\n' "$1" | awk -F'|' -v i="$2" '$3==i{c++} END{print c+0}'; }
ready_endpoints() {
  kubectl -n "$1" get endpointslice -l "kubernetes.io/service-name=$2" \
    -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' 2>/dev/null | grep -c '^true$'
}
newest_pod() {
  kubectl -n "$1" get pods -l "$2" --sort-by=.metadata.creationTimestamp \
    -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | awk '{print $NF}'
}
names_sorted() { kubectl -n "$1" get "$2" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//'; }
can_i() { kubectl auth can-i "$1" "$2" -n "$3" --as="$4" 2>/dev/null | awk 'NR==1{print $1}'; }

# compare objects against the uid/resourceVersion baseline recorded by setup.sh
check_snapshot() {
  local f="$STATE/$1" ns ref uid rv cur bad=0
  if [ ! -f "$f" ]; then info "No baseline .ckad-state/$1 (lab not set up via setup.sh) - structural checks only"; return; fi
  while read -r ns ref uid rv; do
    [ -z "${ref:-}" ] && continue
    cur="$(kubectl -n "$ns" get "$ref" -o jsonpath='{.metadata.uid} {.metadata.resourceVersion}' 2>/dev/null)"
    if [ "$cur" != "$uid $rv" ]; then bad=1; fail "$ref untouched since setup" "it was modified, deleted or re-created"; fi
  done < "$f"
  [ "$bad" = 0 ] && pass "Original objects untouched since setup (uid/resourceVersion match baseline)"
}

# live HTTP request through the ingress-nginx controller (port-forward to the controller Service)
ingress_curl() {
  local host="$1" needle="$2" port out="" code="" i pf
  [ "$SKIP_LIVE" = 1 ] && { skip "Live request to http://$host/ (SKIP_LIVE=1)"; return; }
  command -v curl >/dev/null 2>&1 || { skip "Live request to http://$host/ (curl not installed)"; return; }
  kubectl -n ingress-nginx get svc ingress-nginx-controller >/dev/null 2>&1 \
    || { skip "Live request to http://$host/ (Service ingress-nginx/ingress-nginx-controller not found)"; return; }
  port=$((18000 + RANDOM % 2000))
  kubectl -n ingress-nginx port-forward --address 127.0.0.1 svc/ingress-nginx-controller "$port:80" >/dev/null 2>&1 &
  pf=$!; BG_PIDS="$BG_PIDS $pf"
  for i in $(seq 1 20); do curl --noproxy '*' -s -o /dev/null --max-time 1 "http://127.0.0.1:$port/" && break; sleep 0.5; done
  for i in 1 2 3 4 5; do
    out="$(curl --noproxy '*' -s -i --max-time 5 --resolve "$host:$port:127.0.0.1" "http://$host:$port/" 2>/dev/null)"
    code="$(printf '%s\n' "$out" | head -n1 | awk '{print $2}')"
    [ "$code" = 200 ] && break; sleep 2
  done
  kill "$pf" 2>/dev/null; wait "$pf" 2>/dev/null
  eq "curl http://$host/ through ingress-nginx returns HTTP 200" "$code" 200
  has "Response body contains '$needle'" "$out" "$needle"
}

# ================================================================== labs
lab01() {
  local ns=ckad-secret d=deployment/postgres-client s=secret/postgres-credentials e lits
  need_ns $ns || return
  if must_exist $ns $s; then
    eq "Secret key 'database' = inventory"   "$(jp $ns $s '{.data.database}' | base64 --decode 2>/dev/null)" inventory
    eq "Secret key 'password' = ckad-password" "$(jp $ns $s '{.data.password}' | base64 --decode 2>/dev/null)" ckad-password
  fi
  must_exist $ns $d || return
  e='{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_DB")]'
  eq "POSTGRES_DB -> secretKeyRef name postgres-credentials" "$(jp $ns $d "$e.valueFrom.secretKeyRef.name}")" postgres-credentials
  eq "POSTGRES_DB -> secretKeyRef key database"              "$(jp $ns $d "$e.valueFrom.secretKeyRef.key}")" database
  e='{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_PASSWORD")]'
  eq "POSTGRES_PASSWORD -> secretKeyRef name postgres-credentials" "$(jp $ns $d "$e.valueFrom.secretKeyRef.name}")" postgres-credentials
  eq "POSTGRES_PASSWORD -> secretKeyRef key password"              "$(jp $ns $d "$e.valueFrom.secretKeyRef.key}")" password
  lits="$(jp $ns $d '{.spec.template.spec.containers[*].env[*].value}')"
  lacks "No database name left in env[].value" "$lits" inventory
  lacks "No password left in env[].value"      "$lits" ckad-password
  rollout $ns $d || return
  eq "1 Pod Ready" "$(count_ready "$(pod_rows $ns app=postgres-client)")" 1
  run_ok "Running Pod sees POSTGRES_DB=inventory and POSTGRES_PASSWORD=ckad-password" \
    kubectl -n $ns exec deploy/postgres-client -- sh -c 'test "$POSTGRES_DB" = inventory && test "$POSTGRES_PASSWORD" = ckad-password'
}

lab02() {
  local ns=ckad-rollout d=deployment/frontend imgs
  need_ns $ns || return; must_exist $ns $d || return
  eq "Strategy type is RollingUpdate" "$(jp $ns $d '{.spec.strategy.type}')" RollingUpdate
  eq "maxUnavailable is 1"            "$(jp $ns $d '{.spec.strategy.rollingUpdate.maxUnavailable}')" 1
  eq "maxSurge is 2"                  "$(jp $ns $d '{.spec.strategy.rollingUpdate.maxSurge}')" 2
  imgs="$(kubectl -n $ns get rs -l app=frontend -o jsonpath='{range .items[*]}{.spec.template.spec.containers[*].image}{"\n"}{end}' 2>/dev/null)"
  has "A revision with nginx:1.25-alpine exists (update was performed)" "$imgs" "nginx:1.25-alpine"
  ge  "Deployment revision >= 3 (update + rollback)" "$(jp $ns $d '{.metadata.annotations.deployment\.kubernetes\.io/revision}')" 3
  eq  "Current image is nginx:1.24-alpine (rolled back)" "$(jp $ns $d '{.spec.template.spec.containers[?(@.name=="nginx")].image}')" nginx:1.24-alpine
  rollout $ns $d && eq "4/4 replicas ready" "$(jp $ns $d '{.status.readyReplicas}')" 4
}

lab03() {
  local ns=ckad-pod-cpu p=pod/worker f="$LABS/03-pod-resource-constraint/pod.yaml" c='{.spec.containers[?(@.name=="worker")].resources'
  need_ns $ns || return
  if must_exist $ns limitrange/cpu-constraints; then
    eq "LimitRange max CPU unchanged (1)" "$(jp $ns limitrange/cpu-constraints '{.spec.limits[?(@.type=="Container")].max.cpu}')" 1
  fi
  must_exist $ns $p || return
  eq "CPU request unchanged (200m)"               "$(jp $ns $p "$c.requests.cpu}")" 200m
  eq "CPU limit = half of LimitRange max (500m)"  "$(jp $ns $p "$c.limits.cpu}")" 500m
  run_ok "Pod worker is Ready" kubectl -n $ns wait --for=condition=Ready $p --timeout="$TIMEOUT"
  if [ -f "$f" ]; then
    if grep -q 'limits:' "$f" && grep -Eq "cpu:[[:space:]]*[\"']?(500m|0\.5)[\"']?[[:space:]]*$" "$f" && grep -Eq 'cpu:[[:space:]]*"?200m"?' "$f"; then
      pass "pod.yaml was updated (limits.cpu 500m, requests.cpu 200m kept)"
    else
      warn "pod.yaml does not contain the CPU limit" "The task says to create the Pod from the updated pod.yaml"
    fi
  fi
}

lab04() {
  local ns=ckad-api d=deployment/legacy-web f="$LABS/04-deprecated-api/deprecated-deployment.yaml"
  need_ns $ns || return
  must_exist $ns $d || { info "Fix deprecated-deployment.yaml (apps/v1, selector, namespace ckad-api) and apply it"; return; }
  eq "Selector matchLabels app=legacy-web"   "$(jp $ns $d '{.spec.selector.matchLabels.app}')" legacy-web
  eq "Pod template label app=legacy-web"     "$(jp $ns $d '{.spec.template.metadata.labels.app}')" legacy-web
  eq "replicas = 2"                          "$(jp $ns $d '{.spec.replicas}')" 2
  eq "Image nginx:1.25-alpine"               "$(jp $ns $d '{.spec.template.spec.containers[0].image}')" nginx:1.25-alpine
  rollout $ns $d && eq "2 Pods ready" "$(jp $ns $d '{.status.readyReplicas}')" 2
  if [ -f "$f" ]; then
    if grep -Eq '^apiVersion:[[:space:]]*apps/v1[[:space:]]*$' "$f"; then pass "Manifest file uses apps/v1"; else warn "Manifest file still not apps/v1"; fi
    if grep -q 'matchLabels' "$f"; then pass "Manifest file has spec.selector.matchLabels"; else warn "Manifest file has no selector"; fi
    if grep -Eq 'namespace:[[:space:]]*ckad-api' "$f"; then pass "Manifest file targets namespace ckad-api"
    else warn "Manifest file still targets another namespace (original file says ckad-xyz)"; fi
  fi
}

lab05() {
  local ns=ckad-container d=deployment/api rows
  need_ns $ns || return; must_exist $ns $d || return
  eq "Exactly one container, named web-container" "$(jp $ns $d '{.spec.template.spec.containers[*].name}')" web-container
  eq "Image is nginx:1.25-alpine"                 "$(jp $ns $d '{.spec.template.spec.containers[0].image}')" nginx:1.25-alpine
  rollout $ns $d || return
  rows="$(pod_rows $ns app=api)"
  eq "1 Pod Ready" "$(count_ready "$rows")" 1
  eq "Running Pod uses nginx:1.25-alpine" "$(count_image "$rows" nginx:1.25-alpine)" "$(count_rows "$rows")"
}

lab06() {
  local ns=ckad-cron cj=cronjob/half-hour-report j=job/manual-test t='{.spec.jobTemplate.spec.template.spec'
  local cmd args want="/bin/sh -c date; echo Hello from the Kubernetes cluster" owner ann ok i succ reason
  need_ns $ns || return
  if must_exist $ns $cj; then
    eq "Schedule is */30 * * * *"           "$(jp $ns $cj '{.spec.schedule}')" '*/30 * * * *'
    eq "successfulJobsHistoryLimit = 3"     "$(jp $ns $cj '{.spec.successfulJobsHistoryLimit}')" 3
    eq "failedJobsHistoryLimit = 1"         "$(jp $ns $cj '{.spec.failedJobsHistoryLimit}')" 1
    eq "jobTemplate activeDeadlineSeconds = 3" "$(jp $ns $cj '{.spec.jobTemplate.spec.activeDeadlineSeconds}')" 3
    eq "Single container named sp"          "$(jp $ns $cj "$t.containers[*].name}")" sp
    eq "Image busybox:1.28"                 "$(jp $ns $cj "$t.containers[0].image}")" busybox:1.28
    eq "restartPolicy Never"                "$(jp $ns $cj "$t.restartPolicy}")" Never
    cmd="$(jp $ns $cj "$t.containers[0].command[*]}")"; args="$(jp $ns $cj "$t.containers[0].args[*]}")"
    if [ "$cmd" = "$want" ] && [ -z "$args" ]; then
      pass "command = [/bin/sh, -c, date; echo Hello from the Kubernetes cluster]"
    elif [ "${cmd:+$cmd }$args" = "$want" ]; then
      warn "Command is split between command and args" "Expectation asks for it all in 'command'"
    else
      fail "command = [/bin/sh, -c, date; echo Hello from the Kubernetes cluster]" "got command='$cmd' args='$args'"
    fi
  fi
  must_exist $ns $j || { info "Create it: kubectl -n $ns create job --from=cronjob/half-hour-report manual-test"; return; }
  owner="$(jp $ns $j '{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}')"
  ann="$(jp $ns $j '{.metadata.annotations.cronjob\.kubernetes\.io/instantiate}')"
  if [ "$owner" = "CronJob/half-hour-report" ] || [ "$ann" = manual ]; then
    pass "Job manual-test was created from CronJob half-hour-report"
  else
    fail "Job manual-test was created from CronJob half-hour-report" "use: kubectl create job --from=cronjob/half-hour-report manual-test"
  fi
  eq "Job uses container sp / busybox:1.28" "$(jp $ns $j '{.spec.template.spec.containers[0].name}/{.spec.template.spec.containers[0].image}')" "sp/busybox:1.28"
  for i in $(seq 1 15); do
    succ="$(jp $ns $j '{.status.succeeded}')"; reason="$(jp $ns $j '{.status.conditions[?(@.type=="Failed")].reason}')"
    { [ "${succ:-0}" -ge 1 ] 2>/dev/null || [ -n "$reason" ]; } && break; sleep 2
  done
  if [ "${succ:-0}" -ge 1 ] 2>/dev/null; then
    pass "Job manual-test completed"
    has "Job log contains the greeting" "$(kubectl -n $ns logs $j 2>/dev/null)" "Hello from the Kubernetes cluster"
  elif [ "$reason" = DeadlineExceeded ]; then
    warn "Job manual-test failed with DeadlineExceeded" "Expected on slow Pod start (3s deadline, see README); the spec itself is correct"
  else
    warn "Job manual-test has not completed (${reason:-still running})"
  fi
}

lab07() {
  local ns=ckad-ingress i=ingress/web r='{.spec.rules[0].http.paths[0]'
  need_ns $ns || return; must_exist $ns $i || return
  eq "ingressClassName nginx"       "$(jp $ns $i '{.spec.ingressClassName}')" nginx
  eq "Single rule for host ckad.local" "$(jp $ns $i '{.spec.rules[*].host}')" ckad.local
  eq "Path /"                        "$(jp $ns $i '{.spec.rules[0].http.paths[*].path}')" /
  eq "pathType Prefix"               "$(jp $ns $i "$r.pathType}")" Prefix
  eq "Backend Service web"           "$(jp $ns $i "$r.backend.service.name}")" web
  eq "Backend port 80"               "$(jp $ns $i "$r.backend.service.port.number}")" 80
  case "$(jp $ns $i '{.metadata.annotations}')" in *rewrite-target*) warn "rewrite-target annotation present (not needed)";; esac
  ge "Service web has ready endpoints" "$(ready_endpoints $ns web)" 1
  ingress_curl ckad.local "Welcome to nginx!"
}

lab08() {
  local ns=ckad-ingress-fix be d=deployment/catalog
  need_ns $ns || return
  must_exist $ns service/catalog || return
  eq "Service catalog selector is app=catalog" "$(map_of $ns service/catalog .spec.selector)" app=catalog
  eq "Service port 80 -> targetPort 80 (unchanged)" "$(jp $ns service/catalog '{.spec.ports[0].port}->{.spec.ports[0].targetPort}')" "80->80"
  ge "Service catalog has ready endpoints" "$(ready_endpoints $ns catalog)" 1
  if must_exist $ns ingress/catalog; then
    be="$(jp $ns ingress/catalog '{.spec.rules[0].http.paths[0].backend.service.name}')"
    if [ "$be" = catalog ]; then pass "Ingress backend points to Service catalog"
    else fail "Ingress backend points to Service catalog" "backend is '$be' - Service '$be' does not exist (2nd misconfiguration in setup.yaml)"; fi
    eq "Ingress backend port 80"          "$(jp $ns ingress/catalog '{.spec.rules[0].http.paths[0].backend.service.port.number}')" 80
    eq "Ingress host catalog.ckad.local"  "$(jp $ns ingress/catalog '{.spec.rules[0].host}')" catalog.ckad.local
    eq "Ingress class nginx"              "$(jp $ns ingress/catalog '{.spec.ingressClassName}')" nginx
  fi
  if must_exist $ns $d; then
    eq "Deployment Pod label app=catalog (unchanged)" "$(jp $ns $d '{.spec.template.metadata.labels.app}')" catalog
    eq "Deployment ready (1/1)" "$(jp $ns $d '{.status.readyReplicas}')" 1
  fi
  ingress_curl catalog.ckad.local "Welcome to nginx!"
}

lab09() {
  local ns=ckad-canary s=deployment/storefront c=deployment/storefront-canary sl cl svcsel rows ssel n
  need_ns $ns || return
  must_exist $ns $s || return; must_exist $ns $c || return
  rollout $ns $s; rollout $ns $c
  eq "storefront replicas = 8"            "$(jp $ns $s '{.spec.replicas}')" 8
  eq "storefront image nginx:1.24-alpine" "$(jp $ns $s '{.spec.template.spec.containers[0].image}')" nginx:1.24-alpine
  eq "storefront 8 ready"                 "$(jp $ns $s '{.status.readyReplicas}')" 8
  eq "storefront-canary replicas = 2"     "$(jp $ns $c '{.spec.replicas}')" 2
  eq "storefront-canary image nginx:1.25-alpine" "$(jp $ns $c '{.spec.template.spec.containers[0].image}')" nginx:1.25-alpine
  eq "storefront-canary 2 ready"          "$(jp $ns $c '{.status.readyReplicas}')" 2
  eq "Stable Pods carry app=storefront"   "$(jp $ns $s '{.spec.template.metadata.labels.app}')" storefront
  eq "Canary Pods carry app=storefront"   "$(jp $ns $c '{.spec.template.metadata.labels.app}')" storefront
  sl="$(map_of $ns $s .spec.template.metadata.labels)"; cl="$(map_of $ns $c .spec.template.metadata.labels)"
  if [ "$sl" != "$cl" ]; then pass "A label distinguishes stable ($sl) from canary ($cl)"
  else fail "A label distinguishes stable from canary" "both templates have labels: $sl"; fi
  eq "Namespace runs exactly 10 application Pods" "$(count_rows "$(pod_rows $ns)")" 10
  svcsel="$(map_of $ns service/storefront .spec.selector)"
  if [ -z "$svcsel" ]; then fail "Service storefront has a selector"; else
    rows="$(pod_rows $ns "$svcsel")"
    eq "Service selector ($svcsel) matches 8 stable Pods" "$(count_image "$rows" nginx:1.24-alpine)" 8
    eq "Service selector ($svcsel) matches 2 canary Pods" "$(count_image "$rows" nginx:1.25-alpine)" 2
  fi
  eq "Service storefront has 10 ready endpoints (80/20 split)" "$(ready_endpoints $ns storefront)" 10
  ssel="$(map_of $ns $s .spec.selector.matchLabels)"; n="$(count_rows "$(pod_rows $ns "$ssel")")"
  if [ "$n" = 8 ]; then pass "Stable Deployment selector ($ssel) does not overlap canary Pods"
  else warn "Stable Deployment selector ($ssel) also matches canary Pods ($n Pods)" "Works, but overlapping Deployment selectors are discouraged"; fi
}

lab10() {
  local ns=ckad-security d=deployment/toolbox sc='{.spec.template.spec.containers[?(@.name=="toolbox")].securityContext' caps cap pl
  need_ns $ns || return; must_exist $ns $d || return
  eq "Container-level runAsUser = 1000" "$(jp $ns $d "$sc.runAsUser}")" 1000
  caps=" $(jp $ns $d "$sc.capabilities.add[*]}") "
  for cap in NET_ADMIN SYS_TIME; do
    case "$caps" in *" $cap "*) pass "Capability $cap in securityContext.capabilities.add" ;;
      *) fail "Capability $cap in securityContext.capabilities.add" "found:${caps}" ;; esac
  done
  pl="$(jp $ns $d '{.spec.template.spec.securityContext.runAsUser}')"
  [ -n "$pl" ] && info "Note: pod-level runAsUser=$pl is also set (task asks for container level)"
  if rollout $ns $d; then
    eq "Process runs as UID 1000" "$(kubectl -n $ns exec deploy/toolbox -- id -u 2>/dev/null | tr -d '\r')" 1000
  else
    info "If admission policy rejected the Pod: kubectl -n $ns get events --sort-by=.lastTimestamp"
  fi
}

lab11() {
  local ns=ckad-network lbl svc pair np sel src ok i
  need_ns $ns || return
  eq "Exactly the 3 original NetworkPolicies exist (none added/removed)" "$(names_sorted $ns networkpolicy)" "app-ingress database-ingress default-deny-all"
  check_snapshot lab11-networkpolicies.txt
  if exists $ns networkpolicy/default-deny-all; then
    eq "default-deny-all: podSelector {}"           "$(jp $ns networkpolicy/default-deny-all '{.spec.podSelector}')" '{}'
    eq "default-deny-all: policyTypes [Ingress]"    "$(jp $ns networkpolicy/default-deny-all '{.spec.policyTypes[*]}')" Ingress
    eq "default-deny-all: no ingress allow rules"   "$(jp $ns networkpolicy/default-deny-all '{.spec.ingress[*]}')" ""
  fi
  for pair in "app-ingress:app:app-access" "database-ingress:database:database-access"; do
    np="${pair%%:*}"; sel="${pair#*:}"; src="${sel#*:}"; sel="${sel%%:*}"
    exists $ns networkpolicy/$np || continue
    eq "$np: selects app=$sel"             "$(jp $ns networkpolicy/$np '{.spec.podSelector.matchLabels}')" "{\"app\":\"$sel\"}"
    eq "$np: allows only from $src=granted" "$(jp $ns networkpolicy/$np '{.spec.ingress[*].from[*].podSelector.matchLabels}')" "{\"$src\":\"granted\"}"
    eq "$np: port TCP/80"                  "$(jp $ns networkpolicy/$np '{.spec.ingress[*].ports[*].protocol}/{.spec.ingress[*].ports[*].port}')" "TCP/80"
  done
  must_exist $ns pod/client || return
  lbl="$(jp $ns pod/client '{.metadata.labels}')"
  has "client keeps label app=client"         "$lbl" '"app":"client"'
  has "client has label app-access=granted"   "$lbl" '"app-access":"granted"'
  has "client has label database-access=granted" "$lbl" '"database-access":"granted"'
  [ "$SKIP_LIVE" = 1 ] && { skip "Connectivity tests (SKIP_LIVE=1)"; return; }
  for svc in app database; do
    ok=0; for i in 1 2 3; do kubectl -n $ns exec client -- wget -qO- -T 3 "http://$svc" >/dev/null 2>&1 && { ok=1; break; }; sleep 2; done
    if [ $ok = 1 ]; then pass "client can reach http://$svc (TCP 80)"; else fail "client can reach http://$svc (TCP 80)"; fi
  done
  kubectl -n $ns delete pod np-probe --ignore-not-found --wait=true >/dev/null 2>&1
  if kubectl -n $ns run np-probe --image=busybox:1.36 --restart=Never --rm -i --quiet \
       --pod-running-timeout=90s --command -- wget -qO- -T 3 http://app >/dev/null 2>&1; then
    warn "An unlabeled Pod can ALSO reach app" "Your CNI does not enforce NetworkPolicy - connectivity results are inconclusive"
  else
    pass "An unlabeled Pod is blocked from app (policy enforced; other workloads get no access)"
  fi
  kubectl -n $ns delete pod np-probe --ignore-not-found >/dev/null 2>&1
}

lab12() {
  local dir="$LABS/12-docker-image-export" tarf="" c port body i
  command -v docker >/dev/null 2>&1 || { skip "docker CLI not installed"; return; }
  docker info >/dev/null 2>&1      || { skip "Docker daemon not reachable"; return; }
  for c in "$dir/ckad-web-v1.tar" "$PWD/ckad-web-v1.tar" "$ROOT/ckad-web-v1.tar"; do [ -f "$c" ] && { tarf="$c"; break; }; done
  if [ "$ALL_MODE" = 1 ] && [ -z "$tarf" ] && ! docker image inspect ckad-web:v1 >/dev/null 2>&1; then
    skip "Lab not attempted (no ckad-web:v1 image, no ckad-web-v1.tar)"; return
  fi
  run_ok "Local image ckad-web:v1 exists" docker image inspect ckad-web:v1
  if [ -z "$tarf" ]; then
    fail "Archive ckad-web-v1.tar exists" "expected in ${dir#$ROOT/}/ (docker save -o ckad-web-v1.tar ckad-web:v1)"
  else
    pass "Archive found: ${tarf#$ROOT/}"
    if tar -tf "$tarf" 2>/dev/null | grep -qx 'manifest.json'; then pass "Archive is a docker-save image archive (manifest.json)"
    else fail "Archive is a docker-save image archive" "manifest.json missing - was it created with 'docker save'?"; fi
    if { tar -xOf "$tarf" manifest.json; tar -xOf "$tarf" index.json; } 2>/dev/null | grep -q 'ckad-web:v1'; then
      pass "Archive contains tag ckad-web:v1"
    else fail "Archive contains tag ckad-web:v1" "save the tag (docker save ... ckad-web:v1), not the image ID"; fi
    run_ok "docker load -i accepts the archive" docker load -i "$tarf"
  fi
  [ "$SKIP_LIVE" = 1 ] && { skip "Container content test (SKIP_LIVE=1)"; return; }
  docker image inspect ckad-web:v1 >/dev/null 2>&1 || return
  port=$((20000 + RANDOM % 2000))
  docker rm -f ckad-web-validate >/dev/null 2>&1
  if docker run -d --rm --name ckad-web-validate -p "127.0.0.1:$port:80" ckad-web:v1 >/dev/null 2>&1; then
    body=""; for i in $(seq 1 15); do body="$(curl --noproxy '*' -s --max-time 2 "http://127.0.0.1:$port/" 2>/dev/null)" && [ -n "$body" ] && break; sleep 1; done
    if [ "$body" = "$(cat "$dir/index.html")" ]; then pass "Container serves the provided index.html"
    else fail "Container serves the provided index.html" "response differs from ${dir#$ROOT/}/index.html"; fi
    docker rm -f ckad-web-validate >/dev/null 2>&1
  else
    fail "Container from ckad-web:v1 starts"
  fi
}

lab13() {
  local ns=ckad-rbac d=deployment/inspector pod logs i
  need_ns $ns || return; must_exist $ns $d || return
  eq "Deployment uses ServiceAccount pod-reader" "$(jp $ns $d '{.spec.template.spec.serviceAccountName}')" pod-reader
  eq "Container image unchanged"   "$(jp $ns $d '{.spec.template.spec.containers[0].image}')" docker.io/alpine/kubectl:1.34.1
  has "Container command unchanged" "$(jp $ns $d '{.spec.template.spec.containers[0].command[*]}')" "kubectl get pods -n ckad-rbac"
  eq "ServiceAccounts unchanged"   "$(names_sorted $ns serviceaccount)" "default log-reader pod-reader"
  eq "Roles unchanged"             "$(names_sorted $ns role)" "read-pod-logs read-pods"
  eq "RoleBindings unchanged"      "$(names_sorted $ns rolebinding)" "log-reader-binding pod-reader-binding"
  eq "Role read-pods: pods [get list]"     "$(jp $ns role/read-pods '{.rules[*].resources[*]}:{.rules[*].verbs[*]}')" "pods:get list"
  eq "Role read-pod-logs: pods/log [get]"  "$(jp $ns role/read-pod-logs '{.rules[*].resources[*]}:{.rules[*].verbs[*]}')" "pods/log:get"
  eq "pod-reader-binding: pod-reader -> read-pods"    "$(jp $ns rolebinding/pod-reader-binding '{.subjects[*].name}->{.roleRef.name}')" "pod-reader->read-pods"
  eq "log-reader-binding: log-reader -> read-pod-logs" "$(jp $ns rolebinding/log-reader-binding '{.subjects[*].name}->{.roleRef.name}')" "log-reader->read-pod-logs"
  check_snapshot lab13-rbac.txt
  eq "pod-reader can list pods"                 "$(can_i list pods $ns system:serviceaccount:$ns:pod-reader)" yes
  eq "default still cannot list pods (no RBAC added)" "$(can_i list pods $ns system:serviceaccount:$ns:default)" no
  rollout $ns $d || return
  pod="$(newest_pod $ns app=inspector)"
  eq "Newest Pod ($pod) runs as pod-reader" "$(jp $ns pod/$pod '{.spec.serviceAccountName}')" pod-reader
  logs=""; for i in $(seq 1 15); do logs="$(kubectl -n $ns logs "$pod" 2>/dev/null)"; [ -n "$logs" ] && break; sleep 2; done
  lacks "Logs of $pod contain no Forbidden error" "$logs" Forbidden
  has   "Logs of $pod show a successful Pod listing" "$logs" "inspector-"
}

lab14() {
  local ns=ckad-workload-sa d=deployment/application rows
  need_ns $ns || return; must_exist $ns $d || return
  must_exist $ns serviceaccount/application-sa
  eq "Pod template serviceAccountName = application-sa" "$(jp $ns $d '{.spec.template.spec.serviceAccountName}')" application-sa
  rollout $ns $d || return
  rows="$(pod_rows $ns app=application)"
  eq "All running Pods use application-sa" "$(printf '%s\n' "$rows" | awk -F'|' 'NF{print $4}' | sort -u | tr '\n' ' ' | sed 's/ $//')" application-sa
  ge "Pod Ready" "$(count_ready "$rows")" 1
}

lab15() {
  local ns=ckad-probe d=deployment/web p='{.spec.template.spec.containers[?(@.name=="web")].livenessProbe' pod
  need_ns $ns || return; must_exist $ns $d || return
  eq "livenessProbe httpGet path /healthz" "$(jp $ns $d "$p.httpGet.path}")" /healthz
  eq "livenessProbe httpGet port 8080"     "$(jp $ns $d "$p.httpGet.port}")" 8080
  eq "initialDelaySeconds 10"              "$(jp $ns $d "$p.initialDelaySeconds}")" 10
  eq "periodSeconds 10"                    "$(jp $ns $d "$p.periodSeconds}")" 10
  rollout $ns $d || return
  pod="$(newest_pod $ns app=web)"
  eq "Running Pod $pod has the probe" "$(jp $ns pod/$pod '{.spec.containers[?(@.name=="web")].livenessProbe.httpGet.path}')" /healthz
  if [ "$SKIP_LIVE" = 1 ]; then skip "Probe observation (SKIP_LIVE=1)"; else
    info "Observing $pod for ${PROBE_WAIT}s so the probe runs a few times..."; sleep "$PROBE_WAIT"
  fi
  eq "No container restarts" "$(jp $ns pod/$pod '{.status.containerStatuses[0].restartCount}')" 0
  eq "Pod is Ready"          "$(jp $ns pod/$pod '{.status.conditions[?(@.type=="Ready")].status}')" True
  eq "No 'Unhealthy' (probe failed) events" \
     "$(kubectl -n $ns get events --field-selector "involvedObject.name=$pod,reason=Unhealthy" -o name 2>/dev/null | grep -c .)" 0
}

lab16() {
  local ns=ckad-nodeport s=service/web-nodeport np sel
  need_ns $ns || return; must_exist $ns $s || return
  eq "Type NodePort"  "$(jp $ns $s '{.spec.type}')" NodePort
  eq "port 80"        "$(jp $ns $s '{.spec.ports[0].port}')" 80
  eq "targetPort 80"  "$(jp $ns $s '{.spec.ports[0].targetPort}')" 80
  np="$(jp $ns $s '{.spec.ports[0].nodePort}')"
  if [ -n "$np" ] && [ "$np" -ge 30000 ] 2>/dev/null && [ "$np" -le 32767 ]; then pass "nodePort $np allocated in 30000-32767"
  else fail "nodePort allocated in 30000-32767" "got '${np:-<empty>}'"; fi
  sel="$(map_of $ns $s .spec.selector)"
  if [ -z "$sel" ]; then fail "Service has a selector"
  else eq "Selector ($sel) selects the 2 Deployment Pods" "$(count_rows "$(pod_rows $ns "$sel")")" 2; fi
  eq "2 ready endpoints" "$(ready_endpoints $ns web-nodeport)" 2
}

lab17() {
  local ns=ckad-resources d=deployment/web r='{.spec.template.spec.containers[?(@.name=="nginx")].resources'
  need_ns $ns || return; must_exist $ns $d || return
  eq "CPU request 100m" "$(jp $ns $d "$r.requests.cpu}")" 100m
  eq "CPU limit 300m"   "$(jp $ns $d "$r.limits.cpu}")" 300m
  rollout $ns $d || return
  eq "2 replicas ready"     "$(jp $ns $d '{.status.readyReplicas}')" 2
  eq "2 replicas available" "$(jp $ns $d '{.status.availableReplicas}')" 2
  eq "Running Pods carry the new limit" \
     "$(kubectl -n $ns get pods -l app=web -o jsonpath='{range .items[?(@.status.phase=="Running")]}{.spec.containers[0].resources.limits.cpu}{"\n"}{end}' 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//')" 300m
}

# ================================================================== main
lab_title() {
  case "$1" in
    01) echo "Secret-backed environment variables" ;; 02) echo "Rolling update and rollback" ;;
    03) echo "Pod CPU request and namespace limit" ;; 04) echo "Replace a deprecated API version" ;;
    05) echo "Update container name and image" ;;     06) echo "CronJob every 30 minutes" ;;
    07) echo "Create an Ingress" ;;                   08) echo "Troubleshoot an inaccessible Ingress" ;;
    09) echo "20% canary deployment" ;;               10) echo "Security context and capabilities" ;;
    11) echo "NetworkPolicy" ;;                       12) echo "Build and export a Docker image" ;;
    13) echo "ServiceAccount/RBAC issue" ;;           14) echo "Assign a ServiceAccount to a workload" ;;
    15) echo "Liveness probe" ;;                      16) echo "Expose a Deployment with NodePort" ;;
    17) echo "Deployment CPU requests and limits" ;;
  esac
}
norm() {
  local s="${1#lab}"; s="${s#-}"
  s="$(printf '%s' "$s" | sed -E 's/^([0-9]+).*/\1/')"
  case "$s" in ''|*[!0-9]*) return 1 ;; esac
  s=$((10#$s)); { [ "$s" -ge 1 ] && [ "$s" -le 17 ]; } || return 1
  printf '%02d' "$s"
}
run_lab() {
  LAB="$1"; local f0=$FAIL p0=$PASS w0=$WARN res
  printf '\n%s== Lab %s - %s ==%s\n' "$B" "$1" "$(lab_title "$1")" "$N"
  "lab$1"
  if   [ $FAIL -gt $f0 ]; then res="${R}FAIL${N} ($((FAIL-f0)) failed)"
  elif [ $PASS -eq $p0 ]; then res="${D}SKIPPED${N}"
  elif [ $WARN -gt $w0 ]; then res="${G}PASS${N} ${Y}(with warnings)${N}"
  else res="${G}PASS${N}"; fi
  SUMMARY="${SUMMARY}$(printf '  Lab %s  %-40s %s' "$1" "$(lab_title "$1")" "$res")"$'\n'
}

[ $# -eq 0 ] && { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
SEL=""
for a in "$@"; do
  case "$a" in
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    all) ALL_MODE=1; SEL="$(seq -w 1 17 | tr '\n' ' ')" ;;
    *) n="$(norm "$a")" || { echo "Unknown lab '$a' (use 01-17 or all)" >&2; exit 2; }; SEL="$SEL $n" ;;
  esac
done

need_cluster=0; for n in $SEL; do [ "$n" != 12 ] && need_cluster=1; done
if [ $need_cluster = 1 ]; then
  command -v kubectl >/dev/null 2>&1 || { echo "kubectl not found" >&2; exit 2; }
  kubectl cluster-info --request-timeout=8s >/dev/null 2>&1 \
    || { echo "${R}Cannot reach the Kubernetes API (context: $(kubectl config current-context 2>/dev/null || echo none))${N}" >&2; exit 2; }
fi

for n in $SEL; do run_lab "$n"; done

printf '\n%s== Summary ==%s\n%s' "$B" "$N" "$SUMMARY"
printf '\n  %s%d passed%s, %s%d failed%s, %s%d warnings%s, %d skipped\n' "$G" $PASS "$N" "$R" $FAIL "$N" "$Y" $WARN "$N" $SKIP
[ $FAIL -eq 0 ]

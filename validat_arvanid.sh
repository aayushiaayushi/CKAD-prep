#!/usr/bin/env bash
# ==============================================================================
# CKAD Practice Questions - Accurate Solution Validation Script
# Repository: https://github.com/aravind4799/CKAD-Practice-Questions
#
# Usage:
#   ./validate.sh             # Validate all 16 questions and show exam score
#   ./validate.sh all         # Validate all 16 questions and show exam score
#   ./validate.sh 1           # Validate only Question 1
#   ./validate.sh 3 4 7       # Validate multiple specific questions
#   ./validate.sh --help      # Show usage guide
# ==============================================================================

set -uo pipefail

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

PASS_COUNT=0
FAIL_COUNT=0
TOTAL_COUNT=0

resolve_lab_dir() {
  if [[ -n "${CKAD_LAB_DIR:-}" ]]; then
    LAB_DIR="$CKAD_LAB_DIR"
  elif [[ -d "/root" && -r "/root" ]] && { [[ -d "/root/app-source" ]] || [[ -f "/root/broken-deploy.yaml" ]] || [[ -f "/root/fix-ingress.yaml" ]] || [[ -w "/root" ]]; }; then
    LAB_DIR="/root"
  else
    LAB_DIR="${HOME}/ckad-lab"
  fi
}

pass_q() {
  local qlabel="$1"
  local detail="${2:-}"
  TOTAL_COUNT=$((TOTAL_COUNT + 1))
  PASS_COUNT=$((PASS_COUNT + 1))
  if [[ -n "$detail" ]]; then
    printf "%-48s ${GREEN}[PASS]${NC} %s\n" "$qlabel" "$detail"
  else
    printf "%-48s ${GREEN}[PASS]${NC}\n" "$qlabel"
  fi
}

fail_q() {
  local qlabel="$1"
  local reason="$2"
  TOTAL_COUNT=$((TOTAL_COUNT + 1))
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf "%-48s ${RED}[FAIL]${NC} %s\n" "$qlabel" "$reason"
}

b64_decode() {
  local input="$1"
  [[ -z "$input" ]] && return 0
  printf '%s' "$input" | base64 -d 2>/dev/null \
    || printf '%s' "$input" | base64 --decode 2>/dev/null \
    || printf '%s' "$input" | base64 -D 2>/dev/null
}

cpu_to_millicores() {
  local val="${1:-}"
  [[ -z "$val" ]] && { echo 0; return; }
  if [[ "$val" == *m ]]; then
    awk -v v="${val%m}" 'BEGIN { printf "%.0f\n", v + 0 }'
  else
    awk -v v="$val" 'BEGIN { printf "%.0f\n", (v + 0) * 1000 }'
  fi
}

mem_to_bytes() {
  local val="${1:-}"
  [[ -z "$val" ]] && { echo 0; return; }
  awk -v s="$val" 'BEGIN {
    if      (s ~ /Ki$/)   { sub(/Ki$/, "", s);   printf "%.0f\n", (s + 0) * 1024 }
    else if (s ~ /Mi$/)   { sub(/Mi$/, "", s);   printf "%.0f\n", (s + 0) * 1024 * 1024 }
    else if (s ~ /Gi$/)   { sub(/Gi$/, "", s);   printf "%.0f\n", (s + 0) * 1024 * 1024 * 1024 }
    else if (s ~ /Ti$/)   { sub(/Ti$/, "", s);   printf "%.0f\n", (s + 0) * 1024 * 1024 * 1024 * 1024 }
    else if (s ~ /[Kk]$/) { sub(/[Kk]$/, "", s); printf "%.0f\n", (s + 0) * 1000 }
    else if (s ~ /M$/)    { sub(/M$/, "", s);    printf "%.0f\n", (s + 0) * 1000 * 1000 }
    else if (s ~ /G$/)    { sub(/G$/, "", s);    printf "%.0f\n", (s + 0) * 1000 * 1000 * 1000 }
    else if (s ~ /T$/)    { sub(/T$/, "", s);    printf "%.0f\n", (s + 0) * 1000 * 1000 * 1000 * 1000 }
    else                  {                      printf "%.0f\n", s + 0 }
  }'
}

check_cluster() {
  if ! command -v kubectl >/dev/null 2>&1; then
    printf "${RED}[ERROR]${NC} kubectl is not installed or not in PATH.\n" >&2
    exit 1
  fi
  if ! kubectl cluster-info >/dev/null 2>&1; then
    printf "${RED}[ERROR]${NC} Cannot connect to a Kubernetes cluster.\n" >&2
    exit 1
  fi
}

# ------------------------------------------------------------------------------
# Q1: Secret 'db-credentials' + Deployment 'api-server' using secretKeyRef
# ------------------------------------------------------------------------------
validate_q1() {
  local label="Q1  Secret from Hardcoded Variables"
  if ! kubectl get secret db-credentials -n default >/dev/null 2>&1; then
    fail_q "$label" "Secret 'db-credentials' not found in namespace 'default'"
    return
  fi

  local raw_user raw_pass dec_user dec_pass
  raw_user=$(kubectl get secret db-credentials -n default -o jsonpath='{.data.DB_USER}' 2>/dev/null)
  raw_pass=$(kubectl get secret db-credentials -n default -o jsonpath='{.data.DB_PASS}' 2>/dev/null)
  dec_user=$(b64_decode "$raw_user")
  dec_pass=$(b64_decode "$raw_pass")

  if [[ "$dec_user" != "admin" || "$dec_pass" != "Secret123!" ]]; then
    fail_q "$label" "Secret 'db-credentials' data mismatch (expected DB_USER=admin, DB_PASS=Secret123!)"
    return
  fi

  if ! kubectl get deploy api-server -n default >/dev/null 2>&1; then
    fail_q "$label" "Deployment 'api-server' missing in namespace 'default'"
    return
  fi

  local u_ref u_key u_val p_ref p_key p_val replicas ready updated
  u_ref=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_USER")].valueFrom.secretKeyRef.name}' 2>/dev/null)
  u_key=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_USER")].valueFrom.secretKeyRef.key}' 2>/dev/null)
  u_val=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_USER")].value}' 2>/dev/null)

  p_ref=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_PASS")].valueFrom.secretKeyRef.name}' 2>/dev/null)
  p_key=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_PASS")].valueFrom.secretKeyRef.key}' 2>/dev/null)
  p_val=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_PASS")].value}' 2>/dev/null)

  if [[ -n "$u_val" || -n "$p_val" ]]; then
    fail_q "$label" "Deployment 'api-server' still has hardcoded env 'value' instead of valueFrom.secretKeyRef"
    return
  fi

  if [[ "$u_ref" != "db-credentials" || "$u_key" != "DB_USER" || "$p_ref" != "db-credentials" || "$p_key" != "DB_PASS" ]]; then
    fail_q "$label" "Deployment 'api-server' must map DB_USER and DB_PASS via valueFrom.secretKeyRef -> db-credentials"
    return
  fi

  replicas=$(kubectl get deploy api-server -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  ready=$(kubectl get deploy api-server -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  updated=$(kubectl get deploy api-server -n default -o jsonpath='{.status.updatedReplicas}' 2>/dev/null)
  if [[ "${ready:-0}" -lt 1 || "${updated:-0}" != "${replicas:-1}" ]]; then
    fail_q "$label" "Deployment 'api-server' rollout not ready yet (ready=${ready:-0}/${replicas:-1})"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q2: CronJob 'backup-job' in namespace 'default'
# ------------------------------------------------------------------------------
validate_q2() {
  local label="Q2  CronJob Schedule & History Limits"
  if ! kubectl get cronjob backup-job -n default >/dev/null 2>&1; then
    fail_q "$label" "CronJob 'backup-job' not found in namespace 'default'"
    return
  fi

  local sched succ fail_lim deadline restart img cmd_args
  sched=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.schedule}' 2>/dev/null)
  succ=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.successfulJobsHistoryLimit}' 2>/dev/null)
  fail_lim=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.failedJobsHistoryLimit}' 2>/dev/null)
  deadline=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.jobTemplate.spec.activeDeadlineSeconds}' 2>/dev/null)
  restart=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.jobTemplate.spec.template.spec.restartPolicy}' 2>/dev/null)
  img=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.jobTemplate.spec.template.spec.containers[0].image}' 2>/dev/null)
  cmd_args=$(kubectl get cronjob backup-job -n default -o jsonpath='{.spec.jobTemplate.spec.template.spec.containers[0].command} {.spec.jobTemplate.spec.template.spec.containers[0].args}' 2>/dev/null)

  [[ "$sched" != "*/30 * * * *" ]] && { fail_q "$label" "Expected schedule '*/30 * * * *', got '$sched'"; return; }
  [[ "$succ" != "3" ]] && { fail_q "$label" "Expected successfulJobsHistoryLimit=3, got '${succ:-unset}'"; return; }
  [[ "$fail_lim" != "2" ]] && { fail_q "$label" "Expected failedJobsHistoryLimit=2, got '${fail_lim:-unset}'"; return; }
  [[ "$deadline" != "300" ]] && { fail_q "$label" "Expected activeDeadlineSeconds=300, got '${deadline:-unset}'"; return; }
  [[ "$restart" != "Never" ]] && { fail_q "$label" "Expected restartPolicy='Never', got '${restart:-unset}'"; return; }

  if [[ ! "$img" =~ ^(docker\.io/library/)?busybox(:latest)?$ ]]; then
    fail_q "$label" "Expected image 'busybox:latest', got '$img'"
    return
  fi

  if [[ "$cmd_args" != *"echo"* || "$cmd_args" != *"Backup completed"* ]]; then
    fail_q "$label" "Container command/args must echo 'Backup completed' (got: $cmd_args)"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q3: RBAC (log-sa, log-role, log-rb) + Pod 'log-collector' in namespace 'audit'
# ------------------------------------------------------------------------------
validate_q3() {
  local label="Q3  SA, Role & RoleBinding from Logs"
  kubectl get sa log-sa -n audit >/dev/null 2>&1 || { fail_q "$label" "ServiceAccount 'log-sa' missing in 'audit'"; return; }
  kubectl get role log-role -n audit >/dev/null 2>&1 || { fail_q "$label" "Role 'log-role' missing in 'audit'"; return; }
  kubectl get rolebinding log-rb -n audit >/dev/null 2>&1 || { fail_q "$label" "RoleBinding 'log-rb' missing in 'audit'"; return; }

  local rb_role rb_kind rb_subjs
  rb_role=$(kubectl get rolebinding log-rb -n audit -o jsonpath='{.roleRef.name}' 2>/dev/null)
  rb_kind=$(kubectl get rolebinding log-rb -n audit -o jsonpath='{.roleRef.kind}' 2>/dev/null)
  rb_subjs=$(kubectl get rolebinding log-rb -n audit -o jsonpath='{.subjects[?(@.kind=="ServiceAccount")].name}' 2>/dev/null)

  if [[ "$rb_kind" != "Role" || "$rb_role" != "log-role" || " $rb_subjs " != *" log-sa "* ]]; then
    fail_q "$label" "RoleBinding 'log-rb' must bind Role 'log-role' to ServiceAccount 'log-sa'"
    return
  fi

  local can_get can_list can_watch can_del
  can_get=$(kubectl auth can-i get pods --as=system:serviceaccount:audit:log-sa -n audit 2>/dev/null || true)
  can_list=$(kubectl auth can-i list pods --as=system:serviceaccount:audit:log-sa -n audit 2>/dev/null || true)
  can_watch=$(kubectl auth can-i watch pods --as=system:serviceaccount:audit:log-sa -n audit 2>/dev/null || true)
  can_del=$(kubectl auth can-i delete pods --as=system:serviceaccount:audit:log-sa -n audit 2>/dev/null || true)

  if [[ "$can_get" != "yes" || "$can_list" != "yes" || "$can_watch" != "yes" ]]; then
    fail_q "$label" "'log-sa' lacks required get/list/watch permissions on pods in 'audit'"
    return
  fi
  if [[ "$can_del" == "yes" ]]; then
    fail_q "$label" "'log-role' grants excessive permissions (delete pods allowed; expected only get, list, watch)"
    return
  fi

  local pod_sa pod_phase
  pod_sa=$(kubectl get pod log-collector -n audit -o jsonpath='{.spec.serviceAccountName}' 2>/dev/null)
  pod_phase=$(kubectl get pod log-collector -n audit -o jsonpath='{.status.phase}' 2>/dev/null)
  if [[ "$pod_sa" != "log-sa" ]]; then
    fail_q "$label" "Pod 'log-collector' is using '${pod_sa:-default}' instead of 'log-sa'"
    return
  fi
  if [[ "$pod_phase" != "Running" ]]; then
    fail_q "$label" "Pod 'log-collector' is in phase '${pod_phase:-Missing}' (expected Running)"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q4: Fix Broken Pod 'metrics-pod' with 'monitor-sa' in namespace 'monitoring'
# ------------------------------------------------------------------------------
validate_q4() {
  local label="Q4  Fix Broken Pod ServiceAccount"
  if ! kubectl get pod metrics-pod -n monitoring >/dev/null 2>&1; then
    fail_q "$label" "Pod 'metrics-pod' not found in namespace 'monitoring'"
    return
  fi

  local pod_sa pod_phase last_log
  pod_sa=$(kubectl get pod metrics-pod -n monitoring -o jsonpath='{.spec.serviceAccountName}' 2>/dev/null)
  pod_phase=$(kubectl get pod metrics-pod -n monitoring -o jsonpath='{.status.phase}' 2>/dev/null)

  if [[ "$pod_sa" != "monitor-sa" ]]; then
    fail_q "$label" "Pod 'metrics-pod' uses ServiceAccount '${pod_sa:-unset}' (expected 'monitor-sa')"
    return
  fi
  if [[ "$pod_phase" != "Running" ]]; then
    fail_q "$label" "Pod 'metrics-pod' is '${pod_phase}' (expected Running)"
    return
  fi

  last_log=$(kubectl logs metrics-pod -n monitoring --tail=1 2>/dev/null || true)
  if [[ "$last_log" == ERROR:* ]]; then
    fail_q "$label" "Pod 'metrics-pod' is still logging authorization errors: $last_log"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q5: Build Container Image 'my-app:1.0' and Save Tarball 'my-app.tar'
# ------------------------------------------------------------------------------
validate_q5() {
  local label="Q5  Build Image & Save Tarball"
  resolve_lab_dir

  local tar_path=""
  for candidate in "/root/my-app.tar" "${LAB_DIR}/my-app.tar" "./my-app.tar"; do
    if [[ -f "$candidate" ]]; then
      tar_path="$candidate"
      break
    fi
  done

  if [[ -z "$tar_path" ]]; then
    fail_q "$label" "Tarball not found at '${LAB_DIR}/my-app.tar'"
    return
  fi

  if [[ ! -s "$tar_path" ]]; then
    fail_q "$label" "Tarball '$tar_path' is empty"
    return
  fi

  local tar_list
  tar_list=$(tar -tf "$tar_path" 2>/dev/null || true)
  if [[ "$tar_list" != *"manifest.json"* && "$tar_list" != *"oci-layout"* ]]; then
    fail_q "$label" "'$tar_path' is not a valid container image archive (missing manifest.json / oci-layout)"
    return
  fi

  local meta=""
  if [[ "$tar_list" == *"manifest.json"* ]]; then
    meta+=$(tar -xOf "$tar_path" manifest.json 2>/dev/null || true)
  fi
  if [[ "$tar_list" == *"index.json"* ]]; then
    meta+=$(tar -xOf "$tar_path" index.json 2>/dev/null || true)
  fi
  if [[ "$tar_list" == *"repositories"* ]]; then
    meta+=$(tar -xOf "$tar_path" repositories 2>/dev/null || true)
  fi

  if [[ -n "$meta" && "$meta" != *"my-app"* ]]; then
    fail_q "$label" "Archive '$tar_path' does not appear to contain image 'my-app:1.0'"
    return
  fi

  pass_q "$label" "($tar_path)"
}

# ------------------------------------------------------------------------------
# Q6: Canary Deployment (8 v1 + 2 v2 replicas selected by 'web-service')
# ------------------------------------------------------------------------------
validate_q6() {
  local label="Q6  Canary Deployment (80/20 Split)"
  kubectl get deploy web-app -n default >/dev/null 2>&1 || { fail_q "$label" "Deployment 'web-app' missing in 'default'"; return; }
  kubectl get deploy web-app-canary -n default >/dev/null 2>&1 || { fail_q "$label" "Deployment 'web-app-canary' missing in 'default'"; return; }
  kubectl get svc web-service -n default >/dev/null 2>&1 || { fail_q "$label" "Service 'web-service' missing in 'default'"; return; }

  local v1_rep v1_rdy v1_app v1_ver v2_rep v2_rdy v2_app v2_ver svc_app svc_ver ep_count
  v1_rep=$(kubectl get deploy web-app -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  v1_rdy=$(kubectl get deploy web-app -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  v1_app=$(kubectl get deploy web-app -n default -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
  v1_ver=$(kubectl get deploy web-app -n default -o jsonpath='{.spec.template.metadata.labels.version}' 2>/dev/null)

  v2_rep=$(kubectl get deploy web-app-canary -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  v2_rdy=$(kubectl get deploy web-app-canary -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  v2_app=$(kubectl get deploy web-app-canary -n default -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
  v2_ver=$(kubectl get deploy web-app-canary -n default -o jsonpath='{.spec.template.metadata.labels.version}' 2>/dev/null)

  svc_app=$(kubectl get svc web-service -n default -o jsonpath='{.spec.selector.app}' 2>/dev/null)
  svc_ver=$(kubectl get svc web-service -n default -o jsonpath='{.spec.selector.version}' 2>/dev/null)

  [[ "$v1_rep" != "8" ]] && { fail_q "$label" "Deployment 'web-app' has replicas=${v1_rep:-0} (expected 8)"; return; }
  [[ "$v2_rep" != "2" ]] && { fail_q "$label" "Deployment 'web-app-canary' has replicas=${v2_rep:-0} (expected 2)"; return; }
  [[ "$v1_app" != "webapp" || "$v1_ver" != "v1" ]] && { fail_q "$label" "'web-app' pod labels must include app=webapp, version=v1"; return; }
  [[ "$v2_app" != "webapp" || "$v2_ver" != "v2" ]] && { fail_q "$label" "'web-app-canary' pod labels must include app=webapp, version=v2"; return; }
  [[ "$svc_app" != "webapp" || -n "$svc_ver" ]] && { fail_q "$label" "Service 'web-service' must select app=webapp without version filter"; return; }

  if [[ "${v1_rdy:-0}" != "8" || "${v2_rdy:-0}" != "2" ]]; then
    fail_q "$label" "Waiting for ready replicas (web-app=${v1_rdy:-0}/8, web-app-canary=${v2_rdy:-0}/2)"
    return
  fi

  ep_count=$(kubectl get endpoints web-service -n default -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | wc -w | tr -d ' ')
  if [[ "$ep_count" -ne 10 ]]; then
    fail_q "$label" "Service 'web-service' has $ep_count ready endpoints (expected 10)"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q7: Fix NetworkPolicy by Updating Pod Labels in 'network-demo'
# ------------------------------------------------------------------------------
validate_q7() {
  local label="Q7  NetworkPolicy Pod Labels"
  local f_lbl b_lbl d_lbl
  f_lbl=$(kubectl get pod frontend -n network-demo -o jsonpath='{.metadata.labels.role}' 2>/dev/null)
  b_lbl=$(kubectl get pod backend -n network-demo -o jsonpath='{.metadata.labels.role}' 2>/dev/null)
  d_lbl=$(kubectl get pod database -n network-demo -o jsonpath='{.metadata.labels.role}' 2>/dev/null)

  if [[ "$f_lbl" != "frontend" || "$b_lbl" != "backend" || "$d_lbl" != "db" ]]; then
    fail_q "$label" "Pod role labels: frontend='${f_lbl:-missing}', backend='${b_lbl:-missing}', database='${d_lbl:-missing}' (expected frontend, backend, db)"
    return
  fi

  # Ensure NetworkPolicies were not deleted or modified
  local np1_sel np2_to np2_from np3_to np3_from
  if ! kubectl get networkpolicy deny-all allow-frontend-to-backend allow-backend-to-db -n network-demo >/dev/null 2>&1; then
    fail_q "$label" "One or more required NetworkPolicies in 'network-demo' were deleted"
    return
  fi
  np1_sel=$(kubectl get networkpolicy deny-all -n network-demo -o jsonpath='{.spec.podSelector.matchLabels}' 2>/dev/null)
  np2_to=$(kubectl get networkpolicy allow-frontend-to-backend -n network-demo -o jsonpath='{.spec.podSelector.matchLabels.role}' 2>/dev/null)
  np2_from=$(kubectl get networkpolicy allow-frontend-to-backend -n network-demo -o jsonpath='{.spec.ingress[0].from[0].podSelector.matchLabels.role}' 2>/dev/null)
  np3_to=$(kubectl get networkpolicy allow-backend-to-db -n network-demo -o jsonpath='{.spec.podSelector.matchLabels.role}' 2>/dev/null)
  np3_from=$(kubectl get networkpolicy allow-backend-to-db -n network-demo -o jsonpath='{.spec.ingress[0].from[0].podSelector.matchLabels.role}' 2>/dev/null)

  if [[ (-n "$np1_sel" && "$np1_sel" != "map[]") || "$np2_to" != "backend" || "$np2_from" != "frontend" || "$np3_to" != "db" || "$np3_from" != "backend" ]]; then
    fail_q "$label" "NetworkPolicies were modified (task requires updating ONLY Pod labels)"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q8: Fix Broken Deployment YAML ('broken-deploy.yaml' -> Deployment 'broken-app')
# ------------------------------------------------------------------------------
validate_q8() {
  local label="Q8  Fix Broken Deployment YAML"
  resolve_lab_dir

  local manifest_file=""
  for f in "/root/broken-deploy.yaml" "${LAB_DIR}/broken-deploy.yaml"; do
    [[ -f "$f" ]] && { manifest_file="$f"; break; }
  done

  if [[ -n "$manifest_file" ]] && grep -Eq '^[[:space:]]*apiVersion:[[:space:]]*extensions/v1beta1' "$manifest_file"; then
    fail_q "$label" "File '$manifest_file' still uses deprecated 'extensions/v1beta1'"
    return
  fi

  if ! kubectl get deploy broken-app -n default >/dev/null 2>&1; then
    fail_q "$label" "Deployment 'broken-app' not found in namespace 'default'"
    return
  fi

  local sel_lbl tmpl_lbl rep rdy
  sel_lbl=$(kubectl get deploy broken-app -n default -o jsonpath='{.spec.selector.matchLabels.app}' 2>/dev/null)
  tmpl_lbl=$(kubectl get deploy broken-app -n default -o jsonpath='{.spec.template.metadata.labels.app}' 2>/dev/null)
  rep=$(kubectl get deploy broken-app -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  rdy=$(kubectl get deploy broken-app -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)

  if [[ -z "$sel_lbl" || "$sel_lbl" != "$tmpl_lbl" ]]; then
    fail_q "$label" "Deployment 'broken-app' selector ('$sel_lbl') does not match template label ('$tmpl_lbl')"
    return
  fi
  if [[ "${rdy:-0}" != "${rep:-2}" || "${rep:-0}" -lt 1 ]]; then
    fail_q "$label" "Deployment 'broken-app' replicas not ready (${rdy:-0}/${rep:-2})"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q9: Rolling Update (nginx:1.20 -> nginx:1.25) and Rollback (-> nginx:1.20)
# ------------------------------------------------------------------------------
validate_q9() {
  local label="Q9  Rolling Update & Rollback"
  if ! kubectl get deploy app-v1 -n default >/dev/null 2>&1; then
    fail_q "$label" "Deployment 'app-v1' not found in namespace 'default'"
    return
  fi

  local img rev rep rdy upd rs_images
  img=$(kubectl get deploy app-v1 -n default -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
  rev=$(kubectl get deploy app-v1 -n default -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}' 2>/dev/null)
  rep=$(kubectl get deploy app-v1 -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  rdy=$(kubectl get deploy app-v1 -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  upd=$(kubectl get deploy app-v1 -n default -o jsonpath='{.status.updatedReplicas}' 2>/dev/null)
  rs_images=$(kubectl get rs -n default -l app=app-v1 -o jsonpath='{.items[*].spec.template.spec.containers[0].image}' 2>/dev/null)

  if [[ "$img" == "nginx:1.25" ]]; then
    fail_q "$label" "Deployment 'app-v1' is currently on 'nginx:1.25' (rollback to 'nginx:1.20' not completed)"
    return
  fi
  if [[ "$img" != "nginx:1.20" ]]; then
    fail_q "$label" "Expected active image 'nginx:1.20' after rollback, got '$img'"
    return
  fi
  if [[ "${rev:-1}" -lt 3 || " $rs_images " != *" nginx:1.25 "* ]]; then
    fail_q "$label" "Rollout history does not show update to 'nginx:1.25' followed by rollback (revision=${rev:-1})"
    return
  fi
  if [[ "${rdy:-0}" != "${rep:-2}" || "${upd:-0}" != "${rep:-2}" ]]; then
    fail_q "$label" "Rollback rollout still in progress (ready=${rdy:-0}/${rep:-2})"
    return
  fi

  pass_q "$label" "(revision $rev, active image $img)"
}

# ------------------------------------------------------------------------------
# Q10: Readiness Probe on Deployment 'api-deploy' (/ready:8080, delay=5, period=10)
# ------------------------------------------------------------------------------
validate_q10() {
  local label="Q10 Readiness Probe on Deployment"
  if ! kubectl get deploy api-deploy -n default >/dev/null 2>&1; then
    fail_q "$label" "Deployment 'api-deploy' not found in namespace 'default'"
    return
  fi

  local path port delay period rep rdy upd
  path=$(kubectl get deploy api-deploy -n default -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.httpGet.path}' 2>/dev/null)
  port=$(kubectl get deploy api-deploy -n default -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.httpGet.port}' 2>/dev/null)
  delay=$(kubectl get deploy api-deploy -n default -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.initialDelaySeconds}' 2>/dev/null)
  period=$(kubectl get deploy api-deploy -n default -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.periodSeconds}' 2>/dev/null)
  rep=$(kubectl get deploy api-deploy -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  rdy=$(kubectl get deploy api-deploy -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  upd=$(kubectl get deploy api-deploy -n default -o jsonpath='{.status.updatedReplicas}' 2>/dev/null)

  [[ "$path" != "/ready" ]] && { fail_q "$label" "Expected readinessProbe httpGet.path='/ready', got '${path:-unset}'"; return; }
  [[ "$port" != "8080" ]] && { fail_q "$label" "Expected readinessProbe httpGet.port=8080, got '${port:-unset}'"; return; }
  [[ "$delay" != "5" ]] && { fail_q "$label" "Expected initialDelaySeconds=5, got '${delay:-unset}'"; return; }
  [[ "$period" != "10" ]] && { fail_q "$label" "Expected periodSeconds=10, got '${period:-unset}'"; return; }

  if [[ "${rdy:-0}" != "${rep:-2}" || "${upd:-0}" != "${rep:-2}" || "${rep:-0}" -lt 1 ]]; then
    fail_q "$label" "Deployment 'api-deploy' pods are not all Ready yet (${rdy:-0}/${rep:-2})"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q11: Pod & Container SecurityContext on Deployment 'secure-app'
# ------------------------------------------------------------------------------
validate_q11() {
  local label="Q11 Pod & Container SecurityContext"
  if ! kubectl get deploy secure-app -n default >/dev/null 2>&1; then
    fail_q "$label" "Deployment 'secure-app' not found in namespace 'default'"
    return
  fi

  local pod_uid caps rep rdy upd
  pod_uid=$(kubectl get deploy secure-app -n default -o jsonpath='{.spec.template.spec.securityContext.runAsUser}' 2>/dev/null)
  caps=$(kubectl get deploy secure-app -n default -o jsonpath='{.spec.template.spec.containers[?(@.name=="app")].securityContext.capabilities.add}' 2>/dev/null)
  rep=$(kubectl get deploy secure-app -n default -o jsonpath='{.spec.replicas}' 2>/dev/null)
  rdy=$(kubectl get deploy secure-app -n default -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
  upd=$(kubectl get deploy secure-app -n default -o jsonpath='{.status.updatedReplicas}' 2>/dev/null)

  if [[ "$pod_uid" != "1000" ]]; then
    fail_q "$label" "Expected Pod-level securityContext.runAsUser=1000, got '${pod_uid:-unset}'"
    return
  fi
  if [[ "$caps" != *"NET_ADMIN"* ]]; then
    fail_q "$label" "Container 'app' securityContext.capabilities.add does not include 'NET_ADMIN' (got: ${caps:-unset})"
    return
  fi
  if [[ "${rdy:-0}" != "${rep:-1}" || "${upd:-0}" != "${rep:-1}" ]]; then
    fail_q "$label" "Deployment 'secure-app' pods not ready (${rdy:-0}/${rep:-1})"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q12: Fix Service Selector on 'web-svc' in namespace 'default'
# ------------------------------------------------------------------------------
validate_q12() {
  local label="Q12 Fix Service Selector (web-svc)"
  if ! kubectl get svc web-svc -n default >/dev/null 2>&1; then
    fail_q "$label" "Service 'web-svc' not found in namespace 'default'"
    return
  fi

  local sel_app sel_tier ep_ips
  sel_app=$(kubectl get svc web-svc -n default -o jsonpath='{.spec.selector.app}' 2>/dev/null)
  sel_tier=$(kubectl get svc web-svc -n default -o jsonpath='{.spec.selector.tier}' 2>/dev/null)
  ep_ips=$(kubectl get endpoints web-svc -n default -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)

  if [[ "$sel_app" != "webapp" ]]; then
    fail_q "$label" "Service 'web-svc' selector.app is '${sel_app:-unset}' (expected 'webapp')"
    return
  fi
  if [[ -n "$sel_tier" && "$sel_tier" != "frontend" ]]; then
    fail_q "$label" "Service 'web-svc' selector.tier='$sel_tier' does not match 'frontend'"
    return
  fi
  if [[ -z "$ep_ips" ]]; then
    fail_q "$label" "Service 'web-svc' has no active endpoints"
    return
  fi

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q13: Create NodePort Service 'api-nodeport' (80 -> 9090, app=api)
# ------------------------------------------------------------------------------
validate_q13() {
  local label="Q13 Create NodePort Service"
  if ! kubectl get svc api-nodeport -n default >/dev/null 2>&1; then
    fail_q "$label" "Service 'api-nodeport' not found in namespace 'default'"
    return
  fi

  local stype sel_app tport nport ep_ips
  stype=$(kubectl get svc api-nodeport -n default -o jsonpath='{.spec.type}' 2>/dev/null)
  sel_app=$(kubectl get svc api-nodeport -n default -o jsonpath='{.spec.selector.app}' 2>/dev/null)
  tport=$(kubectl get svc api-nodeport -n default -o jsonpath='{.spec.ports[?(@.port==80)].targetPort}' 2>/dev/null)
  nport=$(kubectl get svc api-nodeport -n default -o jsonpath='{.spec.ports[?(@.port==80)].nodePort}' 2>/dev/null)
  ep_ips=$(kubectl get endpoints api-nodeport -n default -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)

  [[ "$stype" != "NodePort" ]] && { fail_q "$label" "Expected type='NodePort', got '${stype:-unset}'"; return; }
  [[ "$sel_app" != "api" ]] && { fail_q "$label" "Expected selector app='api', got '${sel_app:-unset}'"; return; }
  [[ "$tport" != "9090" ]] && { fail_q "$label" "Expected port 80 -> targetPort 9090, got targetPort='${tport:-unset}'"; return; }
  [[ -z "$nport" ]] && { fail_q "$label" "No nodePort allocated on Service 'api-nodeport'"; return; }
  [[ -z "$ep_ips" ]] && { fail_q "$label" "Service 'api-nodeport' has 0 active endpoints"; return; }

  pass_q "$label" "(NodePort: $nport)"
}

# ------------------------------------------------------------------------------
# Q14: Create Ingress 'web-ingress' (web.example.com / Prefix -> web-svc:8080)
# ------------------------------------------------------------------------------
validate_q14() {
  local label="Q14 Create Ingress Resource"
  if ! kubectl get ingress web-ingress -n default >/dev/null 2>&1; then
    fail_q "$label" "Ingress 'web-ingress' not found in namespace 'default'"
    return
  fi

  local host path ptype svc port
  host=$(kubectl get ingress web-ingress -n default -o jsonpath='{.spec.rules[0].host}' 2>/dev/null)
  path=$(kubectl get ingress web-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].path}' 2>/dev/null)
  ptype=$(kubectl get ingress web-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].pathType}' 2>/dev/null)
  svc=$(kubectl get ingress web-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].backend.service.name}' 2>/dev/null)
  port=$(kubectl get ingress web-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].backend.service.port.number}' 2>/dev/null)

  [[ "$host" != "web.example.com" ]] && { fail_q "$label" "Expected host 'web.example.com', got '${host:-unset}'"; return; }
  [[ "$path" != "/" ]] && { fail_q "$label" "Expected path '/', got '${path:-unset}'"; return; }
  [[ "$ptype" != "Prefix" ]] && { fail_q "$label" "Expected pathType 'Prefix', got '${ptype:-unset}'"; return; }
  [[ "$svc" != "web-svc" || "$port" != "8080" ]] && { fail_q "$label" "Expected backend 'web-svc:8080', got '${svc:-unset}:${port:-unset}'"; return; }

  pass_q "$label"
}

# ------------------------------------------------------------------------------
# Q15: Fix Ingress PathType ('fix-ingress.yaml' -> Ingress 'api-ingress')
# ------------------------------------------------------------------------------
validate_q15() {
  local label="Q15 Fix Ingress PathType"
  resolve_lab_dir

  local manifest_file=""
  for f in "/root/fix-ingress.yaml" "${LAB_DIR}/fix-ingress.yaml"; do
    [[ -f "$f" ]] && { manifest_file="$f"; break; }
  done

  if [[ -n "$manifest_file" ]] && grep -q 'InvalidType' "$manifest_file"; then
    fail_q "$label" "File '$manifest_file' still contains invalid pathType 'InvalidType'"
    return
  fi

  if ! kubectl get ingress api-ingress -n default >/dev/null 2>&1; then
    fail_q "$label" "Ingress 'api-ingress' not found in namespace 'default'"
    return
  fi

  local path ptype svc port
  path=$(kubectl get ingress api-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].path}' 2>/dev/null)
  ptype=$(kubectl get ingress api-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].pathType}' 2>/dev/null)
  svc=$(kubectl get ingress api-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].backend.service.name}' 2>/dev/null)
  port=$(kubectl get ingress api-ingress -n default -o jsonpath='{.spec.rules[0].http.paths[0].backend.service.port.number}' 2>/dev/null)

  [[ "$path" != "/api" ]] && { fail_q "$label" "Expected path '/api', got '${path:-unset}'"; return; }
  if [[ "$ptype" != "Prefix" && "$ptype" != "Exact" && "$ptype" != "ImplementationSpecific" ]]; then
    fail_q "$label" "Invalid pathType '${ptype:-unset}'"
    return
  fi
  [[ "$svc" != "api-svc" || "$port" != "8080" ]] && { fail_q "$label" "Expected backend 'api-svc:8080', got '${svc:-unset}:${port:-unset}'"; return; }

  pass_q "$label" "(pathType: $ptype)"
}

# ------------------------------------------------------------------------------
# Q16: Pod 'resource-pod' in 'prod' with Half of ResourceQuota Limits
# ------------------------------------------------------------------------------
validate_q16() {
  local label="Q16 Resource Requests & Limits vs Quota"
  if ! kubectl get pod resource-pod -n prod >/dev/null 2>&1; then
    fail_q "$label" "Pod 'resource-pod' not found in namespace 'prod'"
    return
  fi

  local q_cpu q_mem
  q_cpu=$(kubectl get resourcequota -n prod -o jsonpath='{.items[0].spec.hard.limits\.cpu}' 2>/dev/null)
  q_mem=$(kubectl get resourcequota -n prod -o jsonpath='{.items[0].spec.hard.limits\.memory}' 2>/dev/null)
  if [[ -z "$q_cpu" || -z "$q_mem" ]]; then
    fail_q "$label" "No ResourceQuota with limits.cpu / limits.memory found in namespace 'prod'"
    return
  fi

  local p_img p_phase req_cpu req_mem lim_cpu lim_mem
  p_img=$(kubectl get pod resource-pod -n prod -o jsonpath='{.spec.containers[0].image}' 2>/dev/null)
  p_phase=$(kubectl get pod resource-pod -n prod -o jsonpath='{.status.phase}' 2>/dev/null)
  req_cpu=$(kubectl get pod resource-pod -n prod -o jsonpath='{.spec.containers[0].resources.requests.cpu}' 2>/dev/null)
  req_mem=$(kubectl get pod resource-pod -n prod -o jsonpath='{.spec.containers[0].resources.requests.memory}' 2>/dev/null)
  lim_cpu=$(kubectl get pod resource-pod -n prod -o jsonpath='{.spec.containers[0].resources.limits.cpu}' 2>/dev/null)
  lim_mem=$(kubectl get pod resource-pod -n prod -o jsonpath='{.spec.containers[0].resources.limits.memory}' 2>/dev/null)

  if [[ ! "$p_img" =~ ^(docker\.io/library/)?nginx:latest$ ]]; then
    fail_q "$label" "Expected image 'nginx:latest', got '${p_img:-unset}'"
    return
  fi

  local q_cpu_m exp_lim_cpu_m actual_lim_cpu_m actual_req_cpu_m
  q_cpu_m=$(cpu_to_millicores "$q_cpu")
  exp_lim_cpu_m=$((q_cpu_m / 2))
  actual_lim_cpu_m=$(cpu_to_millicores "$lim_cpu")
  actual_req_cpu_m=$(cpu_to_millicores "$req_cpu")

  local q_mem_b exp_lim_mem_b actual_lim_mem_b actual_req_mem_b min_req_mem_b
  q_mem_b=$(mem_to_bytes "$q_mem")
  exp_lim_mem_b=$(awk -v q="$q_mem_b" 'BEGIN { printf "%.0f\n", q / 2 }')
  actual_lim_mem_b=$(mem_to_bytes "$lim_mem")
  actual_req_mem_b=$(mem_to_bytes "$req_mem")
  min_req_mem_b=$(mem_to_bytes "128Mi")

  if [[ "$actual_lim_cpu_m" -ne "$exp_lim_cpu_m" ]]; then
    fail_q "$label" "CPU limit '$lim_cpu' (${actual_lim_cpu_m}m) is not half of quota '$q_cpu' (expected ${exp_lim_cpu_m}m)"
    return
  fi
  if [[ "$actual_lim_mem_b" != "$exp_lim_mem_b" ]]; then
    fail_q "$label" "Memory limit '$lim_mem' is not half of quota '$q_mem'"
    return
  fi
  if [[ "$actual_req_cpu_m" -lt 100 ]]; then
    fail_q "$label" "CPU request '${req_cpu:-0}' (${actual_req_cpu_m}m) is below minimum 100m"
    return
  fi
  if awk -v r="$actual_req_mem_b" -v m="$min_req_mem_b" 'BEGIN { exit !(r < m) }'; then
    fail_q "$label" "Memory request '${req_mem:-0}' is below minimum 128Mi"
    return
  fi
  if [[ "$p_phase" != "Running" ]]; then
    fail_q "$label" "Pod 'resource-pod' phase is '$p_phase' (expected Running)"
    return
  fi

  pass_q "$label" "(limits: cpu=$lim_cpu, mem=$lim_mem)"
}

usage() {
  cat <<EOF
CKAD Practice Validation Script

Usage:
  ./validate.sh              Validate all 16 questions and show exam score
  ./validate.sh all          Validate all 16 questions and show exam score
  ./validate.sh <1..16>...   Validate specific question(s) (e.g. ./validate.sh 1 3 10)
  ./validate.sh --help       Show this help message
EOF
}

print_summary() {
  local pct=0
  if [[ "$TOTAL_COUNT" -gt 0 ]]; then
    pct=$(( (PASS_COUNT * 100) / TOTAL_COUNT ))
  fi
  echo "======================================================================"
  printf "${BOLD}Score: %d / %d (%d%%)${NC}  |  Passed: ${GREEN}%d${NC}  |  Failed: ${RED}%d${NC}\n" \
    "$PASS_COUNT" "$TOTAL_COUNT" "$pct" "$PASS_COUNT" "$FAIL_COUNT"
  if [[ "$TOTAL_COUNT" -eq 16 ]]; then
    if [[ "$pct" -ge 66 ]]; then
      printf "Exam Status: ${GREEN}${BOLD}PASS${NC} (CKAD passing threshold is 66%%)\n"
    else
      printf "Exam Status: ${YELLOW}${BOLD}IN PROGRESS / BELOW 66%%${NC} (CKAD passing threshold is 66%%)\n"
    fi
  fi
  echo "======================================================================"
}

main() {
  if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || "${1:-}" == "help" ]]; then
    usage
    exit 0
  fi

  check_cluster

  echo "======================================================================"
  echo "              CKAD PRACTICE VALIDATION REPORT                         "
  echo "======================================================================"

  if [[ $# -eq 0 || "${1:-}" == "all" ]]; then
    for i in $(seq 1 16); do
      "validate_q${i}"
    done
  else
    for arg in "$@"; do
      num="${arg#q}"
      num="${num#Q}"
      case "$num" in
        1|2|3|4|5|6|7|8|9|10|11|12|13|14|15|16)
          "validate_q${num}"
          ;;
        *)
          printf "${RED}[ERROR]${NC} Invalid question number: '%s' (expected 1..16 or all)\n" "$arg" >&2
          exit 1
          ;;
      esac
    done
  fi

  print_summary
  [[ "$FAIL_COUNT" -eq 0 ]]
}

main "$@"

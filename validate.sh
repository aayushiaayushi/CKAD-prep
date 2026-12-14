#!/usr/bin/env bash
# Validates lab answers the way the exam grades: live object fields, Pod state, endpoints, curl, files.
# Usage: ./validate.sh [1-17|all]
LAB_DIR="${LAB_DIR:-$HOME/ckad-labs}"
PASS=0; FAIL=0
pass(){ echo "  PASS  $1"; PASS=$((PASS+1)); }
fail(){ echo "  FAIL  $1  -> $2"; FAIL=$((FAIL+1)); }
check(){ if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "got '$2', want '$3'"; fi; }
present(){ if [[ -n "$2" ]]; then pass "$1"; else fail "$1" "empty"; fi; }
yesno(){ if [[ "$2" == yes ]]; then pass "$1"; else fail "$1" "not satisfied"; fi; }
f(){ kubectl get "$1" "$2" -n "$3" -o jsonpath="$4" 2>/dev/null; }
ready(){ local r; r=$(f deploy "$2" "$1" '{.status.readyReplicas}'); echo "${r:-0}"; }
to_m(){ case "$1" in *m) echo "${1%m}";; *) echo $(( $1 * 1000 ));; esac; }
http_code(){ curl -s -o /tmp/ckad_body -w '%{http_code}' --max-time 5 --resolve "$1:80:127.0.0.1" "http://$1/"; }

v01(){
  local ns=ckad-secret
  present "Secret postgres-credentials has 'database' key" "$(f secret postgres-credentials $ns '{.data.database}')"
  present "Secret postgres-credentials has 'password' key" "$(f secret postgres-credentials $ns '{.data.password}')"
  check "database value preserved (appdb)" "$(f secret postgres-credentials $ns '{.data.database}' | base64 -d)" "appdb"
  check "password value preserved" "$(f secret postgres-credentials $ns '{.data.password}' | base64 -d)" "s3cr3t-pass"
  check "No literal POSTGRES_DB value" "$(f deploy postgres-client $ns '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_DB")].value}')" ""
  check "No literal POSTGRES_PASSWORD value" "$(f deploy postgres-client $ns '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_PASSWORD")].value}')" ""
  check "POSTGRES_DB -> key database" "$(f deploy postgres-client $ns '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_DB")].valueFrom.secretKeyRef.key}')" "database"
  check "POSTGRES_PASSWORD -> key password" "$(f deploy postgres-client $ns '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_PASSWORD")].valueFrom.secretKeyRef.key}')" "password"
  check "Both reference secret postgres-credentials" "$(f deploy postgres-client $ns '{.spec.template.spec.containers[0].env[?(@.name=="POSTGRES_PASSWORD")].valueFrom.secretKeyRef.name}')" "postgres-credentials"
  check "Replacement Pod Running" "$(kubectl get pods -n $ns -l app=postgres-client -o jsonpath='{.items[0].status.phase}' 2>/dev/null)" "Running"
}

v02(){
  local ns=ckad-rollout
  check "maxUnavailable = 1" "$(f deploy frontend $ns '{.spec.strategy.rollingUpdate.maxUnavailable}')" "1"
  check "maxSurge = 2" "$(f deploy frontend $ns '{.spec.strategy.rollingUpdate.maxSurge}')" "2"
  present "ReplicaSet with nginx:1.25 was created (update observed)" "$(kubectl get rs -n $ns -o jsonpath='{.items[*].spec.template.spec.containers[0].image}' | tr ' ' '\n' | grep '1.25-alpine')"
  check "Rolled back: image is nginx:1.24-alpine" "$(f deploy frontend $ns '{.spec.template.spec.containers[0].image}')" "nginx:1.24-alpine"
  yesno "Rollout completes" "$(kubectl rollout status deploy/frontend -n $ns --timeout=90s >/dev/null 2>&1 && echo yes)"
}

v03(){
  local ns=ckad-pod-cpu max expected
  max=$(kubectl get limitrange -n $ns -o jsonpath='{.items[0].spec.limits[?(@.type=="Container")].max.cpu}' 2>/dev/null)
  expected="$(( $(to_m "$max") / 2 ))m"
  check "Pod worker CPU limit = half LimitRange max ($max)" "$(f pod worker $ns '{.spec.containers[0].resources.limits.cpu}')" "$expected"
  check "CPU request unchanged (200m)" "$(f pod worker $ns '{.spec.containers[0].resources.requests.cpu}')" "200m"
  check "Pod Running" "$(f pod worker $ns '{.status.phase}')" "Running"
  yesno "pod.yaml contains a limits section" "$(grep -q 'limits:' "$LAB_DIR/lab03/pod.yaml" 2>/dev/null && echo yes)"
}

v04(){
  local ns=ckad-api
  check "legacy-app apiVersion apps/v1" "$(f deploy legacy-app $ns '{.apiVersion}')" "apps/v1"
  present "Selector present" "$(f deploy legacy-app $ns '{.spec.selector.matchLabels.app}')"
  check "Selector matches template label" "$(f deploy legacy-app $ns '{.spec.template.metadata.labels.app}')" "$(f deploy legacy-app $ns '{.spec.selector.matchLabels.app}')"
  check "Two Pods ready" "$(ready $ns legacy-app)" "2"
  yesno "deprecated-deployment.yaml uses apps/v1" "$(grep -q '^apiVersion: apps/v1' "$LAB_DIR/lab04/deprecated-deployment.yaml" 2>/dev/null && echo yes)"
}

v05(){
  local ns=ckad-container
  check "Single container named web-container" "$(f deploy api $ns '{.spec.template.spec.containers[*].name}')" "web-container"
  check "Image nginx:1.25-alpine" "$(f deploy api $ns '{.spec.template.spec.containers[0].image}')" "nginx:1.25-alpine"
  check "Rollout ready (1 replica)" "$(ready $ns api)" "1"
}

v06(){
  local ns=ckad-cron jp=
  check "CronJob apiVersion batch/v1" "$(f cronjob half-hour-report $ns '{.apiVersion}')" "batch/v1"
  check "Schedule */30 * * * *" "$(f cronjob half-hour-report $ns '{.spec.schedule}')" "*/30 * * * *"
  check "Container name sp" "$(f cronjob half-hour-report $ns '{.spec.jobTemplate.spec.template.spec.containers[0].name}')" "sp"
  check "Image busybox:1.28" "$(f cronjob half-hour-report $ns '{.spec.jobTemplate.spec.template.spec.containers[0].image}')" "busybox:1.28"
  check "restartPolicy Never" "$(f cronjob half-hour-report $ns '{.spec.jobTemplate.spec.template.spec.restartPolicy}')" "Never"
  check "Command date; echo Hello..." "$(f cronjob half-hour-report $ns '{.spec.jobTemplate.spec.template.spec.containers[0].command[2]}')" "date; echo Hello from the Kubernetes cluster"
  check "activeDeadlineSeconds 3" "$(f cronjob half-hour-report $ns '{.spec.jobTemplate.spec.activeDeadlineSeconds}')" "3"
  check "successfulJobsHistoryLimit 3" "$(f cronjob half-hour-report $ns '{.spec.successfulJobsHistoryLimit}')" "3"
  check "failedJobsHistoryLimit 1" "$(f cronjob half-hour-report $ns '{.spec.failedJobsHistoryLimit}')" "1"
  check "Job manual-test owned by CronJob" "$(f job manual-test $ns '{.metadata.ownerReferences[0].kind}')" "CronJob"
}

v07(){
  local ns=ckad-ingress
  check "ingress apiVersion networking.k8s.io/v1" "$(f ingress web $ns '{.apiVersion}')" "networking.k8s.io/v1"
  check "ingressClassName nginx" "$(f ingress web $ns '{.spec.ingressClassName}')" "nginx"
  check "Host ckad.local" "$(f ingress web $ns '{.spec.rules[0].host}')" "ckad.local"
  check "Path /" "$(f ingress web $ns '{.spec.rules[0].http.paths[0].path}')" "/"
  check "pathType Prefix" "$(f ingress web $ns '{.spec.rules[0].http.paths[0].pathType}')" "Prefix"
  check "Backend service web" "$(f ingress web $ns '{.spec.rules[0].http.paths[0].backend.service.name}')" "web"
  check "Backend port 80" "$(f ingress web $ns '{.spec.rules[0].http.paths[0].backend.service.port.number}')" "80"
  check "No rewrite-target annotation" "$(f ingress web $ns '{.metadata.annotations.nginx\.ingress\.kubernetes\.io/rewrite-target}')" ""
  check "curl HTTP status 200" "$(http_code ckad.local)" "200"
  yesno "curl body contains 'Welcome to nginx!'" "$(grep -q 'Welcome to nginx!' /tmp/ckad_body 2>/dev/null && echo yes)"
}

v08(){
  local ns=ckad-ingress-fix ep
  check "Service catalog selector app=catalog" "$(f svc catalog $ns '{.spec.selector.app}')" "catalog"
  ep=$(kubectl get endpoints catalog -n $ns -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | wc -w | tr -d ' ')
  yesno "Service catalog has >=1 endpoint" "$([[ $ep -ge 1 ]] && echo yes)"
  check "Ingress host still catalog.ckad.local (unchanged)" "$(f ingress catalog $ns '{.spec.rules[0].host}')" "catalog.ckad.local"
  check "Service port still 80" "$(f svc catalog $ns '{.spec.ports[0].port}')" "80"
  check "curl catalog.ckad.local HTTP 200" "$(http_code catalog.ckad.local)" "200"
}

v09(){
  local ns=ckad-canary ep canary_ips ip canary_ep=0 total_ep total_pods
  check "storefront spec.replicas = 8" "$(f deploy storefront $ns '{.spec.replicas}')" "8"
  check "storefront ready = 8" "$(ready $ns storefront)" "8"
  check "storefront-canary ready = 2" "$(ready $ns storefront-canary)" "2"
  check "Canary image nginx:1.25-alpine" "$(f deploy storefront-canary $ns '{.spec.template.spec.containers[0].image}')" "nginx:1.25-alpine"
  check "Service selector app=storefront" "$(f svc storefront $ns '{.spec.selector.app}')" "storefront"
  total_pods=$(kubectl get pods -n $ns --no-headers 2>/dev/null | wc -l | tr -d ' ')
  yesno "Namespace has <=10 Pods (now $total_pods)" "$([[ $total_pods -le 10 ]] && echo yes)"
  ep=$(kubectl get endpoints storefront -n $ns -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)
  canary_ips=$(kubectl get pods -n $ns -l track=canary -o jsonpath='{.items[*].status.podIP}' 2>/dev/null)
  for ip in $canary_ips; do [[ " $ep " == *" $ip "* ]] && canary_ep=$((canary_ep+1)); done
  total_ep=$(echo $ep | wc -w | tr -d ' ')
  check "Canary Pods receiving traffic = 2" "$canary_ep" "2"
  check "Stable Pods receiving traffic = 8" "$((total_ep - canary_ep))" "8"
}

v10(){
  local ns=ckad-security
  check "runAsUser 1000 at container level" "$(f deploy toolbox $ns '{.spec.template.spec.containers[0].securityContext.runAsUser}')" "1000"
  check "No pod-level runAsUser" "$(f deploy toolbox $ns '{.spec.template.spec.securityContext.runAsUser}')" ""
  check "Capabilities add NET_ADMIN and SYS_TIME" "$(f deploy toolbox $ns '{.spec.template.spec.containers[0].securityContext.capabilities.add[*]}')" "NET_ADMIN SYS_TIME"
  check "Deployment ready" "$(ready $ns toolbox)" "1"
}

v11(){
  local ns=ckad-network before=5 count
  check "Pod client labeled role=client" "$(f pod client $ns '{.metadata.labels.role}')" "client"
  yesno "client reaches app:80" "$(kubectl exec client -n $ns -- wget -q -T 3 -O- http://app >/dev/null 2>&1 && echo yes)"
  yesno "client reaches database:80" "$(kubectl exec client -n $ns -- wget -q -T 3 -O- http://database >/dev/null 2>&1 && echo yes)"
  if kubectl run np-probe -n $ns --rm -i --restart=Never --image=busybox:1.36 -- wget -q -T 3 -O- http://app >/dev/null 2>&1; then
    fail "Unlabeled Pod is blocked from app" "connection succeeded"
  else pass "Unlabeled Pod is blocked from app"; fi
  count=$(kubectl get networkpolicy -n $ns --no-headers 2>/dev/null | wc -l | tr -d ' ')
  check "No NetworkPolicies added or removed (5)" "$count" "$before"
}

v12(){
  local d="$LAB_DIR/lab12"
  if ! command -v docker >/dev/null; then echo "  SKIP  docker not available"; return; fi
  yesno "Image ckad-web:v1 exists" "$(docker image inspect ckad-web:v1 >/dev/null 2>&1 && echo yes)"
  yesno "Image serves provided index.html" "$(docker run --rm ckad-web:v1 cat /usr/share/nginx/html/index.html 2>/dev/null | diff -q - "$d/index.html" >/dev/null && echo yes)"
  yesno "ckad-web-v1.tar is a valid image archive" "$(tar -tf "$d/ckad-web-v1.tar" 2>/dev/null | grep -qx 'manifest.json' && echo yes)"
}

v13(){
  local ns=ckad-rbac logs
  check "inspector uses pod-lister ServiceAccount" "$(f deploy inspector $ns '{.spec.template.spec.serviceAccountName}')" "pod-lister"
  logs=$(kubectl logs deploy/inspector -n $ns --tail=20 2>/dev/null)
  check "No Forbidden errors in recent logs" "$(echo "$logs" | grep -c Forbidden)" "0"
  yesno "Logs show a successful pod listing" "$(echo "$logs" | grep -q '^NAME' && echo yes)"
  check "pod-reader Role unchanged (get list watch)" "$(f role pod-reader $ns '{.rules[0].verbs[*]}')" "get list watch"
  check "pod-lister-binding unchanged" "$(f rolebinding pod-lister-binding $ns '{.subjects[0].name}')" "pod-lister"
}

v14(){
  local ns=ckad-workload-sa sas
  check "Deployment serviceAccountName application-sa" "$(f deploy application $ns '{.spec.template.spec.serviceAccountName}')" "application-sa"
  sas=$(kubectl get pods -n $ns -l app=application --field-selector=status.phase=Running -o jsonpath='{.items[*].spec.serviceAccountName}' 2>/dev/null | tr ' ' '\n' | sort -u)
  check "Running Pods report application-sa" "$sas" "application-sa"
}

v15(){
  local ns=ckad-probe lp
  lp=$(f deploy web $ns '{.spec.template.spec.containers[0].livenessProbe}')
  present "Liveness probe configured" "$lp"
  check "httpGet path /healthz" "$(f deploy web $ns '{.spec.template.spec.containers[0].livenessProbe.httpGet.path}')" "/healthz"
  check "httpGet port 8080" "$(f deploy web $ns '{.spec.template.spec.containers[0].livenessProbe.httpGet.port}')" "8080"
  check "initialDelaySeconds 10" "$(f deploy web $ns '{.spec.template.spec.containers[0].livenessProbe.initialDelaySeconds}')" "10"
  check "periodSeconds 10" "$(f deploy web $ns '{.spec.template.spec.containers[0].livenessProbe.periodSeconds}')" "10"
  check "Deployment ready" "$(ready $ns web)" "1"
  check "No restarts on replacement Pod" "$(kubectl get pods -n $ns -l app=web -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)" "0"
}

v16(){
  local ns=ckad-nodeport np ep
  check "Service type NodePort" "$(f svc web-nodeport $ns '{.spec.type}')" "NodePort"
  check "port 80" "$(f svc web-nodeport $ns '{.spec.ports[0].port}')" "80"
  check "targetPort 80" "$(f svc web-nodeport $ns '{.spec.ports[0].targetPort}')" "80"
  np=$(f svc web-nodeport $ns '{.spec.ports[0].nodePort}')
  yesno "nodePort set and in 30000-32767 (got '$np')" "$([[ -n $np && $np -ge 30000 && $np -le 32767 ]] && echo yes)"
  check "Selector app=web" "$(f svc web-nodeport $ns '{.spec.selector.app}')" "web"
  ep=$(kubectl get endpoints web-nodeport -n $ns -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | wc -w | tr -d ' ')
  yesno "Service has ready endpoints" "$([[ $ep -ge 1 ]] && echo yes)"
}

v17(){
  local ns=ckad-resources
  check "Request cpu 100m" "$(f deploy web $ns '{.spec.template.spec.containers[0].resources.requests.cpu}')" "100m"
  check "Limit cpu 300m" "$(f deploy web $ns '{.spec.template.spec.containers[0].resources.limits.cpu}')" "300m"
  check "Both replicas ready" "$(ready $ns web)" "2"
  yesno "Rollout completes" "$(kubectl rollout status deploy/web -n $ns --timeout=90s >/dev/null 2>&1 && echo yes)"
}

run(){ echo "== Lab $(printf %02d "$1") =="; "v$(printf %02d "$1")"; echo; }

case "${1:-all}" in
  all) for i in $(seq 1 17); do run "$i"; done ;;
  *)   run "$1" ;;
esac
echo "RESULT: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]

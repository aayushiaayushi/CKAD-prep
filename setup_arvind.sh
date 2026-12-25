#!/usr/bin/env bash
# ==============================================================================
# CKAD Practice Questions - Accurate Environment Setup Script
# Repository: https://github.com/aravind4799/CKAD-Practice-Questions
#
# Usage:
#   ./setup.sh              # Set up all 16 questions
#   ./setup.sh all          # Set up all 16 questions
#   ./setup.sh 3            # Set up / reset only Question 3
#   ./setup.sh 8 10 15      # Set up / reset multiple specific questions
#   ./setup.sh clean        # Delete all practice resources and generated files
#   ./setup.sh --help       # Show usage guide
#
# Environment Variables:
#   CKAD_LAB_DIR            # Override host file directory (defaults to /root
#                           # if writable, otherwise $HOME/ckad-lab)
# ==============================================================================

set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m'

info()  { printf "${BLUE}[INFO]${NC}  %s\n" "$*"; }
ok()    { printf "${GREEN}[READY]${NC} %s\n" "$*"; }
warn()  { printf "${YELLOW}[NOTE]${NC}  %s\n" "$*"; }
err()   { printf "${RED}[ERROR]${NC} %s\n" "$*" >&2; }

resolve_lab_dir() {
  if [[ -n "${CKAD_LAB_DIR:-}" ]]; then
    LAB_DIR="$CKAD_LAB_DIR"
    mkdir -p "$LAB_DIR"
    return
  fi

  if [[ -d "/root" && -w "/root" ]]; then
    LAB_DIR="/root"
  elif mkdir -p "/root" 2>/dev/null && [[ -w "/root" ]]; then
    LAB_DIR="/root"
  else
    LAB_DIR="${HOME}/ckad-lab"
    mkdir -p "$LAB_DIR"
  fi
}

check_cluster() {
  if ! command -v kubectl >/dev/null 2>&1; then
    err "kubectl is not installed or not in PATH."
    exit 1
  fi
  if ! kubectl cluster-info >/dev/null 2>&1; then
    err "Cannot connect to a Kubernetes cluster. Start your cluster (Minikube / Kind / Docker Desktop / OrbStack) first."
    exit 1
  fi
}

ensure_namespace() {
  local ns="$1"
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

# ------------------------------------------------------------------------------
# Question 1: Create Secret from Hardcoded Variables (Namespace: default)
# Also prepares containerPort 9090 & app=api label so Q1 and Q13 coexist cleanly.
# ------------------------------------------------------------------------------
setup_q1() {
  info "Q1: Setting up Deployment 'api-server' with hardcoded env vars in 'default'..."
  kubectl delete secret db-credentials -n default --ignore-not-found >/dev/null
  kubectl delete deploy api-server -n default --ignore-not-found --wait=true >/dev/null
  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api-server
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: api
  template:
    metadata:
      labels:
        app: api
    spec:
      containers:
        - name: api
          image: nginx:alpine
          ports:
            - containerPort: 9090
          command: ["/bin/sh", "-c"]
          args:
            - |
              printf 'server { listen 9090; location / { return 200 "api-server ok\\n"; } }\n' > /etc/nginx/conf.d/default.conf
              exec nginx -g 'daemon off;'
          env:
            - name: DB_USER
              value: "admin"
            - name: DB_PASS
              value: "Secret123!"
EOF
  ok "Q1 ready (Deployment 'api-server' in 'default'; Secret 'db-credentials' removed)."
}

# ------------------------------------------------------------------------------
# Question 2: Create CronJob with Schedule and History Limits (Namespace: default)
# ------------------------------------------------------------------------------
setup_q2() {
  info "Q2: Cleaning existing CronJob 'backup-job' in 'default'..."
  kubectl delete cronjob backup-job -n default --ignore-not-found >/dev/null
  kubectl delete job backup-job-test -n default --ignore-not-found >/dev/null
  ok "Q2 ready (clean state in 'default' for CronJob 'backup-job')."
}

# ------------------------------------------------------------------------------
# Question 3: Create SA, Role, and RoleBinding from Logs Error (Namespace: audit)
# Pod performs real Kubernetes API calls using its mounted ServiceAccount token.
# ------------------------------------------------------------------------------
setup_q3() {
  info "Q3: Setting up namespace 'audit' and Pod 'log-collector'..."
  ensure_namespace audit
  kubectl delete pod log-collector -n audit --ignore-not-found --wait=true >/dev/null
  kubectl delete rolebinding log-rb -n audit --ignore-not-found >/dev/null
  kubectl delete role log-role -n audit --ignore-not-found >/dev/null
  kubectl delete sa log-sa -n audit --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: log-collector
  namespace: audit
  labels:
    ckad-practice: "true"
spec:
  containers:
    - name: collector
      image: curlimages/curl:8.7.1
      command: ["/bin/sh", "-c"]
      args:
        - |
          CACERT=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          while true; do
            TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
            NS=$(cat /var/run/secrets/kubernetes.io/serviceaccount/namespace)
            RESP=$(curl -sS --cacert "$CACERT" -H "Authorization: Bearer $TOKEN" \
              "https://kubernetes.default.svc/api/v1/namespaces/$NS/pods" 2>&1 || true)
            if echo "$RESP" | grep -q '"status": *"Failure"'; then
              MSG=$(echo "$RESP" | grep '"message"' | sed 's/.*"message": *"//; s/",*$//; s/\\"/"/g')
              echo "ERROR: ${MSG:-$RESP}"
            elif echo "$RESP" | grep -q '"kind": *"PodList"'; then
              echo "INFO: Successfully listed pods in namespace \"$NS\""
            else
              echo "WARN: Unexpected API response: $RESP"
            fi
            sleep 5
          done
EOF
  ok "Q3 ready (Pod 'log-collector' running in namespace 'audit' with real RBAC checks)."
}

# ------------------------------------------------------------------------------
# Question 4: Fix Broken Pod with Correct ServiceAccount (Namespace: monitoring)
# Pod queries live K8s API for pods & services; only 'monitor-sa' is bound to
# 'metrics-reader' with the needed get/list/watch permissions.
# ------------------------------------------------------------------------------
setup_q4() {
  info "Q4: Setting up namespace 'monitoring', RBAC objects, and Pod 'metrics-pod'..."
  ensure_namespace monitoring
  kubectl delete pod metrics-pod -n monitoring --ignore-not-found --wait=true >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: monitor-sa
  namespace: monitoring
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: wrong-sa
  namespace: monitoring
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: admin-sa
  namespace: monitoring
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: metrics-reader
  namespace: monitoring
rules:
  - apiGroups: [""]
    resources: ["pods", "services"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: full-access
  namespace: monitoring
rules:
  - apiGroups: ["*"]
    resources: ["*"]
    verbs: ["*"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: view-only
  namespace: monitoring
rules:
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: monitor-binding
  namespace: monitoring
subjects:
  - kind: ServiceAccount
    name: monitor-sa
    namespace: monitoring
roleRef:
  kind: Role
  name: metrics-reader
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: admin-binding
  namespace: monitoring
subjects:
  - kind: ServiceAccount
    name: admin-sa
    namespace: monitoring
roleRef:
  kind: Role
  name: view-only
  apiGroup: rbac.authorization.k8s.io
---
apiVersion: v1
kind: Pod
metadata:
  name: metrics-pod
  namespace: monitoring
  labels:
    ckad-practice: "true"
spec:
  serviceAccountName: wrong-sa
  containers:
    - name: metrics-collector
      image: curlimages/curl:8.7.1
      command: ["/bin/sh", "-c"]
      args:
        - |
          CACERT=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt
          while true; do
            TOKEN=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)
            NS=$(cat /var/run/secrets/kubernetes.io/serviceaccount/namespace)
            PODS_RESP=$(curl -sS --cacert "$CACERT" -H "Authorization: Bearer $TOKEN" \
              "https://kubernetes.default.svc/api/v1/namespaces/$NS/pods" 2>&1 || true)
            SVCS_RESP=$(curl -sS --cacert "$CACERT" -H "Authorization: Bearer $TOKEN" \
              "https://kubernetes.default.svc/api/v1/namespaces/$NS/services" 2>&1 || true)
            if echo "$PODS_RESP" | grep -q '"status": *"Failure"'; then
              MSG=$(echo "$PODS_RESP" | grep '"message"' | sed 's/.*"message": *"//; s/",*$//; s/\\"/"/g')
              echo "ERROR: ${MSG:-$PODS_RESP}"
            elif echo "$SVCS_RESP" | grep -q '"status": *"Failure"'; then
              MSG=$(echo "$SVCS_RESP" | grep '"message"' | sed 's/.*"message": *"//; s/",*$//; s/\\"/"/g')
              echo "ERROR: ${MSG:-$SVCS_RESP}"
            else
              echo "INFO: Metrics fetched successfully for pods and services in \"$NS\""
            fi
            sleep 5
          done
EOF
  ok "Q4 ready (Pod 'metrics-pod' using 'wrong-sa' in namespace 'monitoring')."
}

# ------------------------------------------------------------------------------
# Question 5: Build Container Image with Podman/Docker and Save as Tarball
# ------------------------------------------------------------------------------
setup_q5() {
  resolve_lab_dir
  info "Q5: Creating Dockerfile in '${LAB_DIR}/app-source'..."
  mkdir -p "${LAB_DIR}/app-source"
  rm -f "${LAB_DIR}/my-app.tar"

  cat > "${LAB_DIR}/app-source/Dockerfile" <<'EOF'
FROM alpine:3.19
WORKDIR /app
RUN echo "my-app v1.0 ready" > /app/status.txt
CMD ["cat", "/app/status.txt"]
EOF
  ok "Q5 ready (Dockerfile created at '${LAB_DIR}/app-source/Dockerfile'; target tarball: '${LAB_DIR}/my-app.tar')."
}

# ------------------------------------------------------------------------------
# Question 6: Create Canary Deployment with Manual Traffic Split (Namespace: default)
# Includes tier=frontend label so Q6 and Q12 share Deployment 'web-app' cleanly.
# ------------------------------------------------------------------------------
setup_q6() {
  info "Q6: Setting up Deployment 'web-app' (5 replicas, v1) and Service 'web-service' in 'default'..."
  kubectl delete deploy web-app-canary -n default --ignore-not-found --wait=true >/dev/null
  kubectl delete deploy web-app -n default --ignore-not-found --wait=true >/dev/null
  kubectl delete svc web-service -n default --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-app
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 5
  selector:
    matchLabels:
      app: webapp
      version: v1
  template:
    metadata:
      labels:
        app: webapp
        version: v1
        tier: frontend
    spec:
      containers:
        - name: web
          image: nginx:alpine
          ports:
            - containerPort: 80
          command: ["/bin/sh", "-c"]
          args:
            - |
              echo "web-app version v1" > /usr/share/nginx/html/index.html
              exec nginx -g 'daemon off;'
---
apiVersion: v1
kind: Service
metadata:
  name: web-service
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  selector:
    app: webapp
  ports:
    - port: 80
      targetPort: 80
EOF
  ok "Q6 ready (Deployment 'web-app' [5 replicas] and Service 'web-service' in 'default')."
}

# ------------------------------------------------------------------------------
# Question 7: Fix NetworkPolicy by Updating Pod Labels (Namespace: network-demo)
# ------------------------------------------------------------------------------
setup_q7() {
  info "Q7: Setting up namespace 'network-demo', NetworkPolicies, and mislabeled Pods..."
  ensure_namespace network-demo
  kubectl delete pod frontend backend database -n network-demo --ignore-not-found --wait=true >/dev/null
  kubectl delete networkpolicy deny-all allow-frontend-to-backend allow-backend-to-db -n network-demo --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
  namespace: network-demo
spec:
  podSelector: {}
  policyTypes:
    - Ingress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-to-backend
  namespace: network-demo
spec:
  podSelector:
    matchLabels:
      role: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              role: frontend
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-backend-to-db
  namespace: network-demo
spec:
  podSelector:
    matchLabels:
      role: db
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              role: backend
---
apiVersion: v1
kind: Pod
metadata:
  name: frontend
  namespace: network-demo
  labels:
    role: wrong-frontend
spec:
  containers:
    - name: web
      image: nginx:alpine
---
apiVersion: v1
kind: Pod
metadata:
  name: backend
  namespace: network-demo
  labels:
    role: wrong-backend
spec:
  containers:
    - name: app
      image: nginx:alpine
---
apiVersion: v1
kind: Pod
metadata:
  name: database
  namespace: network-demo
  labels:
    role: wrong-db
spec:
  containers:
    - name: db
      image: redis:alpine
EOF
  ok "Q7 ready (3 NetworkPolicies and 3 mislabeled Pods in namespace 'network-demo')."
}

# ------------------------------------------------------------------------------
# Question 8: Fix Broken Deployment YAML (File: broken-deploy.yaml -> default)
# Genuinely broken: deprecated extensions/v1beta1 + missing/mismatched selector!
# ------------------------------------------------------------------------------
setup_q8() {
  resolve_lab_dir
  info "Q8: Writing broken manifest '${LAB_DIR}/broken-deploy.yaml'..."
  kubectl delete deploy broken-app -n default --ignore-not-found --wait=true >/dev/null

  cat > "${LAB_DIR}/broken-deploy.yaml" <<'EOF'
apiVersion: extensions/v1beta1
kind: Deployment
metadata:
  name: broken-app
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: wrong-label
  template:
    metadata:
      labels:
        app: myapp
    spec:
      containers:
        - name: web
          image: nginx:alpine
          ports:
            - containerPort: 80
EOF
  ok "Q8 ready (Broken manifest created at '${LAB_DIR}/broken-deploy.yaml')."
}

# ------------------------------------------------------------------------------
# Question 9: Perform Rolling Update and Rollback (Namespace: default)
# ------------------------------------------------------------------------------
setup_q9() {
  info "Q9: Creating Deployment 'app-v1' (image nginx:1.20) in 'default'..."
  kubectl delete deploy app-v1 -n default --ignore-not-found --wait=true >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: app-v1
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 2
  selector:
    matchLabels:
      app: app-v1
  template:
    metadata:
      labels:
        app: app-v1
    spec:
      containers:
        - name: web
          image: nginx:1.20
          ports:
            - containerPort: 80
EOF
  ok "Q9 ready (Deployment 'app-v1' running 'nginx:1.20' at revision 1 in 'default')."
}

# ------------------------------------------------------------------------------
# Question 10: Add Readiness Probe to Deployment (Namespace: default)
# Configures nginx on port 8080 AND serves HTTP 200 on /ready so rollout succeeds!
# ------------------------------------------------------------------------------
setup_q10() {
  info "Q10: Creating Deployment 'api-deploy' listening on port 8080 (/ready -> 200) in 'default'..."
  kubectl delete deploy api-deploy -n default --ignore-not-found --wait=true >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api-deploy
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 2
  selector:
    matchLabels:
      app: api-deploy
  template:
    metadata:
      labels:
        app: api-deploy
    spec:
      containers:
        - name: api
          image: nginx:alpine
          ports:
            - containerPort: 8080
          command: ["/bin/sh", "-c"]
          args:
            - |
              printf 'server {\n  listen 8080;\n  location / { return 200 "api ok\\n"; }\n  location = /ready { return 200 "ready\\n"; }\n}\n' > /etc/nginx/conf.d/default.conf
              exec nginx -g 'daemon off;'
EOF
  ok "Q10 ready (Deployment 'api-deploy' in 'default', serving /ready on port 8080 without probes)."
}

# ------------------------------------------------------------------------------
# Question 11: Configure Pod and Container Security Context (Namespace: default)
# Uses busybox so runAsUser: 1000 + NET_ADMIN runs cleanly without root-port crash.
# ------------------------------------------------------------------------------
setup_q11() {
  info "Q11: Creating Deployment 'secure-app' (container 'app') in 'default'..."
  kubectl delete deploy secure-app -n default --ignore-not-found --wait=true >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: secure-app
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: secure-app
  template:
    metadata:
      labels:
        app: secure-app
    spec:
      containers:
        - name: app
          image: busybox:1.36
          command: ["/bin/sh", "-c", "sleep 3600"]
EOF
  ok "Q11 ready (Deployment 'secure-app' with container 'app' and no securityContext in 'default')."
}

# ------------------------------------------------------------------------------
# Question 12: Fix Service Selector (Namespace: default)
# Reuses Deployment 'web-app' if already present (from Q6); creates broken 'web-svc'.
# ------------------------------------------------------------------------------
setup_q12() {
  info "Q12: Ensuring Deployment 'web-app' and broken Service 'web-svc' (selector app=wrongapp) in 'default'..."
  if ! kubectl get deploy web-app -n default >/dev/null 2>&1; then
    kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-app
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 2
  selector:
    matchLabels:
      app: webapp
      version: v1
  template:
    metadata:
      labels:
        app: webapp
        version: v1
        tier: frontend
    spec:
      containers:
        - name: web
          image: nginx:alpine
          ports:
            - containerPort: 80
EOF
  fi

  kubectl delete svc web-svc -n default --ignore-not-found >/dev/null
  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: web-svc
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  selector:
    app: wrongapp
  ports:
    - name: http
      port: 80
      targetPort: 80
    - name: http-8080
      port: 8080
      targetPort: 80
EOF
  ok "Q12 ready (Service 'web-svc' with broken selector 'app=wrongapp' in 'default')."
}

# ------------------------------------------------------------------------------
# Question 13: Create NodePort Service (Namespace: default)
# Reuses Deployment 'api-server' if present from Q1 so Q1 progress isn't lost.
# ------------------------------------------------------------------------------
setup_q13() {
  info "Q13: Ensuring Deployment 'api-server' (app=api, port 9090) and removing 'api-nodeport' in 'default'..."
  kubectl delete svc api-nodeport -n default --ignore-not-found >/dev/null

  if ! kubectl get deploy api-server -n default >/dev/null 2>&1; then
    setup_q1
  fi
  ok "Q13 ready (Deployment 'api-server' ready; create NodePort Service 'api-nodeport' in 'default')."
}

# ------------------------------------------------------------------------------
# Question 14: Create Ingress Resource (Namespace: default)
# Note: In 'all' mode, Service 'web-svc' is already created by Q12 with port 8080
# exposed so Q12's broken selector isn't overwritten. In standalone './setup.sh 14',
# Service 'web-svc' is created with selector 'app=web' on port 8080.
# ------------------------------------------------------------------------------
setup_q14() {
  local mode="${1:-standalone}"
  info "Q14: Setting up Deployment 'web-deploy' (app=web) for Ingress 'web-ingress' in 'default'..."
  kubectl delete ingress web-ingress -n default --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-deploy
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: web
          image: nginx:alpine
          ports:
            - containerPort: 80
EOF

  if [[ "$mode" != "all" ]] || ! kubectl get svc web-svc -n default >/dev/null 2>&1; then
    kubectl delete svc web-svc -n default --ignore-not-found >/dev/null
    kubectl apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: web-svc
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  selector:
    app: web
  ports:
    - port: 8080
      targetPort: 80
EOF
  fi
  ok "Q14 ready (Deployment 'web-deploy' and Service 'web-svc' ready; create Ingress 'web-ingress')."
}

# ------------------------------------------------------------------------------
# Question 15: Fix Ingress PathType (File: fix-ingress.yaml -> default)
# Genuinely broken: pathType: InvalidType, and Ingress is NOT pre-created!
# ------------------------------------------------------------------------------
setup_q15() {
  resolve_lab_dir
  info "Q15: Setting up Service 'api-svc' in 'default' and broken '${LAB_DIR}/fix-ingress.yaml'..."
  kubectl delete ingress api-ingress -n default --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api-svc-backend
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  replicas: 1
  selector:
    matchLabels:
      app: api-svc-backend
  template:
    metadata:
      labels:
        app: api-svc-backend
    spec:
      containers:
        - name: api
          image: nginx:alpine
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: api-svc
  namespace: default
  labels:
    ckad-practice: "true"
spec:
  selector:
    app: api-svc-backend
  ports:
    - port: 8080
      targetPort: 80
EOF

  cat > "${LAB_DIR}/fix-ingress.yaml" <<'EOF'
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: api-ingress
  namespace: default
spec:
  rules:
    - http:
        paths:
          - path: /api
            pathType: InvalidType
            backend:
              service:
                name: api-svc
                port:
                  number: 8080
EOF
  ok "Q15 ready (Broken Ingress manifest written to '${LAB_DIR}/fix-ingress.yaml')."
}

# ------------------------------------------------------------------------------
# Question 16: Add Resource Requests and Limits to Pod (Namespace: prod)
# Creates ONLY the ResourceQuota (does NOT pre-create 'resource-pod'!).
# ------------------------------------------------------------------------------
setup_q16() {
  info "Q16: Setting up namespace 'prod' with ResourceQuota 'prod-quota'..."
  ensure_namespace prod
  kubectl delete pod resource-pod -n prod --ignore-not-found --wait=true >/dev/null
  kubectl delete resourcequota prod-quota -n prod --ignore-not-found >/dev/null

  kubectl apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: ResourceQuota
metadata:
  name: prod-quota
  namespace: prod
spec:
  hard:
    limits.cpu: "2"
    limits.memory: "4Gi"
EOF
  ok "Q16 ready (ResourceQuota 'prod-quota' [limits.cpu=2, limits.memory=4Gi] in namespace 'prod')."
}

# ------------------------------------------------------------------------------
# Clean / Teardown
# ------------------------------------------------------------------------------
clean_all() {
  resolve_lab_dir
  info "Cleaning up all CKAD practice resources..."

  # Dedicated practice namespaces (plus legacy q1..q16 if user ran old setup)
  kubectl delete namespace audit monitoring network-demo prod \
    q1 q2 q3 q4 q5 q6 q7 q8 q9 q10 q11 q12 q13 q14 q15 q16 \
    --ignore-not-found >/dev/null 2>&1 || true

  # Resources in 'default' namespace
  kubectl delete deploy api-server web-app web-app-canary broken-app app-v1 \
    api-deploy secure-app web-deploy api-svc-backend \
    -n default --ignore-not-found >/dev/null
  kubectl delete svc web-service web-svc api-nodeport api-svc \
    -n default --ignore-not-found >/dev/null
  kubectl delete ingress web-ingress api-ingress \
    -n default --ignore-not-found >/dev/null
  kubectl delete cronjob backup-job -n default --ignore-not-found >/dev/null
  kubectl delete job backup-job-test -n default --ignore-not-found >/dev/null
  kubectl delete secret db-credentials -n default --ignore-not-found >/dev/null

  # Generated host lab files
  rm -rf "${LAB_DIR}/app-source" "${LAB_DIR}/my-app.tar" \
         "${LAB_DIR}/broken-deploy.yaml" "${LAB_DIR}/fix-ingress.yaml"

  ok "All CKAD practice resources and generated lab files have been removed."
}

usage() {
  cat <<EOF
CKAD Practice Setup Script

Usage:
  ./setup.sh              Set up all 16 practice questions
  ./setup.sh all          Set up all 16 practice questions
  ./setup.sh <1..16>...   Set up or reset specific question(s) (e.g. ./setup.sh 3 8 15)
  ./setup.sh clean        Remove all practice resources and generated files
  ./setup.sh --help       Show this help message

Environment:
  CKAD_LAB_DIR            Directory for host-file tasks Q5, Q8, Q15
                          (Default: /root if writable, otherwise \$HOME/ckad-lab)
EOF
}

run_all() {
  resolve_lab_dir
  echo "======================================================================"
  echo "            CKAD PRACTICE ENVIRONMENT SETUP (Q1 - Q16)                "
  echo "======================================================================"
  setup_q1
  setup_q2
  setup_q3
  setup_q4
  setup_q5
  setup_q6
  setup_q7
  setup_q8
  setup_q9
  setup_q10
  setup_q11
  setup_q12
  setup_q13
  setup_q14 "all"
  setup_q15
  setup_q16
  echo "======================================================================"
  ok "All 16 questions are set up!"
  if [[ "$LAB_DIR" != "/root" ]]; then
    warn "Host files for Q5, Q8, and Q15 were placed in '${LAB_DIR}' (since /root is not writable):"
    echo "       - Q5 : ${LAB_DIR}/app-source/Dockerfile  (save tarball to ${LAB_DIR}/my-app.tar)"
    echo "       - Q8 : ${LAB_DIR}/broken-deploy.yaml"
    echo "       - Q15: ${LAB_DIR}/fix-ingress.yaml"
  else
    info "Host files for Q5, Q8, and Q15 are in /root (/root/app-source, /root/broken-deploy.yaml, /root/fix-ingress.yaml)."
  fi
  warn "Note: Q12 and Q14 both reference 'Service/web-svc' in 'default'. Solve Q12 first, or run './setup.sh 14' to reset Q14 individually."
  echo "======================================================================"
}

main() {
  if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || "${1:-}" == "help" ]]; then
    usage
    exit 0
  fi

  check_cluster

  if [[ $# -eq 0 || "${1:-}" == "all" ]]; then
    run_all
    exit 0
  fi

  if [[ "${1:-}" == "clean" || "${1:-}" == "--clean" || "${1:-}" == "teardown" ]]; then
    clean_all
    exit 0
  fi

  resolve_lab_dir
  for arg in "$@"; do
    num="${arg#q}"
    num="${num#Q}"
    case "$num" in
      1)  setup_q1 ;;
      2)  setup_q2 ;;
      3)  setup_q3 ;;
      4)  setup_q4 ;;
      5)  setup_q5 ;;
      6)  setup_q6 ;;
      7)  setup_q7 ;;
      8)  setup_q8 ;;
      9)  setup_q9 ;;
      10) setup_q10 ;;
      11) setup_q11 ;;
      12) setup_q12 ;;
      13) setup_q13 ;;
      14) setup_q14 "standalone" ;;
      15) setup_q15 ;;
      16) setup_q16 ;;
      *)
        err "Unknown question or command: '$arg' (expected 1..16, all, or clean)"
        usage
        exit 1
        ;;
    esac
  done
}

main "$@"


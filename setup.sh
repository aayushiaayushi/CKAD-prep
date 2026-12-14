#!/usr/bin/env bash
# CKAD lab environment. Usage: ./setup.sh [cluster|labs|all]
set -euo pipefail
CLUSTER=ckad
LAB_DIR="${LAB_DIR:-$HOME/ckad-labs}"

need(){ command -v "$1" >/dev/null || { echo "Missing required tool: $1"; exit 1; }; }
ns(){ kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null; }

create_cluster(){
  need kind; need kubectl; need docker
  kind get clusters 2>/dev/null | grep -qx "$CLUSTER" && { echo "Cluster $CLUSTER exists"; return; }
  cat <<'YAML' | kind create cluster --name "$CLUSTER" --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
- role: control-plane
  kubeadmConfigPatches:
  - |
    kind: InitConfiguration
    nodeRegistration:
      kubeletExtraArgs:
        node-labels: "ingress-ready=true"
  extraPortMappings:
  - {containerPort: 80, hostPort: 80, protocol: TCP}
  - {containerPort: 30080, hostPort: 30080, protocol: TCP}
YAML
  kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml
  kubectl wait --namespace ingress-nginx --for=condition=ready pod \
    --selector=app.kubernetes.io/component=controller --timeout=240s
}

lab01(){ ns ckad-secret; kubectl apply -n ckad-secret -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: postgres-client}
spec:
  replicas: 1
  selector: {matchLabels: {app: postgres-client}}
  template:
    metadata: {labels: {app: postgres-client}}
    spec:
      containers:
      - name: client
        image: busybox:1.36
        command: ["sh","-c","sleep 3600"]
        env:
        - {name: POSTGRES_DB, value: appdb}
        - {name: POSTGRES_PASSWORD, value: s3cr3t-pass}
YAML
}

lab02(){ ns ckad-rollout; kubectl apply -n ckad-rollout -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: frontend}
spec:
  replicas: 3
  selector: {matchLabels: {app: frontend}}
  template:
    metadata: {labels: {app: frontend}}
    spec:
      containers:
      - name: nginx
        image: nginx:1.24-alpine
YAML
}

lab03(){ ns ckad-pod-cpu; kubectl apply -n ckad-pod-cpu -f - <<'YAML'
apiVersion: v1
kind: LimitRange
metadata: {name: cpu-max}
spec:
  limits:
  - type: Container
    max: {cpu: 500m}
YAML
  mkdir -p "$LAB_DIR/lab03"; cat > "$LAB_DIR/lab03/pod.yaml" <<'YAML'
apiVersion: v1
kind: Pod
metadata:
  name: worker
  namespace: ckad-pod-cpu
spec:
  containers:
  - name: worker
    image: nginx:1.25-alpine
    resources:
      requests:
        cpu: 200m
YAML
}

lab04(){ ns ckad-api; mkdir -p "$LAB_DIR/lab04"; cat > "$LAB_DIR/lab04/deprecated-deployment.yaml" <<'YAML'
# Do NOT apply this as-is: extensions/v1beta1 is no longer served.
apiVersion: extensions/v1beta1
kind: Deployment
metadata:
  name: legacy-app
  namespace: ckad-api
spec:
  replicas: 2
  template:
    metadata:
      labels:
        app: legacy-app
    spec:
      containers:
      - name: nginx
        image: nginx:1.25-alpine
        ports:
        - containerPort: 80
YAML
}

lab05(){ ns ckad-container; kubectl apply -n ckad-container -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: api}
spec:
  replicas: 1
  selector: {matchLabels: {app: api}}
  template:
    metadata: {labels: {app: api}}
    spec:
      containers:
      - name: old-container
        image: nginx:1.24-alpine
YAML
}

lab06(){ ns ckad-cron; }

lab07(){ ns ckad-ingress; kubectl apply -n ckad-ingress -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 1
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
      - name: nginx
        image: nginx:1.25-alpine
        ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: web}
spec:
  selector: {app: web}
  ports: [{port: 80, targetPort: 80}]
YAML
}

lab08(){ ns ckad-ingress-fix; kubectl apply -n ckad-ingress-fix -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: catalog}
spec:
  replicas: 2
  selector: {matchLabels: {app: catalog}}
  template:
    metadata: {labels: {app: catalog}}
    spec:
      containers:
      - name: nginx
        image: nginx:1.25-alpine
        ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: catalog}
spec:
  selector: {app: catalogue}   # BUG: Pods are labeled app=catalog
  ports: [{port: 80, targetPort: 80}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: catalog}
spec:
  ingressClassName: nginx
  rules:
  - host: catalog.ckad.local
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service: {name: catalog, port: {number: 80}}
YAML
}

lab09(){ ns ckad-canary; kubectl apply -n ckad-canary -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: storefront}
spec:
  replicas: 5
  selector: {matchLabels: {app: storefront}}
  template:
    metadata: {labels: {app: storefront}}
    spec:
      containers:
      - name: storefront
        image: nginx:1.24-alpine
        ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: storefront}
spec:
  selector: {app: storefront}
  ports: [{port: 80, targetPort: 80}]
YAML
}

lab10(){ ns ckad-security; kubectl apply -n ckad-security -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: toolbox}
spec:
  replicas: 1
  selector: {matchLabels: {app: toolbox}}
  template:
    metadata: {labels: {app: toolbox}}
    spec:
      containers:
      - name: toolbox
        image: busybox:1.36
        command: ["sh","-c","sleep 3600"]
YAML
}

lab11(){ ns ckad-network; kubectl apply -n ckad-network -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: app}
spec:
  replicas: 1
  selector: {matchLabels: {app: app}}
  template:
    metadata: {labels: {app: app}}
    spec:
      containers: [{name: nginx, image: nginx:1.25-alpine, ports: [{containerPort: 80}]}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: database}
spec:
  replicas: 1
  selector: {matchLabels: {app: database}}
  template:
    metadata: {labels: {app: database}}
    spec:
      containers: [{name: nginx, image: nginx:1.25-alpine, ports: [{containerPort: 80}]}]
---
apiVersion: v1
kind: Service
metadata: {name: app}
spec: {selector: {app: app}, ports: [{port: 80, targetPort: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: database}
spec: {selector: {app: database}, ports: [{port: 80, targetPort: 80}]}
---
apiVersion: v1
kind: Pod
metadata: {name: client}
spec:
  containers: [{name: client, image: busybox:1.36, command: ["sh","-c","sleep 3600"]}]
---
# Existing policies (setup-owned, the exam-style starting point)
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny}
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-dns}
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
  - ports: [{port: 53, protocol: UDP}, {port: 53, protocol: TCP}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-to-app}
spec:
  podSelector: {matchLabels: {app: app}}
  policyTypes: [Ingress]
  ingress:
  - from: [{podSelector: {matchLabels: {role: client}}}]
    ports: [{port: 80, protocol: TCP}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-to-database}
spec:
  podSelector: {matchLabels: {app: database}}
  policyTypes: [Ingress]
  ingress:
  - from: [{podSelector: {matchLabels: {role: client}}}]
    ports: [{port: 80, protocol: TCP}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: client-egress}
spec:
  podSelector: {matchLabels: {role: client}}
  policyTypes: [Egress]
  egress:
  - to:
    - podSelector: {matchLabels: {app: app}}
    - podSelector: {matchLabels: {app: database}}
    ports: [{port: 80, protocol: TCP}]
YAML
}

lab12(){
  mkdir -p "$LAB_DIR/lab12"
  cat > "$LAB_DIR/lab12/Dockerfile" <<'EOF'
FROM nginx:1.25-alpine
COPY index.html /usr/share/nginx/html/index.html
EOF
  echo "<h1>CKAD lab 12</h1>" > "$LAB_DIR/lab12/index.html"
}

lab13(){ ns ckad-rbac; kubectl apply -n ckad-rbac -f - <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: log-viewer}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: pod-lister}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: pod-reader}
rules:
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["get","list","watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: configmap-reader}
rules:
- apiGroups: [""]
  resources: ["configmaps"]
  verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: pod-lister-binding}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: pod-reader}
subjects: [{kind: ServiceAccount, name: pod-lister, namespace: ckad-rbac}]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: log-viewer-binding}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: configmap-reader}
subjects: [{kind: ServiceAccount, name: log-viewer, namespace: ckad-rbac}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: inspector}
spec:
  replicas: 1
  selector: {matchLabels: {app: inspector}}
  template:
    metadata: {labels: {app: inspector}}
    spec:
      containers:
      - name: inspector
        image: alpine/k8s:1.30.2
        command: ["sh","-c","while true; do kubectl get pods -n ckad-rbac; sleep 20; done"]
YAML
}

lab14(){ ns ckad-workload-sa; kubectl apply -n ckad-workload-sa -f - <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: application-sa}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: application}
spec:
  replicas: 1
  selector: {matchLabels: {app: application}}
  template:
    metadata: {labels: {app: application}}
    spec:
      containers: [{name: nginx, image: nginx:1.25-alpine}]
YAML
}

lab15(){ ns ckad-probe; kubectl apply -n ckad-probe -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 1
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
      - name: web
        image: python:3.12-alpine
        command: ["sh","-c","mkdir -p /www && echo ok > /www/healthz && python -m http.server 8080 --directory /www"]
        ports: [{containerPort: 8080}]
YAML
}

lab16(){ ns ckad-nodeport; kubectl apply -n ckad-nodeport -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 2
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers: [{name: nginx, image: nginx:1.25-alpine, ports: [{containerPort: 80}]}]
YAML
}

lab17(){ ns ckad-resources; kubectl apply -n ckad-resources -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata: {name: web}
spec:
  replicas: 2
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers: [{name: nginx, image: nginx:1.25-alpine}]
YAML
}

make_labs(){
  need kubectl
  for i in $(seq -w 1 17); do "lab$i"; echo "Lab $i ready"; done
  echo "Done. Lab files: $LAB_DIR"
}

case "${1:-labs}" in
  cluster) create_cluster ;;
  labs)    make_labs ;;
  all)     create_cluster; make_labs ;;
  *) echo "Usage: $0 [cluster|labs|all]"; exit 1 ;;
esac

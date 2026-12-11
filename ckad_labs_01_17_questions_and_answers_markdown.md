# CKAD Practice Labs (01 - 17) - Questions and Step-by-Step Solutions

---

## Lab 01 - Move hard-coded database values to a Secret

**Question:**
The `postgres-client` Deployment in namespace `ckad-secret` contains the PostgreSQL database name and password as literal environment variable values. Create Secret `postgres-credentials` with keys `database` and `password`, update the Deployment to consume those keys, and redeploy it.

**Steps:**
1. Inspect the existing Deployment to retrieve the literal database name and password values:
   ```bash
   kubectl get deploy postgres-client -n ckad-secret -o yaml
   ```

2. Create the Secret `postgres-credentials` with keys `database` and `password`:
   ```bash
   kubectl create secret generic postgres-credentials -n ckad-secret \
     --from-literal=database='<DB_NAME>' \
     --from-literal=password='<DB_PASSWORD>'
   ```

3. Export the Deployment manifest and replace the literal values under `env[].value` with `secretKeyRef`:
   ```bash
   kubectl get deploy postgres-client -n ckad-secret -o yaml > deploy.yaml
   ```
   Update the `env` section in `deploy.yaml`:
   ```yaml
   env:
     - name: POSTGRES_DB
       valueFrom:
         secretKeyRef:
           name: postgres-credentials
           key: database
     - name: POSTGRES_PASSWORD
       valueFrom:
         secretKeyRef:
           name: postgres-credentials
           key: password
   ```

4. Apply the updated Deployment and verify the rollout:
   ```bash
   kubectl apply -f deploy.yaml
   kubectl rollout status deploy/postgres-client -n ckad-secret
   kubectl get pods -n ckad-secret
   ```

---

## Lab 02 - Configure, perform, and roll back an update

**Question:**
For Deployment `frontend` in namespace `ckad-rollout`, configure rolling updates with `maxUnavailable: 1` and `maxSurge: 2`. Update image `nginx` from `nginx:1.24-alpine` to `nginx:1.25-alpine`, verify the rollout, and then roll back to the previous revision.

**Steps:**
1. Patch Deployment `frontend` to set `maxUnavailable: 1` and `maxSurge: 2`:
   ```bash
   kubectl patch deploy frontend -n ckad-rollout --type='merge' -p \
     '{"spec":{"strategy":{"type":"RollingUpdate","rollingUpdate":{"maxUnavailable":1,"maxSurge":2}}}}'
   ```

2. Update the `nginx` container image to `nginx:1.25-alpine` and verify:
   ```bash
   kubectl set image deploy/frontend nginx=nginx:1.25-alpine -n ckad-rollout
   kubectl rollout status deploy/frontend -n ckad-rollout
   kubectl get deploy frontend -n ckad-rollout -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
   ```

3. Roll back to the previous revision and verify `nginx:1.24-alpine` is restored:
   ```bash
   kubectl rollout undo deploy/frontend -n ckad-rollout
   kubectl rollout status deploy/frontend -n ckad-rollout
   kubectl get deploy frontend -n ckad-rollout -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
   ```

---

## Lab 03 - Create a Pod with CPU constraints

**Question:**
A Pod manifest is provided in `pod.yaml`. Inspect the namespace `ckad-pod-cpu` and set the Pod's container CPU limit to half of the maximum allowed CPU value. Keep the existing CPU request unchanged. Create Pod `worker` in namespace `ckad-pod-cpu` using the updated file.

**Steps:**
1. Inspect the `LimitRange` in namespace `ckad-pod-cpu` to find the max CPU:
   ```bash
   kubectl describe limitrange -n ckad-pod-cpu
   ```
   *(Max CPU is `500m`, so half of the maximum allowed CPU is `250m`.)*

2. Edit `pod.yaml` to add `resources.limits.cpu: 250m` while preserving `resources.requests.cpu: 200m`:
   ```yaml
   apiVersion: v1
   kind: Pod
   metadata:
     name: worker
     namespace: ckad-pod-cpu
   spec:
     containers:
       - name: worker
         image: <existing-image>
         resources:
           requests:
             cpu: 200m
           limits:
             cpu: 250m
   ```

3. Create the Pod and verify its configuration:
   ```bash
   kubectl apply -f pod.yaml
   kubectl get pod worker -n ckad-pod-cpu -o yaml
   ```

---

## Lab 04 - Replace a deprecated Deployment API

**Question:**
Manifest `deprecated-deployment.yaml` uses an API version no longer served by current Kubernetes releases. Update it to a supported API version and deploy it in namespace `ckad-api`.

**Steps:**
1. Inspect `deprecated-deployment.yaml`:
   ```bash
   cat deprecated-deployment.yaml
   ```

2. Update `apiVersion` to `apps/v1`, set `namespace` to `ckad-api`, and ensure `spec.selector.matchLabels` matches `spec.template.metadata.labels`:
   ```yaml
   apiVersion: apps/v1
   kind: Deployment
   metadata:
     name: <deployment-name>
     namespace: ckad-api
   spec:
     replicas: 2
     selector:
       matchLabels:
         app: <app-label>
     template:
       metadata:
         labels:
           app: <app-label>
       spec:
         containers:
           - name: <container-name>
             image: <image-name>
   ```

3. Apply the manifest and verify two Pods become ready:
   ```bash
   kubectl apply -f deprecated-deployment.yaml
   kubectl get pods -n ckad-api
   ```

---

## Lab 05 - Update a container name and image

**Question:**
Update Deployment `api` in namespace `ckad-container`. Rename container `old-container` to `web-container` and set its image to `nginx:1.25-alpine`. Ensure the resulting Pod reaches `Running`.

**Steps:**
1. Export Deployment `api`:
   ```bash
   kubectl get deploy api -n ckad-container -o yaml > api-deploy.yaml
   ```

2. Edit `api-deploy.yaml` to rename `old-container` to `web-container` and update the image to `nginx:1.25-alpine`:
   ```yaml
   spec:
     template:
       spec:
         containers:
           - name: web-container
             image: nginx:1.25-alpine
   ```

3. Apply the updated Deployment and verify the rollout:
   ```bash
   kubectl apply -f api-deploy.yaml
   kubectl rollout status deploy/api -n ckad-container
   kubectl get pods -n ckad-container
   ```

---

## Lab 06 - Create a CronJob and trigger a manual Job

**Question:**
In namespace `ckad-cron`, create CronJob `half-hour-report` that runs every 30 minutes. It must use container name `sp`, image `busybox:1.28`, and restart policy `Never`. Run `/bin/sh -c 'date; echo Hello from the Kubernetes cluster'`. Set each Job's `activeDeadlineSeconds` to `3`. Retain up to `3` successful Jobs and `1` failed Job using `successfulJobsHistoryLimit` and `failedJobsHistoryLimit`. Create a Job named `manual-test` from CronJob `half-hour-report` to run it immediately.

**Steps:**
1. Generate a base CronJob manifest:
   ```bash
   kubectl create cronjob half-hour-report -n ckad-cron \
     --image=busybox:1.28 \
     --schedule="*/30 * * * *" \
     --restart=Never \
     --dry-run=client -o yaml -- /bin/sh -c 'date; echo Hello from the Kubernetes cluster' > cronjob.yaml
   ```

2. Update `cronjob.yaml` with container name `sp`, `activeDeadlineSeconds: 3`, `successfulJobsHistoryLimit: 3`, and `failedJobsHistoryLimit: 1`:
   ```yaml
   apiVersion: batch/v1
   kind: CronJob
   metadata:
     name: half-hour-report
     namespace: ckad-cron
   spec:
     schedule: "*/30 * * * *"
     successfulJobsHistoryLimit: 3
     failedJobsHistoryLimit: 1
     jobTemplate:
       spec:
         activeDeadlineSeconds: 3
         template:
           spec:
             restartPolicy: Never
             containers:
               - name: sp
                 image: busybox:1.28
                 command:
                   - /bin/sh
                   - -c
                   - date; echo Hello from the Kubernetes cluster
   ```

3. Create the CronJob and trigger the manual Job:
   ```bash
   kubectl apply -f cronjob.yaml
   kubectl create job manual-test --from=cronjob/half-hour-report -n ckad-cron
   kubectl get jobs -n ckad-cron
   kubectl logs -n ckad-cron -l job-name=manual-test
   ```

---

## Lab 07 - Create an Ingress

**Question:**
Deployment and Service `web` already exist in namespace `ckad-ingress` on a kind cluster. Create Ingress `web` using class `nginx`. Route host `ckad.local` and path prefix `/` to Service `web` on port `80`. Use curl to request `http://ckad.local/` through the Ingress controller and show the HTTP status and response body.

**Steps:**
1. Create `ingress.yaml` using `networking.k8s.io/v1`:
   ```yaml
   apiVersion: networking.k8s.io/v1
   kind: Ingress
   metadata:
     name: web
     namespace: ckad-ingress
   spec:
     ingressClassName: nginx
     rules:
       - host: ckad.local
         http:
           paths:
             - path: /
               pathType: Prefix
               backend:
                 service:
                   name: web
                   port:
                     number: 80
   ```

2. Apply the Ingress and verify:
   ```bash
   kubectl apply -f ingress.yaml
   kubectl get ingress web -n ckad-ingress
   ```

3. Send the HTTP request through the Ingress controller using `curl`:
   ```bash
   curl -i -s -H "Host: ckad.local" http://localhost/
   ```

---

## Lab 08 - Troubleshoot an inaccessible Ingress

**Question:**
Ingress, Service, and Deployment `catalog` exist in namespace `ckad-ingress-fix`, but `http://catalog.ckad.local/` is inaccessible. Identify and fix the configuration issue.

**Steps:**
1. Inspect the Ingress, Service, Endpoints, and Pods in `ckad-ingress-fix`:
   ```bash
   kubectl get ingress,svc,endpoints,pods -n ckad-ingress-fix
   kubectl describe ingress catalog -n ckad-ingress-fix
   kubectl describe svc catalog -n ckad-ingress-fix
   ```

2. Identify the broken link along `Ingress -> Service -> Endpoints/Pods` (such as a Service selector mismatch leaving Endpoints empty, an incorrect `targetPort`/`port`, or an Ingress `host`/`path`/`backend` mismatch).

3. Fix only the misconfigured field (for example, updating the Service selector or port) and verify Endpoints and HTTP access:
   ```bash
   kubectl get endpoints catalog -n ckad-ingress-fix
   curl -i -s -H "Host: catalog.ckad.local" http://localhost/
   ```

---

## Lab 09 - Create a canary deployment

**Question:**
Namespace `ckad-canary` may contain no more than ten application Pods. Deployment `storefront` runs five Pods with image `nginx:1.24-alpine`. Scale it to eight Pods and create a canary Deployment named `storefront-canary` with two Pods using image `nginx:1.25-alpine`. Both versions must receive traffic through the existing Service `storefront`, targeting approximately 80% stable traffic and 20% canary traffic.

**Steps:**
1. Scale the stable Deployment `storefront` from `5` to `8` replicas:
   ```bash
   kubectl scale deploy storefront -n ckad-canary --replicas=8
   ```

2. Inspect Service `storefront` to confirm its selector labels:
   ```bash
   kubectl get svc storefront -n ckad-canary -o yaml
   ```

3. Create `canary.yaml` for Deployment `storefront-canary` with `2` replicas, image `nginx:1.25-alpine`, and matching Service selector labels (`app: storefront`):
   ```yaml
   apiVersion: apps/v1
   kind: Deployment
   metadata:
     name: storefront-canary
     namespace: ckad-canary
   spec:
     replicas: 2
     selector:
       matchLabels:
         app: storefront
         track: canary
     template:
       metadata:
         labels:
           app: storefront
           track: canary
       spec:
         containers:
           - name: storefront
             image: nginx:1.25-alpine
             ports:
               - containerPort: 80
   ```

4. Apply the canary Deployment and verify replica counts and endpoints:
   ```bash
   kubectl apply -f canary.yaml
   kubectl get deploy -n ckad-canary
   kubectl get pods -n ckad-canary
   kubectl get endpoints storefront -n ckad-canary
   ```

---

## Lab 10 - Configure security context and capabilities

**Question:**
Update Deployment `toolbox` in namespace `ckad-security`. Configure container `toolbox` to run as user ID `1000` and add Linux capabilities `NET_ADMIN` and `SYS_TIME`.

**Steps:**
1. Export Deployment `toolbox`:
   ```bash
   kubectl get deploy toolbox -n ckad-security -o yaml > toolbox.yaml
   ```

2. Add `runAsUser: 1000` and `capabilities.add` (`NET_ADMIN`, `SYS_TIME`) under `spec.template.spec.containers[0].securityContext`:
   ```yaml
   spec:
     template:
       spec:
         containers:
           - name: toolbox
             image: <existing-image>
             securityContext:
               runAsUser: 1000
               capabilities:
                 add:
                   - NET_ADMIN
                   - SYS_TIME
   ```

3. Apply the updated manifest and verify the rollout:
   ```bash
   kubectl apply -f toolbox.yaml
   kubectl rollout status deploy/toolbox -n ckad-security
   kubectl get deploy toolbox -n ckad-security -o jsonpath='{.spec.template.spec.containers[0].securityContext}{"\n"}'
   ```

---

## Lab 11 - Network Policy

**Question:**
Namespace `ckad-network` contains an `app` Deployment, a `database` Deployment, and a `client` Pod. Services `app` and `database` expose the corresponding Deployments on TCP port 80. NetworkPolicies are already configured, but Pod `client` cannot connect to either Service. Ensure Pod `client` can connect only to `app` and `database` on TCP port 80, with no access to other workloads. Do not modify, delete, or replace any existing NetworkPolicy, and do not create additional NetworkPolicies.

**Steps:**
1. Inspect existing `NetworkPolicy` resources and Pod labels in `ckad-network`:
   ```bash
   kubectl get netpol,pods,svc -n ckad-network --show-labels
   kubectl get netpol -n ckad-network -o yaml
   ```

2. Identify the Pod labels required by the existing `NetworkPolicy` rules (on `client`, `app`, or `database` Pods) and apply the missing label to the appropriate Pod(s) without modifying any `NetworkPolicy`:
   ```bash
   kubectl label pod <pod-name> -n ckad-network <key>=<value> --overwrite
   ```

3. Verify connectivity from `client` to `app` and `database` on TCP port 80, and confirm other workloads remain blocked:
   ```bash
   kubectl exec -n ckad-network client -- nc -zv -w 2 app 80
   kubectl exec -n ckad-network client -- nc -zv -w 2 database 80
   ```

---

## Lab 12 - Build and export a Docker image

**Question:**
Build the Docker image defined in this directory. Tag it `ckad-web:v1` and export it to `ckad-web-v1.tar`.

**Steps:**
1. Verify `Dockerfile` and `index.html` are present in the working directory:
   ```bash
   ls -la
   ```

2. Build and tag the Docker image:
   ```bash
   docker build -t ckad-web:v1 .
   ```

3. Export the image to `ckad-web-v1.tar` and verify the archive:
   ```bash
   docker save -o ckad-web-v1.tar ckad-web:v1
   ls -lh ckad-web-v1.tar
   ```

---

## Lab 13 - Diagnose and correct a ServiceAccount/RBAC issue

**Question:**
Deployment `inspector` in namespace `ckad-rbac` is running, but its logs contain errors. Inspect the logs to identify the issue, then review the available ServiceAccounts and their existing RBAC permissions to determine which ServiceAccount can resolve it. Update only the Deployment to use that ServiceAccount and verify that the errors are resolved. Do not modify ServiceAccounts, Roles, or RoleBindings.

**Steps:**
1. Check the logs of Deployment `inspector` to confirm the `Forbidden` RBAC error:
   ```bash
   kubectl logs -n ckad-rbac deploy/inspector
   ```

2. Check which ServiceAccount in `ckad-rbac` has permission to `list` `pods`:
   ```bash
   kubectl get sa,roles,rolebindings -n ckad-rbac
   kubectl auth can-i list pods -n ckad-rbac --as=system:serviceaccount:ckad-rbac:<sa-name>
   ```

3. Update Deployment `inspector` to use the authorized ServiceAccount:
   ```bash
   kubectl set serviceaccount deploy/inspector <authorized-sa-name> -n ckad-rbac
   ```

4. Verify the rollout and check the new Pod logs:
   ```bash
   kubectl rollout status deploy/inspector -n ckad-rbac
   kubectl logs -n ckad-rbac deploy/inspector --tail=50
   ```

---

## Lab 14 - Assign a ServiceAccount to a workload

**Question:**
Deployment `application` in namespace `ckad-workload-sa` currently uses the namespace's `default` ServiceAccount. Update it to use existing ServiceAccount `application-sa`.

**Steps:**
1. Update Deployment `application` to use ServiceAccount `application-sa`:
   ```bash
   kubectl set serviceaccount deploy/application application-sa -n ckad-workload-sa
   ```

2. Verify the rollout and confirm the running Pod uses `application-sa`:
   ```bash
   kubectl rollout status deploy/application -n ckad-workload-sa
   kubectl get pods -n ckad-workload-sa -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.serviceAccountName}{"\n"}{end}'
   ```

---

## Lab 15 - Configure a liveness probe

**Question:**
Deployment `web` in namespace `ckad-probe` is running without a liveness probe. Configure an HTTP GET liveness probe for container `web` on path `/healthz`, port `8080`, with initial delay `10` seconds and period `10` seconds.

**Steps:**
1. Export Deployment `web`:
   ```bash
   kubectl get deploy web -n ckad-probe -o yaml > web-probe.yaml
   ```

2. Add the `livenessProbe` to container `web` in `web-probe.yaml`:
   ```yaml
   containers:
     - name: web
       image: <existing-image>
       livenessProbe:
         httpGet:
           path: /healthz
           port: 8080
         initialDelaySeconds: 10
         periodSeconds: 10
   ```

3. Apply the updated manifest and verify Pod health:
   ```bash
   kubectl apply -f web-probe.yaml
   kubectl rollout status deploy/web -n ckad-probe
   kubectl get pods -n ckad-probe
   ```

---

## Lab 16 - Expose a Deployment with NodePort

**Question:**
Expose Deployment `web` in namespace `ckad-nodeport` as Service `web-nodeport`. The Service must listen on port `80`, target container port `80`, and select the Deployment's Pods.

**Steps:**
1. Expose Deployment `web` as a `NodePort` Service:
   ```bash
   kubectl expose deploy web -n ckad-nodeport \
     --name=web-nodeport \
     --type=NodePort \
     --port=80 \
     --target-port=80
   ```

2. Verify the Service type, ports, and ready endpoints:
   ```bash
   kubectl get svc web-nodeport -n ckad-nodeport
   kubectl get endpoints web-nodeport -n ckad-nodeport
   ```

---

## Lab 17 - Add CPU requests and limits

**Question:**
In namespace `ckad-resources`, update Deployment `web` so container `nginx` requests `100m` CPU and is limited to `300m` CPU. Redeploy the application.

**Steps:**
1. Export Deployment `web`:
   ```bash
   kubectl get deploy web -n ckad-resources -o yaml > web-resources.yaml
   ```

2. Set `requests.cpu` to `100m` and `limits.cpu` to `300m` on container `nginx`:
   ```yaml
   containers:
     - name: nginx
       image: <existing-image>
       resources:
         requests:
           cpu: 100m
         limits:
           cpu: 300m
   ```

3. Apply the updated manifest and verify the rollout:
   ```bash
   kubectl apply -f web-resources.yaml
   kubectl rollout status deploy/web -n ckad-resources
   kubectl get deploy web -n ckad-resources
   ```
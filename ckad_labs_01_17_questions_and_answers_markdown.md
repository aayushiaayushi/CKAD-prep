# CKAD Practice Labs (17)

Quick start:
1. `./setup.sh all` creates a kind cluster and all 17 lab starting states.
2. Do the labs. Each lab's question is listed below.
3. `./validate.sh 5` checks one lab. `./validate.sh all` checks everything.
4. `./cleanup.sh` removes everything.

Requirements: docker, kind, kubectl, curl (lab 12 needs docker only).

## Questions

1. **Move hard-coded database values to a Secret** (ns `ckad-secret`): Deployment `postgres-client` has literal `POSTGRES_DB` and `POSTGRES_PASSWORD` env values. Create Secret `postgres-credentials` with keys `database` and `password`, point the env vars at those keys, and redeploy.
2. **Configure, perform, and roll back an update** (ns `ckad-rollout`): Deployment `frontend` gets `maxUnavailable: 1` and `maxSurge: 2`. Change image `nginx:1.24-alpine` to `nginx:1.25-alpine`, verify the rollout, then roll back to the previous revision.
3. **Create a Pod with CPU constraints** (ns `ckad-pod-cpu`): Inspect the namespace LimitRange. Set the container CPU limit in `~/ckad-labs/lab03/pod.yaml` to half the maximum. Keep the CPU request. Create Pod `worker`.
4. **Replace a deprecated Deployment API** (ns `ckad-api`): `~/ckad-labs/lab04/deprecated-deployment.yaml` uses an API version current Kubernetes no longer serves. Change it to `apps/v1`, add the required selector, and deploy it so two Pods are ready.
5. **Update a container name and image** (ns `ckad-container`): In Deployment `api`, rename container `old-container` to `web-container` and set image `nginx:1.25-alpine`. The Pod must reach Running.
6. **Create a CronJob** (ns `ckad-cron`): CronJob `half-hour-report`, every 30 minutes, batch/v1. Container `sp`, image `busybox:1.28`, restartPolicy Never, command `/bin/sh -c "date; echo Hello from the Kubernetes cluster"`. Set Job `activeDeadlineSeconds: 3`, successful history 3, failed history 1. Create Job `manual-test` from the CronJob.
7. **Create an Ingress** (ns `ckad-ingress`): Deployment and Service `web` exist. Create Ingress `web` with class `nginx`, host `ckad.local`, path `/` (Prefix) to Service `web` port 80. Curl `http://ckad.local/` and show the status and body.
8. **Troubleshoot an inaccessible Ingress** (ns `ckad-ingress-fix`): `http://catalog.ckad.local/` fails. Find and fix the one misconfiguration between Ingress, Service and Pods. Change nothing else. Service `catalog` needs at least one endpoint.
9. **Create a canary Deployment** (ns `ckad-canary`): Scale `storefront` to 8 Pods. Create Deployment `storefront-canary` with 2 Pods on `nginx:1.25-alpine`. Both must receive traffic through Service `storefront` (about 80% stable, 20% canary). Keep the namespace at 10 or fewer Pods.
10. **Configure security context and capabilities** (ns `ckad-security`): Deployment `toolbox`, container `toolbox` runs as user ID 1000 (container level) and adds capabilities `NET_ADMIN` and `SYS_TIME`.
11. **Network Policy** (ns `ckad-network`): Pod `client` must reach Services `app` and `database` on TCP 80 and nothing else. Do not modify, delete, or create NetworkPolicies.
12. **Build and export a Docker image** (dir `~/ckad-labs/lab12`): Build the Dockerfile, tag `ckad-web:v1`, export to `ckad-web-v1.tar`, so `docker load` can load it.
13. **Diagnose and correct a ServiceAccount/RBAC issue** (ns `ckad-rbac`): Deployment `inspector` logs show a Forbidden error. Find the ServiceAccount that can list Pods and set only the Deployment's `serviceAccountName` to it. Do not change ServiceAccounts, Roles or RoleBindings.
14. **Assign a ServiceAccount to a workload** (ns `ckad-workload-sa`): Deployment `application` uses `default`. Switch it to existing ServiceAccount `application-sa`. The running Pod must report `application-sa`.
15. **Configure a liveness probe** (ns `ckad-probe`): Deployment `web`, container `web`: HTTP GET `/healthz` on port 8080, initialDelaySeconds 10, periodSeconds 10. The replacement Pod must stay running without restarts.
16. **Expose a Deployment with NodePort** (ns `ckad-nodeport`): Expose Deployment `web` as Service `web-nodeport`, type NodePort, port 80, targetPort 80, selecting the Deployment's Pods. Use nodePort 30080 (mapped by the kind config).
17. **Add CPU requests and limits** (ns `ckad-resources`): In Deployment `web`, container `nginx` requests 100m CPU and is limited to 300m. Redeploy. Both replicas must become available.

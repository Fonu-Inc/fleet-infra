# TruckMoov Architecture

End-to-end reference for the CI/CD pipeline and live runtime. Aimed at new devs who need to understand how a `git push` becomes a running pod.

## Repos

| Repo | Owns | CI workflow |
|---|---|---|
| `truckmoov-services-go` | dispatch, notification, tracking | `.github/workflows/services-go-cicd.yml` |
| `truckmoov-services-ts` | auth, fleet | `.github/workflows/auth-cicd.yml` |
| `truckmoov-services-py` | route-solver | `.github/workflows/route-solver-cicd.yml` |
| `truckmoov-platform` | platform infra (kong, grafana, loki, promtail, nats, redis, postgres-svc, valhalla, traccar, api-docs) | `.github/workflows/platform-cicd.yml` |
| `truckmoov-gitops` | ArgoCD `Application` manifests + kustomize overlays — single source of truth for what runs in the cluster | n/a (target of CI) |

## High-level flow

```
                  ┌─────────────────────────┐
                  │  developer push to main │
                  └────────────┬────────────┘
                               │
                  ┌────────────▼────────────┐
                  │   GitHub Actions (CI)   │
                  │ validate → build → push │
                  └────────────┬────────────┘
                               │
            ┌──────────────────┼──────────────────┐
            ▼                                     ▼
     ┌─────────────┐                   ┌────────────────────┐
     │   GHCR      │                   │ truckmoov-gitops   │
     │ container   │                   │ kustomize edit set │
     │  images     │                   │ image + git push   │
     └─────────────┘                   └──────────┬─────────┘
                                                  │
                                                  │ GitHub webhook
                                                  │ POST https://194.5.152.212/argocd/api/webhook
                                                  ▼
                                       ┌──────────────────┐
                                       │     ArgoCD       │
                                       │ application-     │
                                       │ controller       │
                                       │ kubectl apply    │
                                       └────────┬─────────┘
                                                │
                                                ▼
                                       ┌──────────────────┐
                                       │   k3s cluster    │
                                       │ 194.5.152.212    │
                                       └──────────────────┘
```

---

## 1. CI pipelines

Each service repo has the same shape: `validate` → `publish` → `update-gitops`.

### `services-go` (dispatch, notification, tracking)

| Job | Steps |
|---|---|
| `validate` | gofmt check, `go vet`, `go test ./...`, build 3 binaries |
| `publish` (matrix: dispatch, notification, tracking) | `docker login ghcr.io`, `docker buildx build --platform linux/amd64,linux/arm64 --push -f Dockerfile.<svc> -t ghcr.io/fonu-inc/truckmoov-<svc>:sha-<GIT_SHA> .` |
| `update-gitops` | Clone `truckmoov-gitops`, `kustomize edit set image ghcr.io/fonu-inc/truckmoov-<svc>:sha-<GIT_SHA>` for each of dispatch/notification/tracking, commit as `github-actions[bot]`, push |

Trigger: PR or push to main matching `cmd/**`, `internal/**`, `pkg/**`, `api/**`, `deploy/**`, `docs/**`, `Dockerfile.*`, `Makefile`, `go.mod`, `go.sum`, `.env.example`, `.github/workflows/services-go-cicd.yml`. Plus `workflow_dispatch`.

Secrets: `GITHUB_TOKEN` (builtin), `GITOPS_TOKEN` (PAT with `repo` scope on `truckmoov-gitops`).

### `services-ts` (auth, fleet)

Same shape. `validate` runs `pnpm install --frozen-lockfile && pnpm lint && pnpm test && pnpm build`. `publish` is a 2-image matrix (auth, fleet).

### `services-py` (route-solver)

Same shape, single image. `validate` runs `pip install -r route-solver/requirements.txt`, `make proto`, `pytest tests/ -v`. `publish` builds `route-solver/Dockerfile`.

### `truckmoov-platform`

Different: **no image builds** — platform infra uses upstream images (nginx, kong:3.6, grafana/grafana-oss, grafana/loki, grafana/promtail, nats, redis, traccar/traccar, valhalla). CI only syncs manifests to gitops.

| Job | Steps |
|---|---|
| `validate` | `kubectl kustomize k8s/overlays/dev/site-a`, `kubectl kustomize k8s/overlays/stage/site-a`, `docker compose config --quiet`, verify expected k8s resources exist in stage render |
| `deploy-dev` | `rsync` `k8s/base/`, `k8s/overlays/dev/site-a/`, `docs/swagger/`, `grafana/`, `observability/` into `gitops/manifests/platform/...`; `sed` to rewrite relative paths after the rsync; write `postgres-host-patch.yaml` containing the `POSTGRES_HOST` secret as the `postgres` ExternalName; commit and push |

Secrets: `GITHUB_TOKEN`, `GITOPS_TOKEN`, `POSTGRES_HOST`.

### Path quirks worth knowing

`truckmoov-platform/k8s/base/kustomization.yaml` uses `../../docs/swagger/...` and similar paths to reach sibling directories in the *source* repo. After rsync into `truckmoov-gitops/manifests/platform/base/`, those source dirs land at `manifests/platform/base/docs/...` (one level shallower), so the platform CI rewrites `../../docs/` → `docs/` and the same for `grafana/` and `observability/`. Same pattern for the overlay's `../../../base` → `../../base`. This is what the `sed` calls in the workflow handle.

---

## 2. GitOps + ArgoCD sync

`truckmoov-gitops` layout:

```
truckmoov-gitops/
├── bootstrap/
│   ├── install.sh                 # one-time: install ArgoCD, Reloader, Kong ingress
│   ├── imagepullsecret.sh         # one-time: kubectl create secret docker-registry ghcr-pull-secret -n truckmoov
│   └── argocd-kong-ingress.yaml   # /argocd route (strip-path: true) → argocd-server:80
├── apps/                          # 7 ArgoCD Application manifests
│   ├── auth.yaml
│   ├── fleet.yaml
│   ├── dispatch.yaml
│   ├── notification.yaml
│   ├── tracking.yaml
│   ├── route-solver.yaml
│   └── platform.yaml
└── manifests/                     # kustomize overlays — actual k8s resources
    ├── auth/        ├── tracking/
    ├── fleet/       ├── route-solver/
    ├── dispatch/    └── platform/
    ├── notification/    ├── base/
                         │   ├── docs/swagger/...     (rsynced)
                         │   ├── grafana/...          (rsynced)
                         │   ├── observability/...    (rsynced)
                         │   └── *.yaml               (deployments/services/configmaps)
                         └── overlays/dev/
```

### Every `Application` (in `apps/`)

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: <svc>
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/Fonu-Inc/truckmoov-gitops
    targetRevision: main
    path: manifests/<svc>            # or manifests/platform/overlays/dev
  destination:
    server: https://kubernetes.default.svc
    namespace: truckmoov
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
```

### Webhook (skip the 3-min poll)

GitHub repo webhook on `truckmoov-gitops`:
- URL: `https://194.5.152.212/argocd/api/webhook`
- Event: `push`
- `insecure_ssl: 1` (k3s self-signed cert isn't valid for the bare IP — webhook payload is HMAC-signed by ArgoCD so transport TLS verify is non-critical until a real domain is wired)
- Hook ID: `631445858`

Flow:
1. CI pushes to `truckmoov-gitops/main`.
2. GitHub fires the webhook.
3. `argocd-server` receives it, tells the application-controller to refresh affected Applications.
4. `argocd-repo-server` clones the repo, renders kustomize.
5. `argocd-application-controller` diffs against live cluster state.
6. `kubectl apply` to `https://kubernetes.default.svc`.
7. Pods roll out, Application status flips to `Synced` + `Healthy`.

### Sync waves

DopplerSecret CRDs are annotated `argocd.argoproj.io/sync-wave: "-1"` so they apply first; app Deployments are wave `0`. This replaces the old 3s × 20 polling loop the auth-cicd.yml used to do.

### Bootstrap (one time per cluster)

```
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl apply -f https://raw.githubusercontent.com/stakater/Reloader/master/deployments/kubernetes/reloader.yaml
kubectl apply -f bootstrap/argocd-kong-ingress.yaml
./bootstrap/imagepullsecret.sh         # needs $GITHUB_USER and $GHCR_PAT
kubectl apply -f apps/                  # registers 7 ArgoCD Applications
```

Admin password: `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`.

---

## 3. Runtime topology (what's in the cluster)

Namespaces: `truckmoov` (apps + platform infra), `argocd` (ArgoCD control plane), `doppler-operator-system` (Doppler operator).

Entry point: `https://194.5.152.212` (k3s node IP, self-signed TLS). Kong terminates and routes everything.

### Kong route table (`kong/kong.yml`)

| Path | Backend | Notes |
|---|---|---|
| `/auth` | `auth-service:3001` | |
| `/fleet` | `fleet-service:3002` | |
| `/dispatch` | `dispatch-service:3005` | |
| `/notify` | `notification-service:3003` | |
| `/tracking` | `tracking-service:3004` | WebSocket — `protocols: ["http", "https"]`, JWT validated on upgrade |
| `/docs` | `api-docs-portal:80` | Swagger landing |
| `/docs/auth`, `/openapi/auth.json` | `auth-service:3001` | per-service OpenAPI |
| `/docs/fleet`, `/openapi/fleet.json` | `fleet-service:3002` | |
| `/docs/dispatch`, `/openapi/dispatch.json` | `dispatch-service:3005` | |
| `/docs/notification`, `/openapi/notification.json` | `notification-service:3003` | |
| `/grafana` | `grafana:3000` | `preserve_host: true` |
| `/argocd` | `argocd-server:80` | `strip-path: true` |

CORS plugin globally: origins `*`, methods GET/POST/PUT/PATCH/DELETE/OPTIONS, allowed headers include `Authorization`, `X-Correlation-Id`, `X-Tenant-Id`, `credentials: false`, `max_age: 3600`.

### App services (`namespace: truckmoov`)

| Service | Port | Replicas | Outbound deps | Image |
|---|---|---|---|---|
| `auth-service` | 3001 | 2 | Postgres, NATS | `ghcr.io/fonu-inc/truckmoov-auth` |
| `fleet-service` | 3002 | 2 | Postgres, NATS | `ghcr.io/fonu-inc/truckmoov-fleet` |
| `dispatch-service` | 3005 | 2 | Postgres, NATS (pub), Redis, Valhalla (`:8002`), route-solver (`gRPC :50051`), notification (`HTTP :3003`) | `ghcr.io/fonu-inc/truckmoov-dispatch` |
| `notification-service` | 3003 | 2 | Postgres, NATS (sub), Redis | `ghcr.io/fonu-inc/truckmoov-notification` |
| `tracking-service` | 3004 (WS) | 2 | NATS (sub), Redis (pubsub) | `ghcr.io/fonu-inc/truckmoov-tracking` |
| `route-solver-service` | 50051 (gRPC) | 1 | none | `ghcr.io/fonu-inc/truckmoov-route-solver` |

All Deployments:
- `imagePullSecrets: [ghcr-pull-secret]`
- envFrom: own ConfigMap (`truckmoov-<svc>-config`) + own Doppler-managed Secret (`truckmoov-<svc>-secrets`)
- Annotations: `secrets.doppler.com/reload: "true"` (auth/fleet/dispatch/notif/tracking)
- Resource requests/limits: 100m/128Mi → 500m/512Mi (route-solver: 100m/256Mi → 1000m/512Mi)
- Health probes on `/<svc>/health` (HTTP) or gRPC health probe (route-solver)

### Platform infra (`namespace: truckmoov`)

| Workload | Kind | Image | Port | Storage |
|---|---|---|---|---|
| `kong` | Deployment, 2 replicas | `kong:3.6` | 8000 proxy (admin API on 8001, loopback-only within the container, not Service-exposed) | ConfigMap (declarative `KONG_DATABASE=off`) |
| `nats` | StatefulSet, 3 replicas (clustered) | `nats:2.11-alpine` | 4222 client, 6222 cluster routes, 8222 monitoring, JetStream `-js -sd /data -m 8222 --cluster --routes` | PVC `nats-data` 2Gi per pod |
| `redis` | Deployment, 1 replica | `redis:7-alpine` | 6379, `--appendonly yes` | emptyDir |
| `postgres` | Service (ExternalName) | n/a | 5432 | resolves to managed Postgres at `POSTGRES_HOST` from `truckmoov-platform-secrets` |
| `valhalla-deployment` | Deployment, 2 replicas | `ghcr.io/valhalla/valhalla-scripted:latest` | 8002 | PVC `valhalla-data` (Nigeria OSM extract from Geofabrik via init container) |
| `traccar` | Deployment, 1 replica (Recreate) | `traccar/traccar:6` | 8082 web, hostPort 5027/5023/5055 (GPS protocols) | PVC `traccar-data` + ConfigMap-rendered XML |
| `grafana` | Deployment, 1 replica (Recreate) | `grafana/grafana-oss:11.2.0` | 3000 | PVC `grafana-data` |
| `loki` | Deployment, 1 replica (Recreate) | `grafana/loki:3.2.1` | 3100 | PVC `loki-data` |
| `promtail` | DaemonSet | `grafana/promtail:3.2.1` | n/a | hostPath `/var/log/pods`, `/var/log/containers` |
| `api-docs-portal` | Deployment, 1 replica | `nginx:1.27-alpine` | 80 | ConfigMap (Swagger UI HTML) |

Reloader annotations (`reloader.stakater.com/auto: "true"`) on: `kong`, `grafana`, `loki`, `promtail`, `api-docs-portal`.

### ArgoCD control plane (`namespace: argocd`)

Standard ArgoCD install: `argocd-server`, `argocd-application-controller`, `argocd-repo-server`, `argocd-redis`, `argocd-dex-server`, `argocd-notifications-controller`. Exposed via Kong ingress at `/argocd` (`strip-path: true`, backend `argocd-server:80`).

### Doppler operator (`namespace: doppler-operator-system`)

Watches `DopplerSecret` CRDs in `truckmoov` ns, polls Doppler SaaS, materializes K8s `Secret` resources:

| DopplerSecret | Managed K8s Secret | Consumers |
|---|---|---|
| `auth` | `truckmoov-auth-secrets` | auth-service |
| `fleet` | `truckmoov-fleet-secrets` | fleet-service |
| `dispatch` | `truckmoov-dispatch-secrets` | dispatch-service, notification-service |
| `notification` | `truckmoov-notification-secrets` | notification-service |
| `tracking` | `truckmoov-tracking-secrets` | tracking-service (optional) |
| `platform` | `truckmoov-platform-secrets` | kong, grafana, loki, promtail, traccar, postgres ExternalName patch |

---

## 4. Secrets / ConfigMap rotation lifecycle

### Doppler secret rotation
1. Operator edits a value in the Doppler dashboard.
2. `doppler-operator` polls the Doppler API.
3. Operator updates the managed K8s `Secret`.
4. Reloader watches secrets annotated `reloader.stakater.com/auto: "true"` (or the Doppler `secrets.doppler.com/reload: "true"` annotation on the consuming Deployment).
5. Parent Deployment gets a checksum annotation patched in.
6. K8s rolling update — new pods read the new env values.

### ConfigMap rotation (platform infra)
1. Edit `truckmoov-platform/k8s/base/<file>` (or `grafana/`, `observability/`, `docs/swagger/`).
2. Push to main — platform CI rsyncs into gitops and commits.
3. ArgoCD syncs the kustomize-generated ConfigMap into the cluster.
4. Reloader picks up the ConfigMap change and triggers a rolling restart on annotated Deployments.

---

## 5. External dependencies

| Resource | Where | Used by |
|---|---|---|
| GHCR | `ghcr.io/fonu-inc/*` | All 6 service Deployments via `ghcr-pull-secret` |
| Managed Postgres | RDS-like, host injected via `POSTGRES_HOST` GitHub secret → `postgres` ExternalName in cluster | auth, fleet, dispatch, notification, traccar, grafana (optional) |
| Doppler SaaS | `https://www.doppler.com`, project `truckmoov`, configs `dev`/`stg` | Doppler operator → all in-cluster secrets |
| Geofabrik | `https://download.geofabrik.de/africa/nigeria-latest.osm.pbf` | Valhalla init container, cached in `valhalla-data` PVC |

---

## 6. Typical request — dispatch a job, watch the truck

1. Client `POST https://194.5.152.212/dispatch/jobs` with JWT.
2. k3s ingress → Kong → strip-path → `dispatch-service:3005`.
3. dispatch validates JWT, calls `route-solver-service:50051` (gRPC) for optimization, then `http://valhalla:8002/route` for turn-by-turn.
4. dispatch writes the job to Postgres, publishes `job.created` to NATS subject under stream `truckmoov_events`.
5. `notification-service` subscribes, looks up prefs in Redis, fires WhatsApp/SMS via external APIs (config in `truckmoov-notification-secrets`).
6. GPS device sends position to Traccar on hostPort 5027 (Teltonika) — Traccar writes to the `traccar` schema in managed Postgres.
7. Client `WS connect wss://194.5.152.212/tracking?vehicle_id=...&token=...`. Kong upgrades, routes to `tracking-service:3004`; tracking validates JWT (handler returns 403 if invalid — see `truckmoov-services-go/internal/tracking/interfaces/http/handler_test.go`), subscribes to a Redis pubsub channel, streams positions.

---

## 7. Observability

- `promtail` DaemonSet tails `/var/log/pods/**` on every node, ships to `loki:3100`.
- `grafana:3000` queries Loki (logs) and a TimescaleDB datasource (`TRUCKMOOV_GRAFANA_DS_*` env from `truckmoov-platform-secrets`) for metrics. Exposed at `https://194.5.152.212/grafana`.
- ArgoCD UI at `https://194.5.152.212/argocd` shows Application sync + health status — primary failure-tracking surface.

---

## 8. Cleanup of legacy SSH-push pipeline

All four service repos used to deploy via SSH (scp the manifests, build image on the k3s host with `ctr images import`, run `kubectl apply` remotely). That pattern is gone. These GitHub secrets are obsolete and can be removed once everything is healthy: `DEV_SSH_KEY`, `DEV_SSH_HOST`, `DEV_SSH_PORT`, `DEV_SSH_USER`.

Keep: all `DOPPLER_*` and app-specific (`POSTGRES_HOST`, etc.).

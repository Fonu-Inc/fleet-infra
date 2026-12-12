# Local dev stack

Runs the gateway and infrastructure on your machine with Docker. Kong, Grafana, Loki and the API docs page use the same files the cluster uses, under `manifests/platform/base/`. Run these commands from this folder; the service repos are expected next to `truckmoov-gitops`.

## Quick start

1. Copy env vars:
```bash
cp .env.example .env
```
2. Run local infra with Kong + mock services:
```bash
make dev
```
Or run Kong against services running on your host (`:3001-3005`):
```bash
make dev-host
```
3. Verify gateway routes:
- http://localhost:8000/docs
- http://localhost:8000/auth/health
- http://localhost:8000/fleet/health
- http://localhost:8000/notify/health
- http://localhost:8000/tracking/health
- http://localhost:8000/dispatch/health
- http://localhost:8000/docs/auth
- http://localhost:8000/docs/fleet
- http://localhost:8000/docs/dispatch

## Modes
- `make infra`: only infra dependencies (postgres, redis, nats)
- `make dev`: infra + kong + real auth/fleet/notification/dispatch service containers, plus mock tracking container
- `make dev-host`: infra + kong using `kong/kong.yml` rewritten to host targets (`host.docker.internal`)
- `make ts-dev`: runs auth + fleet on the host and tees logs for Promtail/Grafana
- `make go-dev`: runs notification + tracking + dispatch on the host and tees logs for Promtail/Grafana
- `make grafana`: postgres + grafana + loki + promtail with provisioned datasources and starter dashboards
- `docker compose --profile timescaledb up -d`: optional timescaledb profile

`make dev` and `make dev-host` force-recreate the Kong container so declarative config changes (routes/plugins/CORS) are applied immediately.

## Environment variables

Core local infra vars:
- `KONG_PROXY_PORT`, `KONG_ADMIN_PORT`
- `POSTGRES_IMAGE`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`
- `REDIS_PORT`
- `NATS_CLIENT_PORT`, `NATS_MONITOR_PORT`, `NATS_STREAM`

Observability vars:
- `GRAFANA_IMAGE`, `GRAFANA_PORT`
- `LOKI_IMAGE`, `LOKI_PORT`
- `PROMTAIL_IMAGE`
- `GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD`
- `GRAFANA_DOMAIN`, `GRAFANA_ROOT_URL`, `GRAFANA_SERVE_FROM_SUB_PATH`
- `GF_SECURITY_ALLOW_EMBEDDING`, `GF_SECURITY_CSRF_TRUSTED_ORIGINS`, `GF_SECURITY_CSRF_ADDITIONAL_HEADERS`
- `GRAFANA_DATABASE_*`
- `TRUCKMOOV_GRAFANA_DS_*`
- `TRUCKMOOV_GRAFANA_LOKI_URL`

Shared storage vars owned by this repo:
- `OBJECT_STORAGE_PROVIDER`, `OBJECT_STORAGE_REGION`, `OBJECT_STORAGE_ENDPOINT`
- `OBJECT_STORAGE_BUCKET`, `OBJECT_STORAGE_PUBLIC_BUCKET`, `OBJECT_STORAGE_ACCESS_KEY`, `OBJECT_STORAGE_SECRET_KEY`
- `OBJECT_STORAGE_FORCE_PATH_STYLE`, `OBJECT_STORAGE_PUBLIC_BASE_URL`, `OBJECT_STORAGE_PREFIX`

Notification WhatsApp vars owned by this repo:
- `WHATSAPP_API_BASE_URL`: defaults to `https://graph.facebook.com/v18.0`
- `WHATSAPP_PHONE_NUMBER_ID`: Meta WhatsApp phone number ID for outbound sends
- `WHATSAPP_BUSINESS_ACCOUNT_ID`: Meta WhatsApp Business Account ID for template creation and listing in Business Manager
- `WHATSAPP_ACCESS_TOKEN`: permanent or system-user access token for the WhatsApp Cloud API
- `WHATSAPP_WEBHOOK_VERIFY_TOKEN`: keep this ready for the inbound webhook flow we will add next

Local recommendation:
- treat this repo as the source of truth for shared port assignments
- when you change `POSTGRES_PORT`, `REDIS_PORT`, or `NATS_CLIENT_PORT` here, update the service repos to match

## Service integration
By default, Kong routes to service container DNS names:
- `auth-service:3001`
- `fleet-service:3002`
- `notification-service:3003`
- `tracking-service:3004`
- `dispatch-service:3005`

Replace mock containers with real service containers from service repos, or update `kong/kong.yml` targets.

## Unified API docs

- `http://localhost:8000/docs` is the gateway-owned Swagger portal.
- It currently aggregates:
  - auth
  - fleet
  - dispatch
- In `make dev` mock mode, auth, fleet, and dispatch all run as real service containers, so their Swagger UIs and raw OpenAPI docs work without separate host-side processes.
- Per-service Swagger UIs still remain available at:
  - `http://localhost:8000/docs/auth`
  - `http://localhost:8000/docs/fleet`
  - `http://localhost:8000/docs/dispatch`

Notification and tracking are not included in the unified portal yet because they do not expose OpenAPI specs today.

## Object storage

Shared object storage is configured against Wasabi, not a local MinIO container. This repo owns the shared env contract; service repos should consume the same keys when they need uploads or object reads.

Required env vars:
- `OBJECT_STORAGE_PROVIDER`: use `wasabi`
- `OBJECT_STORAGE_REGION`: Wasabi region slug such as `eu-west-1`
- `OBJECT_STORAGE_ENDPOINT`: region endpoint such as `https://s3.eu-west-1.wasabisys.com`
- `OBJECT_STORAGE_BUCKET`: shared bucket name for the environment
- `OBJECT_STORAGE_PUBLIC_BUCKET`: public bucket for stable auth/media URLs when needed
- `OBJECT_STORAGE_ACCESS_KEY`, `OBJECT_STORAGE_SECRET_KEY`: Wasabi credentials
- `OBJECT_STORAGE_FORCE_PATH_STYLE`: usually `false` for Wasabi
- `OBJECT_STORAGE_PUBLIC_BASE_URL`: public bucket host or CDN base URL
- `OBJECT_STORAGE_PREFIX`: optional environment or service prefix such as `dev/`

Recommended usage:
- keep one Wasabi bucket per environment, or use strict prefixes if you must share a bucket
- keep service-owned paths separated, for example `auth/`, `fleet/`, `dispatch/`
- store these values in Doppler or Kubernetes secrets, not in committed env files

See [docs/object-storage.md](/home/urizen/fonu-work/truckmoov/truckmoov-platform/docs/object-storage.md) for the integration contract.

## Grafana

Local observability runs as Docker services with repo-managed provisioning:

```bash
make grafana
```

Then open `http://localhost:3000` and sign in with `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from `.env`.

The default Postgres datasource and a Loki logs datasource are both provisioned from environment variables. No UI datasource setup is required.

Key env vars:
- `GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD`: Grafana login
- `GRAFANA_ROOT_URL`, `GRAFANA_DOMAIN`: canonical URL settings for reverse-proxy and production use
- `GRAFANA_SERVE_FROM_SUB_PATH`: set `true` when Grafana is published behind `/grafana/`
- `GRAFANA_DATABASE_*`: Grafana's own metadata database settings. Defaults to local SQLite for local bring-up, but can be switched to Postgres via env only.
- `TRUCKMOOV_GRAFANA_DS_*`: Truckmoov application datasource settings used by provisioned dashboards
- `TRUCKMOOV_GRAFANA_LOKI_URL`: Loki base URL used for app log queries in Grafana

Loki stores logs, and Promtail tails container stdout logs and pushes them into Loki.

To capture the TypeScript service logs without Dockerizing that repo yet:

```bash
make grafana
make ts-dev
```

`make ts-dev` runs `../truckmoov-services-ts` with `pnpm dev` and writes the combined host-process output to `.logs/truckmoov-services-ts/dev.log`, which Promtail scrapes into Loki.

Starter assets live under `grafana/provisioning`, `grafana/dashboards`, and `observability/`.

## CORS handling

- Kong declarative config (`kong/kong.yml`) includes a global CORS plugin.
- Default is local-friendly (`origins: ["*"]`, standard API methods, common auth/tenant headers).
- Before production, restrict `origins` to your real frontend domains.

## Image architecture note
- `postgres` uses `POSTGRES_IMAGE` from `.env` (default: `postgis/postgis:16-3.4`).
- As of March 6, 2026, checked tags for `postgis/postgis` in this project are amd64-only.
- If you need arm64 locally, set `POSTGRES_IMAGE` to an arm64-capable Postgres/PostGIS image in `.env` and restart platform services.

## Kubernetes
- Base manifests: `k8s/base`
- Environment + site overlays:
  - `k8s/overlays/dev/site-a`, `k8s/overlays/dev/site-b`
  - `k8s/overlays/stage/site-a`, `k8s/overlays/stage/site-b`
  - `k8s/overlays/prod/site-a`, `k8s/overlays/prod/site-b`

The k8s templates are vendor-neutral and can be adapted for Kubernetes/OpenShift.

The platform base now includes Grafana, Loki, and Promtail. In-cluster Grafana is expected to run behind Kong at `/grafana/`, so set `GRAFANA_ROOT_URL` and `GRAFANA_SERVE_FROM_SUB_PATH=true` in your environment secret for cluster deployments.

# Service Integration Guide

## Local integration pattern
1. Start shared infra from this repo:
```bash
make infra
```
Or start infra + Kong preconfigured for host services:
```bash
make dev-host
```
2. Run service repos on host:
- `truckmoov-services-ts` on `:3001` and `:3002`
- `truckmoov-services-go` on `:3003`, `:3004`, and `:3005`
3. Ensure Kong routes in `kong/kong.yml` resolve to either docker services or host ports.

If running services on host instead of Docker, set upstreams like `http://host.docker.internal:3001`.

## Eventing
- NATS URL: `nats://localhost:4222`
- Suggested stream: `truckmoov.events`
- Subject examples:
  - `tm.<tenant>.vehicle.location.updated`
  - `tm.<tenant>.job.status.changed`
  - `tm.<tenant>.alert.triggered`
  - `tm.<tenant>.message.delivery.updated`

## Enterprise-managed NATS
If your enterprise provides NATS externally, disable local NATS and inject connection details via secret refs.

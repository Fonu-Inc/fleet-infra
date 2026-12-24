# Encryption between services

Connections inside the cluster use TLS, and the caller checks the certificate. The exceptions are Grafana, Loki and the API docs: they stay on plain HTTP and will sit in a private network in production. TLS also covers services on the same server, which Cilium's own encryption does not cover.

## How it fits together

- `manifests/cert-manager` issues and renews certificates. `manifests/internal-tls/certificates.yaml` lists one per service, all signed by one internal authority that lives only in the cluster.
- Certificates last a year and renew 60 days early. Reloader then restarts the pod, so a renewal looks like a normal restart.
- Our services listen on 8443 when `TLS_DIR` is set. Postgres, Redis (6380), NATS and Kong use their own TLS support.
- Traccar's API, Valhalla and the map server cannot do it well themselves, so an nginx container in the same pod does it for them (`manifests/platform/base/tls-proxy`).
- Callers trust the authority through `ca.crt`, mounted at `/tls`. Values in a Deployment's `env` win over Doppler, so an old address in Doppler has no effect.

## Adding a service

1. Add a certificate named after its Service in `certificates.yaml`.
2. Copy a `tls.yaml` from a service in the same language.
3. Allow port 8443 in its network policy.

## Checking

```bash
kubectl -n truckmoov get certificate
```

Every line should say `True`. To replace one early, use `cmctl renew <name> -n truckmoov`. Do not delete its secret: Reloader restarts pods when a secret changes, not when it is created again.

## The server's own nginx

Kong also answers TLS on `127.0.0.1:30443`. To encrypt the hop from the server's nginx, save the authority on the server:

```bash
kubectl -n truckmoov get secret internal-trust -o jsonpath='{.data.ca\.crt}' | base64 -d | sudo tee /etc/truckmoov/internal-ca.crt
```

Then replace `proxy_pass http://127.0.0.1:30081;` in the API's site with:

```nginx
proxy_pass https://127.0.0.1:30443;
proxy_ssl_verify on;
proxy_ssl_trusted_certificate /etc/truckmoov/internal-ca.crt;
proxy_ssl_name kong;
proxy_ssl_server_name on;
```

## Never delete `internal-ca`

Every pod trusts it. If it is replaced, restart everything in the namespace, starting with the data stores.

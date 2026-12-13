# Object storage

Truckmoov uses Wasabi as the shared S3-compatible object storage provider.

This platform repo owns the shared configuration contract:
- environment variable names
- secret values for each environment
- operational guidance for local/dev/prod parity

Service repos own:
- what objects they write
- object key design under their prefix
- upload and download authorization
- metadata persistence in their own databases
- retention and lifecycle rules at the business layer

## Shared env contract

Use the same keys across every service:

```env
OBJECT_STORAGE_PROVIDER=wasabi
OBJECT_STORAGE_REGION=eu-west-1
OBJECT_STORAGE_ENDPOINT=https://s3.eu-west-1.wasabisys.com
OBJECT_STORAGE_BUCKET=truckmoov-dev
OBJECT_STORAGE_PUBLIC_BUCKET=public-truckmoov-dev
OBJECT_STORAGE_ACCESS_KEY=replace-me
OBJECT_STORAGE_SECRET_KEY=replace-me
OBJECT_STORAGE_FORCE_PATH_STYLE=false
OBJECT_STORAGE_PUBLIC_BASE_URL=https://public-truckmoov-dev.s3.eu-west-1.wasabisys.com
OBJECT_STORAGE_PREFIX=dev/
```

## Consumption rules

- Build SDK clients against `OBJECT_STORAGE_ENDPOINT`, `OBJECT_STORAGE_REGION`, and the access credentials.
- Treat Wasabi as S3-compatible object storage.
- Default to virtual-hosted style; keep `OBJECT_STORAGE_FORCE_PATH_STYLE=false` unless a specific SDK requires otherwise.
- Prefix object keys by service, for example `auth/avatars/...` or `fleet/documents/...`.
- Use `OBJECT_STORAGE_PUBLIC_BUCKET` for public display media when a service needs stable, non-expiring URLs.
- Set `OBJECT_STORAGE_PUBLIC_BASE_URL` to the public Wasabi bucket host or a CDN in front of it.
- Public-media uploads should be written with `public-read` ACL or an equivalent bucket policy. Stable URLs alone do not make a private object readable.
- Do not share raw object keys between services without a defined contract.

## Identity document encryption

The auth service encrypts ID and KYC files (`auth/onboarding-applications/`, `auth/kyc/`, `system/kyc/`) with AES-256-GCM before writing them. The bucket holds ciphertext only; the API decrypts and serves them through short-lived signed links.

```env
DOCUMENT_ENCRYPTION_KEYS=k1:<base64 32-byte key>
```

- One value per environment, held in Doppler, never in this repo.
- Generate a key with `openssl rand -base64 32`.
- Comma-separated `id:key` pairs; the first encrypts, all decrypt. To rotate, put the new key first and keep the old one until the auth service logs `document_encryption_backfill ... sealed=0`.
- The auth service refuses to start in production without it.

## Environment layout

- Dev: separate Wasabi bucket or a strict `dev/` prefix.
- Stage: separate Wasabi bucket or a strict `stage/` prefix.
- Prod: separate Wasabi bucket strongly preferred.

## Local development

This repo no longer starts a local object-storage container. Services should use the configured Wasabi bucket directly through env/secrets, which keeps local and production behavior aligned.

## Wasabi public bucket checklist

For a stable `https://...wasabisys.com/...` URL to work in the browser:

- the object must be uploaded as public-readable, or
- the bucket must have a public `GetObject` policy for the relevant keys

Recommended for `public-truckmoov-dev`:

- disable any Wasabi public-access block that overrides public bucket/object reads
- add a bucket policy allowing `s3:GetObject` on `arn:aws:s3:::public-truckmoov-dev/*`
- keep `OBJECT_STORAGE_PUBLIC_BUCKET=public-truckmoov-dev`
- keep `OBJECT_STORAGE_PUBLIC_BASE_URL=https://public-truckmoov-dev.s3.eu-west-1.wasabisys.com`

This backend now sets `ACL=public-read` for public media uploads, but existing objects uploaded before that change may still return `AccessDenied` until they are re-uploaded.

# 0019. OpenTofu state in Cloudflare R2, encrypted client-side

Status: Accepted (2026-12) — supersedes [ADR 0004](0004-encrypted-state-in-s3.md)

## Context

[ADR 0004](0004-encrypted-state-in-s3.md) stored OpenTofu state in AWS S3 via
an AWS SSO sandbox account. Losing access to that AWS account meant losing the
state bucket, and AWS's post-2025 Free Tier closes Free-plan accounts after six
months (with S3 excluded from Always Free). Meanwhile, Cloudflare is already
useful for future portfolio hosting, DNS, and tunnels, and R2 offers a
permanent free tier (10 GB storage, 1M Class A / 10M Class B operations per
month) with an S3-compatible API.

## Decision

Move OpenTofu's `backend "s3"` target from AWS S3 to a private Cloudflare R2
bucket (`homelab-tofu-state`) with native lockfile locking (`use_lockfile =
true`) and the same client-side OpenTofu state encryption (`pbkdf2` +
`aes_gcm`, `enforced = true`).

Store a bucket-scoped R2 API token (`Object Read & Write`) and the account's S3
endpoint (`AWS_ENDPOINT_URL_S3`) in 1Password (`r2-tofu-state` in vault
`homelab`), injected via `infra/.env.tpl` and `op run`. Unset `AWS_PROFILE` in
the `Makefile` OpenTofu targets so ambient AWS CLI profiles cannot interfere.

## Consequences

- No AWS account, AWS CLI, or `aws sso login` step is needed to work on the
  homelab; `op run` provides every secret on both machines.
- The Cloudflare account ID and R2 keys stay out of the public repository.
- State stays on a permanent free tier with zero egress fees.
- **Trade-off:** R2 does not support S3 object versioning, so there is no
  built-in rollback of a bad state write. Because `infra/` manages only a small
  number of Proxmox VMs, recovery remains straightforward: re-import the VMs
  from Proxmox (as done during this migration) or rebuild them.

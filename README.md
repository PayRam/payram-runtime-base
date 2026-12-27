# payram-runtime-base

Runtime base image used by [`payram-core`](https://github.com/PayRam/payram-core) as the `FROM` for the final runtime stage.

The image contains the set of system packages every PayRam deployment needs — PostgreSQL, Redis, Supervisor, Node.js, and a few small utilities — all pinned to a known combination. Pre-building this image means the main `payram-core` Docker build doesn't have to reinstall these on every CI run, saving 1–2 minutes per build.

## What's inside

| Component | Version | Source |
|---|---|---|
| Debian | 13.8 (trixie), with every security update at build time | `debian:trixie-20261218-slim` (pinned by digest) + `apt-get upgrade` |
| Node.js | 26.15.1 (LTS) | official `node:26.15.1-trixie-slim` image (pinned by digest) |
| npm, npx, corepack | none, on purpose | use a builder image for installs (payram-core builds the dashboard `FROM node:26.15.1`) |
| PostgreSQL | 17.12 (pinned; stays on 17) | `apt.postgresql.org` |
| PostgreSQL JIT | none, on purpose: LLVM and llvmjit are left out (~170 MB); `pg_jit_available()` is false, checked at build | — |
| Redis | 8.12.2 (pinned, modules off) | `packages.redis.io` |
| nginx | 1.30.9 (pinned, stable line) | `nginx.org` |
| OpenSSL | 3.5.9 | Debian 13 |
| Supervisor 4.2.5, gettext-base, wget | Debian 13 | apt |

Base images are pinned by tag and digest, the vendor packages by exact
version, and the repository signing keys by checksum. A
changed key fails the build until it is checked and its checksum
updated.

Nothing proprietary — this image is deliberately public so anyone can inspect, reproduce, or pull without authentication.

## Pulling the image

```bash
docker pull ghcr.io/payram/runtime-base:v2
```

Tag conventions:
- `vX.Y.Z` — exact version (e.g., `v2.0.0`).
- `vX` — floating tag for the latest in the major series (e.g., `v2` → `v2.0.0`, later `v2.1.0`).
- `latest` — most recently pushed tag.

`payram-core` should reference the **major** tag (`v2`) so it picks up patch/minor updates automatically. Only bump to `v3`, `v4`, etc., when you make a breaking change (e.g., PostgreSQL major-version upgrade).

## Using it from payram-core

In `payram-core/Dockerfile`:

```dockerfile
FROM ghcr.io/payram/runtime-base:v2 as base
```

That single line replaces the ~25 lines of apt-install work in the old base stage.

## Releasing a new version

1. Edit `Dockerfile` with the desired changes (e.g., bumping a package).
2. Update `CHANGELOG.md` with a one-line entry.
3. Commit to `main`.
4. Tag: `git tag vX.Y.Z && git push origin vX.Y.Z`.
5. GitHub Actions builds the image, scans it with Trivy, and only if the scan passes builds for `linux/amd64` and `linux/arm64` and pushes it to GHCR under three tags: exact version, major, and `latest`.

### Vulnerability scan

Every pull request and tag build scans the image for known vulnerabilities (OS packages and anything installed with Node.js). The build fails on any HIGH or CRITICAL finding that has a fixed version (`--ignore-unfixed`), so a vulnerable image is never pushed. Trivy itself is pinned by tag and digest in `.github/workflows/build-and-push.yml`. To run the same scan locally:

```bash
docker build -t payram-runtime-base:scan .
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  ghcr.io/aquasecurity/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36 \
  image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 payram-runtime-base:scan
```

Docker reuses a cached `apt-get upgrade` layer, so use `--no-cache` to see what a fresh build gets.

### Versioning guidance

- **Patch (`v1.0.0` → `v1.0.1`)**: CVE fix, same software versions.
- **Minor (`v1.0.0` → `v1.1.0`)**: add or upgrade a minor component.
- **Major (`v1.0.0` → `v2.0.0`)**: breaking change — something `payram-core` must opt into (e.g., PostgreSQL 17 → 18).

## Manual build (for local testing)

```bash
docker buildx build \
  --platform linux/amd64 \
  -t ghcr.io/payram/runtime-base:local-test \
  --load \
  .
```

## Package visibility

The image package lives at <https://github.com/orgs/PayRam/packages/container/package/runtime-base>.

On first push, GHCR packages default to private. Flip it to public once, under **Package settings → Danger Zone → Change visibility**.

## License

MIT — the image is a thin wrapper around upstream open-source components. See each underlying project for their own licenses.

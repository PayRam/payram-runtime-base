# syntax=docker/dockerfile:1.29.0@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# PayRam runtime base image
# -------------------------
# Rarely-changing foundation for the combined PayRam image.  Builds of
# payram-core start FROM this instead of reinstalling postgres / redis /
# nginx / supervisor on every build, shaving 1–2 minutes off every CI run.
#
# Bump the tag (v2.0.0 → v2.1.0) when you change anything here.
# Bump the MAJOR tag (v2 → v3) only for breaking changes that require
# payram-core to opt in (e.g., PostgreSQL or Node.js major-version upgrade).
#
# Rebuild it whenever Node.js, Debian, PostgreSQL, Redis or nginx publish
# security fixes: nothing here updates by itself, and a running install gets
# them only from a new image.
#
# Every FROM names a tag AND its digest: the tag says which release it is, the
# digest makes the build use exactly the bytes that were reviewed, even if the
# tag is re-pushed. To bump one, change both
# (`docker buildx imagetools inspect <image>:<tag>` prints the index digest).

# Node.js comes from the official image, pinned to an exact release of the
# 26 line, LTS since 28 October 2026. Debian stable ships Node.js 20, past
# its end of life.
FROM node:26.13.1-trixie-slim@sha256:abe7e5a82b61a8ef67b315b85497c9e65173387ccf2f4a029248184b8e020be5 AS node

# npm itself comes from the registry, newer than the 11.20.0 Node.js ships:
# 11.21.3 bundles the fixed undici (6.29.1) and brace-expansion (5.0.12), High
# advisories in 11.20.0. Pinned by checksum (it matches the registry's sha512
# integrity for this version). npm is not used at runtime, only kept for
# anyone working inside the container, so it stays on the 11 line.
FROM scratch AS npm
ADD --checksum=sha256:ee5fc68e724c4bdba38db9d96d9c661d4e736e4be7001ae44d2fbbaa52159514 \
    https://registry.npmjs.org/npm/-/npm-11.21.3.tgz /npm.tgz

# Debian 13 by name and by dated build (13.8, 23 November 2026): `stable`
# would jump to the next Debian release on its own the day it ships.
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

# Signing keys of the vendor repositories, pinned by checksum so a changed key
# fails the build instead of being trusted silently. Fingerprints (nginx's
# 573BFD6B… expires 24 May 2027; nginx.org will publish a new file before then
# and this checksum must be updated after checking it):
#   nginx    573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62, 8540A6F18833A80E9C1653A42FD21310B49F6B46,
#            9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3
#   pgdg     B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8
#   redis    54318FA4052D1E61A6B6F7BB5F4349D6BF53AA0C
ADD --chmod=644 --checksum=sha256:55385da31d198fa6a5012d40ae98ecb272a6c4e8fffffba94719ffd3e87de37a \
    https://nginx.org/keys/nginx_signing.key /usr/share/keyrings/nginx.asc
ADD --chmod=644 --checksum=sha256:0144068502a1eddd2a0280ede10ef607d1ec592ce819940991203941564e8e76 \
    https://www.postgresql.org/media/keys/ACCC4CF8.asc /usr/share/keyrings/pgdg.asc
ADD --chmod=644 --checksum=sha256:817b5a78358d00ed6b71884d70ad5d2eab9934badca1a34299fdc6a2e4a8ad20 \
    https://packages.redis.io/gpg /usr/share/keyrings/redis.asc

# Each vendor's own repository, so the image gets their current releases
# rather than the versions Debian froze for trixie (nginx 1.26, Redis 8.0):
#   nginx       stable line, from nginx.org
#   PostgreSQL  17, from apt.postgresql.org (a new major needs pg_upgrade
#               for existing data, so it changes only with a new MAJOR tag;
#               a new 17.x minor runs on the same data directory as is)
#   Redis       latest release, from packages.redis.io
# Their packages are pinned to exact versions in the install below, so the
# version is set in code rather than by the build date. The vendors keep old
# versions in their repositories, so a rebuild of the same commit gets the
# same nginx, Redis and PostgreSQL.
COPY <<EOF /etc/apt/sources.list.d/vendors.sources
Types: deb
URIs: https://nginx.org/packages/debian
Suites: trixie
Components: nginx
Signed-By: /usr/share/keyrings/nginx.asc

Types: deb
URIs: https://apt.postgresql.org/pub/repos/apt
Suites: trixie-pgdg
Components: main
Signed-By: /usr/share/keyrings/pgdg.asc

Types: deb
URIs: https://packages.redis.io/deb
Suites: trixie
Components: main
Signed-By: /usr/share/keyrings/redis.asc
EOF

# PayRam keeps its database in its own data directory (startup.sh), so the
# package's default cluster in /var/lib/postgresql/17/main is never used.
COPY <<EOF /etc/postgresql-common/createcluster.d/payram.conf
create_main_cluster = false
EOF

# `upgrade` brings the packages already in debian:trixie-slim up to date with
# Debian's security fixes, not only the ones installed here. The vendor
# repositories need ca-certificates for HTTPS, so it is installed first, with
# them switched off. wget is not used by the image itself: setup_payram.sh and
# the updater's installer check health with `docker exec payram wget`, and the
# copies already on merchants' servers expect it.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    mv /etc/apt/sources.list.d/vendors.sources /tmp/ && \
    apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates && \
    mv /tmp/vendors.sources /etc/apt/sources.list.d/ && \
    apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y --no-install-recommends \
        libatomic1 libstdc++6 \
        supervisor \
        wget \
        nginx=1.30.8-1~trixie \
        gettext-base \
        redis-server=6:8.12.0-1rl1~trixie1 redis-tools=6:8.12.0-1rl1~trixie1 \
        postgresql-17=17.12-1.pgdg13+1 postgresql-client-17=17.12-1.pgdg13+1 && \
    # Redis's package loads its search, JSON, time-series and bloom-filter
    # modules. PayRam uses Redis as a plain cache, so they stay off: less
    # memory, less code listening. (Vector sets are built into Redis 8 and
    # always listed by MODULE LIST.)
    sed -i 's/^loadmodule /# loadmodule /' /etc/redis/redis.conf

# The Node.js binary needs libatomic1 and libstdc++6, installed above.
COPY --from=node /usr/local/bin/node /usr/local/bin/node
RUN --mount=type=bind,from=npm,source=/npm.tgz,target=/tmp/npm.tgz \
    mkdir -p /usr/local/lib/node_modules/npm && \
    tar -xzf /tmp/npm.tgz -C /usr/local/lib/node_modules/npm \
        --strip-components=1 --no-same-owner && \
    ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && \
    ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx && \
    node --version && npm --version && nginx -v && redis-server --version && \
    /usr/lib/postgresql/17/bin/postgres --version

ENV PATH="/usr/lib/postgresql/17/bin:$PATH"

LABEL org.opencontainers.image.source="https://github.com/PayRam/payram-runtime-base"
LABEL org.opencontainers.image.description="Runtime base for PayRam: Debian 13, Node.js 26, PostgreSQL 17, Redis, nginx, supervisor"
LABEL org.opencontainers.image.licenses="MIT"

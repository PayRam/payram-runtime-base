# syntax=docker/dockerfile:1.29.0@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# PayRam runtime base image
# -------------------------
# Rarely-changing foundation for the combined PayRam image.  Builds of
# payram-core start FROM this instead of reinstalling postgres / redis /
# nginx / supervisor on every build, shaving 1–2 minutes off every CI run.
#
# Bump the tag (v2.1.0 → v2.2.0) when you change anything here.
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
FROM node:26.15.1-trixie-slim@sha256:a74d637856659a6f5bb7e8e815a0c9c0be1901711ae0d0279c1e8a53e8d0c27e AS node

# Debian 13 by name and by dated build (13.8, 18 December 2026): `stable`
# would jump to the next Debian release on its own the day it ships.
FROM debian:trixie-20261218-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

# Signing keys of the vendor repositories, pinned by checksum so a changed key
# fails the build instead of being trusted silently. Fingerprints (nginx's
# 573BFD6B… expires 24 May 2027; nginx.org will publish a new file before then
# and this checksum must be updated after checking it):
#   nginx    573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62, 8540A6F18833A80E9C1653A42FD21310B49F6B46,
#            9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3
#   pgdg     B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8
#   redis    7D18B3118601AE8E7164060C1DAFBC586C45B649 (APT key since 16 December
#            2026; Redis replaced 54318FA4… after a breach of its build systems,
#            re-signed every package with it and retired https://packages.redis.io/gpg:
#            https://redis.io/blog/security-incident-redis-development-systems-122026/.
#            Fingerprint checked against Redis's APT install guide.)
ADD --chmod=644 --checksum=sha256:55385da31d198fa6a5012d40ae98ecb272a6c4e8fffffba94719ffd3e87de37a \
    https://nginx.org/keys/nginx_signing.key /usr/share/keyrings/nginx.asc
ADD --chmod=644 --checksum=sha256:0144068502a1eddd2a0280ede10ef607d1ec592ce819940991203941564e8e76 \
    https://www.postgresql.org/media/keys/ACCC4CF8.asc /usr/share/keyrings/pgdg.asc
ADD --chmod=644 --checksum=sha256:55a8b326eaac745c3fdf3e3be75d3dde0190464efa02a66e192abefbd545accf \
    https://packages.redis.io/keys/deb /usr/share/keyrings/redis.asc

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
        nginx=1.30.9-1~trixie \
        gettext-base \
        redis-server=6:8.12.2-1rl1~trixie1 redis-tools=6:8.12.2-1rl1~trixie1 \
        postgresql-17=17.12-1.pgdg13+1 postgresql-client-17=17.12-1.pgdg13+1 && \
    # Redis's package loads its search, JSON, time-series and bloom-filter
    # modules. PayRam uses Redis as a plain cache, so they stay off: less
    # memory, less code listening. (Vector sets are built into Redis 8 and
    # always listed by MODULE LIST.)
    sed -i 's/^loadmodule /# loadmodule /' /etc/redis/redis.conf && \
    # PostgreSQL's JIT is its only use of LLVM: llvmjit.so is the one file
    # that links libLLVM, and libz3 is there only for LLVM. PayRam's queries
    # are small OLTP reads and writes, below the cost at which JIT starts, so
    # it never ran at default settings. Removing it saves about 170 MB
    # (libllvm19, libz3-4, llvmjit and its bitcode); PostgreSQL then reports
    # pg_jit_available() = false and plans every query without JIT. The
    # packages are purged with --force-depends because postgresql-17 lists
    # libllvm19 as a dependency: this must stay the last apt step, since a
    # later `apt-get install` would put them back. payram-core's startup.sh
    # also sets jit = off in the bundled database's config.
    dpkg --purge --force-depends libllvm19 libz3-4 && \
    rm -rf /usr/lib/postgresql/17/lib/llvmjit.so \
           /usr/lib/postgresql/17/lib/llvmjit_types.bc \
           /usr/lib/postgresql/17/lib/bitcode && \
    # The locales package (about 16 MB) is only locale sources and
    # locale-gen; no locale is ever generated here. C, C.UTF-8 and POSIX come
    # with libc, and the bundled database is created with locale C
    # (startup.sh runs initdb with no locale set). postgresql-17 lists it as a
    # dependency, hence --force-depends, as above.
    dpkg --purge --force-depends locales

# Only the Node.js binary is copied (it needs libatomic1 and libstdc++6,
# installed above). The image has no npm, npx or corepack on purpose: the
# dashboard runs as `node .../next start`, nothing here installs packages at
# run time, and npm's bundled tar has fixable HIGH advisories that no npm
# release has picked up. Install dependencies in a builder image
# (payram-core does, FROM node:26.15.1) and copy the result in.
COPY --from=node /usr/local/bin/node /usr/local/bin/node
RUN node --version && nginx -v && redis-server --version && \
    /usr/lib/postgresql/17/bin/postgres --version && \
    ! command -v npm && ! command -v npx && ! command -v corepack

ENV PATH="/usr/lib/postgresql/17/bin:$PATH"

# PostgreSQL without LLVM must still start and answer, with JIT reported as
# unavailable, and a query that asks for JIT must still run. Checked on a
# throwaway cluster that is removed again.
RUN set -e; \
    dir=$(mktemp -d) && chown postgres "$dir" && \
    su postgres -s /bin/sh -c "initdb -D '$dir/db' >/dev/null && \
        pg_ctl -D '$dir/db' -o \"-c listen_addresses='' -c unix_socket_directories='$dir'\" -w start >/dev/null" && \
    jit=$(su postgres -s /bin/sh -c "psql -h '$dir' -Atc 'SELECT pg_jit_available()'") && \
    forced=$(su postgres -s /bin/sh -c "psql -h '$dir' -qAt -c 'SET jit = on' -c 'SET jit_above_cost = 0' -c 'SELECT sum(i) FROM generate_series(1, 100000) i'") && \
    su postgres -s /bin/sh -c "pg_ctl -D '$dir/db' -m fast -w stop >/dev/null" && \
    rm -rf "$dir" && \
    echo "pg_jit_available=$jit forced-JIT query=$forced" && \
    [ "$jit" = f ] && [ "$forced" = 5000050000 ] && \
    ! ls /usr/lib/*/libLLVM* /usr/lib/postgresql/17/lib/llvmjit* 2>/dev/null && \
    locale -a | grep -qx C.utf8

LABEL org.opencontainers.image.source="https://github.com/PayRam/payram-runtime-base"
LABEL org.opencontainers.image.description="Runtime base for PayRam: Debian 13, Node.js 26, PostgreSQL 17, Redis, nginx, supervisor"
LABEL org.opencontainers.image.licenses="MIT"

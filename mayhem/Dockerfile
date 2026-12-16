# syntax=docker/dockerfile:1.7
#
# Commit image for rocksplicator (STANDALONE form: does not build on the org base image).
#
# Why standalone: rocksplicator is pinned to 2017-era folly / wangle / fbthrift / rocksdb 5.7 /
# aws-sdk-cpp 1.2.7 / librdkafka 1.4 / glog 0.3.3 / libjvm (openjdk-8), all built from source by
# upstream on Ubuntu 14.04 with gcc 6. That stack does not compile against the base image's
# Debian trixie / clang-19 / OpenSSL 3. So the image is the upstream CI image (from .travis.yml),
# pinned by digest, with the §6.1 contract replicated on top: the mayhem/agent/sandbox identities,
# the build-contract ENV (ASan+UBSan, halting), a fuzzing toolchain (AFL++, GCC/afl-as mode) under
# /opt/toolchains, and non-root USER mayhem.
FROM gopalrajpurohit/rocksplicator-build@sha256:5f72fa095253a8df876051c75b56143ecf9335889af46074e84fc59ed82a32c2

ARG COMMIT
ARG REPO_URL
# Stays an ARG (never ENV). The upstream image's apt sources are Ubuntu 14.04 (EOL); nothing is
# installed from apt here, every fetch below is pinned by sha256.
ARG SOURCE_DATE_EPOCH
ARG SANITIZER_FLAGS
ARG MAYHEM_JOBS=

USER root

# Identities (SPEC §4): mayhem 2000 builds/owns /mayhem, agent 1000, sandbox 10000.
RUN groupadd -g 2000 mayhem && useradd -m -u 2000 -g 2000 -s /bin/bash mayhem \
 && groupadd -g 1000 agent && useradd -m -u 1000 -g 1000 -s /bin/bash agent \
 && groupadd -g 10000 sandbox && useradd -M -u 10000 -g 10000 -s /usr/sbin/nologin sandbox \
 && mkdir -p /mayhem && chown 2000:2000 /mayhem

# AFL++ 3.14c (the last series whose afl-as "GCC" mode builds with this gcc 6.5 / binutils 2.24;
# no clang with libFuzzer exists for Ubuntu 14.04). Instrumentation is afl-as, reached through
# mayhem/afl-gcc-wrapper.sh (gcc -wrapper), because this gcc is configured --with-as and ignores -B.
ARG AFL_VER=3.14c
ARG AFL_SHA256=36552e3aac5c390dfec4f75d0dd60dc802c3e97b8baf042aa1edb6529dba0766
RUN d=/opt/toolchains/afl && mkdir -p "$d" \
 && curl -fsSL -o /tmp/afl.tgz https://github.com/AFLplusplus/AFLplusplus/archive/refs/tags/${AFL_VER}.tar.gz \
 && echo "${AFL_SHA256}  /tmp/afl.tgz" | sha256sum -c - \
 && tar -xzf /tmp/afl.tgz --strip-components=1 -C "$d" && cd "$d" \
 && (make -j"$(nproc)" all NO_PYTHON=1 > /tmp/afl-build.log 2>&1 || true) && test -x afl-fuzz && test -x afl-as && rm -f /tmp/afl-build.log \
 && rm -f /tmp/afl.tgz && chmod -R a+rX "$d" \
 && ln -sf "$d/afl-fuzz" "$d/afl-showmap" "$d/afl-tmin" "$d/afl-analyze" /usr/local/bin/

# jsoncpp, pinned to the commit of upstream's common/jsoncpp submodule (0e24e3c). The submodule is
# not always checked out in the build context, so build.sh compiles jsoncpp from here.
ARG JSONCPP_REV=0e24e3c64f7ff73ff11c61466d718a8c487e86d0
ARG JSONCPP_SHA256=29f6288f1be0ba70976f54729f9f7541f485ec9700bee815be594f8ed97eb9c5
RUN d=/opt/toolchains/deps/jsoncpp-0e24e3c && mkdir -p "$d/src" \
 && curl -fsSL -o /tmp/jsoncpp.tgz https://github.com/open-source-parsers/jsoncpp/archive/${JSONCPP_REV}.tar.gz \
 && echo "${JSONCPP_SHA256}  /tmp/jsoncpp.tgz" | sha256sum -c - \
 && tar -xzf /tmp/jsoncpp.tgz --strip-components=1 -C "$d/src" && rm -f /tmp/jsoncpp.tgz \
 && chmod -R a+rX,a-w "$d"

# Build contract (SPEC §6.1), gcc flavour: no libFuzzer here, harnesses are AFL file-input targets.
ENV CC=gcc CXX=g++ SRC=/mayhem \
    AFL_PATH=/opt/toolchains/afl \
    SANITIZER_FLAGS="-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -g"

USER mayhem
WORKDIR /mayhem
COPY --chown=2000:2000 . /mayhem

RUN bash mayhem/build.sh
RUN if [ -f mayhem/test.sh ]; then bash mayhem/test.sh; else echo "no mayhem/test.sh"; fi

LABEL org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.revision="${COMMIT}" \
      rlenv.tier="commit" \
      rlenv.source_date_epoch="${SOURCE_DATE_EPOCH}" \
      rlenv.user="mayhem"

USER mayhem
WORKDIR /mayhem

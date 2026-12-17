# syntax=docker/dockerfile:1
# The native server on Ubuntu 24.04, built as CI builds it. See bin/harness for its settings.

FROM docker.io/library/ubuntu:24.04 AS base
ARG RUBY_VERSION=4.0.10
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl git pkg-config \
      libsqlite3-dev libssl-dev libvips-dev libyaml-dev libffi-dev zlib1g-dev libgmp-dev \
    && rm -rf /var/lib/apt/lists/*
# The Ruby that ruby/setup-ruby installs on GitHub's Ubuntu 24.04 runners.
RUN case "$(uname -m)" in x86_64) arch=x64 ;; aarch64) arch=arm64 ;; *) exit 1 ;; esac \
    && dir=/opt/hostedtoolcache/Ruby/$RUBY_VERSION && mkdir -p "$dir" \
    && curl -fsSL "https://github.com/ruby/ruby-builder/releases/download/ruby-$RUBY_VERSION/ruby-$RUBY_VERSION-ubuntu-24.04-$arch.tar.gz" \
       | tar -xz -C "$dir" \
    && ln -s "$dir/$arch" /opt/ruby && /opt/ruby/bin/ruby -v
ENV PATH=/opt/ruby/bin:$PATH

# Only SPINEL_REV reaches the Spinel layer, so other pins don't rebuild it.
FROM base AS spinel-rev
COPY deps.env /
RUN grep '^SPINEL_REV=' /deps.env > /spinel.rev

FROM base AS spinel
COPY --from=spinel-rev /spinel.rev /tmp/
RUN . /tmp/spinel.rev \
    && git clone -q --filter=blob:none https://github.com/rubyspins/spinel.git /opt/spinel \
    && git -C /opt/spinel checkout -q --detach "$SPINEL_REV" \
    && make -C /opt/spinel deps && make -C /opt/spinel -j"$(nproc)"

FROM spinel AS build
ENV SPINEL_ROOT=/opt/spinel
WORKDIR /app
COPY . .
RUN bin/setup && bin/build
# The license files of everything the binary carries.
RUN mkdir -p /out/licenses/vendor \
    && cp -r LICENSE LICENSE-CAMPFIRE THIRD_PARTY_NOTICES.md licenses/* /out/licenses/ \
    && for d in vendor/* "$SPINEL_ROOT"; do \
         n=$(basename "$d"); for f in "$d"/LICENSE* "$d"/COPYING* "$d"/NOTICE*; do \
           [ -f "$f" ] && mkdir -p "/out/licenses/vendor/$n" && cp "$f" "/out/licenses/vendor/$n/"; \
         done; done; true

FROM docker.io/library/ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates libsqlite3-0 libssl3t64 libvips42t64 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /rails
COPY --from=build /app/build/bin/campfire /rails/bin/campfire
COPY --from=build /app/public /rails/public
COPY --from=build /out/licenses /rails/licenses
COPY bin/harness /rails/bin/harness
RUN ldd /rails/bin/campfire | { ! grep 'not found'; } \
    && mkdir -p /rails/storage/db /rails/storage/files && chmod -R 1777 /rails/storage
ENV HTTP_PORT=80
EXPOSE 80
VOLUME /rails/storage
CMD ["/rails/bin/harness"]

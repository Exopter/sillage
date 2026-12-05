# syntax=docker/dockerfile:1
# check=error=true

# Production image for Kamal deploys.
ARG RUBY_VERSION=4.0.10
FROM docker.io/library/node:24.22.3-bookworm-slim AS frontend
WORKDIR /frontend
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts
COPY script/prepare_cesium_assets.mjs script/prepare_three_assets.mjs script/prepare_leaflet_assets.mjs script/
RUN npm run assets:prepare

FROM docker.io/library/ruby:$RUBY_VERSION-slim-trixie AS base
RUN apt-get update -qq && apt-get install -y --no-install-recommends --only-upgrade libssl3t64 openssl openssl-provider-legacy && dpkg --compare-versions "$(dpkg-query -W -f='${Version}' libssl3t64)" ge '3.5.10-1~deb13u1' && rm -rf /var/lib/apt/lists/*

WORKDIR /rails

RUN apt-get update -qq && \
    apt-get upgrade -y && dpkg --compare-versions "$(dpkg-query -W -f='${Version}' libzstd1)" ge '1.5.7+dfsg-1+deb13u1' && \
    apt-get install --no-install-recommends -y curl ffmpeg libjemalloc2 postgresql-client && \
    ln -s /usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2 /usr/local/lib/libjemalloc.so && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_JOBS="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_RETRY="3" \
    BUNDLE_WITHOUT="development:test" \
    LD_PRELOAD="/usr/local/lib/libjemalloc.so"

FROM base AS build

RUN apt-get update -qq && \
    apt-get upgrade -y && \
    apt-get install --no-install-recommends -y build-essential git libpq-dev libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

COPY Gemfile Gemfile.lock ./

RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    bundle exec bootsnap precompile -j 1 --gemfile

COPY . .
COPY --from=frontend /frontend/public/vendor/cesium /rails/public/vendor/cesium
COPY --from=frontend /frontend/public/vendor/leaflet /rails/public/vendor/leaflet
COPY --from=frontend /frontend/public/vendor/three /rails/public/vendor/three
COPY --from=frontend /frontend/public/vendor/feedback /rails/public/vendor/feedback

RUN bundle exec bootsnap precompile -j 1 app/ lib/
RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

FROM base

RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash

USER 1000:1000

COPY --chown=rails:rails --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --chown=rails:rails --from=build /rails /rails

ENTRYPOINT ["/rails/bin/docker-entrypoint"]

EXPOSE 3000
CMD ["./bin/rails", "server"]

# syntax=docker/dockerfile:1
ARG RUBY_VERSION=3.4.1
FROM ruby:${RUBY_VERSION}-slim-bookworm AS base

WORKDIR /rails

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libjemalloc2 libpq5 \
    && ln -s "/usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2" /usr/local/lib/libjemalloc.so \
    && find /var/lib/apt/lists -type f -delete \
    && gem install bundler --version 2.6.3 --no-document

ENV RAILS_ENV=production \
    RAILS_MAX_THREADS=2 \
    BUNDLE_DEPLOYMENT=1 \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT=development:test \
    LD_PRELOAD=/usr/local/lib/libjemalloc.so

FROM base AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential libpq-dev pkg-config \
    && find /var/lib/apt/lists -type f -delete

COPY Gemfile Gemfile.lock ./
RUN bundle _2.6.3_ install --jobs 3 \
    && find "$BUNDLE_PATH/ruby" -path '*/cache/*.gem' -delete \
    && bundle exec bootsnap precompile -j 1 --gemfile

COPY . .
RUN bundle exec bootsnap precompile -j 1 app/ lib/ \
    && SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

FROM base AS runtime

LABEL service=rails_x

RUN groupadd --system --gid 1000 rails \
    && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash rails

COPY --from=build --chown=rails:rails /usr/local/bundle /usr/local/bundle
COPY --from=build --chown=rails:rails /rails /rails
RUN install -d -o rails -g rails log tmp tmp/pids

ENV HTTP_PORT=3000 \
    TARGET_PORT=3001

USER 1000:1000
EXPOSE 3000

ENTRYPOINT ["/rails/bin/docker-entrypoint"]
CMD ["./bin/thrust", "./bin/rails", "server"]

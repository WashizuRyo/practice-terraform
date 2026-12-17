FROM ruby:3.4.1-slim-bookworm AS base

WORKDIR /app
ENV RAILS_ENV=production \
    RAILS_MAX_THREADS=2 \
    BUNDLE_DEPLOYMENT=true \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT=development:test

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libpq5 \
    && find /var/lib/apt/lists -type f -delete \
    && gem install bundler --version 2.6.3 --no-document

FROM base AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential libpq-dev pkg-config \
    && find /var/lib/apt/lists -type f -delete

COPY Gemfile Gemfile.lock ./
RUN bundle _2.6.3_ install --jobs 3

COPY . .
RUN SECRET_KEY_BASE_DUMMY=1 bundle _2.6.3_ exec rails assets:precompile

FROM base AS runtime

RUN groupadd --gid 1000 rails \
    && useradd --uid 1000 --gid 1000 --no-create-home --shell /usr/sbin/nologin rails \
    && install -d -o rails -g rails log tmp tmp/pids

COPY --from=build /usr/local/bundle /usr/local/bundle
COPY . .
COPY --from=build /app/public/assets /app/public/assets

USER rails
EXPOSE 3000

CMD ["bundle", "_2.6.3_", "exec", "puma"]

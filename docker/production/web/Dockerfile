ARG CADDY_VERSION="2.11.9"
ARG CADDY_FS_S3_VERSION=v0.12.0

#
# Step 1: Build and digest Philomena static assets
#

FROM elixir:1.20.5-alpine AS philomena

WORKDIR /tmp/philomena

ENV MIX_ENV=prod
ENV NODE_ENV=production
ARG FAIRBOORU_BASE_PATH=
ENV FAIRBOORU_BASE_PATH=$FAIRBOORU_BASE_PATH

# Install dependencies and build tools
RUN apk update --allow-untrusted \
    && apk add build-base git npm nodejs --allow-untrusted \
    && mix local.hex --force \
    && mix local.rebar --force

# Copy repo files into the image
COPY . /tmp/philomena

# Install and compile assets
RUN cd /tmp/philomena/assets \
    && NODE_ENV=development npm install \
    && npm run deploy

# Get the dependencies and digest the assets, no need to compile the whole app,
# as we only need the static files for the web server.
RUN cd /tmp/philomena \
    && mix deps.get \
    && mix phx.digest --no-compile -o /tmp/philomena/priv/static

#
# Step 2: Build Caddy with required plugins (e.g. S3 file system)
#

FROM caddy:$CADDY_VERSION-builder-alpine AS builder
ARG CADDY_FS_S3_VERSION

RUN xcaddy build \
    --with github.com/sagikazarmark/caddy-fs-s3@${CADDY_FS_S3_VERSION} \
    --with github.com/mholt/caddy-ratelimit

#
# Step 3: Bundle the static site. Azure uses stock Caddy without storage plugins.
#

FROM caddy:$CADDY_VERSION-alpine AS site

LABEL org.opencontainers.image.authors="liamwhite <liamwhite@users.noreply.github.com>, Nighty <luna@nighty.cloud>, and contributors"
LABEL org.opencontainers.image.description="The official Philomena Web Server image intended for production use."
LABEL org.opencontainers.image.source="https://github.com/philomena-dev/philomena"
LABEL org.opencontainers.image.licenses="AGPL-3.0-only"

COPY --from=philomena /tmp/philomena/priv/static /var/www
COPY docker/production/web/downtime.html /var/www/downtime.html
COPY docker/production/web/error_50x.html /var/www/error_50x.html

EXPOSE 80
EXPOSE 443

FROM site AS azure
COPY docker/azure/web.Caddyfile /etc/caddy/Caddyfile

# Existing standalone and Unraid images use the plugin-enabled default target.
FROM site AS production
ARG FAIRBOORU_CADDYFILE=docker/production/web/Caddyfile
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
COPY ${FAIRBOORU_CADDYFILE} /etc/caddy/Caddyfile

# SPDX-License-Identifier: LGPL-3.0-only
# SPDX-FileCopyrightText: Copyright (C) 2026 mplx <mplx@jennifer-lang.dev>
#
# lore on top of the official Jennifer image. Nothing is compiled: lore is
# Jennifer source, so this is a copy, a lint and an entrypoint.
#
#   scripts/vendor.sh            # the decks, which git does not carry
#   docker build -t lore .
#   docker compose up            # lore + PostgreSQL, see compose.yaml
#
# Every setting is a LORE_* variable; secrets come as *_FILE.

# The interpreter: an exact release, changed here on purpose, at or above the
# floor in deck.toml. test.yml and release.yml pin the same.
ARG JENNIFER_TAG=0.31.1

# The decks are vendored before the build. Without them the build stops here,
# saying so, rather than at the first import.
FROM ghcr.io/jennifer-language/jennifer:${JENNIFER_TAG} AS context
COPY . /context
RUN test -d /context/vendor/jennifer/themes && test -d /context/vendor/deckyard/docs \
 || { echo "vendor/ is missing or incomplete: run scripts/vendor.sh before docker build" >&2; exit 1; }

FROM ghcr.io/jennifer-language/jennifer:${JENNIFER_TAG}

LABEL org.opencontainers.image.title="lore" \
      org.opencontainers.image.description="A small wiki: Markdown, MyST and reStructuredText pages in an SQL database. Configure with LORE_* variables (LORE_DATABASE_FILE for the connection string); see compose.yaml for a quick start." \
      org.opencontainers.image.documentation="https://github.com/jennifer-language/lore" \
      org.opencontainers.image.source="https://github.com/jennifer-language/lore" \
      org.opencontainers.image.licenses="LGPL-3.0-only"

# Root-owned and read-only to the process, which runs as the base image's
# unprivileged user (jennifer, uid 10001).
COPY --from=context /context/bin /app/bin
COPY --from=context /context/src /app/src
COPY --from=context /context/templates /app/templates
COPY --from=context /context/static /app/static
COPY --from=context /context/vendor /app/vendor
COPY --from=context /context/deck.toml /context/camcorder.lock /context/LICENSE.md /app/

# DejaVu Sans: the image's PDF font (LORE_PDF_FONT below), so PDFs show more
# than Latin-1 and are tagged. git: for publish targets that commit and push.
# /etc/lore holds an optional lore.toml or .env.
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends fonts-dejavu-core git ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && chmod 0755 /app/bin/lore \
 && mkdir -p /etc/lore
USER jennifer

# A broken module or pragma fails the build, not the first start.
RUN jennifer lint /app/bin/lore /app/src/*.j

WORKDIR /etc/lore
ENV LORE_PDF_FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf
ENV LORE_LISTEN=:8080
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s \
    CMD ["jennifer", "run", "/app/bin/lore", "health"]
ENTRYPOINT ["jennifer", "run", "/app/bin/lore"]
CMD ["serve"]

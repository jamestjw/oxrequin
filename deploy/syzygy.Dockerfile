FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS download

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl
WORKDIR /syzygy
COPY deploy/syzygy.sha256 /tmp/syzygy.sha256
RUN awk '{ print "https://tablebase.lichess.ovh/tables/standard/3-4-5-" ($2 ~ /rtbz$/ ? "dtz" : "wdl") "/" $2 }' \
    /tmp/syzygy.sha256 | xargs -P 3 -n 1 curl -fsS --retry 4 -O \
 && sha256sum --check --quiet /tmp/syzygy.sha256

FROM scratch

LABEL org.opencontainers.image.source=https://github.com/jamestjw/oxrequin
LABEL org.opencontainers.image.description="Syzygy tablebases for the OxRequin image"
COPY --from=download /syzygy /syzygy

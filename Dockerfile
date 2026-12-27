FROM debian:bookworm-slim AS tables

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl
WORKDIR /tables
COPY deploy/syzygy.sha256 /tmp/syzygy.sha256
RUN awk '{print $2}' /tmp/syzygy.sha256 | xargs -P 3 -I{} \
    curl -fsS --retry 4 -O https://tablebase.lichess.ovh/tables/standard/3-4-5-wdl/{} \
 && sha256sum --check --quiet /tmp/syzygy.sha256

FROM ocaml/opam:debian-12 AS ocaml-builder

WORKDIR /work

COPY --chown=opam:opam dune-project oxrequin.opam ./

RUN opam update default \
 && opam switch create 5.4.0+ox --repos ox=git+https://github.com/oxcaml/opam-repository.git,default -y \
 && opam install --switch=5.4.0+ox -y . --deps-only

ARG FATHOM_REF=c9c6fef0dddc05d2e242c183acf5833149ab676d
RUN curl -fsSL --retry 3 "https://codeload.github.com/jdart1/Fathom/tar.gz/${FATHOM_REF}" -o /tmp/fathom.tar.gz \
 && echo 'ba4553045d796f0521a8554ef21bad44b20fd4a7657eb08ff85d17c9f27ff8ac  /tmp/fathom.tar.gz' | sha256sum -c - \
 && mkdir /tmp/fathom \
 && tar -xzf /tmp/fathom.tar.gz --strip-components=1 -C /tmp/fathom \
 && make -C /tmp/fathom obj/tbprobe.o \
 && ar rcs /tmp/fathom/libfathom.a /tmp/fathom/obj/tbprobe.o

COPY --chown=opam:opam . .

RUN OXREQUIN_FATHOM=1 C_INCLUDE_PATH=/tmp/fathom/src LIBRARY_PATH=/tmp/fathom \
    opam exec --switch=5.4.0+ox -- dune build @install --profile=release

FROM golang:1.25-bookworm AS bot-builder

ARG GOLICHESS_REF=1e39eeb66b4c72762aa4830278f8ae8c57783277
RUN CGO_ENABLED=0 go install "github.com/jamestjw/golichess@${GOLICHESS_REF}"

FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=tables /tables /app/syzygy
ENV OXREQUIN_SYZYGY_PATH=/app/syzygy
COPY --from=ocaml-builder /tmp/fathom/LICENSE /usr/share/doc/fathom/LICENSE
RUN mkdir -p /app/engines
COPY --from=ocaml-builder /work/_build/default/bin/main.exe /app/engines/requin
COPY --from=bot-builder /go/bin/golichess /usr/local/bin/golichess
COPY books /app/books
COPY networks/oxrequin.nnue /app/networks/oxrequin.nnue
ENV OXREQUIN_EVAL_FILE=/app/networks/oxrequin.nnue
RUN echo "94f515a5f3afe8667322838e525b76772c8e170208a62e853db90a3a1036a8ac  $OXREQUIN_EVAL_FILE" | sha256sum -c -

ARG RELEASE=dev
ARG BUILD_DATE=unknown
ENV BOT_RELEASE="OxRequin ${RELEASE} (built ${BUILD_DATE})"

CMD ["golichess", "-config", "/config/config.yml"]

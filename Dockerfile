FROM ocaml/opam:debian-12 AS ocaml-builder

WORKDIR /work

COPY --chown=opam:opam dune-project oxrequin.opam ./

RUN opam update default \
 && opam switch create 5.4.0+ox --repos ox=git+https://github.com/oxcaml/opam-repository.git,default -y \
 && opam install --switch=5.4.0+ox -y . --deps-only

COPY --chown=opam:opam . .

RUN opam exec --switch=5.4.0+ox -- dune build @install --profile=release

FROM golang:1.25-bookworm AS bot-builder

ARG GOLICHESS_REF=0e04e1cf9959734516ce1d66ae5ab14c7a1dd6c1
RUN CGO_ENABLED=0 go install "github.com/jamestjw/golichess@${GOLICHESS_REF}"

FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app

RUN mkdir -p /app/engines
COPY --from=ocaml-builder /work/_build/default/bin/main.exe /app/engines/requin
COPY --from=bot-builder /go/bin/golichess /usr/local/bin/golichess
COPY books /app/books

ARG RELEASE=dev
ARG BUILD_DATE=unknown
ENV BOT_RELEASE="OxRequin ${RELEASE} (built ${BUILD_DATE})"

CMD ["golichess", "-config", "/config/config.yml"]

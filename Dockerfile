FROM debian:bookworm-slim AS tables

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl
WORKDIR /tables
COPY deploy/syzygy.sha256 /tmp/syzygy.sha256
RUN awk '{ print "https://tablebase.lichess.ovh/tables/standard/3-4-5-" ($2 ~ /rtbz$/ ? "dtz" : "wdl") "/" $2 }' \
    /tmp/syzygy.sha256 | xargs -P 3 -n 1 curl -fsS --retry 4 -O \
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

ARG VERSION=
RUN OXREQUIN_VERSION="$VERSION" OXREQUIN_FATHOM=1 C_INCLUDE_PATH=/tmp/fathom/src LIBRARY_PATH=/tmp/fathom \
    opam exec --switch=5.4.0+ox -- dune build @install --profile=release

FROM debian:bookworm-slim

WORKDIR /app

COPY --from=tables /tables /app/syzygy
ENV OXREQUIN_SYZYGY_PATH=/app/syzygy
COPY --from=ocaml-builder /tmp/fathom/LICENSE /usr/share/doc/fathom/LICENSE
RUN mkdir -p /app/engines
COPY --from=ocaml-builder /work/_build/default/bin/main.exe /app/engines/requin
COPY books /app/books
COPY networks/oxrequin.nnue networks/NOTICE.md /app/networks/
ENV OXREQUIN_EVAL_FILE=/app/networks/oxrequin.nnue
RUN echo "166d247fc885c661b91d3d7375525b081ad612c5cd445b98fe537cb670bd21c3  $OXREQUIN_EVAL_FILE" | sha256sum -c -

CMD ["/app/engines/requin"]

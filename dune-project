(lang dune 3.15)

(name oxrequin)

(generate_opam_files true)

(source (github jamestjw/oxrequin))

(maintainers "James Tan")
(authors "James Tan")

(license GPL-3.0-only)

(package
 (name oxrequin)
 (synopsis "Requin chess engine for OxCaml")
 (depends
   (oxcaml-compiler (>= 5.4.0-ox9))
   base
   dune
   ppx_assert
   ppx_deriving
   ppx_inline_test
   ppx_let
   ppx_sexp_conv)
 (tags
  (chess-engine uci chess requin)))

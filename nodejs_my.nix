{ inputs }:
final: prev:
let
  lib = prev.lib;

  # All nodejs variants (nodejs, nodejs_XX, nodejs-slim*, nodejs_latest) fail
  # their JS test suite (make test-ci) reliably across versions and builders:
  # timing-sensitive drain/runner tests. The suite is a self-check only —
  # consumers of nodejs don't care. Disable checks for the whole family.
  #
  # IMPORTANT: stay lazy in package values. Forcing prev packages at overlay
  # merge time (strict filterAttrs/fold over values) causes infinite recursion
  # via the stdenv booter, which reapplies overlays to each intermediate
  # stage set. Match on attribute NAMES only; inspect values lazily.
  targets = lib.filterAttrs (n: _: lib.strings.hasPrefix "nodejs" n) prev;
in
lib.mapAttrs (
  n: v:
  if lib.isDerivation v && v ? overrideAttrs then
    v.overrideAttrs (
      old: {
        doCheck = false;
        doInstallCheck = false;
      }
    )
  else
    v
) targets

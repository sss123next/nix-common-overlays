{ inputs }:
self: super: {
  vcmi_my =
    with super;
    (vcmi.override { stdenv = llvmPackages.stdenv; }).overrideAttrs (old: {
      version = "1.8.0";
      src = fetchFromGitHub {
        owner = "vcmi";
        repo = "vcmi";
        rev = "1.8.0";
        hash = "sha256-0lWVq5IOBrzbDDmcZP960qxNy7MHaY8PDEPmjYJkFkY=";
        fetchSubmodules = true;
        # Disable git background maintenance for the whole prefetch, including submodule clones.
        preFetch = ''
          export GIT_CONFIG_GLOBAL="$TMPDIR/gitconfig"
          printf '[maintenance]\n\tauto = false\n' > "$GIT_CONFIG_GLOBAL"
        '';
      };
      buildInputs = (if old ? buildInputs then old.buildInputs else []) ++ [ curl ];
      cmakeFlags = (if old ? cmakeFlags then old.cmakeFlags else []) ++ [ "-DENABLE_EDITOR=FALSE" ];
    });
}

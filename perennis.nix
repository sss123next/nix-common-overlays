{ inputs }:
self: super: {
  # perennis — SSD write monitoring / lifetime estimation + WebUI (Linux re-implementation of SsdReady).
  # One Rust binary, three roles via subcommands: collectord | serve | status/drives/estimate.
  # Runtime tools are resolved from PATH (+ /usr/sbin): smartctl (smartmontools), fio, nvme (optional) — hence the wrapper.
  perennis = with super; let
    runtimeTools = [ smartmontools fio ];
  in rustPlatform.buildRustPackage {
      pname = "perennis";
      version = "0.2.1";

      src = fetchFromGitHub {
        owner = "TanceMoyashi";
        repo = "perennis";
        rev = "763e691f231f25946a970cabded455eacfa7dcc0";
        hash = "sha256-AmrFOKqvz2PIXBEuG6i2R4g8/KOc+8yV85ayQ2i7PFc=";
      };

      cargoLock.lockFile = fetchurl {
        url = "https://raw.githubusercontent.com/TanceMoyashi/perennis/763e691f231f25946a970cabded455eacfa7dcc0/Cargo.lock";
        hash = "sha256-QMX8hvxsYBctAh+7XJhDZwZnaIhds8o8Up1vLnHdHc0=";
      };

      # rusqlite "bundled" is neutered by nixpkgs' libsqlite3-sys crate override
      # (LIBSQLITE3_SYS_USE_PKG_CONFIG=true) -> link against system sqlite instead.
      nativeBuildInputs = [ makeWrapper pkg-config ];
      buildInputs = [ sqlite ];

      postFixup = ''
        wrapProgram $out/bin/perennis \
          --prefix PATH : "${lib.makeBinPath runtimeTools}"
      '';

      doCheck = false;

      meta = with lib; {
        description = "SSD write monitoring, lifetime estimation and speed tests for Linux";
        homepage = "https://github.com/TanceMoyashi/perennis";
        license = licenses.asl20;
        mainProgram = "perennis";
        platforms = platforms.linux;
      };
    };
}
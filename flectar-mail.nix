{ inputs }:
self: super: {
  flectar-mail =
    with super;
    let
      dlopenLibs = [
        libxkbcommon
        libGL
        wayland
        fontconfig
      ];
    in
    rustPlatform.buildRustPackage {
      pname = "flectar-mail";
      version = "0.1.0-unstable-2026-12-27-r1";

      src = fetchgit {
        url = "https://github.com/flectar/mail";
        rev = "62ac30f630204803eb99c9bd80251f59a30cbfb2";
        sha256 = "sha256-XAjvk2xuv/Jwg8GiClM+UPeJLqH/j//wSUbu8XgI6rY=";
        fetchSubmodules = true;
      };

      cargoHash = "sha256-2CZkcRqWq/7t6B0tLHXZziAKVuCARCksswpwb8j7mJw=";

      patches = [
        ./patches/flectar-mail/0001-add-caching-credential-store.patch
        ./patches/flectar-mail/0002-disable-flectar-services.patch
        ./patches/flectar-mail/0003-add-tls-cert-policy.patch
        ./patches/flectar-mail/0005-add-sort-by-message-size.patch
        ./patches/flectar-mail/0006-sql-level-size-sort.patch
        ./patches/flectar-mail/0007-add-tofu-cert-policy-integration.patch
        ./patches/flectar-mail/0008-restore-password-cache-ui.patch
      ];

      nativeBuildInputs = [
        pkg-config
        python3
        makeWrapper
      ];

      buildInputs = [
        fontconfig
        freetype
        expat
        zlib
        openssl
        dbus
        libGL
        libx11
        libxcb
        libxcursor
        libxi
        libxrandr
        libxkbcommon
        wayland
        udev
        stdenv.cc.cc.lib
      ];

      # Cargo.toml already has strip = "symbols" in [profile.release];
      dontStrip = true;

      # New nixpkgs cargo-setup-hook (cargoUseSystemLibs, preConfigure) exports
      # AWS_LC_SYS_USE_SYSTEM=1, which makes the vendored aws-lc-sys 0.44 build
      # script panic ("requires a system-installed AWS-LC, but none was found"):
      # it probes OPENSSL_DIR, rejects plain OpenSSL (no include/openssl/base.h)
      # and dies. Flectar vendors AWS-LC sources and built them happily before
      # that hook existed, so opt out of the whole system-libs hint set (the old
      # builds never had it). Drop when the vendored aws-lc-sys learns to use
      # pkgs.aws-lc, or the hook learns not to export for non-AWS-LC probes.
      dontCargoUseSystemLibs = true;

      doCheck = false;

      # xkbcommon-dl dlopen()s libxkbcommon-x11.so at runtime. Following
      # ferrite.nix pattern: wrapProgram with LD_LIBRARY_PATH for dlopen'd libs.
      postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
        wrapProgram $out/bin/flectar-mail \
          --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath dlopenLibs}"
      '';

      meta = with lib; {
        description = "A native email client built with Rust, Slint, and Blitz";
        longDescription = ''
          Flectar Mail is a native, lightweight email client with calendar and contacts.
          Minimal memory usage (~20 MB private), no embedded WebView.
          Supports IMAP, JMAP, SMTP, OpenPGP/MIME. Desktop Linux, Windows, macOS, Android, iOS.
        '';
        homepage = "https://flectar.com";
        license = licenses.agpl3Only;
        mainProgram = "flectar-mail";
        platforms = platforms.linux;
        maintainers = [];
      };
    };
}

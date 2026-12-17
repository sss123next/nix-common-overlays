{ inputs }:
self: super: let
  inherit (super)
    lib stdenv stdenvNoCC rustPlatform
    fetchurl fetchFromGitHub fetchgit
    pkg-config nasm xz git cacert patchelf curl gnutar gzip
    bun nodejs_26 installShellFiles makeBinaryWrapper writableTmpDirAsHomeHook
    versionCheckHook copyDesktopItems makeDesktopItem
    wasm-bindgen-cli wasm-bindgen-cli_0_2_129 lld
    alsa-lib at-spi2-core cairo cups dbus fontconfig libGL libdrm libgbm
    libx11 libxcb libxcomposite libxcursor libxdamage libxext libxfixes libxi
    libxkbcommon libxrandr nspr nss openssl pango sqlite vulkan-loader wayland zstd
    ripgrep
  ;

  opencodeSrc = fetchFromGitHub {
    owner = "anomalyco";
    repo = "opencode";
    rev = "bd7edc7f0b6dd3aed4381e21f6829e59b0333231";
    hash = "sha256-xvmAmZkoQMkvqR6wl3AWagxeEhNfktIPqMUyBqzV8ks=";
  };

  desktopSrc = lib.cleanSource (opencodeSrc + "/packages/desktop");

  desktopHashes =
    let
      base = (lib.pipe (opencodeSrc + "/nix/hashes.json") [
        builtins.readFile
        builtins.fromJSON
      ]).desktop;
    in
    base // {
      # Override/update cargoGit hashes that differ between upstream hashes.json
      # and the current Cargo.lock (which may be ahead of the pinned rev).
      cargoGit = (base.cargoGit or {}) // {
        "https://github.com/anomalyco/rune#979e013df78e6d735e93a76376e48c7a0855da20" =
          "sha256-jvzETk9XaLcoyZKBkcTHtSBE/tkOri/N5u8uZlhMNAQ=";
      };
    };

  # ── Desktop/web build infrastructure (adapted from upstream nix/desktop.nix) ──

  stripRustLineComments = text:
    lib.concatStringsSep " " (
      builtins.filter (line: builtins.match "[[:space:]]*//.*" line == null)
        (lib.splitString "\n" (lib.replaceStrings [ "\r" ] [ "" ] text))
    );

  flattenRust = path: " " + stripRustLineComments (builtins.readFile path);

  terminalBuildSupport = flattenRust (opencodeSrc + "/packages/desktop/crates/terminal/build_support.rs");
  terminalBuildRs = flattenRust (opencodeSrc + "/packages/desktop/crates/terminal/build.rs");

  extractRustConstOpt = name: text:
    let
      m = builtins.match ".*[[:space:]]const ${name}: &str =[[:space:]]*\"([^\"]+)\";.*" text;
    in
    if m == null then null else builtins.head m;

  extractRustConst = name: text:
    let v = extractRustConstOpt name text; in
    if v == null then throw "opencode.nix: failed to parse `${name}` from terminal/build_support.rs"
    else v;

  ghosttyVersion = extractRustConst "GHOSTTY_VERSION" terminalBuildSupport;
  ghosttyTarballUrl = extractRustConst "GHOSTTY_TARBALL_URL" terminalBuildSupport;
  ghosttyTarballSha256 = extractRustConst "GHOSTTY_TARBALL_SHA256" terminalBuildSupport;
  zigVersion = extractRustConst "ZIG_VERSION" terminalBuildSupport;

  mkGhosttyVtTarball = hash: fetchurl {
    url = ghosttyTarballUrl;
    inherit hash;
  };

  ghosttyVtTarball = mkGhosttyVtTarball (desktopHashes.ghosttyVtTarball or lib.fakeHash);

  # ── Zig toolchain ──

  zigArchiveNames = {
    "x86_64-linux" = "zig-x86_64-linux-${zigVersion}.tar.xz";
    "aarch64-linux" = "zig-aarch64-linux-${zigVersion}.tar.xz";
    "aarch64-darwin" = "zig-aarch64-macos-${zigVersion}.tar.xz";
  };

  extractZigSha256 = name:
    let
      escapedName = lib.escapeRegex name;
      m = builtins.match ".*url:[[:space:]]*\"[^\"]*/${escapedName}\",[[:space:]]*sha256:[[:space:]]*\"([0-9a-f]{64})\".*" terminalBuildSupport;
    in
    if m == null then throw "opencode.nix: failed to parse Zig sha256 for `${name}`"
    else builtins.head m;

  zigMirrors = name: [
    "https://ziglang.org/download/${zigVersion}/${name}"
    "https://ziglang.freetls.fastly.net/${name}"
    "https://pkg.hexops.org/zig/${name}"
    "https://zigmirror.hryx.net/zig/${name}"
    "https://zig.linus.dev/zig/${name}"
  ];

  mkZigArchive = system: hash:
    let
      name = zigArchiveNames.${system} or (throw "opencode.nix: unsupported platform ${system}");
    in
    fetchurl { urls = zigMirrors name; inherit hash; };

  zigArchive = mkZigArchive stdenv.buildPlatform.system (
    desktopHashes.zig.${stdenv.buildPlatform.system} or lib.fakeHash
  );

  zigToolchain = stdenvNoCC.mkDerivation {
    pname = "zig";
    version = zigVersion;
    src = zigArchive;
    nativeBuildInputs = [ xz ];
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = ''
      mkdir -p "$out"
      cp -R ./* "$out/"
    '';
  };

  # ── Ghostty VT Zig cache ──

  # Build Ghostty VT Zig package cache.  Zig 0.17's built-in HTTP client
  # gets HTTP 400 from deps.files.ghostty.org for most packages, and
  # GitHub/Codeberg are unreachable via git in the build sandbox.
  # Instead we download every dependency via `curl` (which works) and
  # import them with `zig fetch <directory>` (extracted tarball, to avoid
  # Zig 0.17.0's recompress bug that afflicts `zig fetch <tarball>`).
  mkGhosttyVtZigCache = hash:
    stdenvNoCC.mkDerivation {
      pname = "ghostty-vt-zig-cache";
      version = ghosttyVersion;
      src = ghosttyVtTarball;

      nativeBuildInputs = [ cacert curl gnutar gzip ];

      impureEnvVars = lib.fetchers.proxyImpureEnvVars ++ [
        "GIT_PROXY_COMMAND"
        "SOCKS_SERVER"
      ];

      dontConfigure = true;
      dontFixup = true;

      buildPhase = ''
        export HOME="$TMPDIR"
        export SSL_CERT_FILE="${cacert}/etc/ssl/certs/ca-bundle.crt"
        export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
        mkdir -p "$ZIG_GLOBAL_CACHE_DIR"

        # Extract source tarball to read build.zig.zon dependency URLs
        SRC="$TMPDIR/src"
        mkdir -p "$SRC"
        tar -xzf "$src" -C "$SRC" --strip-components=1

        # Helper: download a single URL, extract, and zig fetch.
        # Uses extracted directory to avoid Zig 0.17.0 recompress bug.
        # All informational output goes to stderr; the extracted directory
        # path is printed to stdout for the caller to capture.
        fetch_pkg() {
          local url="$1"
          local name="$(basename "$url")"
          echo "Fetching: $name" >&2

          local dlurl dlname
          case "$url" in
            git+https://github.com/*)
              local stripped
              stripped=$(echo "$url" | sed 's|^git+https://github.com/||')
              local repo
              repo=$(echo "$stripped" | sed 's/#.*//')
              local rev
              rev=$(echo "$stripped" | sed 's/.*#//')
              dlurl="https://github.com/$repo/archive/$rev.tar.gz"
              dlname=$(echo "$repo" | sed 's|/|-|g')-$rev.tar.gz
              ;;
            https://*)
              dlurl="$url"
              dlname="$name"
              ;;
            *)
              echo "  SKIP: $url" >&2
              return 1
              ;;
          esac

          curl -sSL -o "$TMPDIR/$dlname" "$dlurl" 2>/dev/null || {
            echo "  curl failed for $dlurl" >&2
            return 1
          }
          if [ ! -f "$TMPDIR/$dlname" ]; then return 1; fi

          local pkgdir="$TMPDIR/pkg-$dlname"
          mkdir -p "$pkgdir"
          # Detect compression format
          case "$dlname" in
            *.tar.xz)  tar_flags="-xJf" ;;
            *.tar.zst) tar_flags="--zstd -xf" ;;
            *)         tar_flags="-xzf" ;;
          esac
          tar $tar_flags "$TMPDIR/$dlname" -C "$pkgdir" --strip-components=1 || {
            echo "  extract failed for $dlname (tar $tar_flags)" >&2
            rm -f "$TMPDIR/$dlname"
            rm -rf "$pkgdir"
            return 1
          }
          ${zigToolchain}/zig fetch "$pkgdir" 2>/dev/null || \
            echo "  zig fetch skipped for $dlname" >&2
          rm -f "$TMPDIR/$dlname"

          # Return the extracted dir path so caller can scan for transitive deps
          echo "$pkgdir"
        }

        # Scan a build.zig.zon (or directory containing one) for dependency URLs
        scan_deps() {
          local dir="$1"
          if [ -f "$dir/build.zig.zon" ]; then
            grep -rho '\.url = "[^"]*"' "$dir/build.zig.zon" \
              | sed 's/\.url = "//;s/"$//' \
              | sort -u
          fi
        }

        # Collect all deps from the ghostty source tree
        grep -rho '\.url = "[^"]*"' --include='*.zig.zon' "$SRC" \
          | sed 's/\.url = "//;s/"$//' \
          | sort -u \
          > "$TMPDIR/pkg-urls.txt"

        # Iteratively resolve transitive dependencies.
        # We keep resolving until no new URLs are discovered.
        SEEN="$TMPDIR/seen-urls.txt"
        cp "$TMPDIR/pkg-urls.txt" "$SEEN"

        for pass in 1 2 3 4 5; do
          echo "=== Pass $pass ==="
          NEW="$TMPDIR/new-urls-pass$pass.txt"
          : > "$NEW"

          # Fetch each URL not yet fetched
          while IFS= read -r url; do
            [ -z "$url" ] && continue
            # Check if already processed
            if grep -qxF "$url" "$TMPDIR/processed-urls.txt" 2>/dev/null; then
              continue
            fi
            echo "$url" >> "$TMPDIR/processed-urls.txt"

            pkgdir=$(fetch_pkg "$url" || true)
            if [ -n "$pkgdir" ] && [ -d "$pkgdir" ]; then
              # Scan for transitive deps
              scan_deps "$pkgdir" >> "$NEW"
              rm -rf "$pkgdir"
            fi
          done < "$TMPDIR/pkg-urls.txt"

          # Read new URLs, deduplicate against seen
          if [ -s "$NEW" ]; then
            sort -u "$NEW" > "$TMPDIR/new-unique.txt"
            comm -23 "$TMPDIR/new-unique.txt" "$SEEN" > "$TMPDIR/truly-new.txt" 2>/dev/null || \
              cp "$TMPDIR/new-unique.txt" "$TMPDIR/truly-new.txt"
            truly_new=$(wc -l < "$TMPDIR/truly-new.txt")
            echo "  Found $truly_new new transitive URLs"
            if [ "$truly_new" -eq 0 ]; then
              echo "  No new URLs, converged"
              break
            fi
            cat "$TMPDIR/truly-new.txt" >> "$SEEN"
            cp "$TMPDIR/truly-new.txt" "$TMPDIR/pkg-urls.txt"
          else
            echo "  No new URLs, converged"
            break
          fi
        done

        # arocc from GitHub (translate-c's codeberg dep → GitHub tarball)
        echo "Fetching: arocc (GitHub tarball)" >&2
        local arocc_archive="arocc-d0c8c4d9.tar.gz"
        curl -sSL -o "$TMPDIR/$arocc_archive" \
          "https://github.com/Vexu/arocc/archive/d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b.tar.gz"
        if [ -f "$TMPDIR/$arocc_archive" ]; then
          local arocc_dir="$TMPDIR/arocc-extract"
          mkdir -p "$arocc_dir"
          tar -xzf "$TMPDIR/$arocc_archive" -C "$arocc_dir" --strip-components=1
          ${zigToolchain}/zig fetch "$arocc_dir" 2>/dev/null || true
          rm -f "$TMPDIR/$arocc_archive"
          rm -rf "$arocc_dir"
        fi

        # zigimg (transitive dep of vaxis, via git URL → GitHub tarball)
        echo "Fetching: zigimg (GitHub tarball)" >&2
        local zigimg_archive="zigimg-c701c9f9.tar.gz"
        curl -sSL -o "$TMPDIR/$zigimg_archive" \
          "https://github.com/sergot/zigimg/archive/c701c9f99779d7ddf594dcc6da8f858fd277d61f.tar.gz"
        if [ -f "$TMPDIR/$zigimg_archive" ]; then
          local zigimg_dir="$TMPDIR/zigimg-extract"
          mkdir -p "$zigimg_dir"
          tar -xzf "$TMPDIR/$zigimg_archive" -C "$zigimg_dir" --strip-components=1
          ${zigToolchain}/zig fetch "$zigimg_dir" 2>/dev/null || true
          rm -f "$TMPDIR/$zigimg_archive"
          rm -rf "$zigimg_dir"
        fi
      '';

      installPhase = ''
        mkdir -p "$out/p"
        if [ -d "$ZIG_GLOBAL_CACHE_DIR/p" ]; then
          cp "$ZIG_GLOBAL_CACHE_DIR"/p/*.tar.gz "$out/p/" 2>/dev/null || true
        fi
        echo "Cached $(ls "$out/p/" 2>/dev/null | wc -l) zig packages"
      '';

      outputHashAlgo = "sha256";
      outputHashMode = "recursive";
      outputHash = hash;
    };

  ghosttyVtZigCache = mkGhosttyVtZigCache "sha256-y2rVtQNyNovGNcPzuRkxsMcp4ddwZ3h0JjVjWptTP60=";

  # ── Git dependency handling for Cargo ──

  extractRawGitUrl = source:
    let
      withoutPrefix = lib.removePrefix "git+" source;
      withoutFrag = builtins.head (lib.splitString "#" withoutPrefix);
    in
    builtins.head (lib.splitString "?" withoutFrag);

  normalizeGitUrl = source:
    let
      withoutSlash = lib.removeSuffix "/" (extractRawGitUrl source);
    in
    lib.removeSuffix ".git" withoutSlash;

  extractGitRev = source:
    let
      parts = lib.splitString "#" source;
    in
    if builtins.length parts < 2 then
      throw "opencode.nix: Cargo.lock git source missing `#<rev>` fragment: ${source}"
    else
      lib.last parts;

  cargoLockData = builtins.fromTOML (builtins.readFile (opencodeSrc + "/packages/desktop/Cargo.lock"));
  gitPackages = builtins.filter (pkg: lib.hasPrefix "git+" (pkg.source or "")) (cargoLockData.package or [ ]);

  namesGitShas = builtins.listToAttrs (
    map (pkg: {
      name = "${pkg.name}-${pkg.version}";
      value = extractGitRev pkg.source;
    }) gitPackages
  );

  gitPackageGroups = builtins.attrValues (builtins.groupBy (pkg: extractGitRev pkg.source) gitPackages);

  cargoGitSpecs = lib.imap0 (idx: group:
    let
      first = builtins.head group;
      rawUrl = extractRawGitUrl first.source;
      repoUrl = normalizeGitUrl first.source;
      gitRev = extractGitRev first.source;
      id = "${repoUrl}#${gitRev}";
      matchingPkgs = builtins.filter (pkg: (namesGitShas."${pkg.name}-${pkg.version}" or null) == gitRev) group;
      representative =
        if matchingPkgs != [ ] then builtins.head matchingPkgs
        else throw "opencode.nix: every crate in ${id} shares a name-version with another git revision";
    in {
      key = toString idx;
      inherit id repoUrl;
      rev = gitRev;
      nameVer = "${representative.name}-${representative.version}";
      updater = fetchgit { url = rawUrl; rev = gitRev; fetchSubmodules = true; hash = lib.fakeHash; };
    }
  ) gitPackageGroups;

  cargoOutputHashes = builtins.listToAttrs (
    map (s: {
      name = s.nameVer;
      value = (desktopHashes.cargoGit or { }).${s.id} or lib.fakeHash;
    }) cargoGitSpecs
  );

  # ── Linux runtime libs ──

  linuxRuntimeLibs = [
    alsa-lib dbus fontconfig libGL libx11 libxcb libxcursor libxext libxi
    libxkbcommon libxrandr openssl vulkan-loader wayland
  ];

  # ── Shared preBuild for any Rust crate in the workspace ──

  workspacePreBuild = ''
    # Stage WGSL shaders from rune-render into rune-paint's vendored source
    # (importCargoLock flattens git workspace crates, breaking relative paths).
    vendor_dir="''${cargoDepsCopy:-$NIX_BUILD_TOP/cargo-vendor-dir}"
    for paint_dir in "$vendor_dir"/rune-paint-*; do
      if [ -d "$paint_dir" ] && [ ! -f "$paint_dir/shaders/clip.wgsl" ]; then
        tmp_paint="$TMPDIR/$(basename "$paint_dir")"
        cp -RL "$paint_dir" "$tmp_paint"
        chmod -R u+w "$tmp_paint"
        mkdir -p "$tmp_paint/shaders"
        cp "$vendor_dir"/rune-render-*/src/shaders/*.wgsl "$tmp_paint/shaders/"
        rm -rf "$paint_dir"
        mv "$tmp_paint" "$paint_dir"
      fi
    done

    # Ghostty VT: extract source tarball and seed Zig's global package cache
    # so the build.rs can compile libghostty-vt without network access.
    mkdir -p "$TMPDIR/ghostty-src" "$TMPDIR/ghostty-vt-cache/zig-pkg-cache/p"
    tar -xzf ${ghosttyVtTarball} --strip-components=1 -C "$TMPDIR/ghostty-src"
    cp ${ghosttyVtZigCache}/p/*.tar.gz "$TMPDIR/ghostty-vt-cache/zig-pkg-cache/p/"
    chmod -R u+w "$TMPDIR/ghostty-src" "$TMPDIR/ghostty-vt-cache"
    export GHOSTTY_SOURCE_DIR="$TMPDIR/ghostty-src"
    export GHOSTTY_VT_CACHE_DIR="$TMPDIR/ghostty-vt-cache"
  '';

  # ── Node modules FOD ──

  node_modules = finalAttrs:
    stdenv.mkDerivation {
      pname = "${finalAttrs.pname}-node_modules";
      inherit (finalAttrs) version src;

      __structuredAttrs = true;
      strictDeps = true;

      impureEnvVars = lib.fetchers.proxyImpureEnvVars ++ [
        "GIT_PROXY_COMMAND"
        "SOCKS_SERVER"
      ];

      nativeBuildInputs = [ bun writableTmpDirAsHomeHook ];

      dontConfigure = true;

      buildPhase = ''
        runHook preBuild

        export BUN_INSTALL_CACHE_DIR=$(mktemp -d)
        bun install \
          --cpu="${if stdenv.hostPlatform.isAarch64 then "arm64" else "x64"}" \
          --os="${if stdenv.hostPlatform.isLinux then "linux" else "darwin"}" \
          --filter './' \
          --filter './packages/cli' \
          --frozen-lockfile \
          --ignore-scripts \
          --no-progress

        bun --bun ./nix/scripts/canonicalize-node-modules.ts
        bun --bun ./nix/scripts/normalize-bun-binaries.ts

        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall

        mkdir -p $out
        find . -type d -name node_modules -exec cp -R --parents {} $out \;
        find $out -type f -name '*.exe' -delete

        runHook postInstall
      '';

      dontFixup = true;

      outputHashAlgo = "sha256";
      outputHashMode = "recursive";
      outputHash = {
        "x86_64-linux"   = "sEpEq1jjM71fbwWG5+zAj7if8V97k7hrPAZiTOAGBcA=";
        "aarch64-linux"  = "sha256-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx=";
        "aarch64-darwin" = "sha256-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx=";
        "x86_64-darwin"  = "sha256-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx=";
      }.${stdenv.hostPlatform.system};
    };

in {
  # ── Native desktop application ──
  opencode-desktop = rustPlatform.buildRustPackage (finalAttrs: {
    pname = "opencode-desktop";
    version = "2.5.1";

    src = desktopSrc;

    cargoLock = {
      lockFile = opencodeSrc + "/packages/desktop/Cargo.lock";
      outputHashes = cargoOutputHashes;
    };

    cargoBuildFlags = [ "-p" "opencode-desktop" ];
    doCheck = false;

    nativeBuildInputs = [
      pkg-config makeBinaryWrapper
    ] ++ lib.optional stdenv.hostPlatform.isx86_64 nasm
      ++ lib.optionals stdenv.hostPlatform.isLinux [ copyDesktopItems patchelf ]
      ++ lib.optionals stdenv.hostPlatform.isDarwin [ super.darwin.autoSignDarwinBinariesHook ];

    buildInputs = [ sqlite zstd ]
      ++ lib.optionals stdenv.hostPlatform.isLinux linuxRuntimeLibs;

    desktopItems = lib.optional stdenv.hostPlatform.isLinux (makeDesktopItem {
      name = "ai.opencode.desktop";
      desktopName = "OpenCode";
      exec = "opencode-desktop %u";
      icon = "ai.opencode.desktop";
      startupWMClass = "ai.opencode.desktop";
      categories = [ "Development" ];
      mimeTypes = [ "x-scheme-handler/opencode" ];
    });

    env = {
      OPENCODE_RUNE_VERSION = finalAttrs.version;
      OPENCODE_RUNE_BUILD_CHANNEL = "stable";
      CARGO_PROFILE_RELEASE_LTO = "thin";
      CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
      ZIG = "${zigToolchain}/zig";
    };

    postPatch = ''
      patchShebangs apps/desktop/scripts scripts
      awk '
        /^\[\[patch\.unused\]\]/ { in_unused = 1; next }
        /^\[\[/ { in_unused = 0 }
        in_unused && /^name = "/ {
          sub(/^name = "/, ""); sub(/"$/, "");
          print
        }
      ' Cargo.lock | while IFS= read -r pkg; do
        sed -i "/^$pkg = { git = /d" Cargo.toml
      done
    '';

    preBuild = workspacePreBuild;

    postInstall = lib.optionalString stdenv.hostPlatform.isLinux ''
      for size in 16 22 24 32 48 64 128 256; do
        install -Dm644 "apps/desktop/assets/icon-prod/linux/$size.png" \
          "$out/share/icons/hicolor/''${size}x''${size}/apps/ai.opencode.desktop.png"
      done
      install -Dm644 apps/desktop/assets/icon-prod/art-512.png \
        "$out/share/icons/hicolor/512x512/apps/ai.opencode.desktop.png"
    ''
    + lib.optionalString stdenv.hostPlatform.isDarwin ''
      app="$out/Applications/OpenCode.app/Contents"
      mkdir -p "$app/MacOS" "$app/Resources"
      mv "$out/bin/opencode-desktop" "$app/MacOS/opencode-desktop"
      makeWrapper "$app/MacOS/opencode-desktop" "$out/bin/opencode-desktop"
    '';

    postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
      patchelf --add-rpath "${lib.makeLibraryPath linuxRuntimeLibs}" "$out/bin/opencode-desktop"
    '';

    passthru = {
      inherit ghosttyVtTarball ghosttyVtZigCache zigToolchain;
    };

    meta = {
      description = "OpenCode Desktop App — native Rune client";
      homepage = "https://opencode.ai";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
      mainProgram = "opencode-desktop";
    };
  });

  # Minimal stub for headless builds: a static HTML page showing the server is up.
  # The real web UI (opencode-web-ui) is preferred; this is only used when the Rust
  # WASM build is skipped.
  opencode-web-assets-stub = stdenvNoCC.mkDerivation {
    pname = "opencode-web-assets-stub";
    version = "0";
    src = null;
    dontUnpack = true;
    buildPhase = ''
      mkdir -p "$out"
      printf '\x00asm\x01\x00\x00\x00' > "$out/app_bg.wasm"
      printf '// The web app is embedded in index.html\n' > "$out/app.js"
      printf '// Minimal boot.js — the app loads from index.html directly\n' > "$out/boot.js"
      cat > "$out/index.html" << 'HTML'
      <!DOCTYPE html>
      <html lang="en">
      <head><meta charset="UTF-8"><title>OpenCode</title></head>
      <body><p>OpenCode server is running.</p></body>
      </html>
      HTML
    '';
    installPhase = "cp -r . $out";
    meta.description = "Minimal stub web UI for OpenCode CLI (fallback when WASM build is unavailable)";
  };

  # ── Web UI bundle (WASM) ──
  opencode-web-ui = rustPlatform.buildRustPackage (finalAttrs: {
    pname = "opencode-web-ui";
    version = "2.5.1";

    src = desktopSrc;

    cargoLock = {
      lockFile = opencodeSrc + "/packages/desktop/Cargo.lock";
      outputHashes = cargoOutputHashes;
    };

    cargoBuildFlags = [
      "-p" "opencode-web" "--lib" "--target" "wasm32-unknown-unknown"
    ] ++ [
      # Size-optimised release profile (matches web.ps1 defaults for wasm)
      "--config" "profile.release.lto=\"fat\""
      "--config" "profile.release.codegen-units=1"
      "--config" "profile.release.opt-level=\"z\""
      "--config" "profile.release.debug=0"
      "--config" "profile.release.strip=\"debuginfo\""
      "--config" "profile.release.incremental=false"
      "--config" "profile.release.package.zeno.opt-level=3"
      "--config" "profile.release.package.rune-paint.opt-level=3"
    ];

    buildType = "release";
    doCheck = false;
    dontFixup = true;

    env = {
      ZIG = "${zigToolchain}/zig";
      # wasm32 rustflags: getrandom backend, SIMD, 2 MiB shadow stack, remap paths
      # Using RUSTFLAGS (space-separated) rather than CARGO_ENCODED_RUSTFLAGS
      # because Nix string literals don't support the \x1f byte separator.
      RUSTFLAGS = "--cfg getrandom_backend=\"wasm_js\" -C target-feature=+simd128 -C link-arg=-zstack-size=2097152 --remap-path-prefix=${desktopSrc}=/app";
    };

    nativeBuildInputs = [
      pkg-config wasm-bindgen-cli_0_2_129 lld
    ] ++ lib.optional stdenv.hostPlatform.isx86_64 nasm;

    # No native libraries needed for wasm32 cross-compilation
    buildInputs = [ ];

    postPatch = ''
      awk '
        /^\[\[patch\.unused\]\]/ { in_unused = 1; next }
        /^\[\[/ { in_unused = 0 }
        in_unused && /^name = "/ {
          sub(/^name = "/, ""); sub(/"$/, "");
          print
        }
      ' Cargo.lock | while IFS= read -r pkg; do
        sed -i "/^$pkg = { git = /d" Cargo.toml
      done

      # Strip desktop-only rune features that trigger compile_error on wasm32.
      # `apps/desktop/Cargo.toml` unconditionally enables `native-file-dialog`
      # (and `tooling`/`keys-overlay`) on the `rune` dependency.  Cargo feature
      # unification merges these into the wasm32 build via opencode-desktop (lib),
      # causing rune's compile_error!("web does not support Rune's hot or
      # native-file-dialog features").  These features are only meaningful for
      # the native desktop binary, not for the library crate.
      for feat in native-file-dialog tooling keys-overlay; do
        pattern="\"$feat\", "
        sed -i "/^rune = { workspace = true, features = /s/$pattern//g" \
          apps/desktop/Cargo.toml
      done
    '';

    preBuild = workspacePreBuild;

    installPhase = ''
      WASM="target/wasm32-unknown-unknown/release/opencode_web.wasm"
      if [ ! -f "$WASM" ]; then
        echo "ERROR: wasm output not found at $WASM"
        find target -name "*.wasm" 2>/dev/null | head -5
        exit 1
      fi

      mkdir -p "$out"
      wasm-bindgen --target web --out-dir "$out" --out-name app "$WASM"

      # Copy static web assets required by buildAppArchive
      cp apps/web/index.html "$out/"
      cp apps/web/boot.js "$out/"

      # Copy runtime assets the page expects
      mkdir -p "$out/fonts" "$out/spell" "$out/sounds" "$out/icons" "$out/i18n" "$out/assets" "$out/pwa" "$out/math"
      cp apps/web/fonts/*.woff2 "$out/fonts/" 2>/dev/null || true
      cp apps/web/spell/*.{aff,dic,LICENSE.txt} "$out/spell/" 2>/dev/null || true
      cp apps/desktop/assets/sounds/* "$out/sounds/" 2>/dev/null || true
      cp apps/web/pwa/* "$out/pwa/" 2>/dev/null || true
      cp apps/desktop/assets/themes.json "$out/" 2>/dev/null || true
      cp LICENSE "$out/" 2>/dev/null || true
      cp THIRD_PARTY_NOTICES.md "$out/" 2>/dev/null || true

      echo "opencode-web-ui: $(wc -c < "$WASM") bytes wasm, $(du -sh "$out" | cut -f1) total"
    '';

    passthru = {
      inherit ghosttyVtTarball ghosttyVtZigCache zigToolchain;
    };

    meta = {
      description = "OpenCode Web UI (WASM bundle for CLI embedding)";
      homepage = "https://opencode.ai";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
      mainProgram = "opencode-web-ui";
    };
  });

  # ── CLI (server) ──
  opencode = stdenv.mkDerivation (finalAttrs: {
    pname = "opencode";
    version = "2.5.1";

    __structuredAttrs = true;
    strictDeps = true;

    src = opencodeSrc;

    patches = [
      ./patches/opencode-retry-attempts.patch
      ./patches/session-scoped-permissions.patch
    ];

    postPatch =
      # Relax Bun version check to a warning
      ''
        substituteInPlace packages/script/src/index.ts \
          --replace-fail \
          'throw new Error(`This script requires bun@''${expectedBunVersionRange}' \
          'console.warn(`Warning: This script requires bun@''${expectedBunVersionRange}'
      ''
      # Stub prettier for schema generation
      + ''
        substituteInPlace packages/cli/script/schema.ts \
          --replace-fail 'import { format } from "prettier"' \
                         'const format = (_input: string) => _input'
      '';

    nativeBuildInputs = [
      bun
      nodejs_26
      installShellFiles
      makeBinaryWrapper
      writableTmpDirAsHomeHook
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      super.darwin.sigtool
    ];

    configurePhase = ''
      runHook preConfigure

      cp -R ${finalAttrs.passthru.node_modules}/. .
      patchShebangs node_modules
      patchShebangs packages/*/node_modules

      runHook postConfigure
    '';

    env.MODELS_DEV_API_JSON = "${super."models-dev"}/dist/_api.json";
    env.OPENCODE_DISABLE_MODELS_FETCH = true;
    env.OPENCODE_VERSION = finalAttrs.version;
    env.OPENCODE_CHANNEL = "prod";
    env.NODE_OPTIONS = "--max-old-space-size=4096";

    buildPhase = ''
      runHook preBuild

      cd ./packages/cli

      # Point at the upstream web UI (opencode-web-ui package).
      # Falls back to the minimal stub directory if the Rust build was skipped.
      if [ -d "${self.opencode-web-ui}/" ]; then
        export OPENCODE_WEB_DIR=${self.opencode-web-ui}
      else
        echo "WARNING: opencode-web-ui not available, using minimal stub"
        export OPENCODE_WEB_DIR=${self.opencode-web-assets-stub}
      fi

      bun --bun ./script/build.ts --single --skip-install --skip-ripgrep

      mkdir -p "$out/share"
      bun --bun ./script/schema.ts config.json
      cp config.json "$out/share/config.json"
      bun --bun ./script/schema.ts tui.json
      cp tui.json "$out/share/tui.json"

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      install -Dm755 dist/cli-*/bin/opencode $out/bin/opencode
      wrapProgram $out/bin/opencode \
        --prefix PATH : ${
          lib.makeBinPath (
            [ ripgrep ]
            ++ lib.optionals stdenv.hostPlatform.isDarwin [ super.sysctl ]
          )
        } \
        ${lib.optionalString stdenv.hostPlatform.isLinux "--prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [ wayland ]}"} \
      --set OPENCODE_DISABLE_AUTOUPDATE true

      install -Dm644 ${super."models-dev".jsonschema} $out/share/model-schema.json
      install -Dm644 ../../services/site/public/v1/docs/theme.json $out/share/theme.json

      runHook postInstall
    '';

    postInstall =
      lib.optionalString stdenv.hostPlatform.isDarwin ''
        codesign --force --sign - $out/bin/.opencode-wrapped
      ''
      + lib.optionalString (stdenv.buildPlatform.canExecute stdenv.hostPlatform) ''
        installShellCompletion --cmd opencode \
          --bash <($out/bin/opencode --completions bash) \
          --zsh <(SHELL=/bin/zsh $out/bin/opencode --completions zsh)
      '';

    dontStrip = true;

    nativeInstallCheckInputs = [
      versionCheckHook
      writableTmpDirAsHomeHook
    ];
    doInstallCheck = true;
    versionCheckKeepEnvironment = [
      "HOME"
      "OPENCODE_DISABLE_MODELS_FETCH"
    ];
    versionCheckProgramArg = "--version";

    passthru = {
      jsonschema = {
        config = "${finalAttrs.finalPackage}/share/config.json";
        theme = "${finalAttrs.finalPackage}/share/theme.json";
        tui = "${finalAttrs.finalPackage}/share/tui.json";
      };
      node_modules = node_modules finalAttrs;
    };

    meta = {
      description = "AI coding agent built for the terminal";
      homepage = "https://opencode.ai";
      changelog = "https://github.com/anomalyco/opencode/releases/tag/v${finalAttrs.version}";
      license = lib.licenses.mit;
      maintainers = with lib.maintainers; [
        delafthi
        DuskyElf
        graham33
      ];
      sourceProvenance = with lib.sourceTypes; [ fromSource ];
      platforms = [
        "aarch64-linux"
        "x86_64-linux"
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      mainProgram = "opencode";
    };
  });
}

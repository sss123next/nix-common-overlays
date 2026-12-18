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
    rev = "0436d6e0d29af5f9d59bfc3c8ae1d6d0d27aabee";
    hash = "sha256-YkaIHxCfMdMinaRYX0fgT7RrJpeC8LlJZcgVeHw+Z8s=";
  };

  # Upstream's own version source (nix/node_modules.nix reads the same file), so a
  # bump never leaves a stale hard-coded version behind.
  version =
    (builtins.fromJSON (builtins.readFile (opencodeSrc + "/packages/cli/package.json"))).version;

  # Build identity the desktop app reports (OPENCODE_RUNE_COMMIT).
  opencodeCommit = opencodeSrc.rev;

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
        # Upstream hashes.json at 0436d6e0 has stale revs for both rune and
        # psychoscript — the CI bot (bot-nix-hashes.yml) hasn't caught up with
        # the Cargo.lock.  Provide the correct hashes here until upstream fixes.
        "https://github.com/anomalyco/rune#270b48787271918a6585bd5179a16da100c845a4" =
          "sha256-0rKkskE63z27uKbWP/BocmXZ+QGpLaLtsL2j4C5yogs=";
        "https://github.com/anomalyco/psychoscript#8e22e3f360341c831c7483b6fa3589da310fd180" =
          "sha256-uTNGxrulqKNyjryYfWK0Aqg3l8W+ufcFyt++iOaTYrM=";
      };
      # ghosttyVtZigCache: the CI bot at 0436d6e0 computed a wrong hash; the
      # actual output (same GHOSTTY_COMMIT = 83fb956, same ZIG 0.17.0, same
      # zig package set) is the old value.  Keep it until upstream fixes.
      ghosttyVtZigCache = "sha256-y2rVtQNyNovGNcPzuRkxsMcp4ddwZ3h0JjVjWptTP60=";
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

  ghosttyVtZigCache = mkGhosttyVtZigCache (desktopHashes.ghosttyVtZigCache or lib.fakeHash);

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

  # Extra libraries the runtime-downloaded CEF browser engine and the Office preview
  # sidecar need (both are FHS glibc executables fetched on first use).  Stock NixOS
  # feeds them to `programs.nix-ld.libraries`.
  linuxEngineLibs = [
    stdenv.cc.cc.lib
    at-spi2-core
    cairo
    cups
    libdrm
    libgbm
    libxcomposite
    libxdamage
    libxfixes
    nspr
    nss
    pango
  ];

  # ── Lazy terminal engine of the web UI (terminal.wasm) ──────────────────
  #
  # Its own cargo workspace (packages/desktop/tools/terminal-wasm) with crates.io-only
  # dependencies, so it takes a cargoHash instead of the workspace cargoLock.  Its
  # build.rs `#[path]`-includes crates/terminal/build.rs, which is why it needs the same
  # `workspacePreBuild` staging of the Ghostty source and the pre-seeded Zig cache.
  # The web app fetches it lazily per terminal session (crates/terminal/src/wasm/host.rs);
  # without it the browser build has no terminal.
  opencodeTerminalWasm = rustPlatform.buildRustPackage (finalAttrs: {
    pname = "opencode-terminal-wasm";
    inherit version;

    src = opencodeSrc;
    sourceRoot = "source/packages/desktop/tools/terminal-wasm";

    # No git sources in this workspace's Cargo.lock.
    cargoHash = "sha256-RpTCePqB2UkRMViIPHwxlYLC1SRT4kYCx8+0YtxXEUs=";

    buildType = "release";
    doCheck = false;
    dontFixup = true;

    # cargo >= 1.64 treats repeated --target as a list, and cargoBuildHook always
    # adds the host triple — the extra host build trips the crate's
    # `not(target_arch = "wasm32")` compile_error.  Invoke cargo once, exactly like
    # scripts/web.ps1 does.
    buildPhase = ''
      runHook preBuild
      cargo build --locked --offline --release --target wasm32-unknown-unknown
      runHook postBuild
    '';

    nativeBuildInputs = [ pkg-config lld ];

    # packages/desktop/.cargo/config.toml makes every Linux link (build scripts and
    # proc macros included) go through apps/desktop/scripts/link-order-linux.sh, whose
    # `#!/usr/bin/env bash` shebang is unresolvable inside the sandbox — patch it, or
    # cargo dies with "linker ... not found (os error 2)".
    postPatch = ''
      patchShebangs ../../apps/desktop/scripts
    '';

    env = {
      ZIG = "${zigToolchain}/zig";
      # scripts/web.ps1 builds this guest with exactly these flags (no JSPI/getrandom).
      RUSTFLAGS = "--remap-path-prefix=${opencodeSrc}=/app -C link-arg=--max-memory=268435456";
    };

    preBuild = workspacePreBuild;

    installPhase = ''
      runHook preInstall

      WASM="target/wasm32-unknown-unknown/release/terminal_wasm.wasm"
      if [ ! -f "$WASM" ]; then
        echo "ERROR: $WASM not found"
        find target -name '*.wasm' 2>/dev/null | head
        exit 1
      fi
      install -Dm644 "$WASM" "$out/terminal.wasm"
      echo "terminal.wasm: $(wc -c < "$out/terminal.wasm") bytes"

      runHook postInstall
    '';

    meta = {
      description = "Standalone zero-import wasm32 Ghostty VT terminal engine (web UI asset)";
      homepage = "https://opencode.ai";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
    };
  });

  # ── Web UI bundle (WASM), embedded into the CLI ─────────────────────────
  #
  # Only the pieces scripts/web.ps1 does as post-processing are missing here: the
  # Brotli sidecars (the CLI's AppArchive compresses on its own), the wasm-opt/-Oz
  # split chunks, and `spell.wasm` (built from rune's own tools/spell-wasm workspace;
  # its absence only costs inline spell-checking in text fields).
  opencodeWebUi = rustPlatform.buildRustPackage (finalAttrs: {
    pname = "opencode-web-ui";
    inherit version;

    src = desktopSrc;

    cargoLock = {
      lockFile = opencodeSrc + "/packages/desktop/Cargo.lock";
      outputHashes = cargoOutputHashes;
    };

    buildType = "release";
    doCheck = false;
    dontFixup = true;

    # Single explicit cargo invocation: cargoBuildHook would add the host triple as a
    # second --target, and cargo (>= 1.64) then builds the workspace for both targets —
    # the native opencode-desktop graph pollutes (and slows) what must be a wasm-only build.
    buildPhase = ''
      runHook preBuild
      cargo build --locked --offline --release --target wasm32-unknown-unknown \
        -p opencode-web --lib \
        --config 'profile.release.lto="fat"' \
        --config 'profile.release.codegen-units=1' \
        --config 'profile.release.opt-level="z"' \
        --config 'profile.release.debug=0' \
        --config 'profile.release.strip="debuginfo"' \
        --config 'profile.release.incremental=false' \
        --config 'profile.release.package.zeno.opt-level=3' \
        --config 'profile.release.package.rune-paint.opt-level=3'
      runHook postBuild
    '';

    env = {
      ZIG = "${zigToolchain}/zig";
      # wasm32 rustflags: getrandom backend, SIMD, 2 MiB shadow stack, remap paths.
      # RUSTFLAGS (space-separated) rather than CARGO_ENCODED_RUSTFLAGS because Nix
      # string literals cannot carry the \x1f separator.
      RUSTFLAGS = "--cfg getrandom_backend=\"wasm_js\" -C target-feature=+simd128 -C link-arg=-zstack-size=2097152 --remap-path-prefix=${desktopSrc}=/app";
    };

    nativeBuildInputs = [
      pkg-config wasm-bindgen-cli_0_2_129 lld
    ] ++ lib.optional stdenv.hostPlatform.isx86_64 nasm;

    # No native libraries needed for wasm32 cross-compilation
    buildInputs = [ ];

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

      # Belt and braces: strip the desktop-only rune features that used to reach the
      # wasm32 graph through feature unification (rune's compile_error! on web targets).
      # apps/desktop/Cargo.toml moved them under cfg(not(target_arch = "wasm32")) with
      # resolver 3, so today this is a no-op; it keeps working if that ever regresses.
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

      # Static page assets (packages/cli/script/app-assets.ts requires index.html,
      # boot.js, app.js, app_bg.wasm; warm.js/sw.js are referenced by boot.js).
      cp apps/web/index.html apps/web/boot.js apps/web/warm.js apps/web/sw.js "$out/"

      # The lazy terminal engine, staged beside app.js like web.ps1 does.
      cp ${opencodeTerminalWasm}/terminal.wasm "$out/terminal.wasm"

      # Runtime assets the page expects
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
      terminalWasm = opencodeTerminalWasm;
    };

    meta = {
      description = "OpenCode Web UI (WASM bundle for CLI embedding)";
      homepage = "https://opencode.ai";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
    };
  });

  # Minimal stub for headless builds: a static HTML page showing the server is up.
  # Only used when the WASM build is switched off (mkOpencode withWebUi = false).
  opencodeWebAssetsStub = stdenvNoCC.mkDerivation {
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

  # ── Native desktop application (Rune) ───────────────────────────────────
  #
  # `bundleCli` ships an `opencode-cli` sidecar next to the app, which is how the GUI
  # finds its server (apps/desktop/src/workspace/servers/sidecar/cli.rs:find_bundled_cli).
  # Left null inside the combined package below, where the sidecar link is created in
  # the CLI's own output instead (no duplicated 250 MB binary).
  mkOpencodeDesktop = { bundleCli ? null }: rustPlatform.buildRustPackage (finalAttrs: {
    pname = "opencode-desktop";
    inherit version;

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
      ++ lib.optionals stdenv.hostPlatform.isDarwin [
        super.darwin.autoSignDarwinBinariesHook
      ];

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
      # Match the bundled CLI's prod channel so no existing service config moves.
      OPENCODE_RUNE_SERVICE_FILE = "service-prod.json";
      OPENCODE_RUNE_COMMIT = opencodeCommit;
      # Thin LTO + 16 CGUs: fat LTO wants ~10 GB in a single rustc.
      CARGO_PROFILE_RELEASE_LTO = "thin";
      CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
      ZIG = "${zigToolchain}/zig";
    };

    postPatch = ''
      patchShebangs apps/desktop/scripts scripts

      # nixpkgs' importCargoLock only vendors [[package]] entries, so drop the
      # [[patch.unused]] git patches from Cargo.toml or offline cargo fails.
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

      ${lib.optionalString (bundleCli != null) ''
        # Symlinked, not copied: a copy would duplicate the 250 MB CLI per output.
        mkdir -p "$out/share/opencode"
        ln -s ${lib.getExe bundleCli} "$out/share/opencode/opencode-cli"
        printf '%s\n' "${bundleCli.version}" > "$out/share/opencode/opencode-cli.version"
      ''}

      install -Dm644 LICENSE "$out/share/doc/opencode-desktop/LICENSE"
      install -Dm644 THIRD_PARTY_NOTICES.md "$out/share/doc/opencode-desktop/THIRD_PARTY_NOTICES.md"
    ''
    + lib.optionalString stdenv.hostPlatform.isDarwin ''
      app="$out/Applications/OpenCode.app/Contents"
      mkdir -p "$app/MacOS" "$app/Resources"
      mv "$out/bin/opencode-desktop" "$app/MacOS/opencode-desktop"
      makeWrapper "$app/MacOS/opencode-desktop" "$out/bin/opencode-desktop"

      install -Dm644 apps/desktop/assets/icon-prod/icon.icns "$app/Resources/icon.icns"
      ${lib.optionalString (bundleCli != null) ''
        ln -s ${lib.getExe bundleCli} "$app/Resources/opencode-cli"
        printf '%s\n' "${bundleCli.version}" > "$app/Resources/opencode-cli.version"
      ''}
      install -Dm644 LICENSE "$app/Resources/LICENSE"
      install -Dm644 THIRD_PARTY_NOTICES.md "$app/Resources/THIRD_PARTY_NOTICES.md"

      cat > "$app/Info.plist" <<EOF
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
        <key>CFBundleName</key><string>OpenCode</string>
        <key>CFBundleDisplayName</key><string>OpenCode</string>
        <key>CFBundleIdentifier</key><string>ai.opencode.desktop.nix</string>
        <key>CFBundleExecutable</key><string>opencode-desktop</string>
        <key>CFBundleIconFile</key><string>icon</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>${finalAttrs.version}</string>
        <key>CFBundleVersion</key><string>1</string>
        <key>LSMinimumSystemVersion</key><string>13.0</string>
        <key>NSHighResolutionCapable</key><true/>
        <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
        <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
        <key>CFBundleURLTypes</key><array><dict>
          <key>CFBundleURLName</key><string>ai.opencode.desktop</string>
          <key>CFBundleURLSchemes</key><array><string>opencode</string></array>
        </dict></array>
        <key>NSLocalNetworkUsageDescription</key><string>OpenCode connects to devices on your local network for SSH servers you add, commands you run in its terminals, and sites you open in the browser pane.</string>
        <key>NSMicrophoneUsageDescription</key><string>OpenCode uses the microphone when you dictate prompts or join voice sessions.</string>
      </dict></plist>
      EOF
    '';

    # dlopen'd libraries (Wayland, libxkbcommon, Vulkan, EGL, X11, fontconfig, D-Bus)
    # must survive fixupPhase's shrink-rpath, so they are added after it.
    postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
      patchelf --add-rpath "${lib.makeLibraryPath linuxRuntimeLibs}" "$out/bin/opencode-desktop"
    '';

    passthru = {
      inherit ghosttyVtTarball ghosttyVtZigCache zigToolchain;
      bundledCli = bundleCli;
    }
    // lib.optionalAttrs stdenv.hostPlatform.isLinux {
      # For `programs.nix-ld.libraries` so the runtime-downloaded CEF browser and
      # Office preview engines can start on stock NixOS.
      nixLdLibraries = linuxRuntimeLibs ++ linuxEngineLibs;
    };

    meta = {
      description = "OpenCode Desktop App — native Rune client";
      homepage = "https://opencode.ai";
      license = lib.licenses.mit;
      platforms = lib.platforms.linux ++ lib.platforms.darwin;
      mainProgram = "opencode-desktop";
    };
  });

  # ── CLI (agent + server) ───────────────────────────────────────────────
  #
  #  withWebUi — embed the real wasm32 web UI (else the stub page);
  #  gui       — derivation of the Rune desktop app to merge into this output (null = CLI only).
  mkOpencodeCli = { withWebUi ? true, gui ? null }: stdenv.mkDerivation (finalAttrs: {
    pname = "opencode";
    inherit version;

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
    ++ lib.optional (gui != null) gui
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

      # Embedded web archive: the real WASM bundle, or the stub when disabled.
      export OPENCODE_WEB_DIR=${if withWebUi then opencodeWebUi else opencodeWebAssetsStub}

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

    # Merge the desktop app after every fixup hook: the GUI binary already carries its
    # own DT_RUNPATH (added in its postFixup) and must not be touched again.
    postFixup = lib.optionalString (gui != null) ''
      mkdir -p "$out/bin"
      cp -R --no-preserve=mode ${gui}/bin/. "$out/bin/"
      cp -R --no-preserve=mode ${gui}/share/. "$out/share/"
      ${lib.optionalString stdenv.hostPlatform.isDarwin ''
        mkdir -p "$out/Applications"
        cp -R --no-preserve=mode ${gui}/Applications/. "$out/Applications/"
      ''}
      chmod -R u+w "$out"

      # The sidecar the app resolves as its bundled CLI (find_bundled_cli looks in
      # <prefix>/share/opencode/opencode-cli for the stable channel).  Relative, so
      # the output does not reference itself through an absolute store path.
      mkdir -p "$out/share/opencode"
      ln -sf ../../bin/opencode "$out/share/opencode/opencode-cli"
      printf '%s\n' "${finalAttrs.version}" > "$out/share/opencode/opencode-cli.version"
    '';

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
      withWebUi = withWebUi;
      webUi = if withWebUi then opencodeWebUi else opencodeWebAssetsStub;
      gui = gui;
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

  # ── Public shape ────────────────────────────────────────────────────────
  #
  #   pkgs.opencode                            CLI + web UI + desktop GUI  (default)
  #   pkgs.opencode.override { withGui = false; }      CLI + web UI
  #   pkgs.opencode.override { withWebUi = false; }    headless CLI + GUI
  #   pkgs.opencode-cli                        CLI + web UI, never the GUI
  #   pkgs.opencode-desktop                    GUI alone (CLI sidecar linked in)
  opencodeArgs = { withWebUi = true; withGui = true; };

  mkOpencode = args:
    let
      a = opencodeArgs // args;
      gui =
        if a.withGui && stdenv.hostPlatform.isLinux then
          mkOpencodeDesktop { }
        else if a.withGui then
          throw "opencode.nix: the Rune desktop app is not packaged for ${stdenv.hostPlatform.system}"
        else
          null;
      pkg = mkOpencodeCli {
        withWebUi = a.withWebUi;
        inherit gui;
      };
    in
    let
      # mkDerivation merges passthru into the top level; our outer update must do the
      # same, or `pkgs.opencode.override` would only live under .passthru.
      extra = {
        options = a;
        nixLdLibraries = if gui == null then [ ] else (gui.passthru.nixLdLibraries or [ ]);
        # Re-runs the whole builder: these flags select derivations, so they cannot be
        # plain mkDerivation arguments (structuredAttrs wants strings).
        override = f: mkOpencode (a // (if builtins.isFunction f then f a else f));
      };
    in
    pkg // { passthru = pkg.passthru // extra; } // extra;

in {
  opencode = mkOpencode { };

  opencode-cli = mkOpencode { withGui = false; };

  opencode-desktop = mkOpencodeDesktop { bundleCli = mkOpencode { withGui = false; }; };

  opencode-web-ui = opencodeWebUi;

  opencode-terminal-wasm = opencodeTerminalWasm;

  opencode-web-assets-stub = opencodeWebAssetsStub;
}

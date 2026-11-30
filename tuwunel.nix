{ inputs }:
self: super:
let
  inherit (super) lib stdenv;

  # Флаги комплектации — соответствующая тройка в nixpkgs объявлена параметрами
  # callPackage, но в оверлее дериват собирается готовым (потребитель не может
  # подмешать аргументы через callPackage), поэтому значения захардкожены по
  # дефолтам nixpkgs: jemalloc и LDAP включены, io_uring — на Linux.
  enableJemalloc = true;
  enableLiburing = stdenv.hostPlatform.isLinux;
  enableLdap = true;

  # tuwunel использует форк RocksDB (matrix-construct/rocksdb, ветка
  # tuwunel-changes) — официальный flake upstream подтягивает именно его.
  # rev берём из flake.lock тега v2.1.0 (github.com/tuwunel/tuwunel, input
  # "rocksdb"): d8a89161c6a53e79d61694289d2b78be36e6ca12 — тот же, что и в
  # nixpkgs unstable для 2.0.0-assets (против v2.1.0 форк не двигался), и
  # narHash подтверждён `nix flake prefetch`.
  #
  # Дальше — дословно приём nixpkgs: берём системный rocksdb, переопределяем
  # ему src на форк и вычищаем cmakeFlags: snappy/zlib не нужны (ни один
  # тюневельный пользователь их не пишет в базы), core/trace-инструменты
  # (ldb, sst_dump) и тесты RocksDB нам не нужны, RTTI не нужен (rust-rocksdb
  # ходит через C-интерфейс), FORCE_SSE42/PORTABLE в форке не существуют или
  # унаследованы от base-пакета.
  rocksdb' =
    (super.rocksdb.override {
      inherit enableLiburing;
      # C++-аллокации RocksDB попадают в jemalloc через интерпозицию символов
      # от unprefixed-аллокатора, который линкует Rust-сборка; второй jemalloc
      # здесь обслуживал бы только opt-in nodump-аллокатор и malloc-stats,
      # которыми tuwunel не пользуется, и из отдельной кучи.
      enableJemalloc = false;
    }).overrideAttrs (final: old: {
      src = super.fetchFromGitHub {
        owner = "matrix-construct";
        repo = "rocksdb";
        rev = "d8a89161c6a53e79d61694289d2b78be36e6ca12";
        hash = "sha256-rNSA2RalASKbbXNQi86eEmIUC8W5YELKUOy0vhEn6Rc=";
      };
      version = "tuwunel-changes";
      # патчи base-пакета (fix-findliburing) форку не нужны
      patches = [ ];
      postPatch = "";
      cmakeFlags =
        lib.subtractLists [
          "-DWITH_SNAPPY=1"
          "-DZLIB=1"
          "-DWITH_ZLIB=1"
          "-DWITH_CORE_TOOLS=1"
          "-DWITH_TESTS=1"
          "-DUSE_RTTI=1"
          "-DFORCE_SSE42=1"
          "-DPORTABLE=1"
        ]
        old.cmakeFlags
        ++ [
          "-DWITH_SNAPPY=0"
          "-DZLIB=0"
          "-DWITH_ZLIB=0"
          "-DWITH_CORE_TOOLS=0"
          "-DWITH_TRACE_TOOLS=0"
          "-DWITH_TESTS=0"
          "-DUSE_RTTI=0"
        ];
      outputs = [ "out" ];
      preInstall = "";
    });
in
{
  # tuwunel 2.1.0 (релиз 2026-11-26, tag v2.1.0 == rev
  # 4b0d90d9743e3f084815b37dcd986bb7efcea1fd) — homeserver, официальный
  # наследник conduwuit/Conduit.
  #
  # Зачем оверлей: nixos-25.11 держит matrix-synapse- era 1.4.9.1 (в нём нет
  # OIDC/MAS и LDAP), а nixos-unstable — кривой тег v2.0.0-assets (самого
  # 2.0.0 upstream не выкладывал, хэш висит на asset-тарболе). Здесь чистый
  # релизный тег 2.1.0. Деривация standalone (без callPackage nixpkgs-овского
  # пакета), но повторяет актуальный рецепт nixpkgs by-name/ma/matrix-tuwunel
  # с двумя поправками под 2.1.0: (1) добавлена feature livekit — вошла в
  # default-features upstream начиная с 2.1.0, (2) ldap НЕ тащит openldap:
  # feature реализована на чистом Rust (crate ldap3, src/service/Cargo.toml:
  # ldap = ["dep:ldap3"]), нативный libldap не линкуется — в nixpkgs,
  # собственно, так же.
  #
  # Миграция с оригинального Conduit/conduwuit — обязанность самого tuwunel,
  # от пакета требуется лишь полные features. Процедура (доки
  # matrix-construct.github.io/tuwunel/migrating.html):
  #   1. обновить conduit до 0.10.17 (conduwuit — до последней 0.4.x),
  #   2. остановить сервер, COLD-бэкап datadir: RocksDB + media + signing key
  #      (без холодного снапшота reconcile может разъехаться с живой БД),
  #   3. заменить binary на tuwunel (переменные окружения CONDUIT_/CONDUWUIT_
  #      распознаются, config.toml совместим),
  #   4. первый boot выполняет in-place reconcile RocksDB сам; откат после
  #      этого boot — ТОЛЬКО restore из бэкапа (формат БД уже мигрирован),
  #   5. OIDC/OAuth: MSC4127 (access/refresh токены в query-параметрах) —
  #      upstream отключил к 2.x, но внешние интеграции, читающие токены из
  #      query, на миграции отвалятся; OIDC callback переехал на
  #      /_tuwunel/ — обновить redirect URIs у провайдера.
  # Бэкап-скрипты могут ссылаться на тот же RocksDB, что и бинарь:
  # pkgs.matrix-tuwunel.passthru.rocksdb.
  matrix-tuwunel = super.rustPlatform.buildRustPackage (finalAttrs: {
    pname = "matrix-tuwunel";
    version = "2.1.0";

    src = super.fetchFromGitHub {
      owner = "matrix-construct";
      repo = "tuwunel";
      tag = "v${finalAttrs.version}";
      hash = "sha256-2qhzCXy6b6vc4Tz9GFszX1rxObZ3j7KsSKjY1TNLOvU=";
    };

    # Интеграционные тесты требуют сети (complement) — гоняем только юниты.
    cargoTestFlags = [ "--lib" "--bins" ];

    cargoHash = "sha256-IaODAYhUSXbp6zMxc2oDtCXvkF6t4Uo20DR/kFuHjQM=";

    nativeBuildInputs = [
      super.pkg-config
      super.rustPlatform.bindgenHook
    ];

    patches = [
      # proc-macro rustc_flags_capture записывает в строку компиляции путь к
      # rustc и тем самым притягивает в closure ~1.5 ГБ rustc-unwrapped;
      # патч превращает макро в noop (аналог nixpkgs PR #462394).
      # Скачан с nixos-unstable 2026-11-30, к v2.1.0 ложится со сдвигом -1.
      ./patches/tuwunel-dont-record-compilation-flags.patch
    ];

    # rustc 1.99 (наш nixpkgs) считает layout async-fn глубже, чем старые
    # компиляторы, на которых upstream сидит через fenix-пин: раскладка
    # membership::join_remote добавляет 130 к глубине query, дефолтный
    # recursion_limit = 128 в crate tuwunel_service переполняется
    # ("queries overflow the depth limit"). В upstream main фикса нет, а
    # router/mod.rs уже сам ставит 256 — атрибут там легален и привычен.
    # Поднимаем потолок (512 — с запасом на check-профиль) во всех корнях
    # крейтов workspace, где лимит не объявлен: потолок не меняет семантику,
    # просто не даёт валить сборку на легальных глубоких layout-запросах.
    postPatch = ''
      for f in src/service/mod.rs src/core/mod.rs src/database/mod.rs src/matrix/mod.rs \
               src/admin/mod.rs src/api/mod.rs src/api/admin/mod.rs src/api/client/mod.rs \
               src/api/federation/mod.rs src/api/mas/mod.rs src/api/oidc/mod.rs \
               src/main/lib.rs src/main/main.rs; do
        grep -q recursion_limit "$f" || sed -i '1i #![recursion_limit = "512"]' "$f"
      done
    '';

    buildInputs = [
      super.bzip2
      super.zstd
      super.aws-lc # rustls-provider: workspace Cargo.toml включает aws-lc-sys
    ]
    ++ lib.optional enableJemalloc (
      super.rust-jemalloc-sys.override {
        # unprefixed: tuwunel линкует malloc_* напрямую (интерпозиция для
        # C++-части RocksDB), а не через _rjem_*-симвопы
        unprefixed = true;
      }
    )
    ++ lib.optional enableLiburing super.liburing;
    # ldap НЕ требует openldap: реализация — crate ldap3 (чистый Rust,
    # LDAP поверх TCP/TLS), см. src/service/Cargo.toml в теге v2.1.0.

    env = {
      ZSTD_SYS_USE_PKG_CONFIG = true;
      ROCKSDB_INCLUDE_DIR = "${rocksdb'}/include";
      ROCKSDB_LIB_DIR = "${rocksdb'}/lib";
    };

    buildNoDefaultFeatures = true;
    # Состав = default-features v2.1.0 (src/main/Cargo.toml), минус
    # io_uring/jemalloc/jemalloc_conf/ldap (у них свои флаги выше), плюс livekit
    # (в дефолты вошёл в 2.1.0). Пасsthrough-записи вида "tuwunel-service/default"
    # из upstream-дефолтов не перечисляем: каждая нативная feature корня
    # транзитивно включает нужные подкрейты, проверено nixpkgs CI на 2.0.0.
    # Набор закрывает требования миграции: oidc+mas+ldap+s3+gcs+jwt.
    # Что делает каждая feature — https://matrix-construct.github.io/tuwunel/development/build-features.html
    buildFeatures = [
      "brotli_compression"
      "bzip2_compression"
      "console"
      "cpu_affinity"
      "direct_tls"
      "element_hacks"
      "email"
      "gcs_storage"
      "gzip_compression"
      "jwt_login"
      "livekit"
      "lz4_compression"
      "markdown"
      "mas"
      "media_thumbnail"
      "oidc"
      "release_max_log_level"
      "s3_storage"
      "sentry_telemetry"
      "synapse_admin"
      "systemd"
      "url_preview"
      "zstd_compression"
    ]
    ++ lib.optionals enableJemalloc [
      "jemalloc"
      "jemalloc_conf"
    ]
    ++ lib.optional enableLiburing "io_uring"
    ++ lib.optional enableLdap "ldap";

    nativeCheckInputs = [
      super.libredirect.hook
      super.cacert
    ];

    # Тесты tuwunel резолвят домены и пишут в datadir: подсовываем фейковый
    # resolv.conf (libredirect, иначе DNS-таймауты в sandbox) и временную БД.
    preCheck = let
      fakeResolvConf = super.writeTextFile {
        name = "resolv.conf";
        text = "nameserver 0.0.0.0\n";
      };
    in ''
      export NIX_REDIRECTS="/etc/resolv.conf=${fakeResolvConf}"
      export TUWUNEL_DATABASE_PATH="$(mktemp -d)/smoketest.db"
    '';

    # libredirect работает через LD_PRELOAD и инертен в статически линкованном
    # бинаре — статичную сборку проверяем без check-фазы (юниты покрываются
    # на динамическом пути).
    doCheck = !stdenv.hostPlatform.isStatic;

    passthru = {
      # тот же RocksDB, что слинкован в бинарь (для backup-скриптов)
      rocksdb = rocksdb';
      tests.version = super.testers.testVersion {
        inherit (finalAttrs) version;
        package = self.matrix-tuwunel;
      };
      # nixosTests.matrix-tuwunel сюда НЕ наследуем: локальная связка
      # оверлеев и модуля nixpkgs — не наша ответственность.
    };

    # страховка на случай, если патч выше не сработал: ссылка на rustc в
    # closure = провал сборки
    disallowedReferences = [ super.rustc-unwrapped ];

    meta = {
      description = "Matrix homeserver written in Rust, official successor to conduwuit (2.1.0 backport over nixpkgs)";
      homepage = "https://github.com/matrix-construct/tuwunel";
      changelog = "https://github.com/matrix-construct/tuwunel/releases/tag/v${finalAttrs.version}";
      license = lib.licenses.asl20;
      maintainers = [ ];
      mainProgram = "tuwunel";
      broken = stdenv.hostPlatform.isDarwin; # rocksdb-линковка на macOS ломается
    };
  });
}

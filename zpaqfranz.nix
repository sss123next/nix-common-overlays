{ inputs }:
self: super:
let
  inherit (super) lib stdenv;

  # Флаги сборки — по upstream Makefile, но с включённым всем, что можно включить
  # на данной архитектуре. Upstream-исходник (один TU, 11 МБ) уже содержит
  # #define ZPAQFULL, т.е. это «полная» версия: -DOPEN её урезает (ни SFTP, ни
  # FUSE, ни libsodium, ни самообновления), -DBUILD_FEDORA (= NOAES + NOFRANZEN +
  # NOEMAIL + NOUPDATE) — тем более. Сюда ничего из этого не передаём.
  zpaqFeatureFlags = [
    # sftp/http: libcurl и libssh подхватываются dlopen() в рантайме (см. postInstall)
    "-DSFTP"
    # команда `mount` (read-only mount архива): единственная настоящая link-зависимость
    "-DZPAQMOUNT"
  ] ++ lib.optionals stdenv.hostPlatform.isx86 [
    # JIT (ZPAQL -> машинный код x86) + аппаратный SHA-2 (target("sha"), gcc >= 4.9)
    "-DHWSHA2"
  ] ++ lib.optionals (!stdenv.hostPlatform.isx86) [
    # JIT есть только для amd64/x86+SSE2; остальное (aarch64, riscv, ppc...) — интерпретатор
    "-DNOJIT"
  ] ++ lib.optionals (stdenv.hostPlatform.isPower && !stdenv.hostPlatform.isPower64) [
    # как в upstream Makefile для 32-битного ppc: меньше функций, меньше RAM
    "-DANCIENT"
    "-DBIG"
  ] ++ lib.optionals (stdenv.hostPlatform.isMips && !stdenv.hostPlatform.isMips64) [ "-DBIG" ]
    ++ lib.optionals stdenv.hostPlatform.isSparc [ "-DALIGNMALLOC" ];

  # что обязано (и не обязано) быть видно в `zpaqfranz -v` -> "-D in effect"
  expectedDefines = [
    "ZPAQFULL"
    "SFTP"
    "ZPAQMOUNT"
    "ZPAQLIBSODIUM"
    "ZPAQZSTD"
  ] ++ lib.optionals stdenv.hostPlatform.isx86 [ "HWSHA2" ];

  forbiddenDefines = [
    "OPEN"
    "NOAES"
    "NOFRANZEN"
    "NOEMAIL"
    "NOUPDATE"
    "BUILD_FEDORA"
  ] ++ lib.optionals stdenv.hostPlatform.isx86 [ "NOJIT" ];
in
{
  # zpaqfranz — multiversioned deduplicating archiver (zpaq 7.15 плюс 15 лет
  # авторских надстроек: AES-256/franzen, BLAKE3/SHA-3/XXH3, снапшоты-версии в
  # одном файле, mount, sftp/http, авто-тесты параноидального уровня).
  #
  # В nixpkgs лежит 64.4, собранный «в лоб»: `eval $CXX ... -Dunix zpaqfranz.cpp`
  # без единого feature-флага, то есть без SFTP, без JIT/HWSHA2, без mount и без
  # -O3 — примерно половина программы. Здесь 65.24 (тег == HEAD main:
  # zpaqfranz.cpp байт-в-байт, внутри 65.24z от 2026-11-26, коммит
  # 4a68c372fa30636b79a782b5ea6b7e7a3d8bc851) и полный функционал.
  #
  # Всех библиотек (Mbed TLS 3.6.4, Monocypher/franzsodium, BLAKE3, zstd, scrypt,
  # XXH3, ...) вендорены в сам zpaqfranz.cpp — внешних build-зависимостей, кроме
  # libfuse3, у проекта нет.
  #
  # Обновлять: поменять version + hash (nix-prefetch-git / mismatch от nix),
  # проверив, что tag всё ещё совпадает с HEAD main.
  zpaqfranz = stdenv.mkDerivation (finalAttrs: {
    pname = "zpaqfranz";
    version = "65.24";

    src = super.fetchFromGitHub {
      owner = "fcorbelli";
      repo = "zpaqfranz";
      rev = finalAttrs.version;
      hash = "sha256-Nzpj/37phdOfkYguQ1qVqvZ4F5bLqbd/Z7MbdRygfBA=";
    };

    nativeBuildInputs = [
      super.installShellFiles
      super.makeWrapper
      super.pkg-config
    ];

    # libfuse3 линкуется по-настоящему (не через dlopen): без -lfuse3 binary
    # собирается и падает на mount, см. NOTES в исходнике (строки ~1780).
    buildInputs = [ super.fuse3 ];

    # -O3 — дефолт upstream (CXXFLAGS ?= -O3 в его Makefile); hardening и rpath
    # подмешивает cc-wrapper через NIX_CFLAGS_COMPILE/NIX_CFLAGS_LINK.
    # Никаких -DNDEBUG/-DNOAES/-DNOUPDATE/-DOPEN: только прибавить, не убавить.
    buildPhase = ''
      runHook preBuild

      $CXX $CXXFLAGS $CPPFLAGS \
        -O3 -Wall -pthread ${lib.concatStringsSep " " zpaqFeatureFlags} \
        $(pkg-config --cflags fuse3) \
        zpaqfranz.cpp -o zpaqfranz \
        -pthread -lm -ldl $(pkg-config --libs fuse3)

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      install -Dm755 zpaqfranz -t $out/bin
      installManPage man/zpaqfranz.1
      # LICENSE — MIT (COPYING в репо — просто текст «as is», man/LICENSE — PD
      # на саму man-страницу)
      install -Dm644 LICENSE -t $out/share/licenses/${finalAttrs.pname}

      runHook postInstall
    '';

    # libcurl (sftp/http), libssh (sftp) и libsodium (переключатель -libsodium в
    # дополнении к встроенному franzsodium) грузятся dlopen() по soname —
    # "libcurl.so.4", "libssh.so.4", "libsodium.so.26" — поэтому в closure как
    # link-зависимости не попадают: путь к ним даёт обёртка. fusermount3 нужен
    # команде mount (setuid-обвязка — уже за системой).
    postInstall = ''
      wrapProgram $out/bin/zpaqfranz \
        --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [
          super.curl
          super.libssh
          super.libsodium
        ]}" \
        --prefix PATH : "${lib.makeBinPath [ super.fuse3.bin ]}"
    '';

    # Симлинки `dir`, `tree` и `robocopy`, которые разводит upstream `make install`
    # («hidden gems»), сюда не тащим намеренно: `dir` — это coreutils, плюс wet-run
    # поведение (-kill + -space). Нужен клон — делаете алиас сами.

    passthru = {
      tests = {
        # отдельный derivation: правки проверок не заставляют заново компилировать
        # 11 МБ TU (6 минут на билдере)
        smoke = super.runCommand "${finalAttrs.pname}-smoke-${finalAttrs.version}" { } ''
          set -e
          zpf="${finalAttrs.finalPackage}/bin/zpaqfranz"

          # 1) «как меня собрали»: строка "-D in effect" из -v
          ver="$($zpf -v | sed -e 's/\x1b\[[0-9;]*m//g')"
          echo "$ver"
          defines="$(grep -i 'D in effect' <<<"$ver")"
          echo "defines: $defines"
          for d in ${lib.escapeShellArgs expectedDefines}; do
            grep -qw "$d" <<<"$defines" || { echo "FAIL: не включено -$d"; exit 1; }
          done
          for d in ${lib.escapeShellArgs forbiddenDefines}; do
            if grep -qw "$d" <<<"$defines"; then
              echo "FAIL: сборка урезана (-$d)"; exit 1
            fi
          done
          grep -q 'full version' <<<"$ver"
          grep -q '${finalAttrs.version}' <<<"$ver"

          # 2) рабочий round-trip: AES-256 архив -> тест -> распаковка -> сверка
          # (ключ передаётся отдельным аргументом: `-key pw`, форма `-key:pw`
          #  парсером 65.x не принимается)
          mkdir -p work/out
          echo 'the quick brown fox' > work/hello.txt
          (
            cd work
            $zpf a test.zpaq hello.txt -key testkey123
            # второй проход: дедупликация (новая версия, только изменения)
            echo 'jumps over the lazy dog' >> hello.txt
            $zpf a test.zpaq hello.txt -key testkey123
            $zpf t test.zpaq -key testkey123
            $zpf x test.zpaq -to out -force -key testkey123
            diff hello.txt out/hello.txt
          )

          # 3) хеш-подсистема (SHA-2/BLAKE3/XXH3 — аппаратные и нет)
          $zpf hash work/hello.txt | grep -i sha

          touch $out
        '';
      };
    };

    meta = with lib; {
      homepage = "https://github.com/fcorbelli/zpaqfranz";
      changelog = "https://github.com/fcorbelli/zpaqfranz/releases/tag/${finalAttrs.version}";
      description = "Advanced multiversioned deduplicating archiver, with HW acceleration, encryption and paranoid-level tests";
      mainProgram = "zpaqfranz";
      license = licenses.mit;
      platforms = platforms.unix;
      maintainers = [ ];
    };
  });
}

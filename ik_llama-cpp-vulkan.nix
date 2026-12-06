{ inputs }:
self: super: {
  ik_llama-cpp-vulkan-git =
    with super;
    stdenv.mkDerivation (
      finalAttrs:
      let
        # Пин апстрима: релизных тегов у ik_llama.cpp нет (только стаб t0002),
        # см. research/nix-overlays/git-version-packaging.
        srcRev = "d6960b3b0d2e8eb8068ea9866d0069bf12aa2e2f";
        # Реквизиты для build-info (в tarball'е .git нет → git-ветка не сработает):
        # 5382 = rev-list --count main на момент пина srcRev.
        buildNumber = "5382";
        buildCommit = "d6960b3b";
      in
      {
        pname = "ik_llama-cpp-vulkan";
        version = "unstable-2026-12-06";

        # fetchGit с ref без rev невозможен в pure-mode (flake eval падает:
        # "in pure evaluation mode, 'fetchGit' doesn't fetch unlocked input"),
        # поэтому пиним rev + hash. Подмодулей нет (.gitmodules пуст).
        src = fetchFromGitHub {
          owner = "ikawrakow";
          repo = "ik_llama.cpp";
          rev = srcRev;
          hash = "sha256-dmMWq5VNSmJZwi7oul6bqCosKMyTVgYL1STnUDJK4S0=";
        };

        # --print-stats / --no-print-stats / --stats-interval N: тонкий вывод
        # таймингов и периодической статистики пропуска сервером.
        # ik-llama-json-schema-pattern (pattern без ^...$-якорей) БОЛЬШЕ НЕ НУЖЕН:
        # upstream a0f285fb "common : translate unanchored JSON schema patterns
        # to search rules" (#3035) делает то же самое и корректнее. Патч отложен
        # в ./patches/superseded/ на случай отката апстрима.
        # ik-llama-deepseek41v-mmproj БОЛЬШЕ НЕ НУЖЕН: upstream bb53c60e
        # "DeepSeek-V4.1: load unsloth GGUFs (ple.* Engram layout, deepseek41v
        # mmproj)" (#3055) принес PROJECTOR_TYPE_DEEPSEEK41 + build_deepseek41()
        # (тот же блок [START] ([IMAGE]*w [NEWLINE])*h [END], pad 127, 1024 токена),
        # плюс алиас "deepseek41v" в clip_projector_type_from_string. Патч отложен
        # в ./patches/superseded/ на случай отката апстрима.
        # ik-llama-deepseek41-kimi-fix ужался до kimi-бита (fused_moe_up_gate=false
        # для KIMI_K3, latent-MoE в build-context, MUL_MAT_ID_FAIL-дамп): ple.*-загрузка
        # engram и LLM_TENSOR_ENGRAM_GATE/KV теперь нативные (тот же #3055).
        patches = [
          ./patches/ik-llama-stats-interval.patch
          ./patches/ik-llama-fix-vk-host-buffer.patch
          ./patches/ik-llama-kv-host-buffer.patch
          ./patches/ik-llama-kimi-k3.patch
          ./patches/ik-llama-deepseek41-kimi-fix.patch
        ];

        # Build includes build_kimi_k3.cpp from patches
        prePatch = ''
          cp ${./patches/build_kimi_k3.cpp} src/graphs/build_kimi_k3.cpp
        '';

        # Базовый уровень инструкций — AVX2. -march=native не использовать:
        # сборка идёт на удалённых билдерах, целевая машина неизвестна.
        # ggml сам включает -mavx/-mavx2/-mfma (GGML_AVX/AVX2=ON при
        # GGML_NATIVE=OFF), здесь флаги распространяются на common/examples/server.
        NIX_CFLAGS_COMPILE = "-mavx -mavx2 -mssse3 -mfma -mf16c -mbmi2 -fno-finite-math-only -O3";
        NIX_CXXFLAGS_COMPILE = "-mavx -mavx2 -mssse3 -mfma -mf16c -mbmi2 -fno-finite-math-only -O3";

        buildInputs = [
          vulkan-headers
          vulkan-loader
          openssl
        ];

        nativeBuildInputs = [
          cmake
          ninja
          # glslc — компилятор шейдеров, нужен только на этапе сборки
          # (find_package(Vulkan COMPONENTS glslc REQUIRED)). Через self:
          # оверлей свой, в super его ещё нет.
          self.shaderc_my
        ];

        postPatch = ''
          # cmake/build-info.cmake безусловно пишет 0/unknown (в mainline тот же
          # код стоит под if (NOT DEFINED ...)), поэтому --version показывал
          # "0 (unknown)". Правим сами: -DBUILD_NUMBER/-DBUILD_COMMIT туда
          # всё равно не попадают, а git-ветка в песочнице не сработает — .git нет.
          substituteInPlace cmake/build-info.cmake \
            --replace-fail 'set(BUILD_NUMBER 0)' \
              'set(BUILD_NUMBER ${buildNumber})' \
            --replace-fail 'set(BUILD_COMMIT "unknown")' \
              'set(BUILD_COMMIT "${buildCommit}")'

          # build_kimi_k3.cpp копируется prePatch, но CMakeLists.txt
          # перечисляет графы явно — добавляем в список.
          sed -i '/graphs\/build_spark2_5.cpp/a\            graphs\/build_kimi_k3.cpp' src/CMakeLists.txt
        '';

        cmakeFlags = with self.lib; [
          (cmakeBool "GGML_NATIVE" false)
          # Примеры выключать нельзя: llama-server собирается из examples/
          # (add_subdirectory(examples) стоит под if (LLAMA_BUILD_EXAMPLES)).
          (cmakeBool "LLAMA_BUILD_EXAMPLES" true)
          (cmakeBool "LLAMA_BUILD_SERVER" true)
          (cmakeBool "LLAMA_BUILD_TESTS" false)
          (cmakeBool "LLAMA_OPENSSL" true)
          (cmakeBool "BUILD_SHARED_LIBS" true)
          (cmakeBool "GGML_CUDA" false)
          (cmakeBool "GGML_METAL" false)
          (cmakeBool "GGML_RPC" true)
          (cmakeBool "GGML_VULKAN" true)
          (cmakeBool "CMAKE_SKIP_BUILD_RPATH" true)
        ];

        postInstall = ''
          mkdir -p $out/include
          cp $src/include/llama.h $out/include/
        '';

        # Бинарники реально запускаются (линковка/рипаф после fixup).
        doInstallCheck = true;
        installCheckPhase = ''
          runHook preInstallCheck
          "$out"/bin/llama-cli --version
          "$out"/bin/llama-server --version
          runHook postInstallCheck
        '';

        meta = {
          description = "llama.cpp fork with better CPU performance and extra quantization types, Vulkan build";
          homepage = "https://github.com/ikawrakow/ik_llama.cpp";
          license = lib.licenses.mit;
          mainProgram = "llama-server";
          platforms = lib.platforms.unix;
        };
      }
    );
}

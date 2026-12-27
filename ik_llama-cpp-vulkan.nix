{ inputs }:
self: super: {
  ik_llama-cpp-vulkan-git =
    with super;
    stdenv.mkDerivation (
      finalAttrs:
      let
        # Пин апстрима: релизных тегов у ik_llama.cpp нет (только стаб t0002),
        # см. research/nix-overlays/git-version-packaging.
        srcRev = "2bdaeff87b60f04b25577d7fc27b01fe4124243b";
        # Реквизиты для build-info (в tarball'е .git нет → git-ветка не сработает):
        # 5565 = rev-list --count main на момент пина srcRev.
        buildNumber = "5565";
        buildCommit = "2bdaeff8";
      in
      {
        pname = "ik_llama-cpp-vulkan";
        version = "unstable-2026-12-27";

        # fetchGit с ref без rev невозможен в pure-mode (flake eval падает:
        # "in pure evaluation mode, 'fetchGit' doesn't fetch unlocked input"),
        # поэтому пиним rev + hash. Подмодулей нет (.gitmodules пуст).
        src = fetchFromGitHub {
          owner = "ikawrakow";
          repo = "ik_llama.cpp";
          rev = srcRev;
          hash = "sha256-MRBeVw6RWG2gQ26H++gEegK9FFsfRIRxzsxpPhCyD18=";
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
        # ik-llama-kimi-k3.patch удалён (superseded): апстрим 03a2ac05 принёс
        # нативную Kimi-K3 (arch, kv, tensor enums, build-context, hparams, model).
        # ik-llama-deepseek41-kimi-fix ужался до kimi-бита (fused_moe_up_gate=false
        # для KIMI_K3, latent-MoE в build-context, MUL_MAT_ID_FAIL-дамп): ple.*-загрузка
        # engram и LLM_TENSOR_ENGRAM_GATE/KV теперь нативные (тот же #3055).
        patches = [
          ./patches/ik-llama-stats-interval.patch
          ./patches/ik-llama-fix-vk-host-buffer.patch
          ./patches/ik-llama-kv-host-buffer.patch
          ./patches/ik-llama-deepseek41-kimi-fix.patch
        ];

        # build_kimi_k3.cpp теперь нативный в апстриме (03a2ac05)
        # prePatch и добавление в CMakeLists.txt удалены.

        # -march=native не использовать: сборка идёт на удалённых билдерах,
        # целевая машина неизвестна. В Nix SOURCE_DATE_EPOCH задан, поэтому
        # GGML_NATIVE_DEFAULT=OFF и ggml сам НЕ включает AVX-флаги (INS_ENB=OFF) —
        # базовый уровень задаём здесь, он покрывает ggml/common/tools
        # (билдеры без AVX2 исключены из распределённой сборки).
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

          # build_kimi_k3.cpp уже в CMakeLists.txt нативного апстрима.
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

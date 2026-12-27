{ inputs }:
self: super:
let
  inherit (super) lib;
  inherit (lib) cmakeBool;
in
{
  stable-diffusion-cpp-vulkan-git =
    super.stdenv.mkDerivation (finalAttrs: {
      pname = "stable-diffusion-cpp-vulkan";
      version = "unstable-2026-12-27";

      outputs = [ "out" "dev" ];

      # fetchGit с submodules; rev зафиксирован для pure-mode (flake eval).
      src = builtins.fetchGit {
        url = "https://github.com/leejet/stable-diffusion.cpp";
        ref = "master";
        submodules = true;
      };

      nativeBuildInputs = [
        super.cmake
        super.ninja
        super.pkg-config
        # glslc — компилятор шейдеров, нужен только на этапе сборки
        # (find_package(Vulkan COMPONENTS glslc REQUIRED)). Через self:
        # оверлей свой, в super его ещё нет.
        self.shaderc_my
      ];

      buildInputs = [
        super.vulkan-headers
        super.vulkan-loader
        super.spirv-headers
        super.spirv-tools
        super.libwebp
      ];

      patches = [
        # ggml Vulkan-бэкенд собирает shaderc через ExternalProject/FetchContent.
        # В песочнице Nix сеть недоступна; патч заменяет сборку shaderc на поиск
        # системного (через pkg-config или find_library).
        ./patches/ggml-vulkan-system-shaderc.patch
      ];

      cmakeFlags = [
        (cmakeBool "SD_BUILD_EXAMPLES" true)
        (cmakeBool "SD_BUILD_SHARED_LIBS" (!super.stdenv.hostPlatform.isStatic))
        (cmakeBool "SD_USE_SYSTEM_GGML" false)
        (cmakeBool "SD_CUDA" false)
        (cmakeBool "SD_HIPBLAS" false)
        (cmakeBool "SD_VULKAN" true)
        (cmakeBool "SD_OPENCL" false)
        (cmakeBool "SD_METAL" false)
        (cmakeBool "SD_SYCL" false)
        (cmakeBool "SD_MUSA" false)
        (cmakeBool "SD_FAST_SOFTMAX" false)
        (cmakeBool "SD_WEBP" true)
        (cmakeBool "SD_USE_SYSTEM_WEBP" true)
      ];

      meta = {
        description = "Stable Diffusion inference in pure C/C++ (Vulkan backend, git master)";
        homepage = "https://github.com/leejet/stable-diffusion.cpp";
        license = lib.licenses.mit;
        mainProgram = "sd-cli";
        maintainers = [ ];
        platforms = [ "x86_64-linux" ];
      };
    });
}

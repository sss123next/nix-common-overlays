{ inputs }:
self: super: {
  shaderc_my =
    with super;
    let
      # Версии из ggml-org/llama.cpp sources.json (vulkan: compile shaders on demand with shaderc)
      glslang = fetchGit {
        url = "https://github.com/KhronosGroup/glslang";
        ref = "main";
        rev = "e1b562a8bed273a02f30b59b66a5d499793cede5";
      };
      spirv-tools = fetchGit {
        url = "https://github.com/KhronosGroup/SPIRV-Tools";
        ref = "main";
        rev = "ef96ed763b43b59b33b31b362f09a02b729fa1c9";
      };
      spirv-headers = fetchGit {
        url = "https://github.com/KhronosGroup/SPIRV-Headers";
        ref = "main";
        rev = "04fd3caa1e8267e4d95c806cad901181728e1006";
      };
    in
    stdenv.mkDerivation {
      pname = "shaderc";
      version = "git";

      outputs = [
        "out"
        "lib"
        "bin"
        "dev"
        "static"
      ];
      src = fetchGit {
        url = "https://github.com/google/shaderc";
        ref = "main";
        rev = "b64fd42c4a2a9d501c47aca5d3571f7673a5e9cc";
      };

      postPatch = ''
        cp -r --no-preserve=mode ${glslang} third_party/glslang
        cp -r --no-preserve=mode ${spirv-tools} third_party/spirv-tools
        ln -s ${spirv-headers} third_party/spirv-tools/external/spirv-headers
        patchShebangs --build utils/
      '';

      nativeBuildInputs = [
        cmake
        python3
      ]
      ++ lib.optionals stdenv.hostPlatform.isDarwin [ cctools ]
      ++ lib.optionals (stdenv.hostPlatform.isDarwin && stdenv.hostPlatform.isAarch64) [
        autoSignDarwinBinariesHook
      ];

      postInstall = ''
        moveToOutput "lib/*.a" $static
      '';

      cmakeFlags = [ "-DSHADERC_SKIP_TESTS=ON"
      "-DCMAKE_POLICY_VERSION_MINIMUM=3.5"
    ];

      # Fix the paths in .pc, even though it's unclear if all these .pc are really useful.
      postFixup = ''
        substituteInPlace "$dev"/lib/pkgconfig/*.pc \
          --replace '=''${prefix}//' '=/' \
          --replace "$dev/$dev/" "$dev/"
      '';

      meta = with lib; {
        inherit (src.meta) homepage;
        description = "Collection of tools, libraries and tests for shader compilation";
        platforms = platforms.all;
        license = [ licenses.asl20 ];
      };
    };
}

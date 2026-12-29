{ inputs }:
self: super: {
  # Переопределяем nixpkgs llama-cpp: Vulkan-сборка (как у нас в
  # llama-cpp-vulkan-git) без встроенного веб-интерфейса — npm run build
  # в tools/ui/ падает с Illegal instruction на удалённом билдере.
  #
  # Сохраняем поддержку .override (callPackage), чтобы пакеты вроде
  # whisper-cpp могли делать llama-cpp.override { vulkanSupport = true; … }.
  llama-cpp = (super.llama-cpp.override {
    vulkanSupport = true;
    metalSupport = false;
    cudaSupport = false;
    rocmSupport = false;
    syclSupport = false;
    openclSupport = false;
    blasSupport = false;
    rpcSupport = false;
    cpuArchDynamicDispatch = true;
  }).overrideAttrs (old: {
    # Убираем npm-шаг: ни preConfigure (npm run build), ни корень npm.
    preConfigure = "";
    npmRoot = null;
    npmDeps = null;
    npmDepsHash = "";

    # Добавляем cmake-флаги отключения UI — upstream поддерживает их,
    # так cmake даже не будет искать собранный UI.
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [
      "-DLLAMA_BUILD_UI=OFF"
      "-DLLAMA_USE_PREBUILT_UI=OFF"
    ];
  });
}

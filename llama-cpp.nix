{ inputs }:
self: super: {
  # Перенаправляем llama-cpp на нашу готовую Vulkan-сборку (llama-cpp-vulkan-git),
  # в которой UI отключён (npm run build не запускается).
  # Оригинальный llama-cpp из nixpkgs падает с Illegal instruction на удалённом
  # билдере из-за npm-сборки веб-интерфейса.
  #
  # makeOverridable нужен, чтобы пакеты вроде whisper-cpp, которые вызывают
  # llama-cpp.override { vulkanSupport = true; … }, не падали — override просто
  # игнорируется и возвращается наш пакет.
  llama-cpp = super.lib.makeOverridable (
    { ... }: self.llama-cpp-vulkan-git
  ) { };
}

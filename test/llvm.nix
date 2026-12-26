let
  pkgs =
    import
      (builtins.fetchTarball {
        url = "https://github.com/NixOS/nixpkgs/archive/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6.tar.gz";
        sha256 = "sha256-NxW4dvb9hbBje56jymYsBWiG0ychvcbDJknuLDnO7zE=";
      })
      {
        config = { };
        overlays = [ ];
      };
  llvm = pkgs.llvmPackages_23;
in
(import ../shell.nix).overrideAttrs (_: {
  ALT_LLVM_CONFIG = "${llvm.llvm.dev}/bin/llvm-config";
  ALT_CLANG_TIDY = "${llvm.clang-unwrapped}/bin/clang-tidy";
  ALT_CLANG_INCLUDE_DIR = "${llvm.clang-unwrapped.dev}/include";
})

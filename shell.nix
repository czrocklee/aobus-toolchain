let
  pkgs = import ./nix/pinned.nix;
  llvm = pkgs.llvmPackages_23;
in
pkgs.mkShell {
  packages = [
    pkgs.bazel_9
    pkgs.actionlint
    pkgs.buildifier
    pkgs.nixfmt
    pkgs.prettier
    pkgs.python3
    pkgs.ruff
    pkgs.shellcheck
    pkgs.shfmt
    llvm.clang
    llvm.clang-unwrapped
    llvm.clang-unwrapped.dev
    llvm.llvm.dev
  ];
  JAVA_HOME = "${pkgs.jdk21_headless}/lib/openjdk";
  CLANG_INCLUDE_DIR = "${llvm.clang-unwrapped.dev}/include";
  TEST_SDK = import ./test/catch.nix pkgs;
}

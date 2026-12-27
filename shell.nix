let
  pkgs = import ./nix/pinned.nix;
  llvm = pkgs.llvmPackages_23;
  libcxxSysroot = pkgs.linkFarm "libcxx-sysroot" {usr = llvm.libcxx.dev;};
in
  pkgs.mkShell {
    packages = [
      pkgs.bazel_9
      pkgs.actionlint
      pkgs.alejandra
      pkgs.buildifier
      pkgs.deadnix
      pkgs.markdownlint-cli
      pkgs.prettier
      pkgs.python3
      pkgs.ruff
      pkgs.shellcheck
      pkgs.shfmt
      pkgs.statix
      pkgs.taplo
      llvm.clang
      llvm.clang-unwrapped
      llvm.clang-unwrapped.dev
      llvm.llvm.dev
    ];
    JAVA_HOME = "${pkgs.jdk21_headless}/lib/openjdk";
    CLANG_INCLUDE_DIR = "${llvm.clang-unwrapped.dev}/include";
    TEST_SDK = import ./test/catch.nix pkgs;
    DUAL_STDLIB_CLANG = "${llvm.clang-unwrapped}/bin/clang";
    DUAL_STDLIB_CXXOPTS = "--sysroot=${libcxxSysroot}:--gcc-toolchain=${pkgs.stdenv.cc.cc}:-idirafter:${pkgs.glibc.dev}/include";
  }

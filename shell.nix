let
  pkgs = import ./nix/pinned.nix;
  llvm = pkgs.llvmPackages_23;
  libcxxSysroot = pkgs.linkFarm "libcxx-sysroot" {usr = llvm.libcxx.dev;};
  tidySdk = pkgs.runCommandCC "tidy-sdk" {} ''
    bash ${./test/linux/make-sdk.sh} "$out"
    mkdir "$out/numbers"
    echo 'constexpr int number = 0;' > "$out/numbers/number.h"
    ${pkgs.jq}/bin/jq --arg include "$out/numbers" \
      '.numbers = {includes: [$include], defines: ["SDK_BONUS=0"]}' \
      "$out/sdk.json" > "$out/combined.json"
  '';
in
  pkgs.mkShell {
    packages = [
      pkgs.bazel_9
      pkgs.actionlint
      pkgs.alejandra
      pkgs.buildifier
      pkgs.deadnix
      pkgs.git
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
    TIDY_SDK = "${tidySdk}/combined.json";
    DUAL_STDLIB_CLANG = "${llvm.clang-unwrapped}/bin/clang";
    DUAL_STDLIB_CXXOPTS = "--sysroot=${libcxxSysroot}:--gcc-toolchain=${pkgs.stdenv.cc.cc}:-idirafter:${pkgs.glibc.dev}/include";
  }

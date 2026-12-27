{
  distdir ? null,
  refreshVendor ? false,
}: let
  pkgs = import ../nix/pinned.nix;
  offline = pkgs.callPackage ../nix/offline.nix {bazel = pkgs.bazel_9;};
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;
  vendorHashes.x86_64-linux = "sha256-e2V1dCnVTB6WPUo6250Wlm/Bp+IHSNW7W1TI0sQXFK0=";
  packageFiles = suffixes: dir: let
    selected = lib.filterAttrs (
      name: type:
        type == "regular" && !lib.hasPrefix "." name && lib.any (suffix: lib.hasSuffix suffix name) suffixes
    ) (builtins.readDir dir);
  in
    lib.fileset.unions (
      [(dir + "/BUILD.bazel")] ++ lib.mapAttrsToList (name: _: dir + "/${name}") selected
    );
  suite = lib.fileset.toSource {
    root = ./suite;
    fileset = packageFiles [".cpp" ".h" ".py" ".txt"] ./suite;
  };
  ruleFiles = packageFiles [
    ".bzl"
    ".cpp"
    ".h"
    ".in"
    ".sh"
  ];
  rules = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../MODULE.bazel
      (ruleFiles ../rules/analysis)
      ../rules/analysis/strict.yaml
      (ruleFiles ../rules/cxx)
      (ruleFiles ../rules/format)
      ../rules/format/.clang-format
      ../rules/format/prettier.json
      ../rules/format/ruff.toml
      (ruleFiles ../rules/lint)
      (ruleFiles ../rules/linux)
      (ruleFiles ../rules/llvm)
      (ruleFiles ../rules/private)
      (ruleFiles ../rules/testing)
    ];
  };
  src = pkgs.runCommand "consumer" {} ''
    mkdir -p "$out/suite"
    cp ${suite}/* "$out/suite/"
    cp ${./linux/BUILD.bazel} "$out/BUILD.bazel"
    cp ${./linux/app.cpp} "$out/app.cpp"
    cp ${../MODULE.bazel.lock} "$out/MODULE.bazel.lock"
    install -m644 ${./linux/MODULE.bazel} "$out/MODULE.bazel"
    printf '\nlinux_sdk(name = "test_sdk", manifest_env = "TEST_SDK")\n' >> "$out/MODULE.bazel"
    printf '\nlocal_path_override(module_name = "aobus_toolchain", path = "${rules}")\n' >> "$out/MODULE.bazel"
  '';
  sdk = pkgs.runCommandCC "test-sdk" {} ''
    bash ${./linux/make-sdk.sh} "$out"
  '';
  plan = offline {
    inherit src distdir;
    repoEnv.NATIVE_SDK = "${sdk}/sdk.json";
    repoEnv.TEST_SDK = import ./catch.nix pkgs;
    buildFlags = ["--compilation_mode=opt"];
    targets = [
      "//:app"
      "//:smoke"
      "//suite:unit"
      "//suite:integration"
    ];
    vendorHash =
      if refreshVendor
      then lib.fakeHash
      else vendorHashes.${system}
          or (throw "No verified vendor hash for ${system}. See nix/README.md#refresh-dependencies.");
  };
in
  pkgs.stdenv.mkDerivation {
    name = "offline-consumer";
    inherit src;
    inherit (plan) buildPhase;
    passthru.vendor = plan.vendor;
    strictDeps = true;
    nativeBuildInputs = [pkgs.python3];
    installPhase = ''
      install -Dm755 bazel-bin/app "$out/bin/app"
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      cd "$TMPDIR"
      env -i "$out/bin/app"
    '';
  }

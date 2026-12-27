{
  lib,
  stdenv,
  bazel,
  jdk21_headless,
  cacert,
}: {
  src,
  targets,
  vendorHash,
  repoEnv ? {},
  buildFlags ? [],
  distdir ? null,
}:
assert targets != []; let
  setup = ''
    export HOME="$TMPDIR/home"
    export JAVA_HOME=${jdk21_headless}/lib/openjdk
    mkdir -p "$HOME"
    CC=$(command -v "$CC")
    export CC
    bzl() {
      ${bazel}/bin/bazel --ignore_all_rc_files --batch --output_user_root="$TMPDIR/bazel" "$@"
    }
  '';
  flags = lib.escapeShellArgs (
    buildFlags
    ++ [
      "--lockfile_mode=error"
      "--repo_env=CC"
      "--repo_env=PATH"
      "--action_env=PATH"
    ]
    ++ lib.mapAttrsToList (key: value: "--repo_env=${key}=${value}") repoEnv
  );
  labels = lib.escapeShellArgs targets;
  vendor = stdenv.mkDerivation {
    name = "bazel-${bazel.version}-vendor";
    inherit src;
    strictDeps = true;
    nativeBuildInputs = [cacert];
    outputHash = vendorHash;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    dontConfigure = true;
    dontInstall = true;
    dontFixup = true;
    buildPhase =
      setup
      + ''
        mkdir -p "$out"
        bzl vendor --vendor_dir="$out" ${flags} \
          ${lib.optionalString (distdir != null) (lib.escapeShellArg "--distdir=${distdir}")} ${labels}
        rm -f "$out/bazel-external"
        if [[ -n $(find "$out" -type l -print -quit) ]]; then
          echo "Cannot freeze a vendor tree containing symlinks" >&2
          exit 1
        fi
      '';
  };
in {
  inherit vendor;
  buildPhase = ''
    runHook preBuild
    ${setup}
    cp -R ${vendor} "$TMPDIR/vendor"
    chmod -R u+w "$TMPDIR/vendor"

    tools=$(bzl info install_base)/embedded_tools
    cp -R "$tools" "$TMPDIR/embedded_tools"
    chmod -R u+w "$TMPDIR/embedded_tools"
    patchShebangs --build "$TMPDIR/embedded_tools/tools/test/"{test-setup,generate-xml}.sh

    bzl test ${flags} --vendor_dir="$TMPDIR/vendor" --repository_disable_download \
      --override_repository=bazel_tools="$TMPDIR/embedded_tools" \
      --jobs="$NIX_BUILD_CORES" --test_env=PATH --test_output=errors ${labels}
    runHook postBuild
  '';
}

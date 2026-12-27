# Test a Bazel project in a Linux Nix sandbox

[offline.nix](offline.nix) separates dependency downloads from the build. It targets native Linux C++ consumers of Bazel 9.2.0 and `rules_cc` 0.2.27. Use the same [Git revision](../RELEASING.md#choose-a-commit) for the helper and the Bazel rules.

## Run the fixture

On x86-64 Linux with the Nix sandbox and `nix-command` enabled, run these commands from the repository root:

```sh
nix-shell --pure test/offline.nix --run true
nix build --offline --no-link --print-out-paths -f test/offline.nix
```

The first command prepares all inputs, including the SDK and fixed-output vendor snapshot, without building the consumer. It may use the network. If upstream archive hosts are unavailable, pass `--arg distdir /absolute/path/to/archives` before `--run true`. The directory must contain the original archive filenames; Bazel checks their digests. This does not replace the module registry. The second command builds the consumer without downloads. A cached result does not re-run tests; add `--rebuild` to check an existing output again.

The [fixture](../test/offline.nix) runs a C++26 SDK smoke test, [Catch2 and Python process tests](../rules/testing/README.md), then runs the installed application with an empty environment. Catch2 comes from a [test-only manifest](../test/catch.nix); the Python interpreter is a native build input. The offline fixture does not fetch or run the LCOV generator. It uses a local rules override and the checkout's lockfile because it tests this checkout. A product needs its own lockfile, dependency pins and vendor hash.

## Use the helper

Fetch the pinned toolchain source with Nix before entering the sandbox. In the consumer's Nix build copy, replace `git_override` with a `local_path_override` pointing at the toolchain's store path. This keeps the Git checkout out of the vendor tree, which cannot contain symlinks. Use the same prepared consumer source for both phases. The [fixture](../test/offline.nix) appends a local override because its input module has no existing override.

Use `pkgs.callPackage ./nix/offline.nix { bazel = pkgs.bazel_9; }` from the pinned toolchain root with a package set that supplies Bazel 9.2.0. A consumer with a different compiler snapshot can supply `bazel` and `jdk21_headless` from a separate tool snapshot. Keep the consumer's `stdenv` for both derivations.

Call the returned function with:

- `src`: the consumer root, including `MODULE.bazel`, `MODULE.bazel.lock` and all BUILD inputs.
- `targets`: an explicit nonempty list for `bazel vendor` and `bazel test`, including at least one test and the binaries to install.
- `vendorHash`: the recursive SHA-256 of the vendor output, not the checksum of a dependency archive.
- `repoEnv` (optional): repository environment values such as `NATIVE_SDK = pkgs.writeText "sdk.json" (builtins.toJSON packages);`. Generate [installed package paths](../rules/linux/README.md) from Nix inputs. SDKs and the compiler are not vendored.
- `buildFlags` (optional): common analysis flags, for example `[ "--compilation_mode=opt" ]`. Project and user rc files are ignored.
- `distdir` (optional): a directory of source archives for the fetch phase only. Pass a Nix path or a directory from a derivation so the sandbox can see it. On the command line, use `--arg distdir /absolute/path/to/archives`, not `--argstr`.

The result provides `vendor` and `buildPhase`. In `stdenv.mkDerivation`, use the same `src`, inherit `buildPhase`, and expose `passthru.vendor` if you want to fetch it separately. Installation, runtime dependencies and checks on the installed tree belong to the consumer. Check `nix-store -q --references` on the final output: absolute compiler header names in diagnostics can retain the compiler in the runtime closure.

## Refresh dependencies

The fixture selects a reviewed vendor hash by platform. A fixed-output cache hit with another platform's hash does not prove that Bazel would fetch the same dependencies. On a new Linux platform, the normal build stops with `No verified vendor hash`.

To refresh the fixture, run this on the native builder for that platform:

```sh
nix build --no-link --arg refreshVendor true -f test/offline.nix vendor
```

This fetch uses `lib.fakeHash`. Expect a hash mismatch with a `got:` value, not a successful build. Review the module, lockfile and dependency changes before setting `vendorHashes.<system>` in [test/offline.nix](../test/offline.nix). Then [run the fixture](#run-the-fixture) without `refreshVendor`. If the output already exists, use `--rebuild` to rerun the tests and installation check, even when the hash is unchanged. A hash alone does not establish platform support.

In your own consumer, set `vendorHash = pkgs.lib.fakeHash` to recompute the hash. Repeat when changing Bazel, target coverage, platform, dependency pins or analysis flags. Do not pin stale repositories in `VENDOR.bazel` to hide a mismatch.

The fetch phase starts from a fresh vendor tree and removes Bazel's transient `bazel-external` link. It rejects other symlinks instead of following them into a host checkout. The build uses a writable copy, keeps the registry metadata and markers, rejects lockfile updates and disables repository downloads. It patches only the copied `bazel_tools` test launchers because their `/usr/bin/env` interpreter is absent in a standard Nix sandbox. The original Bazel installation and the fixed-output snapshot stay read-only.

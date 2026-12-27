# Release the Bazel rules

Packaging is a release step, not a prerequisite for a Bazel build. For development or a Git pin, [use the rules directly](README.md#try-the-rules). `dist/` holds local verification outputs, not the source of the module.

A release consists of `aobus-rules.tar.gz` and `aobus-rules.tar.gz.sha256` from one reviewed revision. The archive root contains `MODULE.bazel`, an empty `BUILD.bazel`, the [MIT license](LICENSE) and `rules/`. Rule definitions, templates, default formatter and clang-tidy configurations and the executable test launcher keep their paths under `rules/`. The archive excludes `MODULE.bazel.lock`, test fixtures, Nix files and compilers. The tag identifies the release; consumers pin the archive by SHA-256. There is no registry dependency on a published module version.

## Prepare a candidate

1. Review changes to the [public API](README.md#public-api), SDK contract and supported compiler versions. Record any required consumer changes. For a breaking change, include the previous and replacement declarations and explain how to revert the upgrade.
2. From a clean checkout, run the [two-SDK archive check](README.md#check-this-checkout) and the [offline fixture](nix/README.md#run-the-fixture). The check builds the archive twice, compares the bytes and tests separate consumer roots. It writes both files under `dist/`.
3. Confirm that [CI](.github/workflows/ci.yml) passed for the exact revision. Review the separate `native-test-reports` artifact for the fixture's test results and coverage. Download the `aobus-rules` artifact and compare the two extracted files with the local pair. Do not publish the CI wrapper ZIP or a repository source snapshot. CI does not create tags or publish releases.

## Verify the distributed bytes

After release approval, attach the tested pair to an immutable `vX.Y.Z` tag. Never replace an existing asset in place. Download both release files through the same path available to consumers. Compare the checksum file byte for byte and test the downloaded archive against the reviewed candidate's digest:

```sh
nix-shell --pure test/llvm.nix --run '
  set -eu
  cmp dist/aobus-rules.tar.gz.sha256 /tmp/download/aobus-rules.tar.gz.sha256
  read -r digest _ < dist/aobus-rules.tar.gz.sha256
  ./script/check-archive.sh --require-dual-llvm /tmp/download/aobus-rules.tar.gz "$digest"
'
```

Run this from the release revision. Before starting Bazel, the check requires both the expected SHA-256 and a byte-for-byte match with a fresh package from that checkout. It then runs consumers against the supplied file. This refreshes the reports in `dist/coverage/` but leaves the archive and checksum in `dist/` unchanged. A local override or a CI artifact alone does not verify a release.

## Upgrade or roll back a consumer

Use [test/upgrade.py](test/upgrade.py) only for pin changes within the same module name and package layout. For the `aobus_rules` rename, follow the [pre-release migration](#upgrade-from-a-pre-release-snapshot) instead.

After the archive check, run `nix-shell --pure --run './script/check-upgrade.sh'` to repeat CI's [upgrade rehearsal](script/check-upgrade.sh). It checks that mismatched releases are rejected, then tests the archive and a temporary copy with only a comment added to `MODULE.bazel`. This exercises upgrade and rollback, not compatibility with a previous release.

For a compatible upgrade, repeat the rehearsal with the consumer's actual previous archive and the downloaded release. Confirm the previous checksum matches the consumer's current pin. Both versions must support the fixture's public rules and the same lockfile.

For a first release, validate a clean consumer installation and record that rollback remains untested. For a breaking change, test the documented migration and its reversal in the consumer checkout, including its lockfile and installation checks. Neither case counts as a pin-only rehearsal.

For the pin-only rehearsal, run:

```sh
nix-shell --pure --run '
  set -eu
  read -r previous _ < /tmp/previous/aobus-rules.tar.gz.sha256
  read -r candidate _ < dist/aobus-rules.tar.gz.sha256
  python3 test/upgrade.py /tmp/previous/aobus-rules.tar.gz "$previous" \
    /tmp/download/aobus-rules.tar.gz "$candidate"
'
```

The check verifies both digests before running Bazel and rejects archives with identical file contents. It changes only the override URL and digest in one GCC consumer, keeping the same output base. Look for `Passed` at baseline, upgrade and rollback. Each step checks the selected repository against the archive, reruns both tests without cached results and runs a fresh copy of the application with an empty environment. This checks compatibility with the fixture, not the distribution channel or a product.

In a separate consumer checkout, save the old pin and run the baseline tests. Update the [root override](README.md#try-the-rules) URL and digest together. Use a URL accessible to the build environment or a trusted local mirror; do not put credentials in `MODULE.bazel`. Review lockfile changes and refresh any [Nix vendor hash](nix/README.md#refresh-dependencies). Run the product's tests and installation checks against the new pin. Then restore the old URL, digest, lockfile and vendor hash and repeat with the same output base. Other repositories must not need a coordinated update.

## Upgrade from a pre-release snapshot

Save the working consumer revision and run its tests and installation checks. To move from `aobus_rules` to [the root module](README.md#try-the-rules), change these inputs together:

1. Replace `bazel_dep(name = "aobus_rules")` with `bazel_dep(name = "aobus_toolchain")` and set the override's `module_name` to `"aobus_toolchain"`. Preserve `dev_dependency = True` where applicable.
2. For a local checkout, point at the new repository root, dropping the trailing `/rules`. For Git, update the commit and remove `strip_prefix = "rules"`. For an archive, update the URL and SHA-256 together. The filename remains `aobus-rules.tar.gz`.
3. Replace `@aobus_rules//` with `@aobus_toolchain//rules/` in loads, `use_repo_rule` calls and target labels, including coverage flags. For example, `@aobus_rules//linux:sdk.bzl` becomes `@aobus_toolchain//rules/linux:sdk.bzl`.
4. Check the `includes` paths in the [Linux SDK manifest](rules/linux/README.md). The importer now rejects header trees containing `BUILD` or `BUILD.bazel` at any depth. Point each affected entry at a dedicated header tree without these files.

For Nix formatting, replace the old formatter entry with `"alejandra"` in `formatters` and any `tools` override, and put Alejandra on `PATH` if using host tools. Update the BUILD file together with the pin: an unknown formatter prevents the whole package from loading.

Review `srcs` before running the writer. [Prettier](rules/format/README.md#prettier) now selects more file types, including `.clang-format`, `.clang-tidy`, `.clangd` and `.prettierrc`. Exclude symlinks from `srcs`; you can still pass a style file separately as `clang_config`.

Both C++ formatters now default to the [Aobus style](rules/format/README.md#choose-tools-and-styles). To keep LLVM formatting, put `BasedOnStyle: LLVM` in a style file and pass its label as `clang_config` to `format` or `config` to `clang_format`. Existing explicit clang-tidy configurations still replace the [built-in profiles](rules/analysis/README.md#build-native-reports). If you pass `config`, remove any `profile` argument, including `profile = "auto"`.

For older snapshots, also check these inputs:

- In `lint`, replace `shellcheck_deps = ["scripts/helper"]` with `shellcheck_srcs = ["scripts/helper"]`. ShellCheck still checks the helper itself.
- In the [Linux SDK manifest](rules/linux/README.md), remove shell quoting and Make escapes. For example, change `"'-Wl,-rpath,$$ORIGIN/my libs'"` to `"-Wl,-rpath,$ORIGIN/my libs"`. Split multiple driver arguments into separate JSON strings.
- Remove any files you do not want Ruff to format from `srcs`. The formatter now follows the same explicit selection as the linter, even with `force-exclude = true`.
- Replace direct loads of implementation files with the [public entry points](README.md#public-api).

Review the updated consumer lockfile, refresh any [Nix vendor hash](nix/README.md#refresh-dependencies) and repeat the baseline checks. To roll back, restore the previous dependency, override and source revision, labels, BUILD files, manifests, lockfile and vendor hash together. Repeat the checks in the same output base.

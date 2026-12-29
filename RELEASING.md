# Pin and upgrade the Bazel rules

Consumers use a full Git commit SHA, not a tag, module version or release archive. Each project chooses its own pin in its [root `MODULE.bazel`](README.md#try-the-rules). Bazel ignores overrides declared by dependencies, so a library's own pin does not propagate to its consumers.

## Choose a commit

Choose a reviewed commit on `main` with a successful [CI push run](https://github.com/czrocklee/aobus-toolchain/actions/workflows/ci.yml?query=branch%3Amain+event%3Apush). Use the SHA of the tested commit on `main`, not the PR's temporary merge commit. To print the most recent successful run's SHA with the GitHub CLI:

```sh
gh run list --repo czrocklee/aobus-toolchain --workflow ci.yml \
  --branch main --event push --status success --limit 1 \
  --json headSha --jq '.[0].headSha // empty'
```

If this prints nothing, check the workflow history before choosing a pin. Do not substitute a moving branch name. Review changes to the [public API](README.md#public-api), SDK requirements and supported compiler versions since your current pin. Document any breaking change and its reversal in the consumer's upgrade PR.

## Upgrade or roll back a consumer

1. Save the working consumer revision. Run its build, tests and installed application checks before changing the pin.
2. For a compatible upgrade, change only `commit` in [`git_override`](README.md#try-the-rules) first. If the module name or layout changed, follow the [migration steps](#migrate-an-older-consumer) instead.
3. Review changes to the consumer's `MODULE.bazel.lock`. For [Nix builds](nix/README.md#use-the-helper), update the toolchain source to the same commit and [recompute the vendor hash](nix/README.md#refresh-dependencies).
4. Repeat the baseline checks in the same Bazel output base. Also test a clean fetch to make sure the consumer can obtain the pinned commit without a local checkout.
5. To roll back, restore the old pin, lockfile, Nix inputs and any related source or BUILD changes together. Repeat the baseline checks. For a first install, there is no previous pin to test.

## What the archive checks cover

[CI](.github/workflows/ci.yml) packages a minimal module to test the rules in isolated consumers. `aobus-rules.tar.gz` contains `MODULE.bazel`, an empty root `BUILD.bazel`, the [license](LICENSE) and the required files under `rules/`. It excludes checkout targets, the lockfile, Nix helpers and test fixtures. The archive and its SHA-256 are test artifacts, not the inputs to `git_override`.

To repeat the checks from a clean toolchain checkout:

```sh
nix-shell --pure test/llvm.nix --run './script/check-archive.sh --require-dual-llvm'
nix-shell --pure --run './script/check-upgrade.sh'
```

The first command compares two builds of the archive, tests the consumers and writes the verified archive and checksum under `dist/`. The second rejects mismatched archives and rehearses an upgrade and rollback using a copy with a comment added to `MODULE.bazel`. This exercises the archive override, not a Git fetch or compatibility with an earlier commit.

To compare two real archives with the same module layout and fixture lockfile, run `python3 -B test/upgrade.py OLD OLD_SHA256 NEW NEW_SHA256` inside `nix-shell --pure`, substituting file paths and digests. Look for `Passed` at baseline, upgrade and rollback. This does not replace the consumer checks above.

## Migrate an older consumer

To move from `aobus_rules` to [the root module](README.md#try-the-rules), change these inputs together:

1. Replace `bazel_dep(name = "aobus_rules")` with `bazel_dep(name = "aobus_toolchain")` and set the override's `module_name` to `"aobus_toolchain"`. Preserve `dev_dependency = True` where applicable.
2. Use `git_override` with the new commit and remove `strip_prefix = "rules"`. Replace any old `archive_override` rather than adding a second override. For local development, point `local_path_override` at the repository root, dropping the trailing `/rules`.
3. Replace `@aobus_rules//` with `@aobus_toolchain//rules/` in loads, `use_repo_rule` calls and target labels, including coverage flags. For example, `@aobus_rules//linux:sdk.bzl` becomes `@aobus_toolchain//rules/linux:sdk.bzl`.
4. Check the `includes` paths in the [Linux SDK manifest](rules/linux/README.md). The importer rejects header trees containing `BUILD` or `BUILD.bazel` at any depth. Point each affected entry at a dedicated header tree without these files.

When moving from an older commit, also check the following:

- If you build `clang_tidy_plugin` or use the default `clang_tidy` or `clang_tidy_test` host, [declare `local_llvm_sdk`](rules/llvm/README.md#linux-and-macos-plugins) in the module containing those targets. Earlier versions supplied that repository implicitly. Remove the declaration when rolling back to a pin without `repositories.bzl`.
- Rebuild [custom clang-tidy checks](rules/llvm/README.md) in release mode. Clang and MSVC now treat checker warnings as errors. Check for name collisions before marking [third-party headers](rules/llvm/README.md#third-party-headers) as system headers: this can change Clang's lookup order for other targets that use the same library.
- Linux plugins replace `--cxxopt=--warning-suppression-mappings=...` and opt out of Bazel's split ThinLTO. If you remap libstdc++ paths, check for `-Wpass-failed` at call sites. Windows hosts disable `compiler_param_file` for compilation only. Application builds keep their settings.
- For Nix formatting, replace `"nixfmt"` with `"alejandra"` in `formatters` and any `tools` override. Put Alejandra on `PATH` if using host tools. Update the BUILD file together with the pin: an unknown formatter prevents the whole package from loading.
- Review `srcs` before running the writer. [Prettier](rules/format/README.md#prettier) selects more file types, including `.clang-format`, `.clang-tidy`, `.clangd` and `.prettierrc`. Exclude symlinks from `srcs`; you can still pass a style file separately as `clang_config`.
- Both C++ formatters default to the [Aobus style](rules/format/README.md#choose-tools-and-styles). To keep LLVM formatting, put `BasedOnStyle: LLVM` in a style file and pass its label as `clang_config` to `format` or `config` to `clang_format`.
- Explicit clang-tidy configurations replace the [built-in profiles](rules/analysis/README.md#build-native-reports). If you pass `config`, remove `options` and any `profile` argument, including `profile = "auto"`. To extend the LLVM defaults, use [shared options](rules/analysis/README.md#share-check-options) instead.
- In `lint`, replace `shellcheck_deps = ["scripts/helper"]` with `shellcheck_srcs = ["scripts/helper"]`. ShellCheck still checks the helper itself.
- In the [Linux SDK manifest](rules/linux/README.md), remove shell quoting and Make escapes. For example, change `"'-Wl,-rpath,$$ORIGIN/my libs'"` to `"-Wl,-rpath,$ORIGIN/my libs"`. Split multiple driver arguments into separate JSON strings.
- Remove any files you do not want Ruff to format from `srcs`. The formatter follows the same explicit selection as the linter, even with `force-exclude = true`.
- Replace direct loads of implementation files with the [public entry points](README.md#public-api).

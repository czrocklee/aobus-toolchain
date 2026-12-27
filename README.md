# aobus-toolchain

`aobus_toolchain` is a [Bazel module](MODULE.bazel) for native C++ projects. Its [rules](rules/) let you import installed Linux packages, select C++26 per target, build custom clang-tidy checks, export compile commands and run formatting, lint and coverage checks. The optional [Nix helper](nix/README.md) separates dependency downloads from sandboxed builds.

The C++ rules bundle the [Aobus formatting style](rules/format/README.md#choose-tools-and-styles) and [strict and relaxed clang-tidy profiles](rules/analysis/README.md#build-native-reports). They do not install or register a compiler, ship a clang-tidy plugin or require a product checkout. Aobus, aobus-tidy and Nest each choose their own dependencies, compiler, tests and release schedule.

## Try the rules

Use Bazel 9.2.0 and upstream `rules_cc` 0.2.27. The [native consumer](#native-consumer-checks) targets Linux x86-64, macOS Intel and ARM64, and Windows x64. Linux x86-64 runs the full suite with JDK 21, GCC 16 and Clang 23 from the [development shell](shell.nix). Ordinary applications need neither LLVM development headers nor clang-tidy. Adding this module does not register a compiler or enable an LLVM SDK.

Pin a commit from `main` whose [CI run](https://github.com/czrocklee/aobus-toolchain/actions/workflows/ci.yml) passed. This project does not publish versioned releases or tags. Bazel needs Git on `PATH` and a trusted CA bundle to fetch the public repository over HTTPS.

In the consumer's **root** `MODULE.bazel`, replace the placeholder with the [selected commit SHA](RELEASING.md#choose-a-commit). Keep an existing `rules_cc` declaration if present.

```starlark
bazel_dep(name = "rules_cc", version = "0.2.27")
bazel_dep(name = "aobus_toolchain")

git_override(
    module_name = "aobus_toolchain",
    remote = "https://github.com/czrocklee/aobus-toolchain.git",
    commit = "<full 40-character commit SHA>",
)
```

For local development, replace `git_override` with `local_path_override` pointing at the checkout root, **not** `rules/`. Restore the Git pin before sharing the change.

```starlark
local_path_override(
    module_name = "aobus_toolchain",
    path = "/absolute/path/to/aobus-toolchain",
)
```

In your `BUILD.bazel`, set the language mode only on the targets that need it:

```starlark
load("@aobus_toolchain//rules/cxx:defs.bzl", "cxx_mode")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")

cxx_mode(
    cc_binary,
    name = "app",
    srcs = ["main.cpp"],
    standard = 26,
)
```

`bazel build //:app` uses the consumer's configured compiler. `cxx_mode` accepts `cc_binary`, `cc_library` or `cc_test` and `standard = 20` or `26`. The supported `rules_cc` compiler IDs are `gcc`, `clang` and `msvc-cl`. GCC and Clang get `-std=c++20` or `-std=c++26`. MSVC gets `/std:c++20` or **`/std:c++latest`**, not a guarantee of C++26 conformance. The macro disables the default MSVC C++17 flag for that target and enables `/permissive-`, `/Zc:__cplusplus` and `/Zc:preprocessor`. Pass other rule attributes normally, without adding another standard flag.

For installed Linux libraries, see the [SDK example](test/linux/BUILD.bazel). Opt into [Linux build profiles](rules/linux/profiles.md) for compiler version checks, debug information, sanitizers and LTO.

## Public API

Use these entry points from `@aobus_toolchain`. Labels starting with `//` below are relative to that repository. For optional list and dictionary arguments to these macros, `None` is equivalent to omitting the argument.

- **Native C++:** load `cxx_mode` from `//rules/cxx:defs.bzl`. It selects by compiler, not host OS. It does not register a toolchain or change dependency flags.
- **Linux C++:** `CXX26` from `//rules/linux:cxx.bzl` remains a list for `cxxopts = CXX26`. Load `linux_profile` and `profiled` from `//rules/linux:profiles.bzl`. In `MODULE.bazel`, declare `linux_sdk` with `use_repo_rule("@aobus_toolchain//rules/linux:sdk.bzl", "linux_sdk")`. Each package in the [SDK manifest](rules/linux/README.md) provides a public `@<sdk>//:<package>` target.
- **LLVM and analysis:** enable the [plugin SDK](rules/llvm/README.md#linux-and-macos-plugins) or [Windows host SDK](rules/llvm/README.md#windows-x64-static-host) with `use_repo_rule` in your `MODULE.bazel`. Load `clang_tidy_plugin` or `clang_tidy_host` from `//rules/llvm:defs.bzl` and [`compile_commands`, `clang_tidy`, `clang_tidy_options` and `clang_tidy_test`](rules/analysis/README.md) from `//rules/analysis:defs.bzl`. Load `DEFAULT_CHECK_OPTIONS` from the same file to extend a baseline value. `compile_commands`, [shared options](rules/analysis/README.md#share-check-options) and an explicit standalone `host` need no SDK. For projects that also build with GCC, [keep the Clang test out of recursive builds](rules/analysis/README.md#run-as-a-test).
- **Testing clang-tidy checks:** use [`clang_tidy_driver_test`](rules/analysis/README.md#test-checks-on-standalone-inputs) from `//rules/analysis:fixtures.bzl` to run a Python test with the host, optional plugin and Clang system includes.
- **Source tools:** load `format` and `clang_format` from `//rules/format:defs.bzl` and `lint` from `//rules/lint:defs.bzl`. The [format](rules/format/README.md) and [lint](rules/lint/README.md) guides describe the generated check labels. Override executables with `tools`, not by naming the module's host repositories.
- **Tests and coverage:** load `python_process_test` from `//rules/testing:defs.bzl`. Use the target `@aobus_toolchain//rules/testing:lcov_merger` for [coverage](rules/testing/README.md#c-coverage).

Other files and repositories are implementation details, even when Bazel can load them. This includes helpers used by generated SDK repositories, bundled style files and the Python launcher. The legacy `//rules/format:tools.bzl` alias `local_formatter` remains available for compatibility only. New consumers should use the default `PATH` lookup or pass executable labels in `tools`.

For [offline Nix builds](nix/README.md#use-the-helper), import `nix/offline.nix` from the same pinned revision.

See [upgrades and rollbacks](RELEASING.md#upgrade-or-roll-back-a-consumer) before changing a pin. Consumers still using `aobus_rules` need the [module migration steps](RELEASING.md#migrate-an-older-consumer).

## Native consumer checks

[CI](.github/workflows/ci.yml) copies the [consumer](test/consumer/BUILD.bazel) to a temporary root and uses `local_path_override` to test this checkout, not a published pin. Each job runs a C++20 application and a separate C++26 or latest-draft test that reads a runfile with a space in its name. Both must work with an invalid LLVM or Clang SDK path. The [driver](test/native.py) runs clang-tidy directly: the strict profile must accept clean input and reject a magic number. A [consumer-defined check](test/consumer/Probe.cpp) must then emit exactly one diagnostic reporting matching LLVM, Clang and host versions. A second check [renames two API calls](rules/llvm/README.md#example-rename-calls-with-a-fix-it) without touching a same-named function in another namespace. CI rechecks, builds and runs the edited copy.

- **Linux x86-64:** run `nix-shell --pure --run 'python3 -B test/native.py'`. The full [checkout checks](#check-this-checkout) and archive, upgrade, coverage and offline tests run separately.
- **macOS 15, Intel and ARM64:** the job selects Clang 23.1.7 and the Xcode SDK. As on Linux, it builds a [plugin](rules/llvm/README.md) and loads it into the matching host.
- **Windows x64:** the job selects MSVC and manifest-only runfiles. It runs the strict profile with the official clang-tidy 23.1.3 executable, then builds a [static host](rules/llvm/README.md#windows-x64-static-host) with the same consumer check used on Linux and macOS.

To repeat a macOS or Windows job, run `python3 script/native-tools.py TARGET DIR` and then `python3 -B test/native.py DIR` from the checkout. Use `python` on Windows. Choose `macos-x86_64`, `macos-arm64` or `windows-x86_64` and an empty directory outside the checkout without spaces. The [installer](script/native-tools.py) checks the architecture and archive hashes. Install Xcode on macOS, or Visual Studio 2026 with C++ tools and ATL on Windows. Put `cmake` on `PATH` before running the Windows installer. The native jobs do not extend Linux-only SDK imports, build profiles, Bazel analysis actions or coverage to other platforms.

## Check this checkout

From a Git checkout on Linux, run `nix-shell --pure --run 'bazel test //:verify'` for the same source checks as CI. The [root targets](BUILD.bazel) use this module's own rules. Inside `nix-shell --pure`, run:

```sh
bazel run //:format        # Apply formatting.
bazel test //:format_check # Check formatting without writing.
bazel test //:lint         # Run source linters and native clang-tidy.
bazel test //:verify       # Run both suites and the Git coverage audit.
```

Use `//:verify` explicitly: `bazel test //...` skips the manual clang-tidy and Git checks. To run one tool, use a label such as `//:format_check_shfmt`, `//:lint_sources_statix` or `//:lint_cpp`. Actionlint runs ShellCheck on inline workflow scripts. The [Markdown policy](.markdownlint.json) leaves line wrapping to Prettier.

The [checkout configuration](.bazelrc) selects Clang and the fixture SDKs. `//:lint_cpp` reuses the consumers' compile actions and checks each header separately. It adds the core and C++ Clang Analyzer checks to the automatic profile. The forced include and formatting sample have no compile actions, so `//:standalone` supplies a C++20 context. The LLVM ABI template is checked by clang-format and compiled after expansion with the plugin.

Add new files to `CHECKOUT_FILES` in their package's `BUILD.bazel`, or to `//:fixtures` for the [two ignored consumers](.bazelignore). For a new Bazel package, add its `//<package>:sources` target to the root `//:sources` filegroup. Use literal paths, not wildcards: Bazel globs can include Git-ignored scratch files in formatting writeback. For C++ files, ensure `//:lint_cpp` reaches the owning target and maps each header to its source.

Only `//:source_coverage` always runs locally. It compares the configured tool manifests and clang-tidy actions with tracked files still present in the working tree and non-ignored untracked files. It also checks that the editor's `.clang-format` symlink points to the bundled style. The other tests cache independently. After a permission-only change, run `bazel test --nocache_test_results //:verify`: Bazel can reuse a cached result even when an executable bit changes. For a file that deliberately needs no source tool, review the [coverage exemptions](script/check-sources.py).

To build the module including the manual coverage target and run the [archive checks](RELEASING.md#what-the-archive-checks-cover) on Linux x86-64:

```sh
nix-shell --pure --run 'bazel query "deps(//...)" >/dev/null && bazel build //... //rules/testing:lcov_merger'
nix-shell --pure test/llvm.nix --run './script/check-archive.sh --require-dual-llvm'
```

This tests the same archive with GCC and Clang, checks that a C++20 application can build without the plugin SDK, replays exported commands and checks incremental builds and native clang-tidy reports. The [format consumer](test/format/BUILD.bazel) checks tool selection, style overrides, writeback and independent caching. Run it alone with `nix-shell --pure --run 'python3 -B test/format.py'`. The [lint consumer](test/lint/BUILD.bazel) checks diagnostics, source selection and cache invalidation across the [supported linters](rules/lint/README.md). Run it with `nix-shell --pure --run 'python3 -B test/lint.py'`.

The [CI shell](test/llvm.nix) adds a second LLVM SDK without changing the selected compiler. The [analysis test](test/analysis.py) rejects mixed tools and headers, then switches from LLVM 23.1.3 to 23.1.6 and back in one Bazel output base. Look for `Passed: LLVM` and `Passed: restore LLVM`. For a single-SDK development run, use `nix-shell --pure --run './script/check-archive.sh'`.

The [native test fixture](test/suite/BUILD.bazel) produces Catch2 and process-test XML and combined C++ LCOV reports under `dist/coverage/`. These reports measure the fixture, not the Starlark rules or a consumer project. Success ends with `Verified` and the archive digest. A fresh machine needs access to Nixpkgs, the Bazel registry and dependency archives. Run the [offline fixture](nix/README.md#run-the-fixture) separately to test the Nix sandbox.

See [PLAN.md](PLAN.md) for the migration gates and unsupported platforms.

## License

[MIT](LICENSE). The rules archive includes the same `LICENSE` at its root.

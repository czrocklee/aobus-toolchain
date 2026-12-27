# aobus-toolchain

`aobus_toolchain` is a [Bazel module](MODULE.bazel) for native C++ projects. Its [rules](rules/) let you import installed Linux packages, select C++26 per target, build clang-tidy plugins, export compile commands and run formatting, lint and coverage checks. The optional [Nix helper](nix/README.md) separates dependency downloads from sandboxed builds.

The C++ rules bundle the [Aobus formatting style](rules/format/README.md#choose-tools-and-styles) and [strict and relaxed clang-tidy profiles](rules/analysis/README.md#build-native-reports). They do not install or register a compiler, ship a clang-tidy plugin or require a product checkout. Aobus, aobus-tidy and Nest each choose their own dependencies, compiler, tests and release schedule.

## Try the rules

The tested platform is Linux x86-64 with Bazel 9.2.0, JDK 21 and upstream `rules_cc` 0.2.27. The [development shell](shell.nix) pins GCC 16 and Clang 23. Ordinary applications need neither LLVM development headers nor clang-tidy.

For local development, point the application's root `MODULE.bazel` at this checkout, **not** its `rules/` subdirectory. No packaging step is required. Keep an existing `rules_cc` declaration if present.

```starlark
bazel_dep(name = "rules_cc", version = "0.2.27")
bazel_dep(name = "aobus_toolchain")

local_path_override(
    module_name = "aobus_toolchain",
    path = "/absolute/path/to/aobus-toolchain",
)
```

To pin a commit without a local checkout, replace **only the override** with the following. Bazel needs Git to fetch the repository.

```starlark
git_override(
    module_name = "aobus_toolchain",
    remote = "<repository URL>",
    commit = "<full Git commit ID>",
)
```

For a [published release](RELEASING.md), Bazel can instead download the small rules archive and verify its SHA-256 without Git. Use one override at a time, in the root module only.

```starlark
archive_override(
    module_name = "aobus_toolchain",
    urls = ["<release URL>/aobus-rules.tar.gz"],
    sha256 = "<64 lowercase hexadecimal digits>",
)
```

In your `BUILD.bazel`, set the language mode only on the targets that need it:

```starlark
load("@aobus_toolchain//rules/linux:cxx.bzl", "CXX26")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")

cc_binary(
    name = "app",
    srcs = ["main.cpp"],
    cxxopts = CXX26,
)
```

`bazel build //:app` uses the consumer's compiler. `CXX26` sets the standard for C++ sources only. It does not choose warnings, optimization, exception handling or RTTI. See the [SDK example](test/linux/BUILD.bazel) for transitive headers and libraries. Opt into [Linux build profiles](rules/linux/profiles.md) for compiler version checks, debug information, sanitizers and LTO.

## Public API

Use these entry points from `@aobus_toolchain`. Labels starting with `//` below are relative to that repository. For optional list and dictionary arguments to these macros, `None` is equivalent to omitting the argument.

- **Linux C++:** load `CXX26` from `//rules/linux:cxx.bzl`. Load `linux_profile` and `profiled` from `//rules/linux:profiles.bzl`. In `MODULE.bazel`, declare `linux_sdk` with `use_repo_rule("@aobus_toolchain//rules/linux:sdk.bzl", "linux_sdk")`. Each package in the [SDK manifest](rules/linux/README.md) provides a public `@<sdk>//:<package>` target.
- **LLVM and analysis:** load [`clang_tidy_plugin`](rules/llvm/README.md) from `//rules/llvm:defs.bzl` and [`compile_commands`, `clang_tidy` and `clang_tidy_test`](rules/analysis/README.md) from `//rules/analysis:defs.bzl`. For projects that also build with GCC, [keep the Clang test out of recursive builds](rules/analysis/README.md#run-as-a-test).
- **Source tools:** load `format` and `clang_format` from `//rules/format:defs.bzl` and `lint` from `//rules/lint:defs.bzl`. The [format](rules/format/README.md) and [lint](rules/lint/README.md) guides describe the generated check labels. Override executables with `tools`, not by naming the module's host repositories.
- **Tests and coverage:** load `python_process_test` from `//rules/testing:defs.bzl`. Use the target `@aobus_toolchain//rules/testing:lcov_merger` for [coverage](rules/testing/README.md#c-coverage).

Other files and repositories are implementation details, even when Bazel can load them. This includes helpers used by generated SDK repositories, bundled style files and the Python launcher. The pre-release `//rules/format:tools.bzl` alias `local_formatter` remains available for compatibility only. New consumers should use the default `PATH` lookup or pass executable labels in `tools`.

The [Nix helper](nix/README.md) is separate from the Bazel archive. Import `nix/offline.nix` from a pinned checkout for its `vendor` and `buildPhase` outputs.

If you already use a development snapshot, check the [pre-release migration notes](RELEASING.md#upgrade-from-a-pre-release-snapshot) before changing the pin.

## Check this checkout

The root module exports rules for other projects. `bazel build //...` alone skips the manual coverage target and does not run the independent consumers in `test/`. To check both the root module and its consumers on Linux x86-64, run from the repository root:

```sh
nix-shell --pure --run 'bazel --ignore_all_rc_files --batch build --lockfile_mode=error //... //rules/testing:lcov_merger'
nix-shell --pure test/llvm.nix --run './script/lint.sh && ./script/check-archive.sh --require-dual-llvm'
```

This tests the same archive with GCC and Clang, checks that a C++20 application can build without the plugin SDK, replays exported commands and checks incremental builds and native clang-tidy reports. The [format consumer](test/format/BUILD.bazel) checks tool selection, style overrides, writeback and independent caching. Run it alone with `nix-shell --pure --run 'python3 -B test/format.py'`. The [lint consumer](test/lint/BUILD.bazel) checks diagnostics, source selection and cache invalidation across the [supported linters](rules/lint/README.md). Run it with `nix-shell --pure --run 'python3 -B test/lint.py'`.

For this checkout's C++ fixtures, run `nix-shell --pure --run './script/format.sh --check'` to check formatting or omit `--check` to apply it. The root `.clang-format` points to the same file shipped with the rules.

The [CI shell](test/llvm.nix) adds a second LLVM SDK without changing the selected compiler. The [analysis test](test/analysis.py) rejects mixed tools and headers, then switches from LLVM 23.1.3 to 23.1.6 and back in one Bazel output base. Look for `Passed: LLVM` and `Passed: restore LLVM`. For a single-SDK development run, use `nix-shell --pure --run './script/check-archive.sh'`.

The [native test fixture](test/suite/BUILD.bazel) produces Catch2 and process-test XML and combined C++ LCOV reports under `dist/coverage/`. These reports measure the fixture, not the Starlark rules or a consumer project. Success ends with `Verified` and the archive digest. A fresh machine needs access to Nixpkgs, the Bazel registry and dependency archives. Run the [offline fixture](nix/README.md#run-the-fixture) separately to test the Nix sandbox.

See [PLAN.md](PLAN.md) for the migration gates and unsupported platforms.

## License

[MIT](LICENSE). The rules archive includes the same `LICENSE` at its root.

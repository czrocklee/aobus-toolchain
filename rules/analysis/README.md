# Export compile commands and run clang-tidy

Use the [rules module](../../README.md#try-the-rules) with Linux `rules_cc` targets. Pick a GCC or Clang configuration for the raw compilation database. Use **Clang** for native clang-tidy or a database intended for Clang tools. A GCC build may enforce GCC-specific compiler checks that Clang cannot satisfy.

`compile_commands` and `clang_tidy` are `manual`. Use [clang_tidy_test](#run-as-a-test) for a test suite. They follow `deps` and `implementation_deps` in the main repository, not external libraries or execution tools. They read configured `CppCompile` actions, including generated sources, rather than guessing flags from BUILD attributes.

All three select only C++ translation units (`.cc`, `.cpp`, `.cxx`, `.c++`, `.C`). In a mixed target, `.c` files are absent from both the database and the reports. If no C++ action matches across the selected roots, analysis fails.

Overlapping roots do not duplicate entries. For `foo.o` and `foo.pic.o` from the same source, the PIC action wins. Compiling one source in two targets with different object paths still produces two entries. Select narrower roots if an editor needs a single configuration.

## Export for an editor

In a package with an `:app` target:

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "compile_commands")

compile_commands(
    name = "commands",
    targets = [":app"],
    clang_tools = True,
)
```

Run from the workspace root with Python 3 on `PATH`. Pass the same compiler, SDK, mode and profile settings as the build. Publish the file only after a successful export:

```sh
bazel run -c opt --repo_env=CC="$(command -v clang)" --repo_env=PATH \
  --action_env=PATH //:commands > compile_commands.json.tmp &&
  mv compile_commands.json.tmp compile_commands.json
```

The launcher writes a JSON array to stdout. Each entry contains `arguments`, `file`, `output` and the absolute Bazel execution root as `directory`. Authored paths point into the workspace; generated files stay under the execution root. Bazel prepares generated headers, virtual include trees and other compile inputs without linking the application. Do not execute entries verbatim: redirect all outputs to scratch files to avoid writing into Bazel's output tree. In addition to `-o` and `-MF`, Bazel ThinLTO passes an index path via `-Xclang -fthin-link-bitcode=…`. The database's `output` is the primary `-o` object, not the index.

Omit `clang_tools` for unmodified compiler flags. `clang_tools = True` and native reports add search paths for one C++ standard library per compile. The last `-stdlib=` or `--stdlib=` driver option selects the library. For the platform default, the rules use the first C++ library found by the `rules_cc` compiler probe, not the union of its default and libc++ probes. If the pinned Nix wrapper exposes only libstdc++ headers, the analysis uses those even with `-stdlib=libc++`, matching the wrapper's actual header search.

Clang tools parse flags without running the Nix compiler wrapper. The rules put Nix glibc headers after Clang's builtin headers. The pinned Nix wrapper still supplies both libstdc++ and glibc paths with `-nostdlibinc`. Use `-nostdinc++` to exclude C++ standard headers or `-nostdinc` to exclude all standard headers. This mode and native reports use the joined spelling for forwarded arguments that Clang tools would otherwise strip, for example `-Xclang=-o` instead of `-Xclang -o`. The exporter does not snapshot the shell environment. Unexpanded `@response` arguments are rejected rather than silently dropped.

The database is local to this output base. Regenerate it after compiler, profile or graph changes. For external batch analysis, reserve the output base until replay finishes: another Bazel invocation can replace SDK symlinks even on a cache hit. Use native actions for CI.

## Build native reports

For the default `@local_llvm_sdk//:clang-tidy` host, [enable the Linux LLVM 23 SDK](../llvm/README.md#linux-and-macos-plugins) in your `MODULE.bazel`. To use only built-in checks without that SDK, set `host` to a standalone clang-tidy file or an executable target. Both configuration verification and analysis receive the target's runfiles.

By default, clang-tidy 23 uses the toolchain's LLVM checks and treats warnings as errors. No plugin or configuration file in your checkout is required.

The built-in `strict` and `relaxed` profiles check included project headers, including generated headers. They suppress lint diagnostics from external Bazel repositories, even when a local `cc_library` forwards those headers with `include_prefix`. Compiler errors still fail the build.

- Clang treats headers found through `-isystem` as system headers, even in your project. You can [check those headers independently](#check-headers-independently).
- When project and external headers share an include tree, the profiles filter diagnostics without rewriting paths. Clang resolves `#include` and `__has_include` as usual, and `__FILE__` retains the virtual include prefix.

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy")

clang_tidy(
    name = "lint",
    targets = [":app"],
)
```

`profile = "auto"` (the default) chooses by workspace-relative path for each source and each separately checked header, even when the owner or dependency uses a different profile:

- `strict` uses the [baseline](options.bzl), including naming, correctness, modernization, portability and performance checks.
- `relaxed` keeps that baseline but [disables selected checks](defs.bzl) for tests, including magic numbers, identifier length, cognitive complexity and both names of the C-style array check. It applies to `test/` and `testing/` at the root or directly under `core/<component>/`, `app/<component>/` or `frontend/<component>/`.

All other paths are strict, including explicitly selected `test/lint/fixture/` cases and paths such as `core/audio/src/test/`. No selected files are skipped. Set `profile = "strict"` or `profile = "relaxed"` to force one policy across the entire selection.

### Share check options

The default target is `@aobus_toolchain//rules/analysis:options`. Use `clang_tidy_options` to extend the LLVM baseline without losing per-file profiles or external header filtering. Pass the target via `options`, not `config`, to `clang_tidy` or `clang_tidy_test`:

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "DEFAULT_CHECK_OPTIONS", "clang_tidy_options", "clang_tidy_test")

METHODS = "readability-identifier-naming.MethodIgnoredRegexp"

clang_tidy_options(
    name = "project_options",
    checks = ["clang-analyzer-core.*"],
    check_options = {
        METHODS: DEFAULT_CHECK_OPTIONS[METHODS] + "|^OnPaint$",
        "readability-function-cognitive-complexity.Threshold": "25",
        "readability-magic-numbers.IgnoredIntegerValues": None,
    },
)

clang_tidy_test(
    name = "lint",
    options = ":project_options",
    targets = [":app"],
)
```

`check_options` replaces individual strings. To extend a value, read it from `DEFAULT_CHECK_OPTIONS`, as above to allow `OnPaint` alongside the baseline method names. `None` removes an inherited key so LLVM uses its own default. An empty string sets the value explicitly.

Use `warnings_as_errors = ""` to report warnings without failing the build, or pass a comma-separated list of globs to promote only selected checks. `bazel build //:project_options` writes `bazel-bin/project_options.json` without an LLVM SDK. This file contains the strict selection, before per-file adjustments.

Check globs apply in order: the LLVM baseline, `checks` from `options`, the relaxed exclusions where applicable, then `extra_checks` on the analysis target. For example, `extra_checks = ["readability-magic-numbers"]` re-enables that check even for tests. Loading `plugin` builds it in the execution configuration but does not select its checks. Enable them through `options` or `extra_checks`, and supply any project-specific paths yourself.

### Replace the baseline

For a self-contained configuration file, pass `config = ":checks.yaml"` instead of `options` and `profile`. Even `profile = "auto"` is incompatible with `config`. The file controls header filtering and warning promotion; `extra_checks` still applies last. For example, this configuration reports null pointer conversions without promoting them to errors:

```yaml
Checks: "-*,modernize-use-nullptr"
```

### Inspect reports

Build the reports, then list the current target's outputs with the same configuration. Scanning `bazel-bin` can pick up old logs after sources are renamed or removed.

```sh
lint() {
  bazel "$@" --repo_env=CC="$(command -v clang)" --repo_env=PATH \
    --repo_env=CLANG_INCLUDE_DIR --action_env=PATH //:lint
}
lint build && lint cquery --output=files
```

Bazel verifies each configuration used by the target once with the selected host and plugin before running one analysis per selected compile. Each action writes a diagnostic log, which can be empty. A nonzero exit prints the diagnostics and fails the build. The rule does not build the application. It declares the host, plugin, configuration, compiler inputs and full declared header closure, including private dependencies. An unread header can invalidate a report without invalidating the object. Use immutable compiler and system SDK installations; the rule does not package system libraries for remote execution.

### Check headers independently

`clang_tidy` and `clang_tidy_test` can analyze a local header as the main file with `-x c++-header`. Choose one mapping per header:

- `sibling_headers = ["//src:lint_headers"]` accepts files or nonempty filegroups. Each header needs an extension and a source with the same directory and stem, such as `src/parser.h` and `src/parser.cc`.
- `headers = {"api.h": "src/api.cpp"}` maps a single header label to its owner's workspace-relative source path. Use this for exceptions such as a separate public include tree.

Each header must match exactly one selected compile. Narrow `targets` if, for example, two configurations compile the same source. If a transition changes the owner's configuration, declare generated headers in the owner's inputs so the rule can select the matching output. Choose a configuration without precompiled headers or forced declarations that would mask missing includes.

## Run as a test

Use `clang_tidy_test` **instead of** `clang_tidy` for a target that should participate in `bazel test`. It accepts the same profiles, configuration and inputs, plus common Bazel test attributes. By default, both `bazel build //...` and `bazel test //...` build the reports. This requires a Clang configuration and, with the default host, the LLVM 23 SDK.

If you also build with GCC or without the SDK, add `tags = ["manual"]` to the test and to any suite that explicitly includes it. Run the test or suite by label in the Clang configuration:

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy_test")

clang_tidy_test(
    name = "lint_cpp",
    targets = [":app"],
    tags = ["manual"],
)
```

```sh
bazel test --repo_env=CC="$(command -v clang)" --repo_env=PATH \
  --repo_env=CLANG_INCLUDE_DIR --action_env=PATH --test_output=all //:lint_cpp
```

`bazel build //:lint_cpp` produces the native reports. `bazel test //:lint_cpp` uses those same actions, then a Python 3 launcher copies their diagnostics into `test.log`. Nonfatal warnings are visible with `--test_output=all`. Invalid configuration and diagnostics promoted to errors fail the **build** before the launcher runs, so there may be no test XML. `--nocache_test_results` reruns the launcher, not up-to-date analysis actions.

If you set `shard_count`, the launcher distributes reports across the shards. Each report appears in one shard's `test.log`. Sharding does not split or repeat the native analysis actions.

The [consumer test](../../test/analysis.py) replays both compiler databases, checks a real plugin diagnostic in a [combined lint suite](../lint/README.md#combine-with-c-checks) and compares executed compiles and reports across source, header, SDK, profile, plugin and configuration changes.

## Test checks on standalone inputs

`clang_tidy_driver_test` runs your [Python script](../testing/README.md#python-process-tests) with a host, optional plugin and Clang system include paths. It needs no application target. Your script chooses the checks, language mode and expected diagnostics.

```starlark
load("@aobus_toolchain//rules/analysis:fixtures.bzl", "clang_tidy_driver_test")

clang_tidy_driver_test(
    name = "probe",
    script = "verify.py",
    plugin = ":Checks",
    args = ["$(rootpath probe.cpp)", "$(CLANG_TIDY_SYSTEM_FLAGS)"],
    data = ["probe.cpp"],
    tags = ["manual"],
)
```

In `verify.py`, unpack `host, plugin, source, *flags = sys.argv[1:]`. Pass `"--load=" + plugin` to `host` unless `plugin` is `-` (no plugin). Put `*flags` after `--`, as in the [driver test](../../test/analysis.py). On Linux, run:

```sh
bazel test --repo_env=CC="$(command -v clang)" --repo_env=PATH \
  --repo_env=CLANG_INCLUDE_DIR --action_env=PATH --test_env=PATH //dev:probe
```

The default `host` comes from your [LLVM SDK](../llvm/README.md#linux-and-macos-plugins). Bazel builds the host and plugin in the execution configuration so application sanitizer and ABI flags do not affect them. Declare all other runtime inputs in `data`. Use `$(CLANG_TIDY_INCLUDES)` for the same directories without `-isystem`.

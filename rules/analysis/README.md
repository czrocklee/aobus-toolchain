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

Use a self-contained clang-tidy configuration. Check selection and failure policy belong to the consumer. For example, put these lines in `checks.yaml` to make a finding fail the build:

```yaml
Checks: "-*,modernize-use-nullptr"
WarningsAsErrors: "*"
```

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy")

clang_tidy(
    name = "lint",
    targets = [":app"],
    config = "checks.yaml",
)
```

The default host uses the [Linux LLVM 23 SDK](../llvm/README.md#sdk-requirements). To use only built-in checks without importing that SDK, set `host` to a standalone clang-tidy file or an executable target. Both configuration verification and analysis receive the target's runfiles. To add custom checks, set `plugin` to the shared object target and enable its checks in the configuration. The plugin builds in the execution configuration.

Build the reports, then list the current target's outputs with the same configuration. Scanning `bazel-bin` can pick up old logs after sources are renamed or removed.

```sh
lint() {
  bazel "$@" --repo_env=CC="$(command -v clang)" --repo_env=PATH \
    --repo_env=CLANG_INCLUDE_DIR --action_env=PATH //:lint
}
lint build && lint cquery --output=files
```

Bazel verifies the configuration with the selected host and plugin before running one analysis per selected compile. Each action writes a diagnostic log, which can be empty. A nonzero exit prints the diagnostics and fails the build. The rule does not build the application. It declares the host, plugin, configuration, compiler inputs and full declared header closure, including private dependencies. An unread header can invalidate a report without invalidating the object. Use immutable compiler and system SDK installations; the rule does not package system libraries for remote execution.

For an independent header check, add `headers = {"api.h": "src/api.cpp"}`. The key is a label for a single local header; the value is its owner's workspace-relative source path. The owner must match exactly one selected compile. The header runs as `c++-header` with that compile's flags and inputs. If a transition changes the owner's configuration, declare generated headers in the owner's inputs so the rule can select the matching output. Choose a configuration without precompiled headers or forced declarations that would mask missing includes.

## Run as a test

Use `clang_tidy_test` **instead of** `clang_tidy` for a target that should participate in `bazel test`. It takes the same `targets`, `config`, `plugin`, `host` and `headers` attributes, plus common Bazel test attributes. By default, both `bazel build //...` and `bazel test //...` build the reports. This requires a Clang configuration and, with the default host, the LLVM 23 SDK.

If you also build with GCC or without the SDK, add `tags = ["manual"]` to the test and to any suite that explicitly includes it. Run the test or suite by label in the Clang configuration:

```starlark
load("@aobus_toolchain//rules/analysis:defs.bzl", "clang_tidy_test")

clang_tidy_test(
    name = "lint_cpp",
    targets = [":app"],
    config = "checks.yaml",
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

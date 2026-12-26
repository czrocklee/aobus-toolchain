# Build a Linux clang-tidy plugin

Use the [rules module](../../README.md#try-the-rules) with a Linux x86-64 LLVM 23 release SDK, Clang and libstdc++. Put `llvm-config` and `clang-tidy` from the same installation on `PATH`. For a split installation, set `CLANG_INCLUDE_DIR` to the absolute include root containing `clang/`, `clang-c/` and `clang-tidy/`.

If only the project's own development targets use these rules, set `dev_dependency = True` on `bazel_dep(name = "aobus_toolchain", ...)`. Downstream roots ignore development dependencies. Keep public source exports in a package that does not load them. A downstream query of the entire project, including its development packages, may still fail when those dependencies are absent.

In `dev/BUILD.bazel`, pass all implementation sources and exactly one registration unit. The host owns LLVM, Clang and the registry. Use header-only dependencies, not another copy of those libraries.

```starlark
load("@aobus_toolchain//rules/llvm:defs.bzl", "clang_tidy_plugin")

clang_tidy_plugin(
    name = "libChecks.so",
    srcs = ["//:module", "//:sources"],
    deps = ["//:headers"],
)
```

The plugin is a `manual` target. A recursive build skips it. Request it explicitly and check for the expected name in the registry, not just a successful exit:

```sh
bazel build --repo_env=CC="$(command -v clang)" --repo_env=PATH \
  --repo_env=CLANG_INCLUDE_DIR --action_env=PATH //dev:libChecks.so
clang-tidy --load="$PWD/bazel-bin/dev/libChecks.so" --config='{}' \
  --checks='*' --list-checks
```

The [consumer test](../../test/consumer.sh) also runs a [checker](../../test/consumer/Probe.cpp) and expects exactly one matching diagnostic. It queries the rules and builds the application with an invalid include root before explicitly requesting the plugin.

## SDK requirements

The rule checks the host and header versions against `llvm-config`. It accepts simple space-separated compiler options, not shell quoting or paths containing spaces. `--cxxflags` must specify the exception mode and `_GLIBCXX_USE_CXX11_ABI` explicitly. The plugin uses C++26 even if the SDK advertises an older standard. A forced header checks `NDEBUG`, RTTI, exceptions and the libstdc++ ABI in each translation unit. These checks do not prove that arbitrary builds with matching version numbers are binary compatible.

For self-lint, use [native clang-tidy reports](../analysis/README.md#build-native-reports) with the plugin as both the analysis target and the loaded plugin. If replaying exported compiler commands separately, reserve the output base until the replay finishes. Another build can replace SDK symlinks while analysis is reading them, even on a cache hit.

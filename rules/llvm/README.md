# Build custom clang-tidy checks

After [adding the rules module](../../README.md#try-the-rules), declare only the SDKs your module uses: [Linux and macOS](#linux-and-macos-plugins), [Windows](#windows-x64-static-host) or [both](../../test/consumer/MODULE.bazel). These are local SDK imports, not compiler toolchains. You do not need `register_toolchains()`. An ordinary C++ project needs neither declaration, even for `bazel fetch --configure`.

Use the repository names shown below in the module that declares the checker. Bazel ignores SDK declarations marked `dev_dependency = True` when that module is a dependency. Omit the flag for a plugin or host that downstream consumers build. A configure fetch checks each enabled SDK on its supported hosts. Both checker targets are `manual`: recursive builds skip them, but `bazel query 'deps(//...)'` still follows their SDK dependencies and can fail on an unsupported host.

Pass the checker sources and one registration unit directly in `srcs`. Use `deps` for header-only dependencies.

## Example: rename calls with a Fix-It

The [consumer module](../../test/consumer/Probe.cpp) registers `consumer-use-milliseconds` alongside the version probe. Its AST matcher looks for direct calls to `::timing::toMillis` in the main file. The [example application](../../test/consumer/migration.cpp) calls it through a namespace alias and a `using` declaration:

- `wall::toMillis(1)` becomes `wall::toMilliseconds(1)`, preserving the alias.
- `toMillis(2)` becomes `::timing::toMilliseconds(2)` because the `using` declaration imports only the old name.
- `video::toMillis(60)` refers to a different function and stays unchanged.

Run `nix-shell --pure --run 'python3 -B test/native.py'` from this checkout on Linux, or follow the [native consumer instructions](../../README.md#native-consumer-checks) for macOS and Windows. The test runs clang-tidy with `--checks='-*,consumer-use-milliseconds' --fix` on a temporary copy, compares the full result, rechecks it with warnings as errors, then builds and runs the edited application. The checkout is never rewritten.

## Linux and macOS plugins

In `MODULE.bazel`, enable the plugin SDK. This also supplies the default host for [native analysis on Linux](../analysis/README.md#build-native-reports).

```starlark
llvm_sdk = use_repo_rule("@aobus_toolchain//rules/llvm:repositories.bzl", "llvm_sdk")
llvm_sdk(name = "local_llvm_sdk", dev_dependency = True)
```

Use Clang and an LLVM 23 release SDK. Put `llvm-config` and `clang-tidy` from the same installation on `PATH`. For separate Clang headers, set `CLANG_INCLUDE_DIR` to the absolute include root containing `clang/`, `clang-c/` and `clang-tidy/`. This changes only header lookup, not the macOS library directory.

- **Linux x86-64:** use libstdc++.
- **macOS Intel or ARM64:** use libc++ ABI v1. The host must export the clang-tidy registry. The rule links `libclang-cpp.dylib` and `libLLVM.dylib` from `llvm-config --libdir` and resolves clang-tidy symbols at load time. Do not link static clang-tidy archives: a second registry can accept registrations that the host never sees.

If only the project's own development targets use these rules, set `dev_dependency = True` on `bazel_dep(name = "aobus_toolchain", ...)`. Downstream roots ignore development dependencies. Keep public source exports in a package that does not load them. A downstream query of the entire project, including its development packages, may still fail when those dependencies are absent.

In `dev/BUILD.bazel`, declare the plugin without a second copy of LLVM or Clang:

```starlark
load("@aobus_toolchain//rules/llvm:defs.bzl", "clang_tidy_plugin")

clang_tidy_plugin(
    name = "Checks",
    srcs = ["//:module", "//:sources"],
    deps = ["//:headers"],
)
```

Use `//dev:Checks` on both platforms. The C++ toolchain names the output `libChecks.so` on Linux and `libChecks.dylib` on macOS. To specify a filename instead, include the extension in `name`.

On Linux, build the plugin and look for the expected name in the registry, not just a successful exit:

```sh
bazel build --repo_env=CC="$(command -v clang)" --repo_env=PATH \
  --repo_env=CLANG_INCLUDE_DIR --action_env=PATH //dev:Checks
clang-tidy --load="$PWD/bazel-bin/dev/libChecks.so" --config='{}' \
  --checks='*' --list-checks
```

On macOS, the default Apple toolchain can ignore `CC`. To match the [native consumer](../../test/native.py), set `LLVM_ROOT` to the [pinned SDK](../../README.md#native-consumer-checks) directory containing `bin/` and `include/`, then use `rules_cc` discovery with Xcode's sysroot and linker:

```sh
export PATH="$LLVM_ROOT/bin:$PATH" CLANG_INCLUDE_DIR="$LLVM_ROOT/include"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
bazel build --repo_env=BAZEL_NO_APPLE_CPP_TOOLCHAIN=1 \
  --repo_env=BAZEL_USE_LEGACY_MACOS_TOOLCHAIN=1 --repo_env=CC="$LLVM_ROOT/bin/clang" \
  --repo_env=PATH --action_env=PATH --repo_env=CLANG_INCLUDE_DIR \
  --repo_env=SDKROOT --action_env=SDKROOT \
  --repo_env="BAZEL_CXXOPTS=--no-default-config:-stdlib=libc++:-isysroot:$SDKROOT:-idirafter:$SDKROOT" \
  --repo_env="BAZEL_LINKOPTS=--no-default-config:-isysroot:$SDKROOT:--ld-path=$(xcrun --find ld)" \
  --macos_minimum_os=15.0 --host_macos_minimum_os=15.0 //dev:Checks
clang-tidy --load="$PWD/bazel-bin/dev/libChecks.dylib" --config='{}' \
  --checks='*' --list-checks
```

The plugin rule checks the host and header versions against `llvm-config`. It accepts simple space-separated compiler options, not shell quoting or paths containing spaces. `--cxxflags` must specify the exception mode and, on Linux, `_GLIBCXX_USE_CXX11_ABI` explicitly. The plugin uses C++26 even if the SDK advertises an older standard. A forced header checks `NDEBUG`, RTTI, exceptions and the standard library ABI in each translation unit. These checks do not prove that arbitrary builds with matching version numbers are binary compatible.

For self-lint on Linux, use [native clang-tidy reports](../analysis/README.md#build-native-reports) with the plugin as both the analysis target and the loaded plugin. If replaying exported compiler commands separately, reserve the output base until the replay finishes. Another build can replace SDK symlinks while analysis is reading them, even on a cache hit.

## Windows x64 static host

The official Windows `clang-tidy.exe` does not export the symbols a plugin needs. Link your checks and the upstream clang-tidy driver into one executable instead.

In `MODULE.bazel`, omit `dev_dependency = True` from this example if other modules build your host:

```starlark
windows_llvm_sdk = use_repo_rule("@aobus_toolchain//rules/llvm:repositories.bzl", "windows_llvm_sdk")
windows_llvm_sdk(name = "windows_llvm_sdk", dev_dependency = True)
```

In `dev/BUILD.bazel`:

```starlark
load("@aobus_toolchain//rules/llvm:defs.bzl", "clang_tidy_host")

clang_tidy_host(
    name = "checks",
    srcs = ["//:module", "//:sources"],
    deps = ["//:headers"],
)
```

Use MSVC x64 with ATL, the official LLVM 23.1.3 release SDK and static x64 Release `/MT` builds of zlib and zstd. The SDK references those libraries but does not ship them. To reproduce CI, run `python script/native-tools.py windows-x86_64 C:\tools\native` from the toolchain checkout with `cmake` on `PATH` and an empty destination. In PowerShell, from the consumer root:

```powershell
$env:WINDOWS_LLVM_SDK = 'C:\tools\native\llvm'
$env:LLVM_COMPRESSION_LIBS = 'C:\tools\native\compression'
C:\tools\native\bazel.exe build --repo_env=WINDOWS_LLVM_SDK --repo_env=LLVM_COMPRESSION_LIBS //dev:checks
.\bazel-bin\dev\checks.exe --config='{}' --checks='*' --list-checks
```

`WINDOWS_LLVM_SDK` must contain `bin/llvm-config.exe`, `include/` and `lib/`. `LLVM_COMPRESSION_LIBS` must contain `zlib.lib` and `zstd.lib`. The rule fixes two MSVC incompatibilities in private copies of `Diagnostic.h` and `Module.h`, leaving the installed headers unchanged.

Use an extensionless target name and do not supply `main`. The host compiles its sources with `/std:c++latest`, the release static CRT, no RTTI and no exceptions, even in a debug build of the application. These settings do not propagate to compiled dependencies. When analyzing code that needs Clang's builtin headers, pass `-resource-dir=<SDK>/lib/clang/23` after `--` because the executable is outside the SDK.

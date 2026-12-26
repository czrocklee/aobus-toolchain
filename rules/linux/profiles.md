# Linux build profiles

Use a profile when your own `cc_library`, `cc_binary` and `cc_test` targets should share a build mode. The consumer selects and registers the C++ toolchain. The profile reads the resolved `rules_cc` toolchain and checks the actual compiler family and optional major version in each translation unit. It does not select a language standard, SDK, warning policy or linker.

After [adding the module](../../README.md#try-the-rules), declare a setting in the consumer's `BUILD.bazel`:

```starlark
load("@aobus_toolchain//rules/linux:cxx.bzl", "CXX26")
load("@aobus_toolchain//rules/linux:profiles.bzl", "linux_profile", "profiled")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")

linux_profile(
    name = "profile",
    build_setting_default = "default",
    clang = [23],
    gcc = [15, 16],
)

profiled(
    cc_binary,
    name = "app",
    srcs = ["main.cpp"],
    profile = ":profile",
    copts = ["-Wall"],
    cxxopts = CXX26,
)
```

Omit both version lists to allow any GCC or Clang major. Supplying either list turns them into an allowlist: `gcc = [15]` alone rejects Clang. For other packages, grant visibility to the setting and use `profile = "//:profile"`.

Apply `profiled` separately to each source library and its final binary or test. Compilation options do not propagate to dependencies. Library link options do propagate to dependents, so avoid mixing incompatible profiles in one link. Bazel execution tools keep their own configuration. Leave SDK imports and the [clang-tidy plugin](../llvm/README.md) outside this wrapper.

## Select a mode

With the setting at `//:profile`, pass the following arguments to `bazel build` or `bazel test`:

| Arguments                            | Compile options                         | Assertions |
| ------------------------------------ | --------------------------------------- | ---------- |
| `-c fastbuild`                       | `-O0 -g0`                               | On         |
| `-c dbg`                             | `-O0 -g`                                | On         |
| `-c opt`                             | `-O2 -g0`                               | Off        |
| `-c opt --//:profile=relwithdebinfo` | `-O2 -g` with frame pointers            | Off        |
| `-c opt --//:profile=lto`            | Optimized with GCC LTO or Clang ThinLTO | Off        |
| `-c dbg --//:profile=asan`           | `-O1 -g` with AddressSanitizer          | On         |

The other sanitizer values are `ubsan`, `asan-ubsan` and `tsan`. They all retain frame pointers and disable recovery. Keep coverage separate from sanitizer and LTO builds. Use one instrumentation mechanism at a time, not extra global `--features` or `--copt` switches. Later target or per-file options can override profile choices. Link-time stripping and Nix installation fixups can remove debug information.

With Nix wrappers, keep the action environment separate from the development shell. Forwarding the shell's target-specific `NIX_HARDENING_ENABLE_*` with `fortify` injects `-O2` before the profile and `_FORTIFY_SOURCE` after it. In Debug the later `-O0` wins, but glibc warns that fortification requires optimization. Do not forward those shell defaults indiscriminately or silence the warning globally.

## Use a matching archiver

Driver-managed LTO needs a compatible linker plugin and archiver. With the pinned Nix shell and upstream local compiler discovery, for example:

```sh
bazel build -c opt --//:profile=lto --repo_env=PATH --action_env=PATH \
  --repo_env=CC="$(command -v clang)" --repo_env=AR="$(command -v llvm-ar)" //:app
```

Use `gcc` and `gcc-ar` together for GCC. Do not also enable Bazel's `thin_lto` or `full_lto` features. The conflict check uses the consuming target's effective features, including its package defaults and target overrides, even when the profile lives in another package. A successful link with ordinary `ar` may mean Bazel passed object files directly and never read the archive.

Run `nix-shell --pure --run './test/profiles.sh'` in the rules checkout. The [fixture](../../test/profiles/BUILD.bazel) forces a real archive link and checks that the cross-file call disappears only under LTO. It runs binaries, inspects debug sections and sanitizer symbols, and uses the same executable as a build tool. These checks cover the build outputs, not post-install stripping.

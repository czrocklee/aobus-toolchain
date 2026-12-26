# aobus-toolchain

`aobus_toolchain` is a [Bazel module](MODULE.bazel) for native C++ projects.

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

## License

[MIT](LICENSE). The rules archive includes the same `LICENSE` at its root.

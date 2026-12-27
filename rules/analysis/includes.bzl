"""System header search for Clang tools that bypass the compiler wrapper."""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")

visibility("private")

def stdlib_includes(includes, stdlib, nix):
    """Select one standard library from the combined rules_cc probes.

    Args:
        includes: Built-in directories in probe order.
        stdlib: Driver selection or "platform" for the first library found.
        nix: Whether to account for Nix's injected libstdc++ fallback.

    Returns:
        Include directories for the selected library only.
    """
    libraries = {}
    for path in includes:
        if "/include/c++/" not in path:
            continue
        family = "libc++" if path.endswith("/c++/v1") else "libstdc++"
        libraries.setdefault(family, []).append(path)
        if stdlib == "platform":
            stdlib = family

    # The pinned Nix wrapper injects libstdc++ even with -stdlib=libc++.
    if nix and stdlib == "libc++" and "libc++" not in libraries:
        stdlib = "libstdc++"
    return libraries.get(stdlib, [])

def _quote(path):
    return "'" + path.replace("'", "'\\''") + "'"

def _fixture_includes_impl(ctx):
    compiler = find_cc_toolchain(ctx)
    if compiler.compiler != "clang":
        fail("Select a Clang toolchain for clang-tidy fixtures")
    paths = compiler.built_in_include_directories
    cxx = stdlib_includes(paths, "platform", nix = False)
    includes = [p for p in paths if "/include/c++/" not in p and not p.endswith("/resource-root/share")]

    # Nix dependency headers precede the standard library. C++ headers must
    # still come before Clang and libc for their #include_next directives.
    resources = [i for i, p in enumerate(includes) if p.endswith("/resource-root/include")]
    index = resources[0] if resources else 0
    includes = includes[:index] + cxx + includes[index:]
    return [platform_common.TemplateVariableInfo({
        "CLANG_TIDY_INCLUDES": " ".join([_quote(path) for path in includes]),
        "CLANG_TIDY_SYSTEM_FLAGS": " ".join([_quote("-isystem" + path) for path in includes]),
    })]

fixture_includes = rule(
    implementation = _fixture_includes_impl,
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)

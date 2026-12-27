"""Validate LLVM SDKs and import the Linux or macOS plugin SDK."""

visibility("private")

_BUILD = """load(%s, "cc_library")
load(%s, "llvm_abi")

package(default_visibility = ["//visibility:public"])

exports_files(["clang-tidy"])

llvm_abi(
    name = "abi",
    copts = %s,
)

cc_library(
    name = "sdk",
    srcs = %s,
    hdrs = glob(["include/**"]),
    features = ["system_include_paths"],
    includes = ["include"],
    linkopts = %s,
)
"""

def query_tool(ctx, tool, *options):
    result = ctx.execute([tool] + list(options))
    if result.return_code:
        fail("%s %s: %s" % (tool, " ".join(options), result.stderr))
    return result.stdout.strip()

def check_headers(ctx, llvm, clang, version):
    for header, macro in [
        (llvm.get_child("llvm/Config/llvm-config.h"), "LLVM_VERSION_STRING"),
        (clang.get_child("clang/Basic/Version.inc"), "CLANG_VERSION_STRING"),
    ]:
        if '#define %s "%s"' % (macro, version) not in ctx.read(header).splitlines():
            fail("Expected %s to match LLVM %s" % (header, version))

def _tool(ctx, name):
    path = ctx.which(name)
    if not path:
        fail("Missing %s on PATH" % name)

    # A new executable can shadow the selected tool without changing PATH.
    for directory in ctx.getenv("PATH", "").split(":"):
        if not directory.startswith("/"):
            continue
        candidate = ctx.path(directory).get_child(name)
        if candidate == path:
            break
        ctx.watch(candidate)
    ctx.watch(path)
    return path

def _import(ctx):
    macos = ctx.os.name.startswith("mac")
    x86 = ctx.os.arch in ["amd64", "x86_64"]
    if not ((ctx.os.name == "linux" and x86) or (macos and (x86 or ctx.os.arch in ["aarch64", "arm64"]))):
        # A multi-platform consumer can fetch both repositories on either host.
        ctx.file("BUILD.bazel", 'fail("clang_tidy_plugin requires Linux x86-64 or macOS x86-64/ARM64")\n')
        return
    config = _tool(ctx, "llvm-config")
    tidy = _tool(ctx, "clang-tidy")
    version = query_tool(ctx, config, "--version")
    banner = query_tool(ctx, tidy, "--version")
    expected = ["LLVM", "version", version]
    if not version.startswith("23.") or not any([line.strip().split(" ")[-3:] == expected for line in banner.splitlines()]):
        fail("Expected matching LLVM 23 tools, got llvm-config %s and %s" % (version, banner))

    llvm = ctx.path(query_tool(ctx, config, "--includedir"))
    clang = ctx.path(ctx.getenv("CLANG_INCLUDE_DIR", str(llvm)))
    if not clang.get_child("clang-tidy/ClangTidyCheck.h").exists:
        fail("Missing clang-tidy headers; set CLANG_INCLUDE_DIR to the Clang SDK include directory")
    check_headers(ctx, llvm, clang, version)
    for name in ["llvm", "llvm-c", "clang", "clang-c", "clang-tidy"]:
        root = llvm if name.startswith("llvm") else clang
        ctx.symlink(root.get_child(name), "include/" + name)

    rtti = query_tool(ctx, config, "--has-rtti")
    if rtti not in ["YES", "NO"] or query_tool(ctx, config, "--assertion-mode") != "OFF":
        fail("Expected a release LLVM SDK with known RTTI settings")
    copts = ["-DNDEBUG", "-frtti" if rtti == "YES" else "-fno-rtti"]
    for arg in query_tool(ctx, config, "--cxxflags").split(" "):
        if not arg:
            continue
        if arg.startswith("-D") or arg in ["-fexceptions", "-fno-exceptions"]:
            copts.append(arg)
        elif macos and arg == "-stdlib=libc++":
            continue
        elif arg not in ["-I" + str(llvm), "-frtti", "-fno-rtti"] and not arg.startswith("-std="):
            fail("Unsupported llvm-config --cxxflags option: " + arg)
    libraries = []
    linkopts = []
    if macos:
        # Resolve the registry from clang-tidy at load time. Linking static
        # clang-tidy archives would register checks in a second registry.
        copts.append("-stdlib=libc++")
        linkopts = ["-Wl,-undefined,dynamic_lookup"]
        lib = ctx.path(query_tool(ctx, config, "--libdir"))
        for name in ["libclang-cpp.dylib", "libLLVM.dylib"]:
            library = lib.get_child(name)
            if not library.exists:
                fail("Missing macOS LLVM SDK library: %s" % library)
            ctx.symlink(library, "lib/" + name)
            libraries.append("lib/" + name)
    ctx.symlink(tidy, "clang-tidy")
    ctx.file("BUILD.bazel", _BUILD % (
        repr(str(Label("@rules_cc//cc:cc_library.bzl"))),
        repr(str(Label("//rules/llvm:abi.bzl"))),
        repr(copts),
        repr(libraries),
        repr(linkopts),
    ))

llvm_sdk = repository_rule(
    implementation = _import,
    configure = True,
    # A chmod-only change can alter PATH resolution without changing a watched digest.
    local = True,
)

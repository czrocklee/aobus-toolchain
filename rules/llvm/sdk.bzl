"""Import the installed clang-tidy host's headers and ABI for plugin targets."""

visibility("//")

_BUILD = """load("@rules_cc//cc:cc_library.bzl", "cc_library")
load(%s, "llvm_abi")

package(default_visibility = ["//visibility:public"])

exports_files(["clang-tidy"])

llvm_abi(
    name = "abi",
    copts = %s,
)

cc_library(
    name = "headers",
    hdrs = glob(["include/**"]),
    features = ["system_include_paths"],
    includes = ["include"],
)
"""

def _query(ctx, tool, option):
    result = ctx.execute([tool, option])
    if result.return_code:
        fail("%s %s: %s" % (tool, option, result.stderr))
    return result.stdout.strip()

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
    if ctx.os.name != "linux" or ctx.os.arch not in ["amd64", "x86_64"]:
        fail("clang_tidy_plugin requires a Linux x86-64 host")
    config = _tool(ctx, "llvm-config")
    tidy = _tool(ctx, "clang-tidy")
    version = _query(ctx, config, "--version")
    banner = _query(ctx, tidy, "--version")
    expected = ["LLVM", "version", version]
    if not version.startswith("23.") or not any([line.strip().split(" ")[-3:] == expected for line in banner.splitlines()]):
        fail("Expected matching LLVM 23 tools, got llvm-config %s and %s" % (version, banner))

    llvm = ctx.path(_query(ctx, config, "--includedir"))
    clang = ctx.path(ctx.getenv("CLANG_INCLUDE_DIR", str(llvm)))
    if not clang.get_child("clang-tidy/ClangTidyCheck.h").exists:
        fail("Missing clang-tidy headers; set CLANG_INCLUDE_DIR to the Clang SDK include directory")
    for header, macro in [
        (llvm.get_child("llvm/Config/llvm-config.h"), "LLVM_VERSION_STRING"),
        (clang.get_child("clang/Basic/Version.inc"), "CLANG_VERSION_STRING"),
    ]:
        if '#define %s "%s"' % (macro, version) not in ctx.read(header).splitlines():
            fail("Expected %s to match LLVM %s" % (header, version))
    for name in ["llvm", "llvm-c", "clang", "clang-c", "clang-tidy"]:
        root = llvm if name.startswith("llvm") else clang
        ctx.symlink(root.get_child(name), "include/" + name)

    rtti = _query(ctx, config, "--has-rtti")
    if rtti not in ["YES", "NO"] or _query(ctx, config, "--assertion-mode") != "OFF":
        fail("Expected a release LLVM SDK with known RTTI settings")
    copts = ["-DNDEBUG", "-frtti" if rtti == "YES" else "-fno-rtti"]
    for arg in _query(ctx, config, "--cxxflags").split(" "):
        if not arg:
            continue
        if arg.startswith("-D") or arg in ["-fexceptions", "-fno-exceptions"]:
            copts.append(arg)
        elif arg not in ["-I" + str(llvm), "-frtti", "-fno-rtti"] and not arg.startswith("-std="):
            fail("Unsupported llvm-config --cxxflags option: " + arg)
    ctx.symlink(tidy, "clang-tidy")
    ctx.file("BUILD.bazel", _BUILD % (repr(str(Label("//rules/llvm:abi.bzl"))), repr(copts)))

llvm_sdk = repository_rule(
    implementation = _import,
    configure = True,
    # A chmod-only change can alter PATH resolution without changing a watched digest.
    local = True,
)

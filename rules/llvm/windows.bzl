"""Import the official Windows x64 release SDK for a static clang-tidy host."""

load(":sdk.bzl", "check_headers", "query_tool")

visibility("private")

_VERSION = "23.1.3"

# llvm-config knows the LLVM closure, not the Clang libraries used by clangTidyMain.
_CLANG = [
    "clangTidyMain",
    "clangTidyUtils",
    "clangTidy",
    "clangStaticAnalyzerFrontend",
    "clangStaticAnalyzerCheckers",
    "clangStaticAnalyzerCore",
    "clangCrossTU",
    "clangIndex",
    "clangUnifiedSymbolResolution",
    "clangScalableStaticAnalysisCore",
    "clangScalableStaticAnalysisAnalyses",
    "clangScalableStaticAnalysisSourceTransformation",
    "clangTooling",
    "clangToolingCore",
    "clangDependencyScanning",
    "clangToolingRefactoring",
    "clangToolingSyntax",
    "clangToolingInclusions",
    "clangToolingInclusionsStdlib",
    "clangTransformer",
    "clangFormat",
    "clangRewrite",
    "clangFrontend",
    "clangDriver",
    "clangSerialization",
    "clangParse",
    "clangSema",
    "clangAnalysis",
    "clangAnalysisLifetimeSafety",
    "clangAnalysisFlowSensitive",
    "clangAnalysisFlowSensitiveModels",
    "clangASTMatchers",
    "clangDynamicASTMatchers",
    "clangQuery",
    "clangIncludeCleaner",
    "clangAST",
    "clangEdit",
    "clangLex",
    "clangAPINotes",
    "clangBasic",
    "clangOptions",
    "clangSupport",
]

_LLVM = [
    "support",
    "option",
    "frontendopenmp",
    "frontendhlsl",
    "windowsdriver",
    "targetparser",
    "bitreader",
    "bitwriter",
    "profiledata",
    "debuginfopdb",
    "plugins",
]

_BUILD = """load(%s, "cc_library")

cc_library(
    name = "sdk",
    srcs = glob(["lib/*.lib"]),
    hdrs = glob(["include/**"]),
    defines = %s,
    includes = ["include"],
    linkopts = [
        "psapi.lib", "shell32.lib", "ole32.lib", "uuid.lib", "advapi32.lib",
        "ws2_32.lib", "ntdll.lib", "version.lib",
    ],
    visibility = ["//visibility:public"],
)
"""

def _directory(ctx, variable):
    value = ctx.getenv(variable, "").replace("\\", "/")
    if value[1:3] != ":/" or not ctx.path(value).is_dir:
        fail("Set --repo_env=%s to an absolute Windows directory" % variable)
    return ctx.path(value)

def _repair(text, old, new, count = 1):
    if text.count(old) != count:
        fail("Unexpected LLVM %s header: expected %d occurrences of %s" % (_VERSION, count, old))
    return text.replace(old, new)

def _headers(ctx, include):
    # MSVC resolves /FI like a quoted include. Use the SDK's existing search
    # path so external hosts don't pick up headers from the consumer's root.
    ctx.symlink(Label("//rules/llvm:windows_abi.h"), "include/aobus_toolchain/windows_abi.h")

    # Quoted includes must see the same repaired files as angle includes. Link
    # sibling directories, but never write through a junction into the SDK.
    for name in ["llvm", "llvm-c", "clang-c", "clang-tidy"]:
        ctx.symlink(include.get_child(name), "include/" + name)
    clang = include.get_child("clang")
    for child in clang.readdir():
        if child.basename != "Basic":
            ctx.symlink(child, "include/clang/" + child.basename)
    for child in clang.get_child("Basic").readdir():
        path = "include/clang/Basic/" + child.basename
        if child.basename == "Diagnostic.h":
            # MSVC instantiates unique_ptr's deleter before DiagnosticConsumer is complete.
            text = _repair(ctx.read(child), "takeClient() { return std::move(Owner); }", "takeClient();")
            marker = "/// A diagnostic client that ignores all diagnostics."
            text = _repair(text, marker, "inline std::unique_ptr<DiagnosticConsumer> DiagnosticsEngine::takeClient() { return std::move(Owner); }\n\n" + marker)
        elif child.basename == "Module.h":
            text = _repair(ctx.read(child), "SubModuleIndex.insert({Name, SubModules.size()})", "SubModuleIndex.insert({Name, static_cast<unsigned>(SubModules.size())})", 2)
        else:
            ctx.symlink(child, path)
            continue
        ctx.file(path, text, executable = False)

def _import(ctx):
    if not ctx.os.name.startswith("windows") or ctx.os.arch not in ["amd64", "x86_64"]:
        ctx.file("BUILD.bazel", 'fail("clang_tidy_host requires Windows x64 and MSVC")\n')
        return
    root = _directory(ctx, "WINDOWS_LLVM_SDK")
    config = root.get_child("bin/llvm-config.exe")
    ctx.watch(config)
    metadata = query_tool(ctx, config, "--version", "--host-target", "--has-rtti", "--assertion-mode").splitlines()
    flags = query_tool(ctx, config, "--cxxflags").split(" ")
    if metadata != [_VERSION, "x86_64-pc-windows-msvc", "NO", "OFF"] or "/EHs-c-" not in flags or "/GR-" not in flags:
        fail("Expected the official LLVM %s x64 release SDK without exceptions or RTTI, got %s" % (_VERSION, metadata))
    include = root.get_child("include")
    check_headers(ctx, include, include, _VERSION)

    # clangTidyMain references every built-in module's anchor and initializes
    # each backend's target info, MC description and available assembly parser.
    lib = root.get_child("lib")
    targets = [c for c in query_tool(ctx, config, "--components").split(" ") if c.endswith(("info", "desc", "asmparser"))]
    llvm = query_tool(ctx, config, "--link-static", "--libnames", *(_LLVM + targets)).split(" ")
    libraries = [lib.get_child(name + ".lib") for name in _CLANG]
    libraries.extend([child for child in lib.readdir() if child.basename.startswith("clangTidy") and child.basename.endswith("Module.lib")])
    libraries.extend([lib.get_child(name) for name in llvm])

    # --system-libs includes the release builder's zstd path and absent zs.lib
    # and xml2s.lib. Only zlib and zstd are referenced by this archive closure.
    compression = _directory(ctx, "LLVM_COMPRESSION_LIBS")
    libraries.extend([compression.get_child("zlib.lib"), compression.get_child("zstd.lib")])
    for library in libraries:
        if not library.exists or library.is_dir:
            fail("Missing static host library: %s" % library)
        ctx.symlink(library, "lib/" + library.basename)
    _headers(ctx, include)
    ctx.file("BUILD.bazel", _BUILD % (
        repr(str(Label("@rules_cc//cc:cc_library.bzl"))),
        repr([flag[2:] for flag in flags if flag.startswith("-D")]),
    ))

windows_llvm_sdk = repository_rule(
    implementation = _import,
    configure = True,
    local = True,
)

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

def _link_siblings(ctx, include, directory, *replaced):
    for child in include.get_child(directory).readdir():
        if child.basename not in replaced:
            ctx.symlink(child, "include/" + directory + "/" + child.basename)

def _headers(ctx, include):
    # MSVC resolves /FI like a quoted include. Use the SDK's existing search
    # path so external hosts don't pick up headers from the consumer's root.
    ctx.symlink(Label("//rules/llvm:windows_abi.h"), "include/aobus_toolchain/windows_abi.h")

    # Quoted includes must see the same repaired files as angle includes. Link
    # sibling directories, but never write through a junction into the SDK.
    for name in ["llvm-c", "clang-c", "clang-tidy"]:
        ctx.symlink(include.get_child(name), "include/" + name)
    _link_siblings(ctx, include, "llvm", "ADT")
    _link_siblings(ctx, include, "llvm/ADT", "bit.h")
    _link_siblings(ctx, include, "clang", "AST", "Basic")
    _link_siblings(ctx, include, "clang/AST", "RecursiveASTVisitor.h")
    _link_siblings(ctx, include, "clang/Basic", "Diagnostic.h", "Module.h")

    # /external:W0 does not cover the MSVC back end. It reports the fallback
    # inlined into countr_zero after the bit-scan intrinsic as unreachable.
    start = "template <typename T> [[nodiscard]] constexpr int countr_zero_constexpr(T Val) {"
    end = "  return llvm::popcount(static_cast<std::make_unsigned_t<T>>((Val & -Val) - 1));\n}"
    text = ctx.read(include.get_child("llvm/ADT/bit.h")).replace("\r\n", "\n")
    text = _repair(text, start, "#pragma warning(push)\n#pragma warning(disable : 4702)\n" + start)
    text = _repair(text, end, end + "\n#pragma warning(pop)")
    ctx.file("include/llvm/ADT/bit.h", text, executable = False)

    # Discard isSameMethod's fallback when the if constexpr branch returns.
    # Otherwise MSVC reports C4702 for every matching Traverse* signature.
    text = ctx.read(include.get_child("clang/AST/RecursiveASTVisitor.h")).replace("\r\n", "\n")
    compare = "    return FirstMethodPtr == SecondMethodPtr;\n"
    text = _repair(text, compare + "  return false;", compare + "  else\n    return false;")
    ctx.file("include/clang/AST/RecursiveASTVisitor.h", text, executable = False)

    # MSVC instantiates unique_ptr's deleter before DiagnosticConsumer is complete.
    text = _repair(ctx.read(include.get_child("clang/Basic/Diagnostic.h")), "takeClient() { return std::move(Owner); }", "takeClient();")
    marker = "/// A diagnostic client that ignores all diagnostics."
    text = _repair(text, marker, "inline std::unique_ptr<DiagnosticConsumer> DiagnosticsEngine::takeClient() { return std::move(Owner); }\n\n" + marker)
    ctx.file("include/clang/Basic/Diagnostic.h", text, executable = False)

    text = _repair(ctx.read(include.get_child("clang/Basic/Module.h")), "SubModuleIndex.insert({Name, SubModules.size()})", "SubModuleIndex.insert({Name, static_cast<unsigned>(SubModules.size())})", 2)
    ctx.file("include/clang/Basic/Module.h", text, executable = False)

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

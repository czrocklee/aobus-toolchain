"""Opt-in clang-tidy plugins and statically linked checker hosts."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("//rules/cxx:defs.bzl", "cxx_mode")
load("//rules/linux:cxx.bzl", "CXX26")

def clang_tidy_plugin(name, srcs, deps = None, visibility = None):
    """Build a C++26 shared object that uses the host's registry.

    Args:
        name: Target name without the lib prefix or extension, or an explicit plugin filename.
        srcs: Checker sources and the consumer's registration unit.
        deps: Header-only dependencies, not LLVM or Clang libraries.
        visibility: Bazel visibility for the plugin target.
    """

    # SDK labels resolve in the module declaring the checker, not this module.
    abi = "@local_llvm_sdk//:abi"
    cc_binary(
        name = name,
        srcs = srcs,
        additional_compiler_inputs = [abi],
        copts = ["$(LLVM_SDK_COPTS)"],
        cxxopts = CXX26,
        linkshared = True,
        linkstatic = True,
        tags = ["manual"],
        toolchains = [abi],
        visibility = visibility,
        deps = (deps or []) + ["@local_llvm_sdk//:sdk"],
    )

def clang_tidy_host(name, srcs, deps = None, visibility = None):
    """Build a Windows x64 clang-tidy executable with consumer checks.

    Args:
        name: Executable target name, without .exe.
        srcs: Checker and registration sources, not a main function.
        deps: Header-only checker dependencies.
        visibility: Bazel visibility for the executable.
    """
    guard = Label("//rules/llvm:windows_abi.h")
    cxx_mode(
        cc_binary,
        name = name,
        srcs = srcs + [Label("//rules/llvm:ClangTidyMain.cpp")],
        additional_compiler_inputs = [guard],
        cxxopts = [
            "/FI$(execpath %s)" % guard,
            "/bigobj",
            "/utf-8",
            "/EHs-c-",
            "/GR-",
            "/D_HAS_EXCEPTIONS=0",
            "/DCLANG_BUILD_STATIC",
            "/DLLVM_BUILD_STATIC",
            "/DNOMINMAX",
            "/D_WIN32_WINNT=0x0A00",
        ],
        # Upstream bundles /EHsc with the defaults and linkstamp-compile
        # implies them. Keep the SDK's release CRT local to these sources.
        features = [
            "-default_compile_flags",
            "-linkstamp-compile",
            "static_link_msvcrt",
            "opt",
            "-dbg",
            "-fastbuild",
        ],
        linkstatic = True,
        standard = 26,
        tags = ["manual"],
        visibility = visibility,
        deps = (deps or []) + ["@windows_llvm_sdk//:sdk"],
    )

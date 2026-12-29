"""Opt-in clang-tidy plugins and statically linked checker hosts."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("//rules/cxx:defs.bzl", "cxx_mode")
load("//rules/linux:cxx.bzl", "CXX26")
load(":abi.bzl", "external_includes")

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
        # The separate ThinLTO backend receives compile flags but not their
        # inputs. Clang's IR backend also ignores source-level warning mappings.
        features = select({
            "@bazel_tools//src/conditions:linux": ["-thin_lto"],
            "//conditions:default": [],
        }),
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
    sdk = "@windows_llvm_sdk//:sdk"
    includes = name + "_external_includes"
    external_includes(
        name = includes,
        deps = deps or [],
        windows_sdk = sdk,
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    cxx_mode(
        cc_binary,
        name = name,
        srcs = srcs + [Label("//rules/llvm:ClangTidyMain.cpp")],
        cxxopts = [
            "/W4",
            "/WX",
            # external_include_paths would also silence the checker's own
            # headers when a downstream module builds this host.
            "/external:W0",
            "$(CHECKER_EXTERNAL_INCLUDES)",
            "/FIaobus_toolchain/windows_abi.h",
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
            # Bazel 9.2 uses GCC escaping in compile response files. MSVC
            # splits /external:I paths containing spaces at the escaped space.
            "-compiler_param_file",
            "-default_compile_flags",
            "-linkstamp-compile",
            "static_link_msvcrt",
            "opt",
            "-dbg",
            "-fastbuild",
        ],
        linkopts = ["/STACK:10000000"],
        linkstatic = True,
        standard = 26,
        tags = ["manual"],
        toolchains = [":" + includes],
        visibility = visibility,
        deps = (deps or []) + [sdk],
    )

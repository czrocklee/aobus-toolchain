"""Opt-in plugin builds for a Linux clang-tidy host."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("//rules/linux:cxx.bzl", "CXX26")

def clang_tidy_plugin(name, srcs, deps = None, visibility = None):
    """Build a C++26 shared object that uses the host's registry.

    Args:
        name: Shared object filename, including the .so suffix.
        srcs: Checker sources and the consumer's registration unit.
        deps: Header-only dependencies, not LLVM or Clang libraries.
        visibility: Bazel visibility for the plugin target.
    """
    abi = Label("@local_llvm_sdk//:abi")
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
        deps = (deps or []) + [Label("@local_llvm_sdk//:headers")],
    )

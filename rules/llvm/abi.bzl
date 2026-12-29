"""Supply SDK flags to clang-tidy plugins and static hosts."""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

PluginCompileInfo = provider(
    "Compiler-only arguments following the plugin's forced ABI header.",
    fields = ["guard", "flags"],
)

def _quote(flag):
    return "'" + flag.replace("'", "'\\''") + "'"

def _external_includes_impl(ctx):
    paths = [ctx.attr.windows_sdk.label.workspace_root + "/include"]

    # A custom toolchain's INCLUDE can contain project directories too.
    for path in find_cc_toolchain(ctx).built_in_include_directories:
        path = path.replace("\\", "/")
        if "/vc/tools/msvc/" in path.lower() or "/windows kits/" in path.lower():
            paths.append(path)

    # rules_cc emits /I even for dependencies' explicit system paths on MSVC.
    for dep in ctx.attr.deps:
        paths.extend(dep[CcInfo].compilation_context.system_includes.to_list())
    return [platform_common.TemplateVariableInfo({
        "CHECKER_EXTERNAL_INCLUDES": " ".join([_quote("/external:I" + path) for path in depset(paths).to_list()]),
    })]

external_includes = rule(
    implementation = _external_includes_impl,
    attrs = {
        "deps": attr.label_list(providers = [CcInfo]),
        "windows_sdk": attr.label(mandatory = True),
    },
    toolchains = use_cc_toolchain(),
)

def _setting(flags, enabled, disabled):
    if (enabled in flags) == (disabled in flags):
        fail("Expected exactly one LLVM SDK setting: %s or %s" % (enabled, disabled))
    return "1" if enabled in flags else "0"

def _literal_warning_root(path):
    # Clang splits on '=' and newlines before parsing glob escapes.
    if "=" in path or "\n" in path:
        fail("Clang warning mappings cannot encode '=' or a newline in an include path: %s" % repr(path))
    return "".join(["\\" + c if c in "\\*?[]{}" else c for c in path.elems()])

def _libstdcxx_warnings(ctx, compiler):
    # Clang reports failed GCC loop hints even in system headers. Match the
    # toolchain's C++ roots, plus common sysroot spellings before normalization.
    roots = ["{/usr,**/usr,sysroot,**/sysroot,**/lib/gcc/**,**/lib64/gcc/**}/include/{c++/[0-9]*,g++-v[0-9]*}"]
    for path in compiler.built_in_include_directories:
        if "/include/c++/" in path or "/include/g++-v" in path:
            roots.append(_literal_warning_root(path))
    mapping = ctx.actions.declare_file("libstdcxx.warnings")
    ctx.actions.write(mapping, "[pass-failed]\n" + "".join([
        "src:%s/bits/stl_algo{,base}.h\n" % root
        for root in roots
    ]))
    return mapping

def _llvm_abi_impl(ctx):
    flags = ctx.attr.copts
    libcxx = "-stdlib=libc++" in flags
    guard = ctx.actions.declare_file(ctx.label.name + ".h")
    ctx.actions.expand_template(
        template = ctx.file._template,
        output = guard,
        substitutions = {
            "AOBUS_LLVM_SDK_RTTI": _setting(flags, "-frtti", "-fno-rtti"),
            "AOBUS_LLVM_SDK_EH": _setting(flags, "-fexceptions", "-fno-exceptions"),
            "AOBUS_LLVM_LIBCXX_DIRECTIVE": "define" if libcxx else "undef",
            "AOBUS_LLVM_SDK_CXX11_ABI": "0" if libcxx else _setting(flags, "-D_GLIBCXX_USE_CXX11_ABI=1", "-D_GLIBCXX_USE_CXX11_ABI=0"),
        },
    )
    inputs = [guard]
    warnings = []
    compiler = find_cc_toolchain(ctx)
    if compiler.compiler == "clang":
        # A shared driver option such as -fuse-ld=lld is unused during -c.
        warnings = ["-Werror", "-Wno-error=unused-command-line-argument"]
        if not libcxx:
            mapping = _libstdcxx_warnings(ctx, compiler)
            inputs.append(mapping)
            warnings.append("--warning-suppression-mappings=" + mapping.path)

            # With -g0 Clang blames the caller after inlining. A remark filter
            # matching no passes retains source locations without enabling DWARF.
            user_flags = ctx.fragments.cpp.copts + ctx.fragments.cpp.cxxopts
            if "-Rpass-analysis" not in user_flags and not any([flag.startswith("-Rpass-analysis=") for flag in user_flags]):
                warnings.append("-Rpass-analysis=^$")
    copts = flags + ["-include", guard.path] + warnings
    return [
        PluginCompileInfo(guard = guard, flags = warnings),
        DefaultInfo(files = depset(inputs)),
        platform_common.TemplateVariableInfo({"LLVM_SDK_COPTS": " ".join([_quote(flag) for flag in copts])}),
    ]

llvm_abi = rule(
    implementation = _llvm_abi_impl,
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
    attrs = {
        "copts": attr.string_list(mandatory = True),
        "_template": attr.label(default = "//rules/llvm:abi.h.in", allow_single_file = True),
    },
)

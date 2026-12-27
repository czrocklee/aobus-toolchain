"""Project SDK flags and check the compiler's effective ABI in the plugin target."""

def _setting(flags, enabled, disabled):
    if (enabled in flags) == (disabled in flags):
        fail("Expected exactly one LLVM SDK setting: %s or %s" % (enabled, disabled))
    return "1" if enabled in flags else "0"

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
    quoted = ["'" + flag.replace("'", "'\\''") + "'" for flag in flags + ["-include", guard.path]]
    return [
        DefaultInfo(files = depset([guard])),
        platform_common.TemplateVariableInfo({"LLVM_SDK_COPTS": " ".join(quoted)}),
    ]

llvm_abi = rule(
    implementation = _llvm_abi_impl,
    attrs = {
        "copts": attr.string_list(mandatory = True),
        "_template": attr.label(default = "//rules/llvm:abi.h.in", allow_single_file = True),
    },
)

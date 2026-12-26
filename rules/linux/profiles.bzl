"""Opt-in build profiles for native GCC and Clang targets on Linux."""

load("@rules_cc//cc:cc_test.bzl", "cc_test")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")

_MODES = {
    "fastbuild": ["-O0", "-g0", "-UNDEBUG"],
    "dbg": ["-O0", "-g", "-UNDEBUG"],
    "opt": ["-O2", "-g0", "-DNDEBUG"],
}

_SANITIZERS = {
    "asan": "address",
    "ubsan": "undefined",
    "asan-ubsan": "address,undefined",
    "tsan": "thread",
}

_ProfileInfo = provider("Whether the profile applies driver LTO in this configuration.", fields = ["driver_lto"])

_LTO_CONFLICT = "Driver LTO cannot be combined with coverage or Bazel LTO features"

def _options(guard, copts, driver_flags = [], *, driver_lto = False):
    # A standalone Make variable is tokenized even with no_copts_tokenization.
    path = "'%s'" % guard.path.replace("'", "'\\''")
    return [
        DefaultInfo(files = depset([guard])),
        _ProfileInfo(driver_lto = driver_lto),
        platform_common.TemplateVariableInfo({
            "AOBUS_PROFILE_COPTS": " ".join(copts + driver_flags + ["-include", path]),
            "AOBUS_PROFILE_LINKOPTS": " ".join(driver_flags),
        }),
    ]

def _target_options(ctx, compiler, guard):
    mode = ctx.var["COMPILATION_MODE"]
    profile = ctx.build_setting_value
    if profile == "default":
        return _options(guard, _MODES[mode])
    if profile == "relwithdebinfo":
        if mode != "opt":
            fail("relwithdebinfo requires -c opt")
        return _options(guard, ["-O2", "-g", "-DNDEBUG", "-fno-omit-frame-pointer"])
    if profile == "lto":
        if mode != "opt":
            fail("lto requires -c opt")
        if ctx.configuration.coverage_enabled:
            fail(_LTO_CONFLICT)
        flag = "-flto=thin" if compiler == "clang" else "-flto"
        return _options(guard, _MODES[mode], [flag], driver_lto = True)
    if profile not in _SANITIZERS:
        fail("Unknown Linux profile: %s" % profile)
    if mode != "dbg":
        fail("%s requires -c dbg" % profile)
    if ctx.configuration.coverage_enabled:
        fail("Run sanitizers and coverage separately")
    flag = "-fsanitize=" + _SANITIZERS[profile]
    return _options(guard, ["-O1", "-g", "-UNDEBUG", "-fno-omit-frame-pointer", "-fno-sanitize-recover=all"], [flag])

def _compiler_check(ctx, compiler):
    if compiler == "clang":
        condition = "!defined(__clang__)"
        major = "__clang_major__"
        versions = ctx.attr.clang
    elif compiler == "gcc":
        condition = "!defined(__GNUC__) || defined(__clang__)"
        major = "__GNUC__"
        versions = ctx.attr.gcc
    else:
        fail("Expected a GCC or Clang toolchain, got %s" % compiler)
    checks = [
        "#if !defined(__linux__) || " + condition,
        '#error "Expected a Linux %s compiler"' % compiler,
    ]
    if ctx.attr.gcc or ctx.attr.clang:
        if not versions:
            fail("The selected compiler is not enabled: %s" % compiler)
        checks.extend([
            "#elif " + " && ".join(["%s != %d" % (major, v) for v in versions]),
            '#error "Expected %s major version in %s"' % (compiler, versions),
        ])
    return "\n".join(checks + ["#endif", ""])

def _profile_impl(ctx):
    guard = ctx.actions.declare_file(ctx.label.name + ".compiler.h")
    if ctx.configuration.is_tool_configuration():
        options = _options(guard, [])
        check = ""
    else:
        compiler = ctx.attr._cc[cc_common.CcToolchainInfo].compiler
        options = _target_options(ctx, compiler, guard)
        check = _compiler_check(ctx, compiler)
    ctx.actions.write(guard, check)
    return options

linux_profile = rule(
    implementation = _profile_impl,
    build_setting = config.string(flag = True),
    attrs = {
        "clang": attr.int_list(),
        "gcc": attr.int_list(),
        "_cc": attr.label(default = "@rules_cc//cc:current_cc_toolchain"),
    },
)

def _profile_features_impl(ctx):
    profile = ctx.attr.profile
    if profile[_ProfileInfo].driver_lto and ("thin_lto" in ctx.features or "full_lto" in ctx.features):
        fail(_LTO_CONFLICT)
    return [profile[platform_common.TemplateVariableInfo]]

_profile_features = rule(
    implementation = _profile_features_impl,
    attrs = {"profile": attr.label(providers = [_ProfileInfo])},
)

def profiled(cc_rule, *, name, profile, **kwargs):
    """Apply a consumer's Linux profile to one rules_cc target.

    Args:
        cc_rule: cc_library, cc_binary or cc_test.
        name: Target name.
        profile: Label of the consumer's linux_profile setting.
        **kwargs: Additional arguments for the selected rule.
    """

    # Resolve package defaults and target overrides together in the consumer's package.
    toolchain = name + "_profile_features"
    _profile_features(
        name = toolchain,
        features = kwargs.get("features", []),
        profile = profile,
        tags = ["manual"],
        testonly = True if cc_rule == cc_test else kwargs.get("testonly"),
        visibility = ["//visibility:private"],
    )
    cc_rule(
        name = name,
        additional_compiler_inputs = [profile] + (kwargs.pop("additional_compiler_inputs", None) or []),
        copts = ["$(AOBUS_PROFILE_COPTS)"] + (kwargs.pop("copts", None) or []),
        linkopts = ["$(AOBUS_PROFILE_LINKOPTS)"] + (kwargs.pop("linkopts", None) or []),
        toolchains = [toolchain] + (kwargs.pop("toolchains", None) or []),
        **kwargs
    )

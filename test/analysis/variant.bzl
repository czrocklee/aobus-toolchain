"""Reach the same C++ dependency in a second target configuration."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

def _opt_impl(_settings, _attr):
    return {"//command_line_option:compilation_mode": "opt"}

_opt = transition(
    implementation = _opt_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _optimized_impl(ctx):
    return [ctx.attr.deps[0][CcInfo]]

optimized = rule(
    implementation = _optimized_impl,
    attrs = {
        "deps": attr.label_list(providers = [CcInfo], allow_empty = False),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
    cfg = _opt,
)

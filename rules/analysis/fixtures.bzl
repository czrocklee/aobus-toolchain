"""Run consumer-owned clang-tidy fixture drivers on Linux."""

load("//rules/private:source_tools.bzl", "single_file")
load("//rules/testing:defs.bzl", "python_process_test")

# sh_test.data uses the target configuration. Keep application sanitizers and
# ABI flags out of the host and the plugin it loads, just as in clang_tidy.
def _exec_tool_impl(ctx):
    tool = single_file(ctx.attr.tool, "clang-tidy")
    return [DefaultInfo(
        files = depset([tool]),
        runfiles = ctx.runfiles(files = [tool]).merge(ctx.attr.tool[DefaultInfo].default_runfiles),
    )]

_exec_tool = rule(
    implementation = _exec_tool_impl,
    attrs = {"tool": attr.label(mandatory = True, allow_files = True, cfg = "exec")},
)

def _driver_tool(name, tool):
    _exec_tool(
        name = name,
        tool = tool,
        tags = ["manual"],
        testonly = True,
        visibility = ["//visibility:private"],
    )
    return ":" + name

def clang_tidy_driver_test(name, script, *, plugin = None, host = "@local_llvm_sdk//:clang-tidy", args = None, data = None, **kwargs):
    """Run a Python fixture driver with the selected host, plugin and toolchain.

    Args:
        name: Test target name.
        script: Python script receiving HOST PLUGIN followed by args.
        plugin: Plugin file, or None to pass '-' for a standalone host.
        host: clang-tidy file, by default the caller's LLVM SDK host.
        args: Driver arguments. $(CLANG_TIDY_INCLUDES) expands to system directories,
            $(CLANG_TIDY_SYSTEM_FLAGS) to the corresponding -isystem flags.
        data: Additional runfiles for the driver.
        **kwargs: Additional sh_test attributes.
    """
    host = _driver_tool(name + ".host", host)
    if plugin:
        plugin = _driver_tool(name + ".plugin", plugin)
    python_process_test(
        name = name,
        script = script,
        args = ["$(rootpath %s)" % host, "$(rootpath %s)" % plugin if plugin else "-"] + (args or []),
        data = [host] + ([plugin] if plugin else []) + (data or []),
        toolchains = [Label("//rules/analysis:fixture_includes")] + (kwargs.pop("toolchains", None) or []),
        **kwargs
    )

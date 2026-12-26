"""Run Bazel's own LCOV merger without building a Java binary or running ijar."""

visibility("private")

_JAVA_RUNTIME = "@bazel_tools//tools/jdk:runtime_toolchain_type"

def _launcher_path(ctx, path):
    prefix = ""
    if not path.startswith("/"):
        prefix = '"$0.runfiles/"'
        path = path[3:] if path.startswith("../") else ctx.workspace_name + "/" + path
    return prefix + "'" + path.replace("'", "'\\''") + "'"

def _merger_impl(ctx):
    runtime = ctx.toolchains[_JAVA_RUNTIME].java_runtime
    jar = ctx.file._jar
    launcher = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(
        output = launcher,
        content = """#!/bin/sh
exec %s -cp %s com.google.devtools.coverageoutputgenerator.Main "$@"
""" % (_launcher_path(ctx, runtime.java_executable_runfiles_path), _launcher_path(ctx, jar.short_path)),
        is_executable = True,
    )
    return [DefaultInfo(
        executable = launcher,
        runfiles = ctx.runfiles(files = [jar], transitive_files = runtime.files),
    )]

lcov_merger = rule(
    implementation = _merger_impl,
    executable = True,
    attrs = {
        "_jar": attr.label(
            default = "@coverage_tools//:all_lcov_merger_tools_deploy.jar",
            allow_single_file = True,
        ),
    },
    toolchains = [_JAVA_RUNTIME],
)

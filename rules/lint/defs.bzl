"""Opt-in, independently cached source lint tests."""

load("//rules/private:source_tools.bzl", "LINT_EXTENSIONS", "host_tool", "single_file", "source_files")

def _workflow_shellcheck(ctx, tool):
    # Actionlint passes -x, allowing undeclared host scripts to affect cached results.
    wrapper = ctx.actions.declare_file(ctx.label.name + ".shellcheck")
    ctx.actions.write(wrapper, """#!/usr/bin/env python3
import os
import sys
from pathlib import Path

root = Path(__file__).parents[%d]
tool = root / %s
args = [arg for arg in sys.argv[1:] if arg not in ("-x", "--external-sources")]
os.execv(tool, [tool, *args])
""" % (wrapper.short_path.count("/"), repr(tool.short_path)), is_executable = True)
    return wrapper

def _lint_impl(ctx):
    name = ctx.attr.linter
    sources = source_files(ctx.files.srcs, name, LINT_EXTENSIONS[name], templates = ctx.attr.templates)
    for src in ctx.files.shellcheck_srcs:
        if not src.is_source or src.short_path.startswith("../"):
            fail("Expected a local ShellCheck source, got " + src.short_path)
        sources[src.short_path] = src

    launcher = ctx.actions.declare_file(ctx.label.name)
    if not sources:
        ctx.actions.write(launcher, "#!/bin/sh\nexit 0\n", is_executable = True)
        return [DefaultInfo(executable = launcher)]

    tool = single_file(ctx.attr.tool, name)
    inputs = [tool] + sources.values()
    if ctx.file.config:
        inputs.append(ctx.file.config)
    runtime = [ctx.attr.tool[DefaultInfo].default_runfiles]
    job = {
        "config": ctx.file.config.short_path if ctx.file.config else None,
        "files": sorted(sources),
        "linter": name,
        "tool": tool.short_path,
    }
    if ctx.attr.shellcheck:
        shellcheck = single_file(ctx.attr.shellcheck, "shellcheck")
        wrapper = _workflow_shellcheck(ctx, shellcheck)
        inputs.extend([shellcheck, wrapper])
        runtime.append(ctx.attr.shellcheck[DefaultInfo].default_runfiles)
        job["shellcheck"] = wrapper.short_path
        job["shellcheck_tool"] = shellcheck.short_path
    manifest = ctx.actions.declare_file(ctx.label.name + ".lint-manifest")
    ctx.actions.write(manifest, json.encode(job))
    ctx.actions.expand_template(
        template = ctx.file._launcher,
        output = launcher,
        substitutions = {'"@MANIFEST@"': repr(manifest.short_path)},
        is_executable = True,
    )
    return [DefaultInfo(
        executable = launcher,
        runfiles = ctx.runfiles(files = [manifest] + inputs).merge_all(runtime),
    )]

_lint_test = rule(
    implementation = _lint_impl,
    test = True,
    attrs = {
        "config": attr.label(allow_single_file = True),
        "linter": attr.string(mandatory = True, values = LINT_EXTENSIONS.keys()),
        "shellcheck": attr.label(allow_files = True, cfg = "exec"),
        "shellcheck_srcs": attr.label_list(allow_files = True),
        "srcs": attr.label_list(mandatory = True, allow_files = True, allow_empty = False),
        "templates": attr.bool(),
        "tool": attr.label(mandatory = True, allow_files = True, cfg = "exec"),
        "_launcher": attr.label(default = "//rules/lint:lint.py.in", allow_single_file = True),
    },
)

def lint(
        name,
        srcs,
        linters,
        tools = None,
        ruff_config = None,
        shellcheck_config = None,
        buildifier_config = None,
        actionlint_config = None,
        shellcheck_srcs = [],
        tags = None,
        visibility = None,
        timeout = None,
        templates = False,
        markdownlint_config = None,
        actionlint_shellcheck = False):
    """Declare a test suite with one read-only test per selected linter.

    Args:
        name: Test suite name. Individual tests are named <name>_<linter>.
        srcs: Local sources and filegroups, filtered by linter.
        linters: Nonempty list of distinct linter names.
        tools: Optional linter name to executable label overrides.
        ruff_config: Ruff TOML configuration.
        shellcheck_config: ShellCheck rc file.
        buildifier_config: Buildifier JSON configuration.
        actionlint_config: Actionlint YAML configuration.
        shellcheck_srcs: Additional local files for ShellCheck to check regardless of extension.
        tags: Tags for the tests. The suite inherits manual.
        visibility: Visibility of the suite and checks.
        timeout: Bazel timeout category for each check. Defaults to short.
        templates: Include .py.in for Ruff. Templates must parse as Python before expansion.
        markdownlint_config: Self-contained markdownlint configuration file.
        actionlint_shellcheck: Run ShellCheck on inline workflow scripts through Actionlint.
    """
    if not linters or len({tool: True for tool in linters}) != len(linters):
        fail("Expected a nonempty list of distinct linters")
    if actionlint_shellcheck and "actionlint" not in linters:
        fail("actionlint_shellcheck requires actionlint")

    tools = tools or {}
    selected = {}
    for tool in list(linters) + (["shellcheck"] if actionlint_shellcheck else []):
        if tool not in LINT_EXTENSIONS:
            fail("Unknown linter: " + tool)
        selected[tool] = tools.get(tool, host_tool(tool))
    for tool in tools:
        if tool not in selected:
            fail("Tool override for disabled linter: " + tool)
        if tools[tool] == None:
            fail("Expected an executable label for " + tool)

    configs = {
        "actionlint": actionlint_config,
        "buildifier": buildifier_config,
        "markdownlint": markdownlint_config,
        "ruff": ruff_config,
        "shellcheck": shellcheck_config,
    }
    for tool, config in configs.items():
        if config != None and tool not in linters:
            fail("Config override for disabled linter: " + tool)
    if shellcheck_srcs and "shellcheck" not in linters:
        fail("shellcheck_srcs requires shellcheck")

    checks = []
    tags = tags or []
    for tool in linters:
        check = name + "_" + tool
        checks.append(":" + check)
        _lint_test(
            name = check,
            srcs = srcs,
            templates = templates,
            linter = tool,
            tool = selected[tool],
            config = configs.get(tool),
            shellcheck = selected["shellcheck"] if tool == "actionlint" and actionlint_shellcheck else None,
            shellcheck_srcs = shellcheck_srcs if tool == "shellcheck" else [],
            size = "small",
            timeout = timeout,
            tags = tags,
            visibility = visibility,
        )
    native.test_suite(
        name = name,
        tests = checks,
        tags = ["manual"] if "manual" in tags else [],
        visibility = visibility,
    )

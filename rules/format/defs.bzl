"""Opt-in source formatting and independent Bazel checks per formatter."""

load("//rules/private:source_tools.bzl", "FORMAT_EXTENSIONS", "host_tool", "single_file", "source_files")

_DEFAULT_CONFIGS = {
    "clang-format": Label("//rules/format:.clang-format"),
    "prettier": Label("//rules/format:prettier.json"),
    "ruff": Label("//rules/format:ruff.toml"),
}

def _launcher(ctx, test):
    files = []
    runtime = []
    jobs = {}
    tools = getattr(ctx.attr, "tools", {})
    configs = ctx.attr.configs if tools else {"clang-format": ctx.attr.config}
    for tool in tools or ["clang-format"]:
        sources = source_files(
            ctx.files.srcs,
            tool,
            FORMAT_EXTENSIONS[tool],
            strict = not tools,
            templates = getattr(ctx.attr, "templates", False),
        )
        if not sources:
            continue
        files.extend(sources.values())
        job = {"files": sorted(sources)}
        inputs = {}
        if tools:
            inputs["tool"] = single_file(tools[tool], tool)
            runtime.append(tools[tool][DefaultInfo].default_runfiles)
            if tool in ctx.attr.ignores:
                inputs["ignore"] = single_file(ctx.attr.ignores[tool])
        if tool in configs:
            config = single_file(configs[tool])
            inputs["config"] = config
            if tool == "prettier":
                job["style_path"] = config.basename if config.short_path.startswith("../") else config.short_path
        for key, file in inputs.items():
            files.append(file)
            job[key] = file.short_path if test else file.path
        jobs[tool] = job

    manifest = ctx.actions.declare_file(ctx.label.name + ".format-manifest")
    ctx.actions.write(manifest, json.encode(jobs))
    launcher = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.expand_template(
        template = ctx.file._launcher,
        output = launcher,
        substitutions = {
            '"@MANIFEST@"': repr(manifest.short_path if test else manifest.path),
            '"@RUNFILE@"': repr(ctx.workspace_name + "/" + manifest.short_path),
            '"@TEST@"': repr(test),
        },
        is_executable = True,
    )
    return [DefaultInfo(
        executable = launcher,
        runfiles = ctx.runfiles(files = [manifest] + files).merge_all(runtime),
    )]

def _run_impl(ctx):
    return _launcher(ctx, False)

def _check_impl(ctx):
    return _launcher(ctx, True)

def _attrs(standalone = False):
    attrs = {
        "srcs": attr.label_list(mandatory = True, allow_files = True, allow_empty = False),
        "_launcher": attr.label(default = "//rules/format:format.py.in", allow_single_file = True),
    }
    if standalone:
        attrs["config"] = attr.label(default = _DEFAULT_CONFIGS["clang-format"], allow_single_file = True)
    else:
        attrs["configs"] = attr.string_keyed_label_dict(allow_files = True)
        attrs["ignores"] = attr.string_keyed_label_dict(allow_files = True)
        attrs["templates"] = attr.bool()
        attrs["tools"] = attr.string_keyed_label_dict(allow_files = True, cfg = "exec", mandatory = True)
    return attrs

_clang_format = rule(implementation = _run_impl, executable = True, attrs = _attrs(standalone = True))
_format = rule(implementation = _run_impl, executable = True, attrs = _attrs())
_format_test = rule(implementation = _check_impl, test = True, attrs = _attrs())

def clang_format(name, srcs, config = None, **kwargs):
    """Declare a manual formatter. Pass --check to the launcher for read-only checks.

    Args:
        name: Executable target name.
        srcs: Local C/C++ sources, headers or filegroups.
        config: Style file label. Defaults to the bundled Aobus style.
        **kwargs: Common rule attributes.
    """
    _clang_format(
        name = name,
        srcs = srcs,
        config = config,
        tags = ["manual"] + (kwargs.pop("tags", None) or []),
        **kwargs
    )

def format(
        name,
        srcs,
        formatters,
        tools = None,
        clang_config = None,
        ruff_config = None,
        prettier_config = None,
        buildifier_config = None,
        clang_ignore = None,
        prettier_ignore = None,
        tags = None,
        visibility = None,
        timeout = None,
        templates = False):
    """Declare a manual writer and a <name>_check suite of read-only tests.

    Args:
        name: Executable target name.
        srcs: Local files or filegroups. Only enabled file types participate.
        formatters: Nonempty list of formatter names.
        tools: Optional formatter name to executable label overrides.
        clang_config: clang-format style file.
        ruff_config: Ruff TOML file.
        prettier_config: Prettier configuration file.
        buildifier_config: Optional Buildifier JSON file.
        clang_ignore: Optional workspace-relative clang-format ignore patterns.
        prettier_ignore: Optional workspace-relative Prettier ignore patterns.
        tags: Tags for the writer and checks.
        visibility: Visibility of the writer and checks.
        timeout: Bazel timeout category for each check. Defaults to short.
        templates: Include .py.in for Ruff and .h.in for clang-format. Templates must parse before expansion.
    """
    if not formatters or len({tool: True for tool in formatters}) != len(formatters):
        fail("Expected a nonempty list of distinct formatters")
    tags = tags or []
    tools = tools or {}
    configs = {
        "buildifier": buildifier_config,
        "clang-format": clang_config,
        "prettier": prettier_config,
        "ruff": ruff_config,
    }
    ignores = {"clang-format": clang_ignore, "prettier": prettier_ignore}
    configs = {tool: label for tool, label in configs.items() if label != None}
    ignores = {tool: label for tool, label in ignores.items() if label != None}
    for kind, values in [("Tool", tools), ("Config", configs), ("Ignore", ignores)]:
        for tool in values:
            if tool not in formatters:
                fail("%s override for disabled formatter: %s" % (kind, tool))

    selected = {}
    checks = []
    for tool in formatters:
        if tool not in FORMAT_EXTENSIONS:
            fail("Unknown formatter: " + tool)
        key = tool.replace("-", "_")
        selected[tool] = tools.get(tool, host_tool(tool))
        if tool in _DEFAULT_CONFIGS:
            configs.setdefault(tool, _DEFAULT_CONFIGS[tool])
        check = name + "_check_" + key
        checks.append(":" + check)
        _format_test(
            name = check,
            srcs = srcs,
            templates = templates,
            tools = {tool: selected[tool]},
            configs = {tool: configs[tool]} if tool in configs else {},
            ignores = {tool: ignores[tool]} if tool in ignores else {},
            size = "small",
            timeout = timeout,
            tags = tags,
            visibility = visibility,
        )
    native.test_suite(
        name = name + "_check",
        tests = checks,
        tags = ["manual"] if "manual" in tags else [],
        visibility = visibility,
    )
    _format(
        name = name,
        srcs = srcs,
        templates = templates,
        tools = selected,
        configs = configs,
        ignores = ignores,
        tags = ["manual"] + tags,
        visibility = visibility,
    )

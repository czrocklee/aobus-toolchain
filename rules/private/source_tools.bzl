"""Host discovery and source selection for the rules module."""

visibility(["//", "//rules/analysis", "//rules/format", "//rules/lint"])

_SHELL = ["sh", "bash", "bats"]
FORMAT_EXTENSIONS = {
    "alejandra": ["nix"],
    "buildifier": ["bazel", "bzl"],
    "clang-format": ["c", "C", "cc", "cpp", "cxx", "c++", "h", "H", "hh", "hpp", "hxx", "h++", "inc", "inl", "ipp", "tpp", "cppm", "ixx", "m", "mm", "def"],
    "prettier": [
        "cjs",
        "css",
        "cts",
        "gql",
        "graphql",
        "graphqls",
        "handlebars",
        "hbs",
        "htm",
        "html",
        "js",
        "json",
        "json5",
        "jsonc",
        "jsx",
        "less",
        "markdown",
        "md",
        "mdown",
        "mdwn",
        "mdx",
        "mjml",
        "mjs",
        "mkd",
        "mkdn",
        "mkdown",
        "mts",
        "pcss",
        "postcss",
        "scss",
        "ts",
        "tsx",
        "vue",
        "xhtml",
        "yaml",
        "yml",
    ],
    "ruff": ["py", "pyi"],
    "shfmt": _SHELL,
    "taplo": ["toml"],
}

LINT_EXTENSIONS = {
    "actionlint": ["yaml", "yml"],
    "buildifier": FORMAT_EXTENSIONS["buildifier"],
    "deadnix": FORMAT_EXTENSIONS["alejandra"],
    "markdownlint": ["md", "markdown"],
    "ruff": FORMAT_EXTENSIONS["ruff"],
    "shellcheck": _SHELL,
    "statix": FORMAT_EXTENSIONS["alejandra"],
    "taplo": FORMAT_EXTENSIONS["taplo"],
}

_BASENAMES = {
    "buildifier": ("BUILD", "WORKSPACE"),
    "prettier": (".clang-format", ".clang-tidy", ".clangd", ".prettierrc"),
}
_TEMPLATE_SUFFIXES = {"clang-format": ".h.in", "ruff": ".py.in"}

def source_files(srcs, tool, extensions, strict = False, templates = False):
    """Select unique local files for one tool.

    Args:
        srcs: Files from the consumer's labels and filegroups.
        tool: Formatter or linter name.
        extensions: File extensions accepted by this tool.
        strict: Require a nonempty C/C++ list for standalone clang-format.
        templates: Include unexpanded templates supported by this tool.

    Returns:
        Source files keyed by workspace path.
    """
    files = {}
    names = _BASENAMES.get(tool, ())
    suffix = _TEMPLATE_SUFFIXES.get(tool) if templates else None
    for src in srcs:
        match = src.extension in extensions or src.basename in names
        if suffix and src.basename.endswith(suffix):
            match = True
        if tool == "actionlint" and src.short_path.rpartition("/")[0] != ".github/workflows":
            match = False
        local = src.is_source and not src.short_path.startswith("../")
        if strict and (not match or not local):
            fail("Expected a local C/C++ source or header, got " + src.short_path)
        if match:
            if not local:
                fail("Expected a local source, got " + src.short_path)
            files[src.short_path] = src
    if strict and not files:
        fail("Expected at least one C/C++ source or header")
    return files

def single_file(target, tool = None):
    """Resolve one configuration file or executable.

    Args:
        target: Configured input target.
        tool: Tool name for executable inputs, otherwise None.

    Returns:
        The declared executable, if applicable, or the target's sole output.
    """
    if tool and target[DefaultInfo].files_to_run.executable:
        return target[DefaultInfo].files_to_run.executable
    outputs = target.files.to_list()
    if tool and not outputs:
        fail("Missing %s: put it on PATH or pass a tools override" % tool)
    if len(outputs) != 1:
        fail("Expected one file from %s" % target.label)
    return outputs[0]

def host_tool(tool):
    """Use the same repository for tools that support both formatting and linting."""
    prefix = "format_" if tool in FORMAT_EXTENSIONS else ""
    return Label("@%s%s//:tool" % (prefix, tool.replace("-", "_")))

def _local_tool(ctx):
    # Only legacy local_formatter declarations infer the program from the repository name.
    name = ctx.attr.tool or ctx.original_name.removeprefix("format_").replace("_", "-")
    if not name or "/" in name or name in [".", ".."]:
        fail("Expected a program name on PATH, got " + repr(name))
    tool = ctx.which(name)

    # A running Bazel server must also notice changes ahead of the current hit.
    for directory in ctx.getenv("PATH", "").split(":"):
        if not directory.startswith("/"):
            continue
        candidate = ctx.path(directory).get_child(name)
        ctx.watch(candidate)
        if candidate == tool:
            break

    # An enabled tool with no matching files need not be installed.
    if tool:
        ctx.symlink(tool, name)
    ctx.file("BUILD.bazel", """filegroup(
    name = "tool",
    srcs = %s,
    visibility = ["//visibility:public"],
)
""" % repr([name] if tool else []))

local_tool = repository_rule(
    implementation = _local_tool,
    attrs = {"tool": attr.string()},
    configure = True,
    # File digests alone do not capture chmod-only changes between invocations.
    local = True,
)

"""Compile database export and native clang-tidy reports for Linux C++ targets."""

load("//rules/private:source_tools.bzl", "single_file")
load(":compiles.bzl", "compile_targets", "compile_units")
load(":includes.bzl", "stdlib_includes")
load(":options.bzl", "ClangTidyOptionsInfo", _DEFAULT_CHECK_OPTIONS = "DEFAULT_CHECK_OPTIONS", _clang_tidy_options = "clang_tidy_options")

DEFAULT_CHECK_OPTIONS = _DEFAULT_CHECK_OPTIONS
clang_tidy_options = _clang_tidy_options

def _clang_args(unit, *, tidy):
    if unit.compiler != "clang":
        fail("Select a Clang toolchain for Clang analysis: " + unit.source.short_path)
    args = []
    excluded = []
    stdlib = "platform"
    operands = {i: unit.argv[i - 1] for i in unit.operands}
    source_index = None
    for i, arg in enumerate(unit.argv):
        if tidy and i in unit.driver_only:
            continue
        if i == unit.source_index:
            source_index = len(args)
        if i in operands:
            # Clang tooling strips driver switches even when forwarded to cc1.
            if operands[i] == "-Xclang" and (arg in ["-c", "-Xclang"] or arg.startswith(("-o", "-M"))):
                args[-1] += "=" + arg
                continue
        elif arg.startswith("-nostd"):
            excluded.append(arg)
        elif arg.startswith(("-stdlib=", "--stdlib=")):
            stdlib = arg.partition("=")[2]
        args.append(arg)
    if "-nostdinc" not in excluded:
        # Nix's wrapper passes both libraries as explicit paths even with -nostdlibinc.
        nix_libc = [p for p in unit.includes if "-glibc-" in p and p.endswith("/include")]
        if "-nostdinc++" not in excluded and (nix_libc or "-nostdlibinc" not in excluded):
            for path in stdlib_includes(unit.includes, stdlib, nix = bool(nix_libc)):
                args.extend(["-isystem", path])
        for path in nix_libc:
            args.extend(["-idirafter", path])
    return args, source_index

def _database_entry(unit, clang_tools):
    args, source_index = _clang_args(unit, tidy = False) if clang_tools else (unit.argv, unit.source_index)
    return {
        "arguments": args,
        "authored": unit.source.is_source and not unit.source.short_path.startswith("../"),
        "source_index": source_index,
        "output": unit.object.path,
    }

def _database_impl(ctx):
    units = compile_units(ctx)
    data = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(data, json.encode([_database_entry(unit, ctx.attr.clang_tools) for unit in units]))
    launcher = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.expand_template(
        template = ctx.file._launcher,
        output = launcher,
        substitutions = {'"@DATABASE@"': repr(data.path)},
        is_executable = True,
    )
    return [DefaultInfo(
        executable = launcher,
        runfiles = ctx.runfiles(files = [data], transitive_files = depset(transitive = [unit.inputs for unit in units])),
    )]

_compile_commands = rule(
    implementation = _database_impl,
    executable = True,
    attrs = {
        "clang_tools": attr.bool(),
        "targets": compile_targets(),
        "_launcher": attr.label(default = "//rules/analysis:database.py.in", allow_single_file = True),
    },
)

def compile_commands(name, targets, **kwargs):
    """Declare a manual database exporter for bazel run.

    Args:
        name: Executable target name.
        targets: Root C++ targets to export.
        **kwargs: Optional clang_tools switch or common rule attributes.
    """
    _compile_commands(
        name = name,
        targets = targets,
        tags = ["manual"] + (kwargs.pop("tags", None) or []),
        **kwargs
    )

# The test policy only removes checks from the shared Aobus baseline.
_RELAXED = [
    "-performance-inefficient-string-concatenation",
    "-bugprone-unchecked-optional-access",
    "-bugprone-unused-return-value",
    "-cppcoreguidelines-avoid-c-arrays",
    "-cppcoreguidelines-pro-type-reinterpret-cast",
    "-cppcoreguidelines-pro-type-vararg",
    "-portability-template-virtual-member-function",
    "-modernize-avoid-c-arrays",
    "-modernize-use-designated-initializers",
    "-readability-function-cognitive-complexity",
    "-readability-identifier-length",
    "-readability-magic-numbers",
]

def _project_path(file):
    # In the default layout even a local genrule's external/foo.h has a ../ short_path.
    return file.path.removeprefix(file.root.path + "/")

def _profile(ctx, main):
    if ctx.file.config:
        return "custom"
    if ctx.attr.profile and ctx.attr.profile != "auto":
        return ctx.attr.profile

    # Classify the file under inspection, not the root target or a header's owner.
    path = _project_path(main)
    if path.startswith("test/lint/fixture/"):
        return "strict"
    parts = path.split("/", 3)
    if len(parts) == 4 and parts[0] in ("app", "core", "frontend"):
        parts = parts[2:]
    return "relaxed" if len(parts) > 1 and parts[0] in ("test", "testing") else "strict"

def _regex_literal(path):
    return "".join(["\\" + c if c in "\\.^$|?*+()[]{}" else c for c in path.elems()])

def _exclude_option(patterns):
    exclude = "^([.]/)?(" + "|".join(patterns) + ")" if patterns else ""
    return "--exclude-header-filter=" + exclude

def _mixed_filter(policy, expander):
    # Filter diagnostic paths, not lookups. A VFS overlay resolves
    # missing/../x.h even when the compiler cannot traverse missing/.
    sep = "/+([.]/+)*"
    child = sep + "([^./]|[.][^./]|[.][.][^/])[^/]*"
    parent = sep + "[.][.]"
    depth = policy.depth
    for tree in policy.trees:
        for file in expander.expand(tree):
            depth = max(depth, file.path.count("/"))

    # Allow balanced trips like sub/nested/../.. between path components,
    # including before the tree (public/../include/tree). An unmatched ..
    # can escape to a project header and must not be filtered out.
    visits = ""
    for _ in range(depth):
        visits = "(" + child + visits + parent + ")*"
    step = visits + sep
    paths = []
    for directory, names in policy.mixed.items():
        prefix = step.join([_regex_literal(part) for part in directory.split("/")])
        paths.append(prefix + step + "(" + "|".join([_regex_literal(name) for name in names]) + ")")

    # LLVM compiles large filters much faster with one shared end anchor.
    descendants = "(" + "|".join(paths) + ")(" + visits + child + ")*$"
    return json.encode(_exclude_option(policy.patterns + [descendants]))

def _header_policy(ctx, unit):
    aliases = {file: True for file in unit.external_aliases.to_list()}
    sibling = Label("@bazel_tools").workspace_root.startswith("../")
    external = {}
    local_dirs = {}
    headers = unit.headers.to_list()
    for file in headers:
        repo = file.owner.workspace_root
        if file.is_source:
            if repo:
                external.setdefault(repo, [])
            continue
        if repo:
            root = file.root.path if sibling else file.root.path + "/" + repo
        elif file.short_path.startswith("../"):
            # A local genrule can share external/<repo>/ with external outputs.
            root = file.root.path + "/external/" + file.short_path.split("/", 2)[1]
        elif aliases and "/_virtual_includes/" in file.path:
            root = file.path.partition("/_virtual_includes/")[0] + "/_virtual_includes"
        else:
            continue
        if repo or file in aliases:
            external.setdefault(root, []).append(file)
        else:
            directory = root
            local_dirs[directory] = True
            for part in file.path[len(root) + 1:].split("/")[:-1]:
                directory += "/" + part
                local_dirs[directory] = True

    if not (sibling or local_dirs or aliases):
        return struct(options = [], inputs = [])  # The bundled filter matches this layout.

    patterns = []
    mixed = {}
    trees = []
    for root, files in external.items():
        if root not in local_dirs:
            patterns.append(_regex_literal(root) + "/")
            continue

        # Stop at the first component that contains no project headers. A
        # forwarded library with thousands of files often needs just one entry.
        for file in files:
            if file.is_directory:
                trees.append(file)
            directory = root
            for name in file.path[len(root) + 1:].split("/"):
                child = directory + "/" + name
                if child not in local_dirs:
                    mixed.setdefault(directory, {})[name] = True
                    break
                directory = child
    if not mixed:
        return struct(options = [_exclude_option(patterns)], inputs = [])

    # Large filters exceed Linux's single-argument limit. LLVM's response parser
    # needs doubled backslashes even inside quotes.
    params = ctx.actions.declare_file(ctx.label.name + "/" + unit.object.path + ".params")
    args = ctx.actions.args()
    args.set_param_file_format("multiline")

    # Bound nested visits by header depth. Register trees as inputs so the
    # callback can measure their contents without listing them in the filter.
    depth = max([file.path.count("/") for file in headers])
    policy = struct(trees = trees, mixed = mixed, patterns = patterns, depth = depth)
    args.add_all(trees, map_each = lambda _: None, allow_closure = True)
    args.add_all([policy], map_each = _mixed_filter)
    ctx.actions.write(params, args)
    return struct(options = ["@" + params.path], inputs = [params])

def _tidy_command(ctx, profile):
    config = ctx.file.config or (ctx.attr.options or ctx.attr._strict)[ClangTidyOptionsInfo].config
    runner = ctx.attr.host[DefaultInfo].files_to_run
    host = runner.executable or single_file(ctx.attr.host)
    tools = [runner if runner.executable else host]
    options = ["./" + host.path, "--use-color=false", "--config-file=" + config.path]
    if ctx.file.plugin:
        tools.append(ctx.file.plugin)
        options.append("--load=./" + ctx.file.plugin.path)
    checks = (_RELAXED if profile == "relaxed" else []) + ctx.attr.extra_checks
    if checks:
        # clang-tidy appends only the last --checks flag to the configured checks.
        options.append("--checks=" + ",".join(checks))

    verified = ctx.actions.declare_file(ctx.label.name + "." + profile + ".verified")
    ctx.actions.run_shell(
        tools = tools,
        inputs = [config],
        outputs = [verified],
        arguments = [verified.path] + options,
        command = 'out=$1; shift; "$@" --verify-config && : >"$out"',
        mnemonic = "AobusClangTidyConfig",
    )
    return struct(tools = tools, options = options, inputs = [config, verified])

def _report(ctx, unit, main, commands, policies):
    profile = _profile(ctx, main)
    if profile not in commands:
        commands[profile] = _tidy_command(ctx, profile)
    command = commands[profile]
    options = list(command.options)
    inputs = command.inputs + [main]
    if not ctx.file.config:
        if unit.headers not in policies:
            policies[unit.headers] = _header_policy(ctx, unit)
        policy = policies[unit.headers]
        options.extend(policy.options)
        inputs.extend(policy.inputs)
    flags, _ = _clang_args(unit, tidy = True)
    path = unit.object.path.removeprefix(ctx.bin_dir.path + "/")
    if main != unit.source:
        flags.extend(["-x", "c++-header"])
        path = "headers/" + _project_path(main)
    report = ctx.actions.declare_file(ctx.label.name + "/" + path + ".log")
    ctx.actions.run_shell(
        tools = command.tools,
        inputs = depset(inputs, transitive = [unit.inputs]),
        outputs = [report],
        arguments = [report.path] + options + [main.path, "--"] + flags,
        command = """out=$1; shift
status=0
log=$("$@" 2>&1) || status=$?
log=${log//"$PWD/"/}
if ((status)); then printf '%s\\n' "$log" >&2; exit "$status"; fi
printf '%s' "${log:+$log$'\\n'}" >"$out"
""",
        mnemonic = "AobusClangTidy",
        progress_message = "clang-tidy " + main.short_path,
    )
    return report

def _header_input(unit, header, generated):
    if header.is_source:
        return header

    # The header label is configured for lint, not necessarily for the owning compile.
    if unit.object not in generated:
        inputs = {}
        for file in unit.inputs.to_list():
            if not file.is_source:
                inputs.setdefault((file.owner, file.short_path), []).append(file)
        generated[unit.object] = inputs
    matches = generated[unit.object].get((header.owner, header.short_path), [])
    if len(matches) == 1:
        return matches[0]
    if not matches and header.root == unit.object.root:
        return header
    fail("Expected one generated %s in the inputs of %s" % (header.short_path, unit.object.path))

def _header_owners(ctx, units):
    if not ctx.attr.headers and not ctx.attr.sibling_headers:
        return {}

    by_source = {}
    by_stem = {}
    for unit in units:
        path = _project_path(unit.source)
        if ctx.attr.headers:
            by_source.setdefault(path, []).append(unit)
        if ctx.attr.sibling_headers:
            by_stem.setdefault(path.rsplit(".", 1)[0], []).append(unit)

    owners = {}
    for target, owner in ctx.attr.headers.items():
        files = target.files.to_list()
        matches = by_source.get(owner, [])
        if len(files) != 1 or files[0].owner.repo_name or len(matches) != 1:
            fail("Expected one local header and one compile for %s: %s" % (target.label, owner))
        if files[0] in owners:
            fail("Repeated header: " + files[0].short_path)
        owners[files[0]] = matches[0]
    for target in ctx.attr.sibling_headers:
        files = target.files.to_list()
        if not files:
            fail("No sibling headers in %s" % target.label)
        for header in files:
            if header.owner.repo_name or header.is_directory or not header.extension:
                fail("Expected a local header file: " + header.short_path)
            if header in owners:
                fail("Repeated header: " + header.short_path)
            matches = by_stem.get(_project_path(header).rsplit(".", 1)[0], [])
            if len(matches) != 1 or header == matches[0].source:
                fail("Expected one same-stem compile for %s, found %s" % (header.short_path, [u.object.path for u in matches]))
            owners[header] = matches[0]
    return owners

def _tidy_reports(ctx):
    if ctx.attr.config and ClangTidyOptionsInfo in ctx.attr.config:
        fail("Pass clang_tidy_options targets via options, not config")
    if ctx.file.config and ctx.attr.options:
        fail("Cannot combine config and options")
    if ctx.file.config and ctx.attr.profile:
        fail("Choose either a built-in profile or a custom config")
    units = compile_units(ctx)
    commands = {}
    policies = {}
    reports = [_report(ctx, unit, unit.source, commands, policies) for unit in units]
    generated = {}
    for header, unit in _header_owners(ctx, units).items():
        main = _header_input(unit, header, generated)
        reports.append(_report(ctx, unit, main, commands, policies))
    return reports

def _tidy_impl(ctx):
    return [DefaultInfo(files = depset(_tidy_reports(ctx)))]

def _tidy_test_impl(ctx):
    reports = _tidy_reports(ctx)

    # The native actions enforce the configured failure policy. The test only
    # publishes the current reports to test.log, including nonfatal warnings.
    launcher = ctx.actions.declare_file(ctx.label.name + ".test")
    ctx.actions.write(launcher, """#!/usr/bin/env python3
import os
import sys
from pathlib import Path

reports = %s
if "TEST_SHARD_STATUS_FILE" in os.environ:
    Path(os.environ["TEST_SHARD_STATUS_FILE"]).touch()
    index = int(os.environ["TEST_SHARD_INDEX"])
    count = int(os.environ["TEST_TOTAL_SHARDS"])
    reports = reports[index::count]
for path in reports:
    sys.stdout.buffer.write(Path(path).read_bytes())
""" % json.encode([report.short_path for report in reports]), is_executable = True)
    return [DefaultInfo(
        executable = launcher,
        files = depset(reports),
        runfiles = ctx.runfiles(files = reports),
    )]

_TIDY_ATTRS = {
    "config": attr.label(allow_single_file = True),
    "extra_checks": attr.string_list(),
    "headers": attr.label_keyed_string_dict(allow_files = True),
    "host": attr.label(mandatory = True, cfg = "exec", allow_files = True),
    "options": attr.label(providers = [ClangTidyOptionsInfo]),
    "plugin": attr.label(cfg = "exec", allow_single_file = True),
    "profile": attr.string(values = ["auto", "strict", "relaxed"]),
    "sibling_headers": attr.label_list(allow_files = True),
    "targets": compile_targets(),
    "_strict": attr.label(default = "//rules/analysis:options", providers = [ClangTidyOptionsInfo]),
}

_clang_tidy = rule(implementation = _tidy_impl, attrs = _TIDY_ATTRS)

_clang_tidy_test = rule(implementation = _tidy_test_impl, attrs = _TIDY_ATTRS, test = True)

# Resolve the default host in the consumer's repository mapping.
_DEFAULT_HOST = "@local_llvm_sdk//:clang-tidy"

def clang_tidy_test(name, targets, **kwargs):
    """Build native clang-tidy reports and include their diagnostics in a Bazel test.

    Args:
        name: Test target name.
        targets: Root C++ targets to analyze.
        **kwargs: Analysis options as for clang_tidy and common test attributes.
    """
    _clang_tidy_test(
        name = name,
        targets = targets,
        host = kwargs.pop("host", None) or _DEFAULT_HOST,
        **kwargs
    )

def clang_tidy(name, targets, config = None, **kwargs):
    """Declare manual clang-tidy reports without building the selected products.

    Args:
        name: Report target name.
        targets: Root C++ targets to analyze.
        config: Optional configuration file instead of the built-in Aobus policies.
        **kwargs: Optional options target, profile (auto, strict, relaxed), extra_checks,
            plugin, host, headers, sibling_headers or common rule attributes.
    """
    _clang_tidy(
        name = name,
        targets = targets,
        config = config,
        host = kwargs.pop("host", None) or _DEFAULT_HOST,
        tags = ["manual"] + (kwargs.pop("tags", None) or []),
        **kwargs
    )

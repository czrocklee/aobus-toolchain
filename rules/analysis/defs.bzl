"""Compile database export and native clang-tidy reports for Linux C++ targets."""

load("//rules/private:source_tools.bzl", "single_file")
load(":compiles.bzl", "compile_targets", "compile_units")

def _stdlib_includes(includes, stdlib, nix):
    # rules_cc probes the configured compiler first, then also probes libc++.
    libraries = {}
    for path in includes:
        if "/include/c++/" not in path:
            continue
        family = "libc++" if path.endswith("/c++/v1") else "libstdc++"
        libraries.setdefault(family, []).append(path)
        if stdlib == "platform":
            stdlib = family

    # The pinned Nix wrapper injects libstdc++ even with -stdlib=libc++.
    if nix and stdlib == "libc++" and "libc++" not in libraries:
        stdlib = "libstdc++"
    return libraries.get(stdlib, [])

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
            for path in _stdlib_includes(unit.includes, stdlib, nix = bool(nix_libc)):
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

def _report(ctx, unit, main, tools, options, verified):
    flags, _ = _clang_args(unit, tidy = True)
    path = unit.object.path.removeprefix(ctx.bin_dir.path + "/")
    if main != unit.source:
        flags.extend(["-x", "c++-header"])
        path = "headers/" + main.short_path
    report = ctx.actions.declare_file(ctx.label.name + "/" + path + ".log")
    ctx.actions.run_shell(
        tools = tools,
        inputs = depset([verified, ctx.file.config, main], transitive = [unit.inputs]),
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

def _tidy_reports(ctx):
    units = compile_units(ctx)
    runner = ctx.attr.host[DefaultInfo].files_to_run
    host = runner.executable or single_file(ctx.attr.host)
    tools = [runner if runner.executable else host]
    options = ["./" + host.path, "--use-color=false", "--config-file=" + ctx.file.config.path]
    if ctx.file.plugin:
        tools.append(ctx.file.plugin)
        options.append("--load=./" + ctx.file.plugin.path)
    verified = ctx.actions.declare_file(ctx.label.name + ".verified")
    ctx.actions.run_shell(
        tools = tools,
        inputs = [ctx.file.config],
        outputs = [verified],
        arguments = [verified.path] + options,
        command = 'out=$1; shift; "$@" --verify-config && : >"$out"',
        mnemonic = "AobusClangTidyConfig",
    )
    reports = [_report(ctx, unit, unit.source, tools, options, verified) for unit in units]
    if not ctx.attr.headers:
        return reports

    by_source = {}
    for unit in units:
        by_source.setdefault(unit.source.short_path, []).append(unit)
    generated = {}
    for header, owner in ctx.attr.headers.items():
        files = header.files.to_list()
        matches = by_source.get(owner, [])
        if len(files) != 1 or files[0].short_path.startswith("../") or len(matches) != 1:
            fail("Expected one local header and one compile for %s: %s" % (header.label, owner))
        unit = matches[0]
        main = _header_input(unit, files[0], generated)
        reports.append(_report(ctx, unit, main, tools, options, verified))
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
    "config": attr.label(mandatory = True, allow_single_file = True),
    "headers": attr.label_keyed_string_dict(allow_files = True),
    "host": attr.label(default = "@local_llvm_sdk//:clang-tidy", cfg = "exec", allow_files = True),
    "plugin": attr.label(cfg = "exec", allow_single_file = True),
    "targets": compile_targets(),
}

_clang_tidy = rule(implementation = _tidy_impl, attrs = _TIDY_ATTRS)

clang_tidy_test = rule(
    implementation = _tidy_test_impl,
    attrs = _TIDY_ATTRS,
    test = True,
    doc = "Build native clang-tidy reports and include their diagnostics in a Bazel test.",
)

def clang_tidy(name, targets, config, **kwargs):
    """Declare manual clang-tidy reports without building the selected products.

    Args:
        name: Report target name.
        targets: Root C++ targets to analyze.
        config: Explicit clang-tidy configuration file.
        **kwargs: Optional plugin, host, headers or common rule attributes.
    """
    _clang_tidy(
        name = name,
        targets = targets,
        config = config,
        tags = ["manual"] + (kwargs.pop("tags", None) or []),
        **kwargs
    )

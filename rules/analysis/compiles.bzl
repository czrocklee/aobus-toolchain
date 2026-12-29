"""Configured Linux C++ compile actions and their declared analysis inputs."""

load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//rules/llvm:abi.bzl", "PluginCompileInfo")

visibility("private")

_CompileInfo = provider("Transitive main-repository C++ compile actions.", fields = ["units", "external_aliases"])
_SOURCE_EXTENSIONS = ["cc", "cpp", "cxx", "c++", "C"]
_DEPENDENCY_ATTRS = ["deps", "implementation_deps"]

# An option value can itself spell a driver switch, e.g. -Xclang -o.
_VALUE_OPTIONS = [
    "-Xclang",
    "-Xpreprocessor",
    "-Xassembler",
    "-Xlinker",
    "-mllvm",
    "-D",
    "-U",
    "-I",
    "-include",
    "-include-pch",
    "-imacros",
    "-isystem",
    "-iquote",
    "-idirafter",
    "-isysroot",
    "--sysroot",
    "-target",
    "--target",
    "-x",
]

def _compile_args(argv, label, plugin_flags):
    source = None
    output = None
    driver_only = [0]
    operands = []
    for i in range(1, len(argv)):
        if operands and i == operands[-1]:
            continue
        arg = argv[i]
        if arg in _VALUE_OPTIONS:
            operands.append(i + 1)
            if arg == "-include" and i + 1 < len(argv):
                # Only the SDK's own warning flags are compile-only. A caller's
                # explicit -Werror must still reach clang-tidy, in its original order.
                flags = plugin_flags.get(argv[i + 1])
                if flags and argv[i + 2:i + 2 + len(flags)] == flags:
                    driver_only.extend(range(i + 2, i + 2 + len(flags)))
        elif arg in ["-o", "-MF", "-MT", "-MQ"]:
            operands.append(i + 1)
            driver_only.extend([i, i + 1])
            if arg == "-o" and i + 1 < len(argv):
                output = argv[i + 1]
        elif arg in ["-MD", "-MMD"]:
            driver_only.append(i)
        elif arg == "-c":
            driver_only.append(i)
            if i + 1 < len(argv) and not argv[i + 1].startswith("-"):
                if source != None:
                    fail("Ambiguous -c source in CppCompile for %s" % label)
                source = i + 1
                driver_only.append(source)
    if source == None:
        fail("Expected -c source in CppCompile for %s" % label)
    return source, output, tuple(driver_only), tuple(operands)

def _external_aliases(target, deps):
    # A local cc_library can put headers from several repositories in the
    # same virtual include tree. Its symlink inputs retain the original owners.
    aliases = []
    for action in target.actions:
        if action.mnemonic != "Symlink":
            continue
        inputs = action.inputs.to_list()
        if len(inputs) == 1 and inputs[0].owner.repo_name:
            aliases.extend([file for file in action.outputs.to_list() if "/_virtual_includes/" in file.path])
    return depset(aliases, transitive = [dep.external_aliases for dep in deps])

def _compiles_impl(target, ctx):
    if ctx.label.repo_name or CcInfo not in target or ctx.configuration.is_tool_configuration():
        return [_CompileInfo(units = depset(), external_aliases = depset())]
    dependencies = [dep for name in _DEPENDENCY_ATTRS for dep in getattr(ctx.rule.attr, name, [])]
    transitive = [dep[_CompileInfo] for dep in dependencies if _CompileInfo in dep]
    external_aliases = _external_aliases(target, transitive)
    headers = [target[CcInfo].compilation_context.headers]
    headers.extend([dep[CcInfo].compilation_context.headers for dep in dependencies if CcInfo in dep])
    closure = depset(getattr(ctx.rule.files, "additional_compiler_inputs", []), transitive = headers)
    plugin_flags = {
        dep[PluginCompileInfo].guard.path: dep[PluginCompileInfo].flags
        for dep in getattr(ctx.rule.attr, "additional_compiler_inputs", [])
        if PluginCompileInfo in dep
    }
    toolchain = find_cc_toolchain(ctx)
    includes = tuple(toolchain.built_in_include_directories)
    units = []
    for action in target.actions:
        if action.mnemonic != "CppCompile":
            continue

        # ThinLTO also declares an indexing .o; only the driver's -o is the primary object.
        objects = {f.path: f for f in action.outputs.to_list() if f.extension == "o"}
        if not objects:
            continue
        argv = action.argv
        if any([arg.startswith("@") for arg in argv]):
            fail("Unexpanded response file in CppCompile for %s" % target.label)
        source_index, output, driver_only, operands = _compile_args(argv, target.label, plugin_flags)
        source_path = argv[source_index]
        if source_path.rsplit(".", 1)[-1] not in _SOURCE_EXTENSIONS:
            continue
        sources = [f for f in action.inputs.to_list() if f.path == source_path]
        if len(sources) != 1 or output not in objects:
            fail("Expected one C++ source and a declared -o object for %s" % target.label)
        units.append(struct(
            source = sources[0],
            source_index = source_index,
            driver_only = driver_only,
            operands = operands,
            object = objects[output],
            argv = tuple(argv),
            inputs = depset(transitive = [action.inputs, closure]),
            headers = closure,
            external_aliases = external_aliases,
            compiler = toolchain.compiler,
            includes = includes,
        ))
    return [_CompileInfo(
        units = depset(units, transitive = [dep.units for dep in transitive]),
        external_aliases = external_aliases,
    )]

_compiles = aspect(
    implementation = _compiles_impl,
    attr_aspects = _DEPENDENCY_ATTRS,
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)

def compile_targets():
    """Return a target list attribute with the compile aspect attached."""
    return attr.label_list(mandatory = True, allow_empty = False, providers = [CcInfo], aspects = [_compiles])

def compile_units(ctx):
    """Collect distinct object paths, preferring PIC over its non-PIC twin.

    Args:
        ctx: Rule context with a compile_targets attribute named targets.

    Returns:
        Compile records in source and object path order.
    """
    units = depset(transitive = [t[_CompileInfo].units for t in ctx.attr.targets]).to_list()
    if not units:
        fail("No main-repository C++ compile actions for %s" % ctx.label)
    objects = {(unit.source.path, unit.object.path): unit for unit in units}
    return [
        objects[(source, output)]
        for source, output in sorted(objects.keys())
        if (source, output[:-2] + ".pic.o") not in objects
    ]

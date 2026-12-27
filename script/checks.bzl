"""Collect the configured source checks' inputs without scanning bazel-bin."""

_TidyInputsInfo = provider("Main files of native clang-tidy actions.", fields = ["paths"])

def _tidy_inputs_impl(target, _ctx):
    paths = []
    for action in target.actions:
        if action.mnemonic == "AobusClangTidy":
            # The main file immediately precedes the compiler flags.
            args = action.argv
            paths.append(args[args.index("--") - 1])
    return [_TidyInputsInfo(paths = paths)]

_tidy_inputs = aspect(implementation = _tidy_inputs_impl)

def _manifests_impl(ctx):
    tidy = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(tidy, json.encode(ctx.attr.tidy[_TidyInputsInfo].paths))
    manifests = [tidy]
    for check in ctx.attr.checks:
        for file in check[DefaultInfo].default_runfiles.files.to_list():
            if file.extension in ("format-manifest", "lint-manifest"):
                manifests.append(file)
    return [DefaultInfo(files = depset(manifests), runfiles = ctx.runfiles(files = manifests))]

source_manifests = rule(
    implementation = _manifests_impl,
    attrs = {
        "checks": attr.label_list(mandatory = True),
        "tidy": attr.label(mandatory = True, aspects = [_tidy_inputs]),
    },
)

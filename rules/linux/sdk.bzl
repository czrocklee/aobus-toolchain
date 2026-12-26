"""Import preinstalled Linux packages without selecting a compiler or a package manager."""

_LISTS = ["includes", "static", "shared", "defines", "linkopts", "deps"]

def _validate(name, spec, packages):
    if not name or not name[0].isalpha() or not all([c.isalnum() or c in "_-.+" for c in name.elems()]):
        fail("Invalid SDK package name: %s" % name)
    if type(spec) != "dict":
        fail("Expected a package object for %s" % name)
    for key, value in spec.items():
        if key == "testonly":
            if type(value) != "bool":
                fail("Expected a boolean for %s.testonly" % name)
        elif key not in _LISTS or type(value) != "list" or not all([type(x) == "string" for x in value]):
            fail("Invalid SDK field or value: %s.%s" % (name, key))
    for dep in spec.get("deps", []):
        if dep not in packages:
            fail("Unknown SDK dependency %s of %s" % (dep, name))

def _project(ctx, name, spec):
    package = dict(spec)
    runtime = {}
    for kind in ["includes", "static", "shared"]:
        paths = []
        for index, value in enumerate(spec.get(kind, [])):
            if not value.startswith("/"):
                fail("Expected an absolute %s path for %s: %s" % (kind, name, value))
            path = ctx.path(value)
            directory = kind == "includes"
            if not path.exists or path.is_dir != directory:
                fail("Missing or invalid %s input for %s: %s" % (kind, name, value))
            dest = "inputs/%s/%s/%d" % (name, kind, index)
            if not directory:
                dest += "/" + path.basename
            if kind == "shared":
                parent = str(path.dirname)
                if any([c in parent for c in [",", ":", "$", " ", "\t", "\n"]]):
                    fail("Unsupported runtime library directory: %s" % parent)
                runtime[parent] = True
            ctx.symlink(path, dest)
            paths.append(dest)
        package[kind] = paths

    package["linkopts"] = spec.get("linkopts", []) + ["-Wl,-rpath," + root for root in runtime]
    return package

def _linux_sdk_impl(ctx):
    if ctx.os.name != "linux":
        fail("linux_sdk requires a Linux host")
    manifest = ctx.getenv(ctx.attr.manifest_env)
    if not manifest or not manifest.startswith("/"):
        fail("Set %s to the absolute path of the Linux SDK manifest" % ctx.attr.manifest_env)
    packages = json.decode(ctx.read(manifest))
    if type(packages) != "dict" or not packages:
        fail("Expected a nonempty SDK package map in %s" % manifest)
    projected = {}
    for name, spec in packages.items():
        _validate(name, spec, packages)
        projected[name] = _project(ctx, name, spec)
    ctx.file("BUILD.bazel", """load(%s, "sdk_targets")

sdk_targets(%s)
""" % (repr(str(Label("//rules/linux:imports.bzl"))), repr(projected)))

linux_sdk = repository_rule(
    implementation = _linux_sdk_impl,
    attrs = {"manifest_env": attr.string(mandatory = True)},
    configure = True,
)
